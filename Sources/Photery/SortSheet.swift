import AppKit
import QuickLookThumbnailing
import SwiftUI
import PhoteryCore

extension Storage {
    /// What is needed to take a sorting back, the newest first.
    static func sortLogs() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder("Sorted"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    static func sortLog(_ f: URL) -> Sorter.Log? { (try? Data(contentsOf: f)).flatMap { try? JSONDecoder().decode(Sorter.Log.self, from: $0) } }
}

/// Works in the background, and not at all if nobody waits for the result any more when it is its turn.
private func whileWanted<T: Sendable>(_ work: @escaping @Sendable () -> T?) async -> T? {
    let t = Task.detached(priority: .userInitiated) { () -> T? in Task.isCancelled ? nil : autoreleasepool { work() } }
    return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
}

/// One folder being sorted.
@MainActor @Observable
final class SortJob: Identifiable {
    typealias Fault = SortPlan.Fault
    /// Everything of one type that goes into one folder. Without a name: what stays.
    struct Group: Identifiable, Equatable { let folder: String?, items: [SortItem]; var id: String { folder ?? "" } }

    var plan: SortPlan {
        didSet {
            guard plan != oldValue else { return }
            if let d = try? JSONEncoder().encode(plan) { UserDefaults.standard.set(d, forKey: "sortPlan") }
            if plan.subfolders != oldValue.subfolders || plan.subfolders && plan.names != oldValue.names { scanSoon() }
            else { arrange(); if plan.looks != oldValue.looks || plan.looksAtFaces != oldValue.looksAtFaces { look() } }
        }
    }
    private(set) var folder: URL?
    private(set) var problem: String?
    private(set) var items: [SortItem] = []
    /// How many files there are that nobody sorts, like documents.
    private(set) var rest = 0
    /// Folders inside that look sorted already.
    private(set) var skipped: [URL] = []
    private(set) var isReading = false
    /// What was found out about each shot.
    private(set) var looks: [Int: SortLook] = [:]
    private(set) var small: [Int: FolderSort.Pictures] = [:]
    /// What was decided by hand: true is blurred, false is good.
    private(set) var judged: [Int: Bool] = [:]
    private(set) var isLooking = false
    private(set) var looked = 0
    private(set) var toLook = 0
    private(set) var started = Date()
    private(set) var groups: [Group] = []
    private(set) var places = SortPlan.Places(SortPlan())
    /// How many files each shot has.
    private(set) var files: [Int: Int] = [:]
    /// The shots that were found for each reason, the most blurred ones first, and those that are almost blurred. A click doesn't take them off the page.
    private(set) var pages: [Fault: [SortItem]] = [:]
    private(set) var nearly: [SortItem] = []
    /// How many files go away for each reason.
    private(set) var counts: [Fault: Int] = [:]
    /// The page on screen: that of a reason, or of a type.
    var shown: String?
    var closeUp = false
    /// The photos that are looked at one by one, and which of them is on screen.
    var large: (list: [SortItem], at: Int)?
    private(set) var sorting: (done: Int, total: Int)?
    private(set) var report: Sorter.Report?
    /// The last sorting of this folder, if it can still be taken back.
    private(set) var last: (file: URL, log: Sorter.Log)?
    /// The folder of the photo that is open, as a suggestion.
    let near: URL?

    @ObservationIgnored private let catalog = Storage.catalog
    @ObservationIgnored private let queue = OperationQueue()
    @ObservationIgnored private let found = Found()
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var sawFaces = Set<Int>()
    @ObservationIgnored private var unreadable = Set<Int>()
    @ObservationIgnored private var scanning: Task<Void, Never>?
    @ObservationIgnored private var draining: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var worker = Sorter()

    /// Decisions made by hand, for when everything has been put back.
    @ObservationIgnored private var decided: [URL: Bool] = [:]

    private struct Result { let shot: Int, key: String?, look: SortLook?, faces: Bool, check: ShotCheck?, pictures: FolderSort.Pictures? }
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(run: Int, result: Result)] = []
        func add(_ run: Int, _ r: Result) { lock.lock(); list.append((run, r)); lock.unlock() }
        func take(_ run: Int) -> [Result] { lock.lock(); defer { lock.unlock() }; let l = list; list = []; return l.filter { $0.run == run }.map(\.result) }
    }

    static var savedPlan: SortPlan { UserDefaults.standard.data(forKey: "sortPlan").flatMap { try? JSONDecoder().decode(SortPlan.self, from: $0) } ?? SortPlan() }
    init(near: URL?) {
        self.near = near
        plan = Self.savedPlan
        queue.maxConcurrentOperationCount = 6; queue.qualityOfService = .userInitiated
    }

    // MARK: Reading the folder

    func open(_ u: URL) {
        let u = u.standardizedFileURL
        stop(); items = []; rest = 0; skipped = []; looks = [:]; small = [:]; judged = [:]; sawFaces = []; unreadable = []; report = nil; shown = nil; closeUp = false; large = nil
        folder = u; problem = nil; last = nil
        arrange(); scan()
    }
    private func scanSoon() { scanning?.cancel(); scanning = Task { try? await Task.sleep(for: .seconds(0.5)); if !Task.isCancelled { keepDecisions(); looks = [:]; small = [:]; judged = [:]; sawFaces = []; unreadable = []; scan() } } }
    /// The numbers of the shots change when a folder is read again.
    private func keepDecisions() { for i in items { if let d = judged[i.shot] { decided[i.url] = d } } }
    private func scan() {
        guard let u = folder else { return }
        stop(); isReading = true; large = nil
        let deep = plan.subfolders, names = plan.names, run = run
        Task {
            let (no, found, log) = await Task.detached(priority: .userInitiated) { () -> (String?, (items: [SortItem], rest: Int, skipped: [URL]), (file: URL, log: Sorter.Log)?) in
                if let no = FolderSort.problem(u) { return (no, ([], 0, []), nil) }
                let log = Storage.sortLogs().lazy.compactMap { f in Storage.sortLog(f).map { (file: f, log: $0) } }.first { $0.log.folder == u.path && $0.log.moves.contains { FileManager.default.fileExists(atPath: $0.to) } }
                return (nil, FolderSort.scan(u, subfolders: deep, skipping: names), log)
            }.value
            guard run == self.run else { return }
            if let no { problem = no }
            (items, rest, skipped) = found; last = log; isReading = false
            files = items.reduce(into: [:]) { $0[$1.shot, default: 0] += 1 }
            for i in items { if let d = decided[i.url] { judged[i.shot] = d } }; decided = [:]
            arrange(); look()
        }
    }

    // MARK: Looking at the photos

    private func stop() {
        run += 1; queue.cancelAllOperations(); draining?.cancel(); draining = nil; isLooking = false; isReading = false
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }
    func close() { scanning?.cancel(); stop(); worker.stop() }

    private func look() {
        stop()
        guard plan.looks, !items.isEmpty, report == nil else { arrange(); return }
        let faces = plan.looksAtFaces, run = run, catalog = catalog
        // The JPEG of a shot opens faster than its RAW file, and shows the same.
        var first: [Int: SortItem] = [:], order: [Int] = []
        for i in items where i.kind != .video && !unreadable.contains(i.shot) && (looks[i.shot] == nil || faces && !sawFaces.contains(i.shot)) {
            if let o = first[i.shot] { if o.kind == .raw { first[i.shot] = i } } else { first[i.shot] = i; order.append(i.shot) }
        }
        let todo = order.map { first[$0]! }
        guard !todo.isEmpty else { arrange(); return }
        isLooking = true; looked = 0; toLook = todo.count; started = Date()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Looking for blurred photos")
        let found = found, queue = queue
        Task {
            // What is known from last time doesn't have to be looked at again.
            let left = await Task.detached(priority: .userInitiated) { () -> [(SortItem, String?)] in
                let keys = catalog.keys(for: todo.map(\.url)), all = Array(keys.values)
                let checks = faces ? catalog.checks(for: all).filter { $0.value.width != nil } : [:], looks = faces ? [:] : catalog.looks(for: all)
                var left: [(SortItem, String?)] = []
                for i in todo {
                    let k = keys[i.url]
                    if let k, let l = faces ? checks[k].map({ SortLook($0) }) : looks[k] { found.add(run, Result(shot: i.shot, key: nil, look: l, faces: faces, check: nil, pictures: nil)) } else { left.append((i, k)) }
                }
                return left
            }.value
            guard run == self.run else { return }
            for (i, known) in left {
                queue.addOperation {
                    autoreleasepool {
                        // Pictures are only kept of those that somebody may want to look at.
                        let r = FolderSort.examine(i.url, faces: faces) { ($0.width ?? 99) >= 0.65 || $0.faceIsSoft || $0.blinks }, key = known ?? Photo.fingerprint(i.url)
                        if known == nil, let key { catalog.remember([i.url: key]) }
                        found.add(run, Result(shot: i.shot, key: key, look: r?.look, faces: faces, check: r?.check, pictures: r?.pictures))
                    }
                }
            }
        }
        draining = Task { while !Task.isCancelled, run == self.run, isLooking { try? await Task.sleep(for: .milliseconds(160)); drain() } }
    }
    private func drain() {
        let new = found.take(run)
        guard !new.isEmpty else { return }
        var l = looks, s = small, facts: [String: SortLook] = [:], checks: [String: ShotCheck] = [:]
        for r in new {
            if let k = r.look { l[r.shot] = k; if r.faces { sawFaces.insert(r.shot) } } else { unreadable.insert(r.shot) }
            if let p = r.pictures { s[r.shot] = p }
            if let key = r.key, let k = r.look { facts[key] = SortLook(width: k.width, spot: k.spot); if let c = r.check { checks[key] = c } }
        }
        // Enough for looking through; the rest is made again when it is scrolled to.
        if s.count > 400 { for (k, _) in s.sorted(by: { (l[$0.key]?.width ?? 99) < (l[$1.key]?.width ?? 99) }).prefix(s.count - 300) { s[k] = nil } }
        looks = l; small = s; looked += new.count
        let catalog = catalog; if !facts.isEmpty { DispatchQueue.global(qos: .utility).async { catalog.store(facts); if !checks.isEmpty { catalog.store(checks) } } }
        if looked >= toLook { isLooking = false; if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil } }
        arrange()
    }
    /// How long it will still take, once that can be told.
    var left: String? {
        let t = Date().timeIntervalSince(started)
        guard isLooking, t > 3, looked > 20 else { return nil }
        let s = t / Double(looked) * Double(toLook - looked)
        return s < 50 ? "less than a minute" : "about \(Int((s / 60).rounded(.up))) minutes"
    }

    // MARK: What goes where

    private func arrange() {
        guard report == nil else { return }
        places = SortPlan.Places(plan)
        let places = places, limit = places.limit
        var all: [String: [SortItem]] = [:], stay: [SortItem] = [], n: [Fault: Int] = [:], found: [Fault: [SortItem]] = [:], close: [SortItem] = [], byHand: [SortItem] = [], seen = Set<Int>()
        for i in items {
            let l = looks[i.shot], j = judged[i.shot]
            if let f = places.fault(of: i, l, judged: j) { n[f, default: 0] += 1 } else if let d = places.folder(for: i, l, judged: j) { all[d, default: []].append(i) } else { stay.append(i) }
            // One picture for each shot, however many files it has.
            guard i.kind != .video, seen.insert(i.shot).inserted else { continue }
            if let f = places.fault(of: i, l) { found[f, default: []].append(i) } else if let l, plan.blurred.on, (l.width ?? 99) >= limit * 0.7 { close.append(i) } else if j == true, plan.blurred.on { byHand.append(i) }
        }
        func order(_ a: SortItem, _ b: SortItem) -> Bool { let x = looks[a.shot]?.width ?? 99, y = looks[b.shot]?.width ?? 99; return (x, b.id) > (y, a.id) }
        found[.blurred]?.sort(by: order); close.sort(by: order)
        byHand = close.dropFirst(12).filter { judged[$0.shot] == true } + byHand
        if !byHand.isEmpty { found[.blurred, default: []] += byHand }
        pages = found; counts = n
        // Only once all have been looked at: until then they would jump about.
        nearly = isLooking ? [] : Array(close.prefix(12))
        func rank(_ f: String) -> Int { f == places.raw ? 0 : f == places.videos ? 2 : 1 }
        groups = all.map { Group(folder: $0.key, items: $0.value) }.sorted { (rank($0.folder!), $0.folder!) < (rank($1.folder!), $1.folder!) } + (stay.isEmpty ? [] : [Group(folder: nil, items: stay)])
        // What is to be taken out is what somebody wants to see first.
        if !faults.contains(where: { Self.page($0) == shown }), !groups.contains(where: { $0.id == shown }) { shown = faults.first.map(Self.page) ?? groups.first?.id }
    }
    static func page(_ f: Fault) -> String { "\u{1}" + f.rawValue }
    /// The reasons that are switched on.
    var faults: [Fault] { Fault.allCases.filter { switch $0 { case .blurred: plan.blurred.on; case .face: plan.faces.on; case .eyes: plan.eyes.on } } }
    var fault: Fault? { faults.first { Self.page($0) == shown } }
    /// Why a photo goes away, if it does, and why it would without anybody's decision.
    func fault(of i: SortItem) -> Fault? { places.fault(of: i, looks[i.shot], judged: judged[i.shot]) }
    func found(_ i: SortItem) -> Fault? { places.fault(of: i, looks[i.shot]) }
    /// The folder a photo goes to, in words.
    func goal(_ i: SortItem) -> String { fault(of: i).map(places.folder) ?? others(i) }
    /// The same if there is nothing wrong with it.
    func others(_ i: SortItem) -> String { places.folder(for: i, looks[i.shot], judged: false) ?? "Stays here" }
    func canFlip(_ i: SortItem) -> Bool { report == nil && sorting == nil && i.kind != .video && (plan.blurred.on || found(i) != nil) }
    /// Leaves a photo with the others, or takes it away.
    func flip(_ i: SortItem) {
        guard canFlip(i) else { return }
        judged[i.shot] = fault(of: i) != nil ? (found(i) == nil ? nil : false) : (found(i) == nil ? true : nil)
        arrange()
    }
    /// Shows a photo large. The arrows then go through all of its page.
    func enlarge(_ i: SortItem) {
        let page = fault.map { (pages[$0] ?? []) + ($0 == .blurred ? nearly : []) } ?? groups.first { $0.id == shown }?.items.filter { $0.kind != .video } ?? []
        large = page.firstIndex { $0.id == i.id }.map { (page, $0) }
        stopTyping()
    }
    /// The keys belong to the photos again, not to the name of a folder.
    func stopTyping() { NSApp.windows.first { $0.sheetParent != nil }?.makeFirstResponder(nil) }
    /// Keys while a photo is seen large.
    func key(_ code: UInt16, _ letter: String?) -> Bool {
        guard let l = large else { return false }
        switch code {
        case 123: turn(-1)
        case 124: turn(1)
        case 49: closeUp.toggle()
        default: guard letter == "b" else { return false }; flip(l.list[l.at])
        }
        return true
    }
    func turn(_ by: Int) { if let l = large, l.list.indices.contains(l.at + by) { large!.at += by } }
    /// Where a file is now.
    func place(_ i: SortItem) -> URL { report?.moved[i.url] ?? i.url }
    var moving: Int { groups.reduce(counts.values.reduce(0, +)) { $0 + ($1.folder == nil ? 0 : $1.items.count) } }

    /// The small copies of a photo that hasn't been kept.
    func load(_ i: SortItem) async {
        guard small[i.shot] == nil else { return }
        let u = place(i), look = looks[i.shot]
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        let p = await whileWanted { FolderSort.pictures(u, look) }
        if let p, !Task.isCancelled { small[i.shot] = p }
    }

    // MARK: Sorting

    func sort(_ model: AppModel) async {
        guard let root = folder, !isLooking, !isReading, sorting == nil, report == nil, moving > 0 else { return }
        guard model.exportProgress == nil else { problem = "Photery is still exporting photos. Sort the folder once that is done."; return }
        large = nil
        let places = places, list = items.compactMap { i in places.folder(for: i, looks[i.shot], judged: judged[i.shot]).map { (item: i, folder: $0) } }, copies = plan.copies
        if let e = Sorter.problem(list, in: root, copies: copies) { problem = e; return }
        problem = nil; sorting = (0, list.count)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let log = Storage.folder("Sorted").appendingPathComponent(f.string(from: Date()) + ".json"), worker = Sorter()
        self.worker = worker
        let (stream, feed) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let work = Task.detached(priority: .userInitiated) { () -> Sorter.Report in
            let r = worker.run(list, in: root, copies: copies, log: log) { n, _ in feed.yield(n) }
            feed.finish(); return r
        }
        for await n in stream { sorting = (n, list.count) }
        let r = await work.value
        sorting = nil; report = r
        if !copies { model.renamed(r.moved); if r.done > 0 { last = Storage.sortLog(log).map { (log, $0) } } }
        for old in Storage.sortLogs().dropFirst(40) { try? FileManager.default.removeItem(at: old) }
    }
    func stopSorting() { worker.stop() }

    /// Puts everything back where it was.
    func undo(_ model: AppModel) async {
        guard let l = last, sorting == nil else { return }
        stop(); sorting = (0, 0)
        keepDecisions()
        let r = await Task.detached(priority: .userInitiated) { Sorter.undo(l.log) }.value
        sorting = nil; model.renamed(r.moved)
        if r.failed.isEmpty { try? FileManager.default.removeItem(at: l.file) }
        if let u = folder { open(u) }
        if let e = r.failed.first { problem = "\(r.failed.count == 1 ? "One file" : "\(r.failed.count) files") couldn't be put back, for example \(e.name): \(e.why)" }
    }
    /// Where the good photos are now, for opening them.
    var sharp: [URL] {
        guard let r = report else { return [] }
        return items.filter { $0.kind != .video && fault(of: $0) == nil && !unreadable.contains($0.shot) }.map { r.moved[$0.url] ?? $0.url }
    }
}

struct SortSheet: View {
    let model: AppModel
    @Bindable var job: SortJob
    @Environment(\.dismiss) private var dismiss
    @State private var over = false
    private let size: CGSize = { let w = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }?.frame.size ?? CGSize(width: 1200, height: 800); return CGSize(width: min(max(w.width - 80, 920), 1500), height: min(max(w.height - 70, 560), 980)) }()

    var body: some View {
        HStack(spacing: 0) {
            Group { if job.folder == nil { start } else { content } }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
                .overlay { if over { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 3).padding(4).allowsHitTesting(false) } }
                .onDrop(of: [.fileURL], isTargeted: $over) { providers in
                    guard job.sorting == nil else { return false }
                    Task { @MainActor in
                        for p in providers { if let u = await RootView.url(p), (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { job.open(u); break } }
                    }
                    return true
                }
            Theme.line.frame(width: 1)
            panel.frame(width: 316)
        }
        .frame(width: size.width, height: size.height).background(Theme.panel).foregroundStyle(Theme.text)
        .interactiveDismissDisabled(job.sorting != nil).onDisappear { job.close() }
        // The first name would be ready for typing otherwise.
        .task { job.stopTyping(); try? await Task.sleep(for: .seconds(0.3)); job.stopTyping() }
    }

    private func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.message = "Choose the folder to sort"; p.prompt = "Choose"; p.directoryURL = job.folder ?? job.near
        if p.runModal() == .OK, let u = p.url { job.open(u) }
    }
    private func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

    // MARK: Before there is a folder

    private var start: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.gearshape").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.dim)
            Text("Which folder should be sorted?").font(.system(size: 18, weight: .semibold))
            Text("Drop it here, or choose it. Blurred photos, RAW files, pictures and videos go into folders inside of it. Nothing is deleted, and you can put everything back.")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 400)
            Button("Choose Folder…", action: choose).buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.defaultAction)
            if let n = job.near { Button("“\(n.lastPathComponent)”, the folder of the open photo") { job.open(n) }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text).underline().help(n.path) }
        }
    }

    // MARK: What the folder will look like

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").font(.system(size: 22)).foregroundStyle(Theme.dim)
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.folder?.lastPathComponent ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(((job.folder?.deletingLastPathComponent().path ?? "") as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if job.sorting == nil { Button("Other Folder…", action: choose).buttonStyle(SmallButton()) }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            if let p = job.problem { Text(p).font(.system(size: 12.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16).padding(.bottom, 12) }
            if job.isReading { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the folder…").font(.system(size: 12.5)).foregroundStyle(Theme.dim) }.padding(16); Spacer() }
            else if job.items.isEmpty {
                if job.problem == nil { nothing.padding(16) }
                Spacer()
            } else { tiles; Theme.line.frame(height: 1); if job.large == nil { page } else { LargeView(job: job) } }
        }
    }
    /// Why there is nothing to do here, and what could be done instead.
    private var nothing: some View {
        VStack(alignment: .leading, spacing: 12) {
            if job.last != nil { Text("Everything in this folder is sorted already. To sort it in another way, click “Undo Last Sorting” first.") }
            else if !job.skipped.isEmpty {
                Text("The photos here are in folders that look sorted already. You can still sort one of them by itself:")
                HStack(spacing: 8) { ForEach(job.skipped.prefix(5), id: \.self) { u in Button(u.lastPathComponent) { job.open(u) }.buttonStyle(SmallButton()).help(u.path) } }
            } else { Text("There are no photos or videos in this folder\(job.plan.subfolders ? "." : " itself. Turn on “Folders inside, too” if they are further down.")") }
        }.font(.system(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }
    private var tiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(job.faults, id: \.self) { f in
                    let n = job.counts[f] ?? 0
                    tile(job.places.folder(f), job.report == nil && job.isLooking ? "\(n.formatted()) so far" : count(n, "file", "files"), "folder.fill", SortJob.page(f), Theme.accent)
                }
                ForEach(job.groups) { g in tile(g.folder ?? "Stays here", count(g.items.count, "file", "files"), g.folder == nil ? "tray" : "folder.fill", g.id, Theme.dim) }
                if job.rest > 0 { Text("\(count(job.rest, "other file stays", "other files stay")) as \(job.rest == 1 ? "it is" : "they are")").font(.system(size: 11.5)).foregroundStyle(Theme.dim).padding(.leading, 6) }
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }
    }
    private func tile(_ name: String, _ note: String, _ symbol: String, _ id: String, _ colour: Color) -> some View {
        Button { job.shown = id; job.large = nil } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(colour)
                VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 12.5, weight: .medium)).lineLimit(1); Text(note).font(.system(size: 11)).foregroundStyle(Theme.dim).monospacedDigit() }
            }
            .padding(.horizontal, 12).frame(minWidth: 112, alignment: .leading).frame(height: 48)
            .background(job.shown == id ? Theme.raised : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(job.shown == id ? Theme.accent : .clear, lineWidth: 1.5) }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(job.shown == id ? .isSelected : [])
    }

    private let columns = [GridItem(.adaptive(minimum: 172, maximum: 230), spacing: 12)]
    @ViewBuilder private var page: some View {
        if let f = job.fault { faultPage(f) }
        else if let g = job.groups.first(where: { $0.id == job.shown }) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) { ForEach(g.items) { i in FileCell(item: i, at: job.place(i)) { job.enlarge(i) }.contextMenu { menu(i) } } }.padding(16)
            }
        } else { Spacer() }
    }
    @ViewBuilder private func menu(_ i: SortItem) -> some View {
        if i.kind != .video { Button("Show Large") { job.enlarge(i) } }
        if job.canFlip(i) { Button(job.fault(of: i) != nil ? "Leave with the Others" : "Put into “\(job.places.folder(job.found(i) ?? .blurred))”") { job.flip(i) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.place(i)]) }
    }
    private func note(_ f: SortJob.Fault, _ any: Bool) -> String {
        switch f {
        case .blurred: !any ? (job.isLooking ? "Nothing blurred so far." : "No blurred photos found.") : job.report != nil ? "The most blurred ones come first." : "The most blurred ones come first. Click a photo to leave it with the others."
        case .face: !any ? (job.isLooking ? "No soft faces so far." : "No soft faces found.") : job.report != nil ? "No face is in focus here." : "No face is in focus here. Click a photo to leave it with the others."
        case .eyes: !any ? (job.isLooking ? "No closed eyes so far." : "No closed eyes found.") : job.report != nil ? "Somebody's eyes are closed here." : "Somebody's eyes are closed here. Click a photo to leave it with the others."
        }
    }
    private func faultPage(_ f: SortJob.Fault) -> some View {
        let list = job.pages[f] ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(note(f, !list.isEmpty)).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(2)
                Spacer()
                Segments(options: [(false, "Whole photo"), (true, f == .blurred ? "Sharpest spot" : "Face")], selection: $job.closeUp).frame(width: 210).help(f == .blurred ? "The sharpest spot, seen closely. If even that is soft, the photo is blurred" : "The face, seen closely")
            }.padding(.horizontal, 16).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: columns, spacing: 14) { ForEach(list) { cell($0) } }
                    if f == .blurred, job.report == nil, !job.nearly.isEmpty {
                        Text("Almost blurred. Click the ones that should go, too.").font(.system(size: 12)).foregroundStyle(Theme.dim).padding(.top, 8)
                        LazyVGrid(columns: columns, spacing: 14) { ForEach(job.nearly) { cell($0) } }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
    }
    private func cell(_ i: SortItem) -> some View { FaultCell(job: job, item: i).contextMenu { menu(i) } }

    // MARK: Rules

    private func bind<T>(_ k: WritableKeyPath<SortPlan, T>) -> Binding<T> { Binding(get: { job.plan[keyPath: k] }, set: { job.plan[keyPath: k] = $0 }) }
    private func group<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View { VStack(alignment: .leading, spacing: 8) { Text(t).font(.system(size: 12, weight: .semibold)); c() } }
    private func rule(_ title: String, _ k: WritableKeyPath<SortPlan, SortPlan.Rule>, _ usual: String) -> some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: bind(k.appending(path: \.on))).toggleStyle(.checkbox).lineLimit(1).frame(width: 142, alignment: .leading)
            TextField(usual, text: bind(k.appending(path: \.folder))).textFieldStyle(.roundedBorder).disabled(!job.plan[keyPath: k].on).opacity(job.plan[keyPath: k].on ? 1 : 0.4).help("The name of the folder. A slash makes a folder in a folder").accessibilityLabel("Folder for \(title)")
        }
    }
    private func hint(_ s: String) -> some View { Text(s).font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }

    private var panel: some View {
        let busy = job.sorting != nil || job.report != nil
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) { Text("Sort a folder").font(.system(size: 15, weight: .semibold)); Spacer(); Text("Goes into").font(.system(size: 11)).foregroundStyle(Theme.dim).frame(width: 134, alignment: .leading) }
                    group("By sharpness") {
                        rule("Blurred photos", \.blurred, "Blurred")
                        if job.plan.blurred.on {
                            ValueSlider(title: "How strict", value: bind(\.strictness), range: 0...100, rest: 50, signed: false)
                            HStack { hint("Only the worst"); Spacer(); hint("All that isn't crisp") }
                            Toggle("Keep RAW and photos apart in there", isOn: bind(\.blurredByType)).toggleStyle(.checkbox)
                        }
                    }
                    group("By type") {
                        rule("RAW", \.raw, "RAW")
                        rule("JPEG, PNG, HEIF", \.pictures, "Photos")
                        if job.plan.pictures.on { Toggle("A folder for each of them", isOn: bind(\.splits)).toggleStyle(.checkbox).padding(.leading, 20).help("JPEG, PNG and HEIF") }
                        rule("Videos", \.videos, "Videos")
                        hint("What you switch off stays where it is.")
                    }
                    group("By people") {
                        rule("Eyes closed", \.eyes, "Eyes closed")
                        rule("Face not in focus", \.faces, "Face not in focus")
                        if job.plan.looksAtFaces { hint("Every face is looked at, so this takes about twice as long. A soft face can be on purpose, for example when the hands are in focus.") }
                    }
                    group("How") {
                        Segments(options: [(false, "Move"), (true, "Copy")], selection: bind(\.copies))
                        Toggle("Folders inside, too", isOn: bind(\.subfolders)).toggleStyle(.checkbox).help("Each one is sorted in itself, so that nothing leaves its folder")
                    }
                }.font(.system(size: 12.5)).padding(16).disabled(busy).opacity(busy ? 0.5 : 1)
            }
            Theme.line.frame(height: 1)
            actions.padding(16)
        }
    }
    private func summary(_ r: Sorter.Report) -> String {
        let kept = r.kept > 0 && job.plan.copies
        if r.done == 0, kept, !r.stopped { return r.kept == 1 ? "The copy was there already." : "All \(r.kept.formatted()) copies were there already." }
        return (r.stopped ? "Stopped. " : "") + "\(count(r.done, "file", "files")) \(job.plan.copies ? "copied" : "sorted") into \(count(r.folders.count, "folder", "folders"))." + (kept ? " \(count(r.kept, "copy was", "copies were")) there already." : "")
    }
    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = job.sorting {
                ProgressView(value: s.total > 0 ? Double(s.done) : nil, total: Double(max(s.total, 1)))
                HStack { Text(s.total > 0 ? "\(s.done.formatted()) of \(s.total.formatted()) files" : "Putting everything back…").font(.system(size: 11.5)).foregroundStyle(Theme.dim).monospacedDigit(); Spacer(); if s.total > 0 { Button("Stop") { job.stopSorting() } } }
            } else if let r = job.report {
                Text(summary(r)).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let e = r.failed.first { Text((r.failed.count == 1 ? "One file wasn't \(job.plan.copies ? "copied" : "moved")" : "\(r.failed.count.formatted()) files weren't \(job.plan.copies ? "copied" : "moved"), for example") + " \(e.name): \(e.why)").font(.system(size: 11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).help(r.failed.prefix(30).map { "\($0.name): \($0.why)" }.joined(separator: "\n")) }
                if job.plan.copies { hint("The originals are still where they were.") }
                Button { let l = job.sharp; dismiss(); model.open(l, instead: model.home, from: job.folder) } label: { Text(job.plan.looks ? "Open the Good Photos" : "Open the Photos").frame(maxWidth: .infinity) }.buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.defaultAction).disabled(r.done + r.kept == 0)
                HStack {
                    Button("Close") { dismiss() }.keyboardShortcut(job.large == nil ? .cancelAction : nil)
                    if !job.plan.copies { Button("Undo") { Task { await job.undo(model) } }.keyboardShortcut("z").disabled(job.last == nil).help("Puts every file back where it was") }
                    Spacer()
                    Button("Show in Finder") { if let u = job.folder { NSWorkspace.shared.open(u) } }
                }
            } else {
                if job.isLooking {
                    ProgressView(value: Double(job.looked), total: Double(max(job.toLook, 1)))
                    Text("\(job.looked.formatted()) of \(job.toLook.formatted()) photos looked at" + (job.left.map { ", \($0) left" } ?? "")).font(.system(size: 11.5)).foregroundStyle(Theme.dim).monospacedDigit()
                } else if job.folder != nil, !job.items.isEmpty {
                    hint(job.moving == 0 ? "There is nothing to sort with these rules." : "Nothing is deleted or replaced. RAW and JPEG of one shot are judged together, and Lightroom's .xmp files go with their photo.")
                }
                Button { Task { await job.sort(model) } } label: { Text(job.moving > 0 ? "\(job.plan.copies ? "Copy" : "Sort") \(count(job.moving, "File", "Files"))" : "Sort").frame(maxWidth: .infinity) }.buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.return, modifiers: .command).help("⌘↩").disabled(job.isLooking || job.isReading || job.moving == 0)
                HStack {
                    Button("Close") { dismiss() }.keyboardShortcut(job.large == nil ? .cancelAction : nil)
                    Spacer()
                    if let l = job.last { Button("Undo Last Sorting") { Task { await job.undo(model) } }.help("Puts back the \(count(l.log.moves.count, "file", "files")) sorted on \(l.log.date.formatted(date: .abbreviated, time: .shortened))") }
                }
            }
        }
    }
}

/// A photo that goes away, or may. A click decides.
private struct FaultCell: View {
    let job: SortJob, item: SortItem
    @State private var over = false
    var body: some View {
        let on = job.fault(of: item) != nil, p = job.small[item.shot], files = job.files[item.shot] ?? 1, goal = job.goal(item), close = job.closeUp
        Button { if job.report == nil { job.flip(item) } else { job.enlarge(item) } } label: {
            VStack(spacing: 5) {
                ZStack {
                    Color(white: 0.2)
                    if let p { Image(decorative: !close ? p.whole : job.fault == .blurred ? p.close : p.face ?? p.close, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: close ? .fill : .fit) } else { ProgressView().controlSize(.small) }
                }
                .frame(height: 122).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 6)).opacity(on ? 1 : 0.55)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2) }
                .overlay(alignment: .topTrailing) { Text(goal).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3).background(on ? Theme.accent : Color(white: 0.1).opacity(0.85), in: Capsule()).foregroundStyle(.white).padding(7) }
                Text(item.url.deletingPathExtension().lastPathComponent + (files > 1 ? "  \(files) files" : "")).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            if over { Button { job.enlarge(item) } label: { Image(systemName: "plus.magnifyingglass").font(.system(size: 13)).frame(width: 28, height: 24).background(Color(white: 0.1).opacity(0.85), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle()) }.buttonStyle(.plain).padding(6).help("Show it large").accessibilityLabel("Show it large") }
        }
        .onHover { over = $0 }
        .help(job.report != nil ? "Show it large" : on ? "Click to leave it with the others" : "Click to put it into “\(job.places.folder(job.found(item) ?? .blurred))”")
        .accessibilityLabel("\(item.url.lastPathComponent), \(goal)")
        .task(id: "\(item.url.path) \(p == nil)") { await job.load(item) }
    }
}

/// Any other file, as Finder shows it.
private struct FileCell: View {
    let item: SortItem, at: URL, open: () -> Void
    @State private var picture: NSImage?
    @Environment(\.displayScale) private var scale
    /// The last few hundred pictures. A grid would otherwise keep every one that was ever on screen.
    private static let store: NSCache<NSURL, NSImage> = { let c = NSCache<NSURL, NSImage>(); c.totalCostLimit = 90 << 20; return c }()
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Color(white: 0.2)
                if let picture { Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
                if item.kind == .video { Image(systemName: "play.circle.fill").font(.system(size: 26)).foregroundStyle(.white.opacity(0.85)).shadow(radius: 3) }
            }.frame(height: 122).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 6))
            Text(item.url.lastPathComponent).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle()).onTapGesture { if item.kind != .video { open() } }.accessibilityAddTraits(item.kind == .video ? [] : .isButton)
        .task(id: at) {
            if let p = Self.store.object(forKey: at as NSURL) { picture = p; return }
            // Whoever scrolls quickly passes by.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            var new: NSImage?
            if item.kind != .video {
                let u = at
                new = await whileWanted { Photo.preview(u, side: 280) }.map { NSImage(cgImage: $0, size: .zero) }
            }
            if new == nil, !Task.isCancelled {
                let r = QLThumbnailGenerator.Request(fileAt: at, size: CGSize(width: 180, height: 122), scale: min(scale, 1.5), representationTypes: .thumbnail)
                new = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage
            }
            guard let new else { return }
            Self.store.setObject(new, forKey: at as NSURL, cost: 280 * 190 * 4)
            if !Task.isCancelled { picture = new }
        }
        .onDisappear { picture = nil }

    }
}

/// One photo after the other, large, for whoever wants to decide themselves.
private struct LargeView: View {
    let job: SortJob
    @State private var picture: (id: Int, all: FolderSort.Pictures)?
    var body: some View {
        if let l = job.large {
            let i = l.list[l.at], page = job.fault, faces = page != nil && page != .blurred
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { job.large = nil } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(SmallButton()).keyboardShortcut(.cancelAction)
                    Text(i.url.lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text("\((l.at + 1).formatted()) of \(l.list.count.formatted())").font(.system(size: 12)).foregroundStyle(Theme.dim).monospacedDigit().fixedSize()
                    Spacer()
                    Segments(options: [(false, "Whole photo"), (true, faces ? "Face" : "Sharpest spot")], selection: Binding(get: { job.closeUp }, set: { job.closeUp = $0 })).frame(width: 210).help("Space")
                }.padding(.horizontal, 16).padding(.vertical, 10)
                ZStack {
                    if let p = picture.flatMap({ $0.id == i.id ? $0.all : nil }) ?? job.small[i.shot] {
                        Image(decorative: !job.closeUp ? p.whole : faces ? p.face ?? p.close : p.close, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    } else { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 16)
                HStack(spacing: 10) {
                    IconButton(symbol: "chevron.left", help: "Previous photo (←)") { job.turn(-1) }.disabled(l.at == 0)
                    if job.canFlip(i) {
                        let on = job.fault(of: i) != nil
                        Segments(options: [(true, job.places.folder(job.found(i) ?? .blurred)), (false, job.others(i))], selection: Binding(get: { on }, set: { if $0 != on { job.flip(i) } })).frame(width: 240).help("Where it goes (B)")
                    } else { Text(job.goal(i)).font(.system(size: 12)).foregroundStyle(Theme.dim) }
                    IconButton(symbol: "chevron.right", help: "Next photo (→)") { job.turn(1) }.disabled(l.at + 1 == l.list.count)
                }.frame(height: 28).padding(.vertical, 12)
            }
            .task(id: i.id) {
                let u = job.place(i), look = job.looks[i.shot]
                let p = await whileWanted { FolderSort.pictures(u, look, side: 1700, closeSide: 520) }
                if let p, !Task.isCancelled { picture = (i.id, p) }
            }
        }
    }
}
