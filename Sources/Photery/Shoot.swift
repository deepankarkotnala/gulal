import AppKit
import SwiftUI
import PhoteryCore

// Work on a whole shoot: getting it off the memory card, finishing every photo, and handing photos on to Printery.

extension AppModel {
    // MARK: Finishing

    /// Finishes every selected photo, each measured by itself. Photos can be looked at and edited in the meantime.
    func finish(_ plan: FinishPlan, sameLook: Bool) {
        let chosen = items.filter { selected.contains($0.id) }
        guard finishing == nil, !chosen.isEmpty, !plan.isEmpty || sameLook else { return }
        let look = sameLook ? adj.look : nil
        finishing = (0, chosen.count); finishStarted = Date(); stopFinishing = false
        // The photo on screen goes first, so that one undo step covers everything.
        newUndoStep()
        let before = adj, here = photo, inside = current.map { c in chosen.contains { $0 === c } } ?? false
        inTurn { [self] in
            var light = 0, noise = 0, straight = 0, faces = 0, changed = 0, unreadable = 0
            func count(_ d: Finisher.Done) { if d.contains(.light) { light += 1 }; if d.contains(.noise) { noise += 1 }; if d.contains(.straight) { straight += 1 }; if d.contains(.faces) { faces += 1 } }
            if inside, let here {
                let r = await Task.detached(priority: .userInitiated) { Finisher.finish(here, before, plan) }.value
                if photo === here, adj == before, r.edits != before { adj = r.edits; newUndoStep(); changed += 1 }
                count(r.done); finishing?.done = 1
            }
            let note = openStep(from: before)
            let rest = chosen.filter { !(inside && $0 === self.item(here?.url ?? $0.url)) }
            // Three at a time keep the graphics processor busy without filling the memory.
            for start in stride(from: 0, to: rest.count, by: 3) where !closing && !stopFinishing {
                let part = Array(rest[start..<min(start + 3, rest.count)])
                let jobs = part.enumerated().map { n, i in (n, i.url, i.key, i.key.map { edits($0) }) }
                let found = await withTaskGroup(of: (Int, String, Adjustments, Adjustments, Finisher.Done)?.self) { group in
                    for (n, url, known, now) in jobs {
                        group.addTask(priority: .userInitiated) {
                            guard let key = known ?? Photo.fingerprint(url), let p = try? Photo(url: url) else { return nil }
                            let old = now ?? Storage.loadEdits(key) ?? Adjustments()
                            var a = old
                            if let look, a.look?.isSame(as: look) != true { a.take(look) }
                            let r = Finisher.finish(p, a, plan)
                            return (n, key, old, r.edits, r.done)
                        }
                    }
                    var all: [(Int, String, Adjustments, Adjustments, Finisher.Done)] = []
                    for await v in group { if let v { all.append(v) } }
                    return all
                }
                unreadable += part.count - found.count
                for (n, key, old, new, done) in found {
                    let i = part[n]
                    if i.key == nil { i.key = key }
                    count(done)
                    // Edited by hand in the meantime? Then the hand wins.
                    guard new != old, edits(key) == old else { continue }
                    note(i, key, old); write(new, to: i, key); changed += 1
                }
                finishing?.done += part.count
            }
            let stopped = stopFinishing
            finishing = nil
            tidyLater()
            var parts: [String] = []
            if light > 0 { parts.append("light on \(light)") }
            if noise > 0 { parts.append("noise on \(noise)") }
            if straight > 0 { parts.append("\(straight) straightened") }
            if faces > 0 { parts.append("faces on \(faces)") }
            say((stopped ? "Stopped. " : "") + (changed == 0 ? "Nothing needed changing." : "\(changed) photo\(changed == 1 ? "" : "s") finished\(parts.isEmpty ? "" : ": " + parts.joined(separator: ", ")). ⌘Z takes it all back.") + (unreadable > 0 ? " \(unreadable) couldn't be read." : ""))
        }
    }

    // MARK: Memory cards

    /// Notices when a card is plugged in.
    func watchCards() {
        guard cardWatch == nil else { return }
        let c = NSWorkspace.shared.notificationCenter
        cardWatch = c.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            guard let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in if await Task.detached(operation: { MemoryCard.mounted().contains { $0.standardizedFileURL == u.standardizedFileURL } }).value { self?.card = u } }
        }
        c.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor in if self?.card?.path == u?.path { self?.card = nil } }
        }
    }

    // MARK: Printery

    /// Nil when Printery isn't installed.
    static let printery: URL? = {
        if let t = ProcessInfo.processInfo.environment["PHOTERY_PRINTERY"] { return URL(fileURLWithPath: t) }       // for checks
        let id = "com.printery.photoprint", usual = URL(fileURLWithPath: "/Applications/Printery.app")
        return Bundle(url: usual)?.bundleIdentifier == id ? usual : NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }()
    static var printeryFolder: URL { ProcessInfo.processInfo.environment["PHOTERY_PRINTERY"].map { URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("handed") } ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery for Printery", isDirectory: true) }

    /// Writes the selected photos with their edits, at full size and quality, and opens them in Printery.
    func openInPrintery() {
        guard photo != nil, exportProgress == nil else { return }
        var s = ExportSettings(); s.space = .displayP3
        let folder = Self.printeryFolder
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { say(error.localizedDescription); return }
        runExport(to: folder, with: s) { [weak self] files in self?.hand(files) }
    }
    /// Nil when Collagery isn't installed. It makes collages, scrapbook pages and posts from several photos.
    static let collagery: URL? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.deepankarkotnala.collagery")
    /// Writes the selected photos with their edits and opens them in Collagery. They have to stay, because the collage goes on using them.
    func openInCollagery() {
        guard photo != nil, exportProgress == nil, let app = Self.collagery else { return }
        let folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery for Collagery", isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { say(error.localizedDescription); return }
        runExport(to: folder, with: ExportSettings()) { [weak self] files in
            guard !files.isEmpty else { return }
            NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, e in
                let why = e?.localizedDescription
                Task { @MainActor in self?.say(why ?? "\(files.count == 1 ? "The photo is" : "\(files.count) photos are") open in Collagery. The files are in Pictures › Photery for Collagery.") }
            }
        }
    }
    func startInstagram() {
        guard photo != nil, post == nil else { return }
        flush()
        let list = selected.count > 1 ? items.filter { selected.contains($0.id) } : [current].compactMap { $0 }
        guard list.count <= 60 else { say("Choose up to \(Slides.most) photos: more don't fit into one post."); return }
        post = InstagramPost(self, list)
    }
    func hand(_ files: [URL]) {
        guard let app = Self.printery, !files.isEmpty else { return }
        NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, e in
            let why = e?.localizedDescription
            Task { @MainActor in self.say(why ?? "\(files.count == 1 ? "The photo is" : "\(files.count) photos are") open in Printery. The files are in Pictures › Photery for Printery.") }
        }
    }
}

// MARK: - Finishing a shoot

struct FinishSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var plan = (UserDefaults.standard.data(forKey: "finishPlan")).flatMap { try? JSONDecoder().decode(FinishPlan.self, from: $0) } ?? FinishPlan()
    @State private var sameLook = false

    private func line(_ title: String, _ text: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.system(size: 13)); Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
        }.toggleStyle(.checkbox)
    }
    var body: some View {
        let n = max(model.selected.count, 1)
        VStack(alignment: .leading, spacing: 13) {
            Text(n == 1 ? "Finish this photo" : "Finish \(n) photos").font(.system(size: 15, weight: .semibold))
            Text("Every photo is measured by itself. What you have already set by hand stays as it is.").font(.system(size: 12)).foregroundStyle(Theme.dim)
            line("Light", "Brightness, highlights and shadows", $plan.light)
            line("Noise", "Only where there is some, usually in evening and indoor photos", $plan.noise)
            line("Straighten", "Level horizons and upright walls, where there are clear lines", $plan.straighten)
            Theme.line.frame(height: 1)
            line("Smooth skin", "On every face. Pores stay", $plan.skin)
            line("Remove pimples", "Moles, freckles and bindis stay", $plan.pimples)
            line("Lighten dark circles", "Under the eyes, gently", Binding(get: { plan.circles > 0 }, set: { plan.circles = $0 ? 50 : 0 }))
            if n > 1, let l = model.adj.look { Theme.line.frame(height: 1); line("The same look on all", "“\(model.library.name(for: l))”, as on the photo you see", $sameLook) }
            HStack {
                Text(n < 20 ? "You can keep working in the meantime." : "Takes about \(max(Int((Double(n) * 0.45 / 60).rounded(.up)), 1)) minute\(n * 45 > 6000 ? "s" : ""). You can keep working in the meantime.").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Finish") {
                    if let d = try? JSONEncoder().encode(plan) { UserDefaults.standard.set(d, forKey: "finishPlan") }
                    dismiss(); model.finish(plan, sameLook: sameLook)
                }.keyboardShortcut(.defaultAction).disabled(plan.isEmpty && !sameLook)
            }.padding(.top, 6)
        }.padding(20).frame(width: 500)
    }
}

/// How far finishing has come, with a way to stop it.
struct FinishProgress: View {
    let model: AppModel
    var body: some View {
        if let p = model.finishing {
            let left = p.done > 5 ? Date().timeIntervalSince(model.finishStarted) / Double(p.done) * Double(p.total - p.done) : nil
            HStack(spacing: 10) {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).frame(width: 110)
                Text("Finishing \(min(p.done + 1, p.total)) of \(p.total)" + (left.map { $0 < 60 ? ", less than a minute" : ", about \(Int(($0 / 60).rounded())) minutes" } ?? "")).font(.system(size: 12)).monospacedDigit()
                Button("Stop") { model.stopFinishing = true }.buttonStyle(SmallButton()).disabled(model.stopFinishing)
            }.padding(.horizontal, 12).padding(.vertical, 7).background(Color(white: 0.08).opacity(0.94), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Importing

/// A card was plugged in.
struct CardBanner: View {
    @Bindable var model: AppModel
    var body: some View {
        if let c = model.card, !model.showImport {
            HStack(spacing: 10) {
                Image(systemName: "sdcard").font(.system(size: 13))
                Text("Memory card “\(MemoryCard.name(c))”").font(.system(size: 12.5)).lineLimit(1)
                Button("Import…") { model.showImport = true }.buttonStyle(SmallButton(prominent: true))
                Button { model.card = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(Theme.dim).accessibilityLabel("Not now")
            }.padding(.horizontal, 12).padding(.vertical, 8).background(Color(white: 0.08).opacity(0.94), in: RoundedRectangle(cornerRadius: 8)).padding(.top, 14)
        }
    }
}

struct ImportSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [URL] = []
    @State private var card: URL?
    @State private var files: [CardFile]?
    @State private var plan = CardCopy.Plan(folder: ImportSheet.saved("importFolder") ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery", isDirectory: true))
    @State private var backup = ImportSheet.saved("importSecond")
    @State private var twice = UserDefaults.standard.bool(forKey: "importTwice")
    @State private var progress: CardCopy.Progress?
    @State private var started = Date()
    @State private var report: CardCopy.Report?
    @State private var problem: String?
    @State private var job = CardCopy()

    static func saved(_ key: String) -> URL? { UserDefaults.standard.string(forKey: key).map { URL(fileURLWithPath: $0, isDirectory: true) } }
    private var whole: CardCopy.Plan { var p = plan; p.second = twice ? backup : nil; return p }
    private var chosen: [CardFile] { (files ?? []).filter { plan.videos || $0.isPhoto } }
    private var summary: String {
        guard let f = files else { return "Reading the card…" }
        let p = f.lazy.filter(\.isPhoto).count, v = f.lazy.filter { !$0.isPhoto && $0.url.pathExtension.lowercased() != "xml" }.count
        return (p == 0 && v == 0 ? "No photos found." : "\(p.formatted()) photo\(p == 1 ? "" : "s")\(v > 0 ? " and \(v.formatted()) video\(v == 1 ? "" : "s")" : ""), \(CardCopy.size(f.reduce(0) { $0 + $1.size }))")
    }
    /// The folders that will be made.
    private var folders: [String] { var seen: [String] = []; for f in chosen { let n = CardCopy.folder(f, plan, in: plan.folder).lastPathComponent; if !seen.contains(n) { seen.append(n) } }; return seen }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from a memory card").font(.system(size: 15, weight: .semibold))
            if let r = report { done(r) } else if let p = progress { running(p) } else { form }
        }
        .padding(20).frame(width: 560)
        .interactiveDismissDisabled(progress != nil && report == nil)
        .task {
            cards = await Task.detached { MemoryCard.mounted() }.value
            card = model.card ?? cards.first
        }
        .task(id: card) {
            files = nil
            guard let c = card else { return }
            let f = await Task.detached(priority: .userInitiated) { MemoryCard.files(on: c) }.value
            if card == c { files = f }
        }
    }

    private func row<V: View>(_ title: String, @ViewBuilder _ v: () -> V) -> some View { GridRow(alignment: .firstTextBaseline) { Text(title).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing); v() } }
    private func path(_ u: URL) -> some View { Text((u.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(u.path) }
    private func folder(_ message: String, _ start: URL?) -> URL? {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.message = message; p.prompt = "Choose"; p.directoryURL = start
        return p.runModal() == .OK ? p.url : nil
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                row("From") {
                    HStack {
                        if cards.isEmpty, card == nil { Text("No card found. Put it in, or choose a folder.").foregroundStyle(Theme.dim) }
                        else if cards.count > 1 { Picker("", selection: $card) { ForEach(cards, id: \.self) { Text(MemoryCard.name($0)).tag(URL?.some($0)) } }.labelsHidden().frame(maxWidth: 220) }
                        else if let c = card { Text(MemoryCard.name(c)).fontWeight(.medium) }
                        Spacer()
                        Button("Other Folder…") { if let u = folder("Choose a card or a folder with photos", card) { card = u } }
                    }
                }
                if card != nil { row("") { HStack(spacing: 8) { if files == nil { ProgressView().controlSize(.small) }; Text(summary) } } }
                row("To") { HStack { path(plan.folder); Spacer(); Button("Change…") { if let u = folder("Where your photos should go", plan.folder) { plan.folder = u } } } }
                row("Event") { TextField("For example: Neha and Arjun", text: $plan.event).textFieldStyle(.roundedBorder) }
                row("") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let f = folders.first { Text(folders.count == 1 ? "Goes into the folder “\(f)”" : "Goes into \(folders.count) folders, one a day, starting with “\(f)”").font(.system(size: 11.5)).foregroundStyle(Theme.dim) }
                        Toggle("Videos too", isOn: $plan.videos).toggleStyle(.checkbox)
                        Toggle("Second copy as a backup", isOn: Binding(get: { twice }, set: { on in if on, backup == nil { backup = folder("Where the second copy should go, best on another disk", nil); twice = backup != nil } else { twice = on } })).toggleStyle(.checkbox)
                        if twice, let b = backup { HStack { path(b); Spacer(); Button("Change…") { if let u = folder("Where the second copy should go, best on another disk", b) { backup = u } } } }
                    }
                }
            }
            if !plan.videos, let f = files, f.contains(where: { !$0.isPhoto }) { Text("The videos stay on the card only. Remember that before you erase it.").font(.system(size: 11.5)).foregroundStyle(.orange) }
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("The card isn't changed. Every copy is compared with the original.").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") { start() }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }.font(.system(size: 12.5))
    }
    private func running(_ p: CardCopy.Progress) -> some View {
        let t = Date().timeIntervalSince(started), speed = t > 2 ? Double(p.bytes) / t : 0, left = speed > 0 ? Double(p.all - p.bytes) / speed : 0
        return VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: Double(p.bytes), total: Double(max(p.all, 1)))
            Text("\(p.name), \(min(p.done + 1, p.total).formatted()) of \(p.total.formatted())" + (speed > 0 ? ", \(CardCopy.size(Int64(speed))) a second, " + (left < 60 ? "less than a minute left" : "about \(Int((left / 60).rounded(.up))) minutes left") : "")).font(.system(size: 12)).monospacedDigit().lineLimit(1).truncationMode(.middle)
            HStack { Text("Leave the card in.").font(.system(size: 11.5)).foregroundStyle(Theme.dim); Spacer(); Button("Stop") { job.stop() } }
        }
    }
    private func done(_ r: CardCopy.Report) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text((r.stopped ? "Stopped. " : "") + "\(r.copied.formatted()) file\(r.copied == 1 ? "" : "s") copied and checked\(whole.second == nil ? "" : ", in both places")." + (r.already > 0 ? " \(r.already.formatted()) \(r.already == 1 ? "was" : "were") there already." : "")).font(.system(size: 13))
            if !r.failed.isEmpty {
                Text("\(r.failed.count) couldn't be copied. Don't erase the card yet.").font(.system(size: 13, weight: .medium)).foregroundStyle(.orange)
                ScrollView { Text(r.failed.prefix(50).map { "\($0.name): \($0.why)" }.joined(separator: "\n")).font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 110)
            }
            HStack {
                if let c = card, cards.contains(c) { Button("Eject Card") { do { try NSWorkspace.shared.unmountAndEjectDevice(at: c); model.card = nil; cards = [] } catch { problem = error.localizedDescription } } }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(r.photos.prefix(1))) }.disabled(r.photos.isEmpty)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open in Photery") { dismiss(); model.open(r.photos, instead: model.home) }.keyboardShortcut(.defaultAction).disabled(r.photos.isEmpty)
            }
        }
    }
    private func start() {
        let files = chosen, p = whole
        if let e = CardCopy.problem(files, p) { problem = e; return }
        UserDefaults.standard.set(p.folder.path, forKey: "importFolder"); UserDefaults.standard.set(twice, forKey: "importTwice")
        if let b = backup { UserDefaults.standard.set(b.path, forKey: "importSecond") }
        problem = nil; started = Date(); progress = CardCopy.Progress(total: files.count, all: files.reduce(0) { $0 + $1.size })
        let job = CardCopy(), activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying a memory card")
        self.job = job
        Task {
            let (stream, feed) = AsyncStream.makeStream(of: CardCopy.Progress.self, bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached(priority: .userInitiated) { () -> CardCopy.Report in
                var last = Date.distantPast
                let r = job.run(files, p) { q in if Date().timeIntervalSince(last) > 0.1 { last = Date(); feed.yield(q) } }
                feed.finish()
                return r
            }
            for await q in stream { progress = q }
            report = await work.value
            ProcessInfo.processInfo.endActivity(activity)
        }
    }
}
