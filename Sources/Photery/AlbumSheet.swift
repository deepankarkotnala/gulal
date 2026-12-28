import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PhoteryCore

extension Storage {
    static func save(_ a: Album) { try? JSONEncoder().encode(a).write(to: folder("Albums").appendingPathComponent("\(a.id.uuidString).json"), options: .atomic) }
    /// The newest first.
    static func albums() -> [Album] {
        ((try? FileManager.default.contentsOfDirectory(at: folder("Albums"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Album.self, from: $0) } }.sorted { $0.made > $1.made }
    }
}

/// Album pages being laid out.
@MainActor @Observable
final class AlbumJob: Identifiable {
    private(set) var album: Album { didSet { saveSoon() } }
    /// Small copies of the photos with their edits.
    private(set) var small: [Int: CGImage] = [:]
    private(set) var loaded = 0
    var selected: UUID?
    private(set) var writing: (done: Int, total: Int)?
    private(set) var similar: Int
    var leavesOut = true { didSet { if leavesOut != oldValue { choose() } } }
    private(set) var canUndo = false
    private(set) var earlier: [Album] = []
    @ObservationIgnored private var steps: [Album] = []
    @ObservationIgnored private var byHand = false
    @ObservationIgnored private var edits: [String: Adjustments] = [:]
    @ObservationIgnored private var all: [(picture: Album.Picture, extra: Bool)] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var last = Date.distantPast

    init(_ model: AppModel, _ items: [PhotoItem]) {
        var a = Album()
        let d = UserDefaults.standard
        a.font = d.string(forKey: "albumFont") ?? a.font; a.paper = Album.Paper.all.first { $0.name == d.string(forKey: "albumPaper") } ?? a.paper; a.ground = d.string(forKey: "albumGround").flatMap(Album.Ground.init) ?? a.ground
        a.amount = d.string(forKey: "albumAmount").flatMap(Album.Amount.init) ?? a.amount; a.gap = d.object(forKey: "albumGap") as? Double ?? a.gap; a.margin = d.object(forKey: "albumMargin") as? Double ?? a.margin
        for i in items {
            let e = i.id == model.currentID ? model.adj : i.key.flatMap(Storage.loadEdits) ?? Adjustments(), taken = Double(i.check?.shape ?? 0) > 0 ? Double(i.check!.shape) : i.thumb.map { $0.size.width / max($0.size.height, 1) } ?? 1.5, size = CGSize(width: taken * 1000, height: 1000), c = Engine.croppedSize(size, e.geometry)
            let faces = (i.check?.faces ?? []).map { f -> CGRect in let p = Engine.shownPoint(CGPoint(x: f.box.minX, y: f.box.minY), size, e.geometry), q = Engine.shownPoint(CGPoint(x: f.box.maxX, y: f.box.maxY), size, e.geometry); return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(q.x - p.x), height: abs(q.y - p.y)) }.filter { CGRect(x: 0, y: 0, width: 1, height: 1).contains(CGPoint(x: $0.midX, y: $0.midY)) }
            edits[i.url.path] = e
            all.append((Album.Picture(file: i.url.path, key: i.key, ratio: c.width / c.height, value: Double(max(i.mark, 0)) * 0.12 + Double(max(i.check?.score ?? 0.4, 0)), taken: i.check?.taken, faces: faces), i.seriesID != nil && !i.isBest && i.mark < 1))
        }
        similar = all.count { $0.extra }
        album = a
        earlier = Storage.albums()
        choose()
    }
    /// Begins with the photos that take part.
    private func choose() {
        var a = album; a.id = UUID(); a.pictures = all.filter { !leavesOut || !$0.extra }.map(\.picture); a.arrange()
        steps = []; canUndo = false; byHand = false; album = a; selected = nil; load()
    }
    /// An earlier album goes on where it was left. Its photos get the edits they have now.
    func open(_ a: Album) {
        for p in a.pictures where edits[p.file] == nil { edits[p.file] = p.key.flatMap(Storage.loadEdits) ?? Adjustments() }
        steps = []; canUndo = false; byHand = true; similar = 0; album = a; selected = nil; load()
    }
    private func load() {
        loading?.cancel(); small = [:]; loaded = 0
        let list = album.pictures, edits = edits
        loading = Task {
            await withTaskGroup(of: (Int, CGImage?).self) { g in
                var next = 0
                func add() { guard next < list.count else { return }; let n = next, p = list[n]; next += 1; g.addTask(priority: .userInitiated) { autoreleasepool { (n, (try? Photo(url: URL(fileURLWithPath: p.file))).flatMap { Exporter().preview($0, edits[p.file] ?? Adjustments(), ExportSettings(), longSide: 620) }) } } }
                for _ in 0..<3 { add() }
                while let (n, i) = await g.next() { if Task.isCancelled { return }; if let i { small[n] = i }; loaded += 1; add() }
            }
        }
    }
    func close() { loading?.cancel(); saving?.cancel(); if !album.pictures.isEmpty, byHand || !album.title.isEmpty { Storage.save(album) } }
    private func saveSoon() {
        saving?.cancel()
        guard byHand || !album.title.isEmpty else { return }
        let a = album; saving = Task { try? await Task.sleep(for: .seconds(1)); if !Task.isCancelled { Storage.save(a) } }
    }

    // MARK: Changes

    /// Settings for the whole album. Typing or dragging counts as one step.
    func set(_ f: (inout Album) -> Void) {
        var a = album; f(&a)
        guard a != album else { return }
        // Another amount or paper lays everything out afresh, as long as nothing was moved by hand.
        if a.amount != album.amount || !byHand && (a.paper != album.paper || a.title.isEmpty != album.title.isEmpty) { let h = Dictionary(a.pages.compactMap { p in p.heading.isEmpty ? nil : p.photos.first.map { ($0, p.heading) } }) { x, _ in x }; a.arrange(); for i in a.pages.indices { if let t = a.pages[i].photos.first.flatMap({ h[$0] }) { a.pages[i].heading = t } } }
        step(); album = a
        let d = UserDefaults.standard; d.set(a.font, forKey: "albumFont"); d.set(a.paper.name, forKey: "albumPaper"); d.set(a.ground.rawValue, forKey: "albumGround"); d.set(a.amount.rawValue, forKey: "albumAmount"); d.set(a.gap, forKey: "albumGap"); d.set(a.margin, forKey: "albumMargin")
    }
    /// A change to single pages.
    func change(_ f: (inout Album) -> Void) { var a = album; f(&a); guard a != album else { return }; last = .distantPast; step(); byHand = true; album = a }
    private func step() { let now = Date(); if now.timeIntervalSince(last) > 0.8 { steps.append(album); if steps.count > 100 { steps.removeFirst() } }; last = now; canUndo = true }
    func undo() { if let a = steps.popLast() { album = a }; canUndo = !steps.isEmpty; last = .distantPast }
    var page: Int? { selected.flatMap { id in album.pages.firstIndex { $0.id == id } } }

    /// One sheet as a picture, for the window.
    nonisolated static func picture(_ a: Album, _ sheet: [Album.Page?], _ small: [Int: CGImage], scale: Double) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int((a.paper.sheet.width * scale).rounded()), height: Int((a.paper.height * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        a.draw(sheet, in: c, scale: scale) { p, _ in small[p.photo].flatMap { i in i.cropping(to: CGRect(x: p.crop.minX * CGFloat(i.width), y: p.crop.minY * CGFloat(i.height), width: p.crop.width * CGFloat(i.width), height: p.crop.height * CGFloat(i.height))) } }
        return c.makeImage()
    }

    // MARK: Printing

    enum Kind { case pages, pdf, printery }
    func write(_ kind: Kind, to folder: URL, name: String) async -> Result<[URL], Error> {
        let a = album, n = a.sheets.count, edits = edits
        var files: [URL] = []
        writing = (0, n); defer { writing = nil }
        let work = kind == .pdf ? FileManager.default.temporaryDirectory.appendingPathComponent("album-\(UUID().uuidString)") : folder
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            for i in 0..<n {
                files.append(try await Task.detached(priority: .userInitiated) {
                    let cg = try Exporter().sheet(a, i) { p in
                        let u = URL(fileURLWithPath: p.file)
                        guard FileManager.default.fileExists(atPath: u.path) else { throw LUTError("“\(u.lastPathComponent)” isn't there any more. Remove it from the album, or put it back.") }
                        return (try Photo(url: u), edits[p.file] ?? Adjustments())
                    }
                    let u = AppModel.freeName(String(format: "\(name) %02d", i + 1), "jpg", in: work); try Album.write(cg, dpi: 300, to: u); return u
                }.value)
                writing = (i + 1, n)
            }
            if kind == .pdf {
                let made = files, u = AppModel.freeName(name, "pdf", in: folder), size = a.paper.sheet, title = a.title
                defer { try? FileManager.default.removeItem(at: work) }
                try await Task.detached(priority: .userInitiated) { try Album.pdf(made, size: size, title: title, to: u) }.value
                files = [u]
            }
            return .success(files)
        } catch { if kind == .pdf { try? FileManager.default.removeItem(at: work) }; return .failure(error) }
    }
}

struct AlbumSheet: View {
    let model: AppModel
    @Bindable var job: AlbumJob
    @Environment(\.dismiss) private var dismiss
    private let size: CGSize = { let w = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }?.frame.size ?? CGSize(width: 1200, height: 800); return CGSize(width: min(max(w.width - 80, 900), 1600), height: min(max(w.height - 70, 540), 1000)) }()

    var body: some View {
        HStack(spacing: 0) { pages; Theme.line.frame(width: 1); panel.frame(width: 300) }
            .frame(width: size.width, height: size.height).background(Theme.panel).foregroundStyle(Theme.text).onDisappear { job.close() }
    }

    // MARK: The pages

    private var pages: some View {
        let a = job.album, wide = a.paper.fold, columns = wide ? 1 : 2, room = size.width - 300 - 60, one = min(wide ? room : (room - 24) / 2, (size.height - 90) * a.paper.sheet.width / a.paper.height)
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(one), spacing: 24), count: columns), spacing: 22) {
                ForEach(Array(a.sheets.enumerated()), id: \.offset) { n, s in SheetView(job: job, sheet: s, number: n + 1, width: one) }
            }.padding(.vertical, 24).frame(maxWidth: .infinity)
        }.background(Theme.canvas)
        .overlay(alignment: .bottomLeading) { if job.loaded < a.pictures.count { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("\(job.loaded) of \(a.pictures.count) photos").monospacedDigit() }.font(.system(size: 11.5)).padding(8).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(12) } }
    }

    // MARK: Settings

    private func bind<T>(_ k: WritableKeyPath<Album, T>) -> Binding<T> { Binding(get: { job.album[keyPath: k] }, set: { v in job.set { $0[keyPath: k] = v } }) }
    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Album pages").font(.system(size: 15, weight: .semibold)); Spacer()
                        if !job.earlier.isEmpty { Menu("Earlier") { ForEach(job.earlier.prefix(20)) { a in Button("\(a.title.isEmpty ? "Without a name" : a.title), \(a.pages.count) pages, \(a.made.formatted(date: .abbreviated, time: .omitted))") { job.open(a) } } }.fixedSize() }
                    }
                    group("Names") {
                        TextField("AARAV & MEERA", text: bind(\.title)).textFieldStyle(.roundedBorder)
                        TextField("12 December 2026, Udaipur", text: bind(\.line)).textFieldStyle(.roundedBorder)
                        Picker("", selection: bind(\.font)) { ForEach(Fonts.curated, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden()
                    }
                    group("Paper") {
                        Picker("", selection: bind(\.paper)) { ForEach(Album.Paper.all) { Text($0.name).tag($0) } }.labelsHidden()
                        Segments(options: Album.Ground.allCases.map { ($0, $0.title) }, selection: bind(\.ground))
                    }
                    group("Photos on a page") {
                        Segments(options: Album.Amount.allCases.map { ($0, $0.title) }, selection: bind(\.amount))
                        ValueSlider(title: "Margin", value: bind(\.margin), range: 0...30, rest: 12, signed: false)
                        ValueSlider(title: "Gap", value: bind(\.gap), range: 0...12, rest: 3, decimals: 1, signed: false)
                        if job.similar > 0 { Toggle("Leave out \(job.similar) similar shots", isOn: $job.leavesOut).toggleStyle(.checkbox).help("Of every series, only the best shot takes part") }
                    }
                    Theme.line.frame(height: 1)
                    if let n = job.page { page(n) } else { Text("Click a page to change it. Drag a photo onto another one, and they change places.").font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                }.font(.system(size: 12.5)).padding(16)
            }
            Theme.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                if let w = job.writing { ProgressView(value: Double(w.done), total: Double(max(w.total, 1))); Text("Page \(min(w.done + 1, w.total)) of \(w.total)").font(.system(size: 11.5)).foregroundStyle(Theme.dim).monospacedDigit() }
                else { Text("\(job.album.sheets.count) \(job.album.paper.fold ? "sheets" : "pages") with \(job.album.pictures.count) photos, at 300 dpi").font(.system(size: 11.5)).foregroundStyle(Theme.dim) }
                if AppModel.printery != nil { Button { Task { await finish(.printery) } } label: { Text("Open in Printery").frame(maxWidth: .infinity) }.buttonStyle(SmallButton(prominent: true)) }
                HStack {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Undo") { job.undo() }.keyboardShortcut("z").disabled(!job.canUndo)
                    Spacer()
                    Menu("Save") { Button("Pages as JPEG…") { Task { await finish(.pages) } }; Button("One PDF…") { Task { await finish(.pdf) } } }.fixedSize()
                }
            }.padding(16).disabled(job.writing != nil || job.album.pages.isEmpty)
        }
    }
    private func group<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View { VStack(alignment: .leading, spacing: 8) { Text(t).font(.system(size: 12, weight: .semibold)); c() } }
    private func page(_ n: Int) -> some View {
        let p = job.album.pages[n]
        return group(p.isTitle ? "The title" : "Page \(n + 1)") {
            if p.isTitle { Text("Drag any photo of the album here to use it for the title.").font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            else {
                HStack(spacing: 8) {
                    IconButton(symbol: "minus", help: "Move the last photo to the next page") { job.change { $0.fewer(n) } }.disabled(p.photos.count < 2)
                    Text(p.photos.count == 1 ? "1 photo" : "\(p.photos.count) photos").monospacedDigit().frame(width: 62)
                    IconButton(symbol: "plus", help: "Take a photo from the next page") { job.change { $0.more(n) } }.disabled(p.photos.count >= 6 || n + 1 >= job.album.pages.count)
                    Spacer()
                    Button("Another Layout") { job.change { $0.pages[n].variant += 1 } }.buttonStyle(SmallButton()).fixedSize()
                }
                TextField("Heading, for example Mehendi or हल्दी", text: Binding(get: { job.page.map { job.album.pages[$0].heading } ?? "" }, set: { v in job.set { if $0.pages.indices.contains(n) { $0.pages[n].heading = v } } })).textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: Out

    private func finish(_ kind: AlbumJob.Kind) async {
        let a = job.album, name = a.title.isEmpty ? "Album" : a.title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ")
        var folder: URL
        if kind == .printery { folder = AppModel.printeryFolder } else {
            let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.prompt = "Save Here"; p.message = kind == .pdf ? "Choose a folder for the PDF" : "Choose a folder for the pages"
            guard p.runModal() == .OK, let u = p.url else { return }
            folder = u
            if kind == .pages { var u = folder.appendingPathComponent(name, isDirectory: true), k = 2; while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(name) \(k)", isDirectory: true); k += 1 }; folder = u }
        }
        switch await job.write(kind, to: folder, name: name) {
        case .failure(let e): let q = NSAlert(); q.messageText = "The album couldn't be finished"; q.informativeText = e.localizedDescription; q.runModal()
        case .success(let files): dismiss(); if kind == .printery { model.hand(files) } else { NSWorkspace.shared.activateFileViewerSelecting(kind == .pdf ? files : [folder]); model.say(kind == .pdf ? "The PDF is saved." : "\(files.count) pages are saved.") }
        }
    }
}

/// One sheet of paper with its photos. Drawn like the printed one, with places to click and drag laid over it.
private struct SheetView: View {
    let job: AlbumJob, sheet: [Album.Page?], number: Int, width: CGFloat
    @State private var picture: CGImage?
    private struct Key: Equatable { let sheet: [Album.Page?], ground: Album.Ground, paper: Album.Paper, gap: Double, margin: Double, title: String, line: String, font: String, there: Int, width: CGFloat }

    var body: some View {
        let a = job.album, k = width / a.paper.sheet.width, photos = Set(sheet.compactMap { $0 }.flatMap(\.photos))
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                if let picture { Image(decorative: picture, scale: 1).resizable().interpolation(.high) } else { Color(white: 0.25) }
                if a.paper.fold { Rectangle().fill(.black.opacity(0.16)).frame(width: 1).offset(x: width / 2) }
                ForEach(Array(sheet.enumerated()), id: \.offset) { half, p in if let p { overlay(p, CGFloat(half) * a.paper.width * k, k) } }
            }
            .frame(width: width, height: a.paper.height * k).shadow(color: .black.opacity(0.4), radius: 5, y: 2)
            Text("\(number)").font(.system(size: 10.5)).foregroundStyle(Theme.dim).monospacedDigit()
        }
        .task(id: Key(sheet: sheet, ground: a.ground, paper: a.paper, gap: a.gap, margin: a.margin, title: a.title, line: a.line, font: a.font, there: photos.count { job.small[$0] != nil }, width: width)) {
            let s = sheet, small = job.small.filter { photos.contains($0.key) }, scale = Double(width * 2 / a.paper.sheet.width)
            let made = await Task.detached(priority: .userInitiated) { AlbumJob.picture(a, s, small, scale: scale) }.value
            if !Task.isCancelled { picture = made }
        }
    }
    @ViewBuilder private func overlay(_ p: Album.Page, _ x: CGFloat, _ k: CGFloat) -> some View {
        let a = job.album, on = job.selected == p.id
        Rectangle().fill(.clear).contentShape(Rectangle()).frame(width: a.paper.width * k, height: a.paper.height * k).overlay { if on { Rectangle().strokeBorder(Theme.accent, lineWidth: 2.5) } }.offset(x: x)
            .onTapGesture { job.selected = on ? nil : p.id }.accessibilityLabel("Page \((a.pages.firstIndex { $0.id == p.id } ?? 0) + 1), \(p.photos.count) photos").accessibilityAddTraits(.isButton)
        ForEach(a.places(p), id: \.photo) { q in PhotoSpot(job: job, page: p.id, title: p.isTitle, photo: q.photo).frame(width: q.rect.width * k, height: q.rect.height * k).offset(x: x + q.rect.minX * k, y: q.rect.minY * k) }
    }
}
private struct PhotoSpot: View {
    let job: AlbumJob, page: UUID, title: Bool, photo: Int
    @State private var over = false
    var body: some View {
        Rectangle().fill(over ? Theme.accent.opacity(0.35) : .clear).contentShape(Rectangle())
            .onTapGesture { job.selected = job.selected == page ? nil : page }
            .draggable("photery-album:\(page.uuidString):\(photo)") { if let i = job.small[photo] { Image(decorative: i, scale: 1).resizable().scaledToFit().frame(width: 130) } }
            .dropDestination(for: String.self) { list, _ in
                let w = (list.first ?? "").split(separator: ":").map(String.init)
                guard w.count == 3, w[0] == "photery-album", let from = UUID(uuidString: w[1]), let other = Int(w[2]), let i = job.album.pages.firstIndex(where: { $0.id == from }), let j = job.album.pages.firstIndex(where: { $0.id == page }), i != j || other != photo else { return false }
                job.change { $0.swap((i, other), (j, photo)) }; return true
            } isTargeted: { over = $0 }
            .contextMenu {
                if !title { Button("Remove from the Album") { job.change { a in if let n = a.pages.firstIndex(where: { $0.id == page }) { a.remove(photo, from: n) } } } }
                Button("Show in Finder") { if job.album.pictures.indices.contains(photo) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: job.album.pictures[photo].file)]) } }
            }
    }
}

extension AppModel {
    /// From the selected photos, or from all that are shown and not rejected.
    func startAlbum() {
        guard photo != nil, albumJob == nil else { return }
        flush()
        let list = selected.count > 1 ? items.filter { selected.contains($0.id) } : shown.filter { !$0.isRejected }
        guard list.count > 1 else { say("Open the photos for the album first."); return }
        guard list.count <= 600 else { say("These are \(list.count) photos. Choose up to 600, for example with Show › 4 stars and up."); return }
        albumJob = AlbumJob(self, list)
    }
}
