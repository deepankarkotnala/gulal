import AppKit
import SwiftUI
import PhoteryCore

/// What goes to Instagram: one photo, alone or spread over several slides, or several photos in one post.
@MainActor @Observable
final class InstagramPost: Identifiable {
    struct Entry: Identifiable {
        let id: URL
        /// The finished photo's size in pixels, a small copy of it with its edits, and where faces are in it.
        var size = CGSize.zero, picture: CGImage?, backdrop: CGImage?, faces: [CGRect] = [], place = Slides.Place()
    }
    var slides: Slides { didSet { if slides != oldValue { changed(from: oldValue) } } }
    private(set) var entries: [Entry]
    private(set) var problem: String?
    private(set) var working: (done: Int, total: Int)?
    /// The edits as they are now, also for the photo that is being worked on.
    @ObservationIgnored private let edits: [URL: Adjustments]
    @ObservationIgnored private let watermark: Watermark?

    init(_ model: AppModel, _ items: [PhotoItem]) {
        var s = UserDefaults.standard.data(forKey: "instagram").flatMap { try? JSONDecoder().decode(Slides.self, from: $0) } ?? Slides()
        s.count = 1
        slides = s
        entries = items.map { Entry(id: $0.url) }
        edits = Dictionary(items.map { i in (i.url, i.id == model.currentID ? model.adj : i.key.flatMap(Storage.loadEdits) ?? Adjustments()) }) { a, _ in a }
        watermark = model.export.watermark.isOn ? model.export.watermark : nil
        let checks = items.map(\.check), open = model.photo
        Task {
            for (n, i) in items.enumerated() {
                let url = i.url, a = edits[url]!, known = checks[n], cached = open?.url == url ? open : nil, long: CGFloat = items.count == 1 ? 2400 : 1300, w = watermark
                let r = await Task.detached(priority: .userInitiated) { Result { () -> (CGSize, CGImage?, CGImage?, [CGRect]) in
                    let p = try cached ?? Photo(url: url); defer { if cached == nil { p.releaseScene() } }
                    var e = ExportSettings(); if let w { e.watermark = w }
                    let small = Exporter().preview(p, a, e, longSide: long), found = (known ?? ShotCheck.examine(url)?.check)?.faces ?? []
                    // Faces are known in the photo as it was taken; here they are needed where the crop shows them.
                    let faces = found.map { f -> CGRect in let c = [(f.box.minX, f.box.minY), (f.box.maxX, f.box.minY), (f.box.minX, f.box.maxY), (f.box.maxX, f.box.maxY)].map { Engine.shownPoint(CGPoint(x: $0.0, y: $0.1), p.size, a.geometry) }; let x = c.map(\.x), y = c.map(\.y); return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!) }
                    return (Engine.croppedSize(p.size, a.geometry), small, small.flatMap { Slides.backdrop($0, CGSize(width: 324, height: 576)) }, faces.filter { CGRect(x: 0, y: 0, width: 1, height: 1).contains(CGPoint(x: $0.midX, y: $0.midY)) })
                } }.value
                switch r {
                case .failure(let e): problem = e.localizedDescription
                case .success(let (size, picture, backdrop, faces)):
                    entries[n].size = size; entries[n].picture = picture; entries[n].backdrop = backdrop; entries[n].faces = faces
                    if items.count == 1 { begin() }
                    entries[n].place = slides.place(faces, size)
                }
            }
        }
    }
    var isReady: Bool { entries.allSatisfy { $0.picture != nil } }
    var isOne: Bool { entries.count == 1 }
    /// A wide photo starts with two slides if nobody is cut then; a panorama with as many as it takes.
    private func begin() {
        guard let e = entries.first, slides.ground == .fill, slides.shape != .wide, slides.shape != .story else { return }
        let ratio = e.size.width / e.size.height, one = slides.shape.size.width / slides.shape.size.height
        guard ratio > 1.25 else { return }
        var s = slides; s.count = min(max(Int((ratio / one).rounded(.down)), 2), s.enough(for: e.size))
        if s.count > 1, s.crossed(e.faces, e.size, s.place(e.faces, e.size)).isEmpty { slides = s }
    }
    private func changed(from old: Slides) {
        if let d = try? JSONEncoder().encode(slides) { UserDefaults.standard.set(d, forKey: "instagram") }
        guard slides.shape != old.shape || slides.count != old.count || slides.ground != old.ground else { return }
        for n in entries.indices where entries[n].picture != nil { entries[n].place = slides.place(entries[n].faces, entries[n].size) }
    }
    func centre() { for n in entries.indices { entries[n].place = slides.place(entries[n].faces, entries[n].size) } }
    /// For how many slides the photo is large enough.
    var most: Int { entries.first.map { $0.size.width > 0 ? max(slides.enough(for: $0.size), slides.count) : 1 } ?? 1 }
    var zoom: Double { get { entries.first?.place.zoom ?? 1 } set { for n in entries.indices { entries[n].place.zoom = newValue } } }
    /// Moves a photo by so many pixels of a slide.
    func move(_ n: Int, from p: Slides.Place, by d: CGSize) {
        let f = slides.frame(entries[n].size, p), c = slides.canvas, free = CGSize(width: c.width - f.width, height: c.height - f.height)
        var q = p
        if abs(free.width) > 1 { q.x = min(max(p.x + Double(2 * d.width / free.width), -1), 1) }
        if abs(free.height) > 1 { q.y = min(max(p.y + Double(2 * d.height / free.height), -1), 1) }
        entries[n].place = q
    }
    /// The slides a cut goes through somebody's head between.
    var crossed: [Int] { entries.first.map { slides.crossed($0.faces, $0.size, $0.place) } ?? [] }

    /// Writes the finished slides and returns the files.
    func write(to folder: URL) async -> Result<[URL], Error> {
        var out: [URL] = []
        let total = entries.count, s = slides, w = watermark, start = Date()
        working = (0, total)
        defer { working = nil }
        for (n, e) in entries.enumerated() {
            let a = edits[e.id] ?? Adjustments(), url = e.id, place = e.place, base = url.deletingPathExtension().lastPathComponent, from = start.addingTimeInterval(Double(out.count))
            let r = await Task.detached(priority: .userInitiated) { Result {
                let all = try Exporter().slides(try Photo(url: url), a, s, place, watermark: w)
                let names = total > 1 ? [String(format: "%02d ", n + 1) + base] : all.count == 1 ? [base] : all.indices.map { base + String(format: all.count > 9 ? " slide %02d" : " slide %d", $0 + 1) }
                return try Exporter.write(all, named: names, to: folder, from: from)
            } }.value
            switch r { case .failure(let x): return .failure(x); case .success(let u): out += u }
            working = (n + 1, total)
        }
        return .success(out)
    }
}

struct InstagramSheet: View {
    let model: AppModel
    @Bindable var post: InstagramPost
    @Environment(\.dismiss) private var dismiss
    @State private var from: (Int, Slides.Place)?
    private let size: CGSize = { let w = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }?.frame.size ?? CGSize(width: 1200, height: 800); return CGSize(width: min(max(w.width - 110, 880), 1300), height: min(max(w.height - 110, 520), 760)) }()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) { strip; Theme.line.frame(height: 1); note }
            Theme.line.frame(width: 1)
            panel.frame(width: 300)
        }.frame(width: size.width, height: size.height).background(Theme.panel).foregroundStyle(Theme.text)
    }

    // MARK: The slides, as they will follow each other

    private var strip: some View {
        GeometryReader { g in
            let one = post.slides.shape.size, n = post.isOne ? post.slides.count : post.entries.count
            // All of them if that isn't too small, else as high as there is room.
            let k = max(min((g.size.height - 56) / one.height, (g.size.width - 48 - CGFloat(n - 1) * 3) / (one.width * CGFloat(n))), min((g.size.height - 56) / one.height, 250 / one.width) * 0.75)
            ScrollView(.horizontal) {
                HStack(spacing: 3) { ForEach(0..<n, id: \.self) { i in cell(post.isOne ? 0 : i, slide: post.isOne ? i : 0, k) } }
                    .padding(.horizontal, 24).frame(minWidth: g.size.width, minHeight: g.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }.background(Theme.canvas)
    }
    private func cell(_ n: Int, slide i: Int, _ k: CGFloat) -> some View {
        let e = post.entries[n], one = post.slides.shape.size, w = one.width * k, h = one.height * k
        return ZStack(alignment: .topLeading) {
            switch post.slides.ground { case .fill: Color(white: 0.2); case .white: Color.white; case .black: Color.black
            case .blur: if let b = e.backdrop { Image(decorative: b, scale: 1).resizable().interpolation(.high).frame(width: w * CGFloat(post.slides.count), height: h).offset(x: -w * CGFloat(i)) } else { Color(white: 0.2) } }
            if let p = e.picture {
                let f = post.slides.frame(e.size, e.place)
                Image(decorative: p, scale: 1).resizable().interpolation(.high).frame(width: f.width * k, height: f.height * k).offset(x: f.minX * k - w * CGFloat(i), y: f.minY * k)
            } else { ProgressView().controlSize(.small).frame(width: w, height: h) }
        }
        .frame(width: w, height: h, alignment: .topLeading).clipped().contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { d in
            if from?.0 != n { from = (n, post.entries[n].place) }
            post.move(n, from: from!.1, by: CGSize(width: d.translation.width / k, height: d.translation.height / k))
        }.onEnded { _ in from = nil })
        .help("Drag to move the photo").accessibilityLabel("Slide \((post.isOne ? i : n) + 1)")
    }
    private var note: some View {
        let cut = post.crossed, soft = post.isOne && post.entries[0].size.width > 0 && post.slides.enlargement(post.entries[0].size, post.entries[0].place) > 1.25
        return HStack {
            if let p = post.problem { Text(p).foregroundStyle(.orange) }
            else if let c = cut.first { Text("The cut between slide \(c) and \(c + 1) goes through somebody's head. Drag the photo, or choose another number of slides.").foregroundStyle(.orange) }
            else if post.isOne, let e = post.entries.first, e.size.width > 0, let n = post.slides.empty(e.size, e.place).first { Text("Slide \(n) shows nothing of the photo. Use fewer slides, or Fill.").foregroundStyle(.orange) }
            else if soft { Text("The photo has too few pixels for this and will look a little soft.").foregroundStyle(.orange) }
            else if !post.isOne { Text("One post with \(post.entries.count) photos, in this order. Drag a photo to move it.\(post.entries.count > Slides.most ? " Instagram takes only \(Slides.most) in one post." : "")").foregroundStyle(post.entries.count > Slides.most ? .orange : Theme.dim) }
            else { Text(post.slides.count > 1 ? "Swiping goes on seamlessly from one slide to the next. Drag to move the photo." : "Drag to move the photo.").foregroundStyle(Theme.dim) }
            Spacer(minLength: 0)
        }.font(.system(size: 12)).lineLimit(2).padding(.horizontal, 14).frame(height: 46)
    }

    // MARK: Settings

    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Instagram").font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 7) {
                Text("Shape").font(.system(size: 12, weight: .semibold))
                Segments(options: Slides.Shape.allCases.map { ($0, $0.title) }, selection: $post.slides.shape, tight: true)
                Text(["Fills most of a phone, and shows whole on your profile.", "The usual portrait shape. Your profile cuts off a little at the sides.", "Your profile cuts off a little at the sides.", "For wide photos. They look small on a phone.", "For stories. Fills the whole screen."][Slides.Shape.allCases.firstIndex(of: post.slides.shape)!]).font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            if post.isOne, post.slides.shape != .story {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Slides").font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 8) {
                        IconButton(symbol: "minus", help: "One slide less") { post.slides.count -= 1 }.disabled(post.slides.count < 2)
                        Text("\(post.slides.count)").font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 24)
                        IconButton(symbol: "plus", help: "One slide more") { post.slides.count += 1 }.disabled(post.slides.count >= post.most)
                        Text(post.slides.count == 1 ? "One picture" : "One photo across \(post.slides.count)").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Photo").font(.system(size: 12, weight: .semibold))
                Segments(options: Slides.Ground.allCases.map { ($0, $0.title) }, selection: $post.slides.ground, tight: true)
                Text(post.slides.ground == .fill ? "Fills the shape. What doesn't fit is cut off." : post.slides.ground == .blur ? "The whole photo, in front of a blurred copy of itself." : "The whole photo, on \(post.slides.ground == .white ? "white" : "black").").font(.system(size: 11)).foregroundStyle(Theme.dim)
                if post.slides.ground == .white || post.slides.ground == .black { ValueSlider(title: "Margin", value: $post.slides.margin, range: 0...15, decimals: 1, signed: false) }
                ValueSlider(title: "Zoom", value: Binding(get: { (post.zoom - 1) * 100 }, set: { post.zoom = 1 + $0 / 100 }), range: 0...100, signed: false)
                Button("Place by Faces") { post.centre() }.buttonStyle(SmallButton()).help("Puts people in the best place, with no cut through a face")
            }
            Spacer(minLength: 0)
            Text("\(Int(post.slides.shape.size.width)) × \(Int(post.slides.shape.size.height)) pixels each, sharpened for phones, as JPEG in the highest quality.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if let w = post.working { ProgressView(value: Double(w.done), total: Double(max(w.total, 1))) }
            VStack(spacing: 8) {
                Button { Task { await send() } } label: { Text("AirDrop to iPhone…").frame(maxWidth: .infinity) }.buttonStyle(SmallButton(prominent: true)).help("Sends the finished pictures to your iPhone, where they land in Photos")
                HStack { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Spacer(); Button("Save…") { Task { await save() } }.keyboardShortcut(.defaultAction) }
            }.disabled(!post.isReady || post.working != nil)
        }.padding(16)
    }
    private func save() async {
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.prompt = "Save Here"; p.message = "Choose a folder for the finished pictures"
        guard p.runModal() == .OK, let folder = p.url else { return }
        await finish(folder) { NSWorkspace.shared.activateFileViewerSelecting($0); model.say($0.count == 1 ? "Saved for Instagram." : "Saved \($0.count) pictures for Instagram.") }
    }
    /// The files have to stay until they have arrived, so they are kept until the next time.
    private func send() async {
        let folder = Storage.folder("Instagram")
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        await finish(folder) { files in
            guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: files) else { model.say("AirDrop isn't available. Turn on Wi-Fi and Bluetooth, or save the pictures instead."); return }
            s.perform(withItems: files)
        }
    }
    private func finish(_ folder: URL, _ then: ([URL]) -> Void) async {
        switch await post.write(to: folder) {
        case .failure(let e): model.say(e.localizedDescription)
        case .success(let files): dismiss(); then(files)
        }
    }
}
