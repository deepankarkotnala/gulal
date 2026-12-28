import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PhoteryCore

/// One photo of a group in which everybody looks good: what is chosen, and how it looks.
@MainActor @Observable
final class BestFaces: Identifiable {
    /// The photos that go together.
    private(set) var shots: [URL]
    /// How many were chosen that show something else.
    private(set) var strangers = 0
    private(set) var group: GroupShot?
    private(set) var opened = 0
    private(set) var problem: String?
    /// The shot that everything else comes from.
    private(set) var main = 0
    /// Who is taken from another shot, and from which one.
    private(set) var choice: [Int: Int] = [:]
    /// How well everybody would go into the main shot, as far as that is known.
    private(set) var matches: [SIMD2<Int>: GroupShot.Match] = [:]
    private(set) var picture: CGImage?
    private(set) var original: CGImage?
    private(set) var isSearching = false
    private(set) var isDrawing = false
    /// The person who is looked at closely.
    private(set) var person: Int?
    private(set) var detail: (before: CGImage, after: CGImage, area: CGRect)?
    private(set) var small: [CGImage?] = []
    var showsOriginal = false
    private(set) var saving: Double?
    @ObservationIgnored private var drawing = 0
    /// Counts the main shots that were tried. What was asked about an earlier one isn't needed any more.
    private final class Turn: @unchecked Sendable { private let lock = NSLock(); private var n = 0; func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }; func isNow(_ k: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return n == k } }
    @ObservationIgnored private let turn = Turn()

    /// `favourite`: the shot with the most stars, if there is one.
    init(_ list: [PhotoItem], favourite: Int?) {
        shots = list.map(\.url)
        let urls = shots, checks = list.map(\.check)
        Task {
            let r = await Task.detached(priority: .userInitiated) { [weak self] in
                Result { () -> (GroupShot, [CGImage?]) in
                    let g = try GroupShot(urls, checks: checks) { n in Task { @MainActor in self?.opened = n } }
                    return (g, g.urls.indices.map { g.thumbnail($0, 160) })
                }
            }.value
            switch r {
            case .failure(let e): problem = e.localizedDescription
            case .success(let (g, t)):
                let best = favourite.flatMap { g.urls.firstIndex(of: urls[$0]) } ?? g.best
                shots = g.urls; strangers = g.others.count; small = t; group = g
                if g.people.allSatisfy(\.isPicture) { problem = "Photery found no faces in these photos." } else { await use(main: best) }
            }
        }
    }
    /// The window is closed: nothing more has to be found out.
    func close() { group?.end(); _ = turn.next(); drawing += 1 }

    /// Everybody in the main shot, from left to right.
    var people: [GroupShot.Person] { group?.people.filter { !$0.isPicture && $0.looks[main] != nil } ?? [] }
    func shot(of person: Int) -> Int { choice[person] ?? main }

    func use(main n: Int) async {
        guard let group else { return }
        let k = turn.next()
        main = n; choice = [:]; matches = [:]; person = nil; detail = nil; isSearching = true
        original = group.preview(main: n, [:]); picture = original
        let found = await Task.detached(priority: .userInitiated) { group.suggestion(main: n) }.value
        guard turn.isNow(k) else { return }
        choice = found; isSearching = false
        draw()
        let turn = turn
        Task.detached(priority: .utility) { [weak self] in
            group.matches(main: n, wanted: { turn.isNow(k) }) { p, s, m in Task { @MainActor in if turn.isNow(k) { self?.matches[SIMD2(p, s)] = m } } }
        }
    }
    func choose(_ p: Int, from n: Int) {
        choice[p] = n == main ? nil : n
        person = p
        draw()
    }
    func look(at p: Int?) { guard person != p else { return }; person = p; detail = nil; if p != nil { draw() } }

    /// First quickly from the small copies, then the part that is looked at from the full photos.
    private func draw() {
        guard let group else { return }
        drawing += 1
        let k = drawing, n = main, c = choice, p = person
        isDrawing = true
        Task {
            let whole = await Task.detached(priority: .userInitiated) { group.preview(main: n, c) }.value
            guard k == drawing else { return }
            picture = whole
            if let p {
                detail = nil
                let d = await Task.detached(priority: .userInitiated) { try? group.detail(main: n, c, person: p) }.value
                guard k == drawing else { return }
                detail = d
            }
            isDrawing = false
        }
    }

    // MARK: What to say about it

    var changes: Int { choice.count }
    private func look(_ p: GroupShot.Person) -> GroupShot.Look? { p.looks[shot(of: p.id)] }
    var status: (text: String, warns: Bool) {
        if group == nil { return ("Opening the photos… \(min(opened + 1, shots.count)) of \(shots.count)", false) }
        if isSearching { return ("Looking for the best faces…", false) }
        let odd = choice.filter { matches[SIMD2($0.key, $0.value)] == .no }.count, shut = people.filter { look($0)?.closed == true }.count
        if odd > 0 { return ("\(odd == 1 ? "One of these people" : "\(odd) of these people") stood differently there. Look closely at the neck, the shoulders and the hands.", true) }
        if shut > 0 { return ("\(shut == 1 ? "One person has" : "\(shut) people have") closed eyes. If no other face fits, try another main photo.", true) }
        let left = strangers == 0 ? "" : strangers == 1 ? " One photo shows something else and was left out." : " \(strangers) photos show something else and were left out."
        if changes == 0 { return ("Everybody looks good in this photo already. Click a face to use another one." + left, false) }
        return ((changes == 1 ? "One face comes from another photo." : "\(changes) faces come from other photos.") + left, false)
    }

    // MARK: Saving

    /// Writes the new photo next to the main one and shows it. Returns whether that worked.
    func save(_ model: AppModel) async -> Bool {
        guard let group, changes > 0, saving == nil else { return false }
        let n = main, c = choice, source = shots[n]
        var to = group.freeName(main: n)
        if !FileManager.default.isWritableFile(atPath: to.deletingLastPathComponent().path) {
            let p = NSSavePanel(); p.nameFieldStringValue = to.lastPathComponent; p.message = "Photery can't write to the folder of these photos. Where should the new one go?"
            p.allowedContentTypes = [to.pathExtension == "tif" ? .tiff : .jpeg]
            guard p.runModal() == .OK, let u = p.url else { return false }
            to = u
        }
        let url = to
        saving = 0
        let r = await Task.detached(priority: .userInitiated) { [weak self] in
            Result { (try group.write(main: n, c, to: url) { f in Task { @MainActor in self?.saving = f } }, group.changed(main: n, c)) }
        }.value
        saving = nil
        switch r {
        case .failure(let e): try? FileManager.default.removeItem(at: url); model.say(e.localizedDescription); return false
        case .success(let (stops, areas)): await model.insert(url, madeFrom: source, brighter: stops, changed: areas); return true
        }
    }
}

struct BestFacesSheet: View {
    let model: AppModel
    @Bindable var job: BestFaces
    @Environment(\.dismiss) private var dismiss
    @State private var hovering = false
    private let cell: CGFloat = 54
    /// As large as the window allows.
    private let size: CGSize = { let w = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }?.frame.size ?? CGSize(width: 1200, height: 800); return CGSize(width: min(max(w.width - 90, 900), 1500), height: min(max(w.height - 80, 540), 980)) }()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) { preview; Theme.line.frame(height: 1); bar }
            Theme.line.frame(width: 1)
            panel.frame(width: 392)
        }
        .frame(width: size.width, height: size.height).background(Theme.panel).foregroundStyle(Theme.text)
        .onDisappear { job.close() }
    }

    // MARK: The picture

    private var preview: some View {
        GeometryReader { g in
            ZStack {
                Theme.canvas
                if let p = job.problem { Text(p).font(.system(size: 13)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 380) }
                else if let c = shown { Image(decorative: c.picture, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit).overlay { if job.person == nil, hovering, !job.showsOriginal { frames } }.padding(10) }
                else { VStack(spacing: 12) { ProgressView().controlSize(.small); Text(job.status.text).font(.system(size: 12.5)).foregroundStyle(Theme.dim).monospacedDigit() } }
            }.frame(width: g.size.width, height: g.size.height)
        }
        .overlay(alignment: .topTrailing) { if shown != nil, job.isDrawing || job.isSearching { ProgressView().controlSize(.small).padding(8).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6)).padding(16) } }
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .onTapGesture { if job.person != nil { job.look(at: nil) } }
    }
    private var shown: (picture: CGImage, Void)? {
        if job.person == nil { return (job.showsOriginal ? job.original : job.picture).map { ($0, ()) } }
        if let d = job.detail { return (job.showsOriginal ? d.before : d.after, ()) }
        // Until the full photos are open, the same part of the small copy.
        guard let p = (job.showsOriginal ? job.original : job.picture), let b = job.people.first(where: { $0.id == job.person })?.looks[job.main]?.box else { return nil }
        let w = CGFloat(p.width), h = CGFloat(p.height), f = b.width * w
        return p.cropping(to: CGRect(x: b.midX * w - f * 2.1, y: b.midY * h - f * 1.6, width: f * 4.2, height: f * 3.6).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral).map { ($0, ()) }
    }
    /// Shows who can be clicked, and who comes from another photo.
    private var frames: some View {
        GeometryReader { g in
            ForEach(job.people) { p in
                if let b = p.looks[job.main]?.box {
                    let changed = job.choice[p.id] != nil
                    RoundedRectangle(cornerRadius: 5).strokeBorder(changed ? Theme.accent : .white.opacity(0.6), lineWidth: changed ? 2 : 1).contentShape(Rectangle())
                        .frame(width: b.width * g.size.width * 1.35, height: b.height * g.size.height * 1.35)
                        .position(x: b.midX * g.size.width, y: b.midY * g.size.height)
                        .onTapGesture { job.look(at: p.id) }
                }
            }
        }
    }
    private var bar: some View {
        HStack(spacing: 12) {
            if job.person != nil { Button("Whole Photo") { job.look(at: nil) }.buttonStyle(SmallButton()).fixedSize() }
            let s = job.status
            if job.group != nil, job.problem == nil { Text(s.text).foregroundStyle(s.warns ? Color.orange : Theme.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 8)
            if job.changes > 0 {
                Text("Hold to See Original").padding(.horizontal, 10).frame(height: 26).background(job.showsOriginal ? Color(white: 0.34) : Theme.raised, in: RoundedRectangle(cornerRadius: 6)).fixedSize()
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !job.showsOriginal { job.showsOriginal = true } }.onEnded { _ in job.showsOriginal = false })
                    .help("Hold to see the main photo as it was taken").accessibilityAddTraits(.isButton).accessibilityAction { job.showsOriginal.toggle() }
            }
        }.font(.system(size: 12)).padding(.horizontal, 14).frame(height: 48)
    }

    // MARK: The faces

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Best faces").font(.system(size: 15, weight: .semibold))
                Text("Photery has picked the main photo and the best face of everybody. Click any face to change that.").font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
            if job.group != nil, job.problem == nil {
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            title("Main photo", "The background, and everybody you don't change")
                            HStack(spacing: 6) { ForEach(job.shots.indices, id: \.self) { shotCell($0) } }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            title("Faces", "One row for each person")
                            ForEach(job.people) { p in HStack(spacing: 6) { ForEach(job.shots.indices, id: \.self) { faceCell(p, $0) } } }
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 6).frame(minWidth: 392, alignment: .leading)
                }.defaultScrollAnchor(.topLeading)
            } else { Spacer() }
            Theme.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                Text("Saved as a new photo next to the main one, at full size. The photos themselves stay as they are.\(model.item(job.shots[job.main])?.isEdited == true ? " It gets the main photo's edits." : "")").font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let f = job.saving { ProgressView(value: f).frame(width: 110); Text("Saving…").font(.system(size: 12)).foregroundStyle(Theme.dim) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save as New Photo") { Task { if await job.save(model) { dismiss() } } }.keyboardShortcut(.defaultAction).disabled(job.changes == 0 || job.isDrawing || job.isSearching)
                }.disabled(job.saving != nil)
            }.padding(16)
        }.disabled(job.saving != nil)
    }
    private func title(_ t: String, _ s: String) -> some View { HStack(alignment: .firstTextBaseline, spacing: 8) { Text(t).font(.system(size: 12, weight: .semibold)); Text(s).font(.system(size: 11)).foregroundStyle(Theme.dim) }.fixedSize() }

    private func shotCell(_ n: Int) -> some View {
        let on = n == job.main, u = job.shots[n]
        return Button { if !on { Task { await job.use(main: n) } } } label: {
            VStack(spacing: 3) {
                ZStack { if n < job.small.count, let t = job.small[n] { Image(decorative: t, scale: 1).resizable().scaledToFill() } else { Color(white: 0.22) } }
                    .frame(width: cell, height: 40).clipShape(RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2.5))
                Text(String(u.deletingPathExtension().lastPathComponent.suffix(8))).font(.system(size: 9.5)).foregroundStyle(on ? Theme.text : Theme.dim).lineLimit(1).truncationMode(.head).frame(width: cell)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(on ? "\(u.lastPathComponent), the main photo" : "Use \(u.lastPathComponent) as the main photo").accessibilityLabel(u.lastPathComponent).accessibilityAddTraits(on ? .isSelected : [])
    }
    @ViewBuilder private func faceCell(_ p: GroupShot.Person, _ n: Int) -> some View {
        if let l = p.looks[n] {
            let on = job.shot(of: p.id) == n, m = n == job.main ? .good : job.matches[SIMD2(p.id, n)], name = job.shots[n].deletingPathExtension().lastPathComponent
            Button { job.choose(p.id, from: n) } label: {
                ZStack(alignment: .topTrailing) {
                    if let c = l.picture { Image(decorative: c, scale: 1).resizable().scaledToFill().frame(width: cell, height: cell) } else { Color(white: 0.22).frame(width: cell, height: cell) }
                    if m == .no, !on { Color.black.opacity(0.6) }
                    HStack(spacing: 2) {
                        if l.closed { sign("eye.slash", Theme.warn) }
                        if l.soft { sign("camera.metering.none", Theme.warn) }
                        if m == .no { sign("exclamationmark", on ? .orange : Color(white: 0.75)) }
                    }.padding(3)
                }.frame(width: cell, height: cell).clipShape(RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2.5)).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help([n == job.main ? "As in the main photo" : "From \(name)", l.closed ? "eyes closed" : nil, l.soft ? "not in focus" : nil, m == .no ? "stood differently, so the join could show" : m == .close ? "look closely at the neck and shoulders" : nil].compactMap { $0 }.joined(separator: ", "))
                .accessibilityLabel("Person \((job.people.firstIndex { $0.id == p.id } ?? 0) + 1) from \(name)\(l.closed ? ", eyes closed" : "")").accessibilityAddTraits(on ? .isSelected : [])
        } else { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.24), style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(width: cell, height: cell).help("Not found in this photo") }
    }
    private func sign(_ s: String, _ c: Color) -> some View { Image(systemName: s).font(.system(size: 9, weight: .bold)).foregroundStyle(.black).frame(width: 16, height: 14).background(c, in: RoundedRectangle(cornerRadius: 3)) }
}
