import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import WebKit
import PhoteryCore

extension Storage {
    static func save(_ g: Gallery) { try? JSONEncoder().encode(g).write(to: folder("Galleries").appendingPathComponent("\(g.id).json"), options: .atomic) }
    /// The newest first.
    static func galleries() -> [Gallery] {
        ((try? FileManager.default.contentsOfDirectory(at: folder("Galleries"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Gallery.self, from: $0) } }.sorted { $0.made > $1.made }
    }
}

/// A gallery for a couple, from the first word to the favourites that come back.
@MainActor @Observable
final class GalleryJob: Identifiable {
    enum Stage: Equatable { case setting, making(Int), ready }
    private(set) var stage = Stage.setting
    var gallery: Gallery { didSet { if gallery != oldValue, stage == .setting { drawSoon() } } }
    /// The photo that is open as the cover, instead of the best one.
    var ownCover = false { didSet { if ownCover != oldValue { cover(); Task { await sample() } } } }
    var watermarked: Bool { didSet { if watermarked != oldValue { Task { await sample() } } } }
    let count: Int
    private(set) var earlier: [Gallery]
    /// Counts up whenever the preview has to be loaded again.
    private(set) var shown = 0
    private(set) var address: URL?
    private(set) var note: String? { didSet { isGood = false } }
    private(set) var isGood = false
    private(set) var zipping = false
    @ObservationIgnored let sampleFolder = Storage.folder("Gallery Preview")
    private struct Source: Sendable { let url: URL, key: String?, edits: Adjustments, shape: Double, value: Double, focus: CGPoint? }
    @ObservationIgnored private let sources: [Source]
    @ObservationIgnored private let current: Int?
    @ObservationIgnored private let watermark: Watermark
    @ObservationIgnored private var samples: [Gallery.Item] = []
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var share: WebShare?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var sampling = 0

    init(_ model: AppModel, _ list: [PhotoItem]) {
        var g = Gallery()
        g.phone = UserDefaults.standard.string(forKey: "galleryPhone") ?? ""
        g.language = UserDefaults.standard.string(forKey: "galleryLanguage").flatMap(Gallery.Language.init) ?? .english
        g.font = UserDefaults.standard.string(forKey: "galleryFont") ?? g.font
        if let d = model.photo?.properties["{Exif}"] as? [String: Any], let t = d["DateTimeOriginal"] as? String {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let day = f.date(from: t) { let o = DateFormatter(); o.locale = Locale(identifier: g.language == .hindi ? "hi_IN" : "en_IN"); o.dateFormat = "d MMMM yyyy"; g.line = o.string(from: day) }
        }
        gallery = g; count = list.count
        watermark = model.export.watermark; watermarked = model.export.watermark.isOn
        sources = list.map { i in
            let a = i.id == model.currentID ? model.adj : i.key.flatMap(Storage.loadEdits) ?? Adjustments(), taken = Double(i.check?.shape ?? 1.5), size = CGSize(width: taken * 1000, height: 1000), c = Engine.croppedSize(size, a.geometry)
            let faces = i.check?.faces ?? [], all = faces.first.map { f in faces.dropFirst().reduce(f.box) { $0.union($1.box) } }
            return Source(url: i.url, key: i.key, edits: a, shape: c.width / c.height, value: Double(max(i.mark, 0)) * 0.5 + Double(i.check?.score ?? 0), focus: all.map { Engine.shownPoint(CGPoint(x: $0.midX, y: $0.midY), size, a.geometry) })
        }
        current = list.firstIndex { $0.id == model.currentID }
        earlier = Storage.galleries()
        cover()
        Task { await sample() }
    }
    private func cover() {
        (gallery.cover, gallery.wide) = Gallery.covers(sources.map { ($0.shape, $0.value, $0.focus) })
        if ownCover, let n = current { let c = Gallery.Cover(number: n + 1, focus: sources[n].focus ?? CGPoint(x: 0.5, y: 0.4)); gallery.cover = c; if sources[n].shape >= 1.2 { gallery.wide = c } }
    }

    // MARK: The preview: the real page, with the cover and the first few photos

    private func sample() async {
        sampling += 1
        let run = sampling, first = gallery.cover.number - 1, list = ([first] + sources.indices.filter { $0 != first }.prefix(7)).filter(sources.indices.contains).map { sources[$0] }, folder = sampleFolder, w = watermarked ? watermark : nil
        let made = await Task.detached(priority: .userInitiated) { () -> [Gallery.Item] in
            for d in ["photos", "small"] { try? FileManager.default.createDirectory(at: folder.appendingPathComponent(d), withIntermediateDirectories: true) }
            return list.enumerated().compactMap { n, s in autoreleasepool {
                guard let p = try? Photo(url: s.url), let cg = try? Exporter().web(p, s.edits, longSide: 1200, watermark: w), (try? Gallery.write(cg, number: n + 1, to: folder)) != nil else { return nil }
                var i = Gallery.Item(file: s.url.path, key: s.key); i.width = cg.width; i.height = cg.height; return i
            } }
        }.value
        guard run == sampling else { return }
        samples = made; draw()
    }
    private func drawSoon() { drawing?.cancel(); drawing = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { draw() } } }
    private func draw() {
        guard !samples.isEmpty, stage == .setting else { return }
        var g = gallery; g.items = samples; g.cover.number = 1; g.wide = g.cover
        // Numbers and the amount are those of the whole gallery.
        let page = g.page().replacingOccurrences(of: "<span>\(samples.count) ", with: "<span>\(count) ")
        try? page.write(to: sampleFolder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        shown += 1
    }

    // MARK: Making it

    static let place: URL = ProcessInfo.processInfo.environment["PHOTERY_GALLERIES"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery Galleries", isDirectory: true)
    func stop() { stopped = true }
    func make() async {
        UserDefaults.standard.set(gallery.phone, forKey: "galleryPhone"); UserDefaults.standard.set(gallery.language.rawValue, forKey: "galleryLanguage"); UserDefaults.standard.set(gallery.font, forKey: "galleryFont")
        let name = gallery.title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces), base = name.isEmpty ? "Gallery" : name
        var folder = Self.place.appendingPathComponent(base, isDirectory: true), k = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = Self.place.appendingPathComponent("\(base) \(k)", isDirectory: true); k += 1 }
        let to = folder, all = sources, w = watermarked ? watermark : nil
        stopped = false; note = nil; stage = .making(0)
        do {
            for d in ["photos", "small"] { try FileManager.default.createDirectory(at: to.appendingPathComponent(d), withIntermediateDirectories: true) }
            var items = [Gallery.Item?](repeating: nil, count: all.count), done = 0, next = 0
            // Three at a time keep the processor busy, and the memory small.
            try await withThrowingTaskGroup(of: (Int, Gallery.Item).self) { g in
                func add() { guard next < all.count else { return }; let n = next, s = all[n]; next += 1; g.addTask(priority: .userInitiated) { try autoreleasepool {
                    let p = try Photo(url: s.url), cg = try Exporter().web(p, s.edits, watermark: w); try Gallery.write(cg, number: n + 1, to: to)
                    var i = Gallery.Item(file: s.url.path, key: s.key ?? Photo.fingerprint(s.url)); i.width = cg.width; i.height = cg.height; return (n, i)
                } } }
                for _ in 0..<3 { add() }
                while let (n, i) = try await g.next() { items[n] = i; done += 1; stage = .making(done); if stopped { g.cancelAll(); throw CancellationError() }; add() }
            }
            var g = gallery; g.items = items.compactMap { $0 }; g.folder = to.path; g.made = Date()
            try g.page().write(to: to.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
            Storage.save(g)
            stage = .ready; gallery = g; earlier = Storage.galleries()
            show()
        } catch {
            // Only what was just made here.
            try? FileManager.default.removeItem(at: to)
            stage = .setting
            if !(error is CancellationError) { note = error.localizedDescription }
        }
    }

    // MARK: Showing it, and what comes back

    var folder: URL { URL(fileURLWithPath: gallery.folder, isDirectory: true) }
    var isThere: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path) }
    func open(_ g: Gallery) { close(); stage = .ready; gallery = g; note = nil; show() }
    func newOne() { close(); stage = .setting }
    private func show() {
        guard isThere else { note = "The folder of this gallery was moved or deleted. Favourites can still be taken over."; return }
        do {
            let s = try WebShare(folder: folder, index: gallery.page(live: true)) { [weak self] who, photos in Task { @MainActor in self?.came(photos, from: who) } }
            share = s
            s.start { [weak self] u in Task { @MainActor in guard let self, self.share === s else { return }; self.address = u; if u == nil { self.note = "This Mac isn't connected to a network, so phones can't open the gallery directly." } } }
        } catch { note = error.localizedDescription }
    }
    private func came(_ photos: [Int], from who: String) { gallery.hearts[who] = photos; Storage.save(gallery) }
    /// A message from the couple. It may belong to an earlier gallery.
    func read(_ text: String) {
        let r = Gallery.read(text)
        guard !r.numbers.isEmpty else { note = "No favourites were found in what you copied. Copy the couple's whole message, then try again."; return }
        if let id = r.id, id != gallery.id { guard let g = Storage.galleries().first(where: { $0.id == id }) else { note = "These favourites belong to a gallery that isn't on this Mac."; return }; open(g) }
        note = "Read \(r.numbers.count) \(r.numbers.count == 1 ? "favourite" : "favourites") from the message."; isGood = true
        came(r.numbers, from: r.who ?? "message")
    }
    func zip() async {
        zipping = true; defer { zipping = false }
        let from = folder, to = from.deletingLastPathComponent().appendingPathComponent(from.lastPathComponent + ".zip")
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            try? FileManager.default.removeItem(at: to)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-c", "-k", "--norsrc", "--keepParent", from.path, to.path]
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit(); return p.terminationStatus == 0
        }.value
        if ok { NSWorkspace.shared.activateFileViewerSelecting([to]) } else { note = "The zip file couldn't be written." }
    }
    func close() { share?.stop(); share = nil; address = nil }
}

struct GallerySheet: View {
    let model: AppModel
    @Bindable var job: GalleryJob
    @Environment(\.dismiss) private var dismiss
    @AppStorage("galleryStars") private var stars = true

    var body: some View {
        Group { if case .ready = job.stage { ready } else { setting } }
            .background(Theme.panel).foregroundStyle(Theme.text).onDisappear { job.close() }
    }

    // MARK: Before

    private var setting: some View {
        HStack(alignment: .top, spacing: 26) {
            PagePreview(folder: job.sampleFolder, shown: job.shown).frame(width: 270, height: 540).background(Theme.canvas).clipShape(RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color(white: 0.34), lineWidth: 1))
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Gallery for the couple").font(.system(size: 15, weight: .semibold)); Spacer()
                    if !job.earlier.isEmpty { Menu("Earlier Galleries") { ForEach(job.earlier.prefix(20)) { g in Button("\(g.title.isEmpty ? "Without a name" : g.title), \(g.made.formatted(date: .abbreviated, time: .omitted)), ♥ \(g.favourites.count)") { job.open(g) } } }.fixedSize() }
                }
                Text("A web page with \(job.count) photos. They tap a heart on the ones they love, and Photery takes the favourites over.").font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 11) {
                    row("Names") { TextField("AARAV & MEERA", text: $job.gallery.title) }
                    row("Line below") { TextField("12 December 2026, Udaipur", text: $job.gallery.line) }
                    row("Lettering") { Picker("", selection: $job.gallery.font) { ForEach(Fonts.curated, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden().fixedSize() }
                    row("Cover") { Picker("", selection: $job.ownCover) { Text("The best photo").tag(false); Text("The photo I have open").tag(true) }.labelsHidden().fixedSize() }
                    row("Language") { Segments(options: Gallery.Language.allCases.map { ($0, $0.title) }, selection: $job.gallery.language).frame(width: 170) }
                    row("Your WhatsApp") {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("+91 98765 43210", text: $job.gallery.phone).frame(width: 170)
                            Text("With country code. Their favourites then come straight to you. Empty, they choose whom to send them to.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if model.export.watermark.isOn { row("Watermark") { Toggle("Your watermark on every photo", isOn: $job.watermarked).toggleStyle(.checkbox) } }
                }.textFieldStyle(.roundedBorder)
                Spacer(minLength: 0)
                if let n = job.note { Text(n).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 10) {
                    if case .making(let n) = job.stage {
                        ProgressView(value: Double(n), total: Double(max(job.count, 1))).frame(width: 130); Text("\(n) of \(job.count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.dim)
                        Spacer(); Button("Stop") { job.stop() }
                    } else {
                        Text("2048 pixels, without camera data or places. Your originals stay with you.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Button("Create Gallery") { Task { await job.make() } }.keyboardShortcut(.defaultAction)
                    }
                }
            }.frame(width: 460, height: 540)
        }.padding(22)
    }
    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View { GridRow { Text(t).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing); c().frame(maxWidth: .infinity, alignment: .leading) }.font(.system(size: 12.5)) }

    // MARK: After

    private var ready: some View {
        let g = job.gallery, n = g.favourites.count, lists = g.hearts.values.filter { !$0.isEmpty }.count
        return HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(.white)
                    if let u = job.address, let q = Self.code(u.absoluteString) { Image(decorative: q, scale: 1).interpolation(.none).resizable().padding(16) } else { Image(systemName: "wifi.slash").font(.system(size: 34)).foregroundStyle(.gray) }
                }.frame(width: 260, height: 260)
                Text(job.address == nil ? "Phones can't reach this Mac." : "Scan with a phone in the same Wi-Fi.").font(.system(size: 13, weight: .semibold))
                if let u = job.address { Text(u.absoluteString).font(.system(size: 11)).foregroundStyle(Theme.dim).textSelection(.enabled).lineLimit(1) }
                Text("The photos go straight from this Mac to the phone, for as long as this window is open. macOS may ask whether Photery may accept connections: allow it.").font(.system(size: 11)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }.frame(width: 270)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) { Text(g.title.isEmpty ? "Gallery" : g.title).font(.system(size: 15, weight: .semibold)).lineLimit(1); Spacer(); Button("New Gallery") { job.newOne() }.buttonStyle(SmallButton()) }
                HStack(spacing: 10) {
                    Image(systemName: n > 0 ? "heart.fill" : "heart").foregroundStyle(Theme.accent).font(.system(size: 22))
                    Text("\(n)").font(.system(size: 26, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
                    Text("of \(g.items.count) photos" + (lists > 1 ? ", from \(lists) lists" : "")).font(.system(size: 12.5)).foregroundStyle(Theme.dim)
                }
                Text(n == 0 ? "Hearts appear here as soon as somebody taps one." : Gallery.short(g.favourites)).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(3).fixedSize(horizontal: false, vertical: true).monospacedDigit()
                Toggle("Give them 5 stars", isOn: $stars).toggleStyle(.checkbox).font(.system(size: 12.5))
                Button("Take Over \(n) Favourites") { job.close(); model.take(g, stars: stars); dismiss() }.buttonStyle(SmallButton(prominent: true)).disabled(n == 0).help("Selects them in the filmstrip")
                Theme.line.frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Somewhere else?").font(.system(size: 12.5, weight: .semibold))
                    Text("Put the folder on a website and send the couple the link. They send their favourites by WhatsApp or email: copy that message and click Paste Message. On a computer, the page also opens without a website.").font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Paste Message") { job.read(NSPasteboard.general.string(forType: .string) ?? "") }.buttonStyle(SmallButton())
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.folder]) }.buttonStyle(SmallButton()).disabled(!job.isThere)
                        Button("Zip") { Task { await job.zip() } }.buttonStyle(SmallButton()).disabled(!job.isThere || job.zipping).help("One file, for sending or uploading")
                        Button("Open in Browser") { NSWorkspace.shared.open(job.folder.appendingPathComponent("index.html")) }.buttonStyle(SmallButton()).disabled(!job.isThere)
                    }
                }
                Spacer(minLength: 0)
                HStack { if let t = job.note { Text(t).font(.system(size: 12)).foregroundStyle(job.isGood ? Theme.good : .orange).fixedSize(horizontal: false, vertical: true) }; if job.zipping { ProgressView().controlSize(.small) }; Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }.frame(width: 440)
        }.padding(22).frame(height: 440)
    }
    private static func code(_ s: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"
        return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

/// The page as a phone shows it, at a smaller scale.
private struct PagePreview: NSViewRepresentable {
    let folder: URL, shown: Int
    final class Keeper { var shown = 0 }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: c); v.pageZoom = 270 / 390; v.underPageBackgroundColor = NSColor(white: 0.115, alpha: 1); v.setAccessibilityLabel("Preview of the gallery")
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        guard shown > 0, context.coordinator.shown != shown else { return }
        context.coordinator.shown = shown
        v.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
    }
}

extension AppModel {
    /// For the selected photos, or for all that are shown and not rejected.
    func startGallery() {
        guard photo != nil, galleryJob == nil else { return }
        flush()
        let list = selected.count > 1 ? items.filter { selected.contains($0.id) } : shown.filter { !$0.isRejected }
        guard list.count > 1 else { say("Open the photos the couple should choose from first."); return }
        galleryJob = GalleryJob(self, list)
    }
    /// The couple's message is on the clipboard.
    func readFavourites() {
        let text = NSPasteboard.general.string(forType: .string) ?? "", r = Gallery.read(text), all = Storage.galleries()
        guard !all.isEmpty else { say("There is no gallery yet. Make one with File › Gallery for the Couple."); return }
        guard let g = r.id.flatMap({ id in all.first { $0.id == id } }) else { say("Copy the couple's whole message first, then choose this again."); return }
        let j = GalleryJob(self, shown.isEmpty ? items : shown); j.open(g); j.read(text); galleryJob = j
    }
    /// Finds the favourites among the open photos, opens those that aren't, selects them all, and gives them stars.
    func take(_ g: Gallery, stars: Bool) {
        var byKey: [String: PhotoItem] = [:]; for i in items { if let k = i.key { byKey[k] = i } }
        var found: [URL] = [], open: [URL] = [], missing = 0
        // Their folder may have been sorted since the gallery was made.
        let gone = g.favourites.map { URL(fileURLWithPath: g.items[$0 - 1].file).standardizedFileURL.path }.filter { !FileManager.default.fileExists(atPath: $0) }
        let sorted = gone.isEmpty ? [:] : Sorter.follow(gone, through: Storage.sortLogs().reversed().compactMap(Storage.sortLog))
        for n in g.favourites {
            let i = g.items[n - 1], old = URL(fileURLWithPath: i.file).standardizedFileURL, u = sorted[old.path] ?? old
            if let p = item(u) ?? i.key.flatMap({ byKey[$0] }) { found.append(p.url) } else if FileManager.default.fileExists(atPath: u.path) { open.append(u) } else { missing += 1 }
        }
        if !open.isEmpty { include(open) }
        let all = found + open
        guard let first = all.first else { say("None of these photos could be found. They may have been moved."); return }
        filter = .all; home = false
        if stars { change(Dictionary(all.map { ($0, 5) }) { a, _ in a }) }
        show(items.first { all.contains($0.url) }?.url ?? first)
        selected = Set(all)
        say("\(all.count) favourites are selected\(stars ? " and have 5 stars" : "").\(missing > 0 ? " \(missing) couldn't be found: they may have been moved." : "")")
    }
}
