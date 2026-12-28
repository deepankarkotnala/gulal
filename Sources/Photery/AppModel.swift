import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import PhoteryCore

enum Tool: String, CaseIterable { case edit = "Edit", masks = "Masks", heal = "Heal", retouch = "Retouch", crop = "Crop", text = "Text" }
enum BrushMode: String, CaseIterable { case smooth = "Smooth", erase = "Erase" }

@MainActor @Observable
final class PhotoItem: Identifiable {
    nonisolated let url: URL
    nonisolated var id: URL { url }
    var thumb: NSImage?
    var isEdited = false
    var key: String?
    /// 1...5 stars, -1 for rejected, 0 for neither.
    var mark = 0
    var check: ShotCheck?
    /// Near-identical shots of the same moment, and this one's place among them.
    var seriesID: Int?
    var seriesPlace = 0
    var seriesCount = 1
    var isBest = false
    /// How many versions of its edits are kept.
    var versions = 1
    @ObservationIgnored var requested = false
    @ObservationIgnored var unreadable = false
    /// Whether its cell is on screen. Read by the threads that make thumbnails.
    nonisolated let visible = Flag()
    init(url: URL) { self.url = url }
    var isRejected: Bool { mark < 0 }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool { get { lock.lock(); defer { lock.unlock() }; return on } set { lock.lock(); on = newValue; lock.unlock() } }
}

@MainActor @Observable
final class AppModel {
    let library = Library()
    let engine = Engine.shared

    var items: [PhotoItem] = [] { didSet { byURL = Dictionary(items.map { ($0.url, $0) }) { a, _ in a }; refilter(); if items.count < 2, picking { picking = false }; if items.isEmpty, !home { home = true } } }
    /// The photos in the filmstrip: all of them, or those the filter lets through.
    private(set) var shown: [PhotoItem] = []
    var filter = ShowFilter.all { didSet { if filter != oldValue { refilter() } } }
    var currentID: URL? { didSet { if currentID != oldValue { current = currentID.flatMap { byURL[$0] } } } }
    private(set) var current: PhotoItem?
    @ObservationIgnored private var byURL: [URL: PhotoItem] = [:]
    /// The photos chosen in the filmstrip, and how.
    var choice = PhotoChoice()
    var selected: Set<URL> { get { choice.ids } set { choice.choose(newValue) } }
    /// An edit of the open photo goes on the other selected ones, too.
    var spreads: Bool { choice.spreads(from: currentID) }
    /// What the arrow keys go through: that which was clicked last. In between, ← and → change the photo, and ↑ and ↓ the look.
    enum Arrows { case both, photos, looks }
    var arrows = Arrows.both
    /// Takes the keys back from a text field.
    @ObservationIgnored var takeKeys: () -> Void = {}
    var photo: Photo? { didSet { if hasPhoto != (photo != nil) { hasPhoto = photo != nil } } }
    /// Changes far less often than the photo itself, which spares the menus from being built again at every step.
    private(set) var hasPhoto = false
    var isLoading = false
    /// The first screen, with everything one can begin. Open photos wait behind it as they are.
    var home = AppModel.startsAtHome || (UserDefaults.standard.stringArray(forKey: "session") ?? []).isEmpty { didSet { if oldValue, !home { redraw() } } }
    static var startsAtHome: Bool { UserDefaults.standard.object(forKey: "startsAtHome") as? Bool ?? true }
    /// What was opened before, for the home screen.
    var recent: [Recent] = UserDefaults.standard.data(forKey: "recent").flatMap { try? JSONDecoder().decode([Recent].self, from: $0) } ?? [] { didSet { if recent != oldValue, let d = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(d, forKey: "recent") } } }
    @ObservationIgnored private(set) var isOpening = false
    var message: String?

    var adj = Adjustments() { didSet { if adj != oldValue { adjustmentsChanged(from: oldValue) } } }
    var tool = Tool.edit { didSet { if tool != oldValue { pickingWhite = false; pickingFocus = false; if tool == .heal { readyToHeal() }; redraw() } } }

    /// Choosing the best shots, with the photo large and the editing panels out of the way.
    var picking = false { didSet { if picking != oldValue { pickingChanged() } } }
    /// While picking, go to the next photo after rating one.
    var movesOn = UserDefaults.standard.object(forKey: "movesOn") as? Bool ?? true { didSet { UserDefaults.standard.set(movesOn, forKey: "movesOn") } }
    /// Progress is kept apart from the rest: it changes many times a second.
    private(set) var isChecking = false
    private(set) var checkDone = 0
    private(set) var checkTotal = 0
    /// Whether there are photos that haven't been checked.
    private(set) var canCheck = false
    private(set) var allSeries: [[PhotoItem]] = []
    var duel: Duel? { didSet { redraw() } }
    var duelZoomed = false { didSet { if duelZoomed != oldValue { loader.fully = duelZoomed ? duel?.waiting.first : nil } } }
    /// How far the view is moved from the face, in face widths, so that both photos show the same spot.
    var duelOffset = CGSize.zero
    @ObservationIgnored var duelSteps: [Duel] = []
    @ObservationIgnored let loader = PhotoLoader()
    @ObservationIgnored private let catalog = Storage.catalog
    /// Ratings and checks are written one after the other in the background, and all of them before Photery quits.
    @ObservationIgnored private let saving = DispatchQueue(label: "photery.saving", qos: .userInitiated)
    @ObservationIgnored private var places: [URL: Int] = [:]
    @ObservationIgnored private var direction = 1
    /// Ratings have their own undo, because rating usually moves on to another photo.
    @ObservationIgnored private var markSteps: [[URL: Int]] = []
    @ObservationIgnored private var markRedo: [[URL: Int]] = []
    @ObservationIgnored private var markedLast = false
    private(set) var canUndoMark = false
    private(set) var canRedoMark = false
    @ObservationIgnored private let checkQueue = OperationQueue()
    @ObservationIgnored private var checkRun = 0
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var tidyTask: Task<Void, Never>?
    @ObservationIgnored private var restTask: Task<Void, Never>?
    @ObservationIgnored private var lastWork = Date.distantPast
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    /// Tells macOS not to slow Photery down while it works in the background.
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var checkStopped = false
    @ObservationIgnored private var unsaved: [String: ShotCheck] = [:]
    @ObservationIgnored private var seriesTask: Task<Void, Never>?
    @ObservationIgnored private var seriesStale = false
    @ObservationIgnored private var thumbed: [PhotoItem] = []
    var selectedText: UUID?
    var cropAspect: Double?                     // width / height, nil = free
    var pickingWhite = false
    /// The next click on the photo says what the lens should make sharp.
    var pickingFocus = false
    var findingDepth = false
    /// Where the focus is, shown for a moment.
    var focusMark: CGPoint?
    /// A section of the edit panel to bring into view.
    var scrollTo: String?
    @ObservationIgnored var markTask: Task<Void, Never>?
    var brush = BrushMode.smooth
    /// Brush radius as a fraction of the photo's longer side.
    var brushSize = 0.02
    /// The healing brush, in points on the screen: it stays the same while the photo is zoomed.
    var healSize = 16.0
    /// The Option key is held: with the healing brush, a click then brings something back.
    var optionDown = false
    var brushSoftness = 60.0
    var showMask = false { didSet { redraw() } }
    var brushAt: CGPoint?
    /// Something being painted over to make it disappear, until the mouse is let go.
    var draft: Retouch.Removal?
    @ObservationIgnored var settling: Task<Void, Never>?
    /// Whether removed things are being filled right now.
    var filling = false
    /// Whether the noise of this photo is being worked out.
    var cleaning = false
    /// For gradients: paint corrections instead of placing the shape.
    var paintsShape = false
    @ObservationIgnored var shapeStart: (CGPoint, [Double])?
    /// Before and after side by side: where the line is, as a share of the canvas width.
    var splitAt: CGFloat? { didSet { redraw() } }
    var straightening = false
    var lookSearch = ""
    /// The part of the list that is shown.
    var lookTab = LookTab(rawValue: UserDefaults.standard.string(forKey: "lookTab") ?? "") ?? .people {
        didSet {
            UserDefaults.standard.set(lookTab.rawValue, forKey: "lookTab")
            if lookTab != oldValue, wall != nil { wall = nil; toggleWall() }
        }
    }
    /// Groups of looks that were folded or unfolded, until the next start; after that the saved settings tell.
    var lookFolds: [String: Bool] = [:]
    /// Whether the search field for looks is being typed in.
    @ObservationIgnored var searchingLooks = false
    /// The look that was chosen last, and in which group.
    var lookCursor: String?
    /// The edits after the last step through the looks. While they are unchanged, the next step belongs to the same undo step.
    @ObservationIgnored private var browsed: Adjustments?
    /// The recipe that is being written or changed, and what it was called before.
    var recipe: FujiRecipe?
    @ObservationIgnored var recipeSource: UUID?
    @ObservationIgnored var beforeRecipe: Adjustments?
    var matching: (done: Int, total: Int)?
    /// Work on a whole shoot.
    var finishing: (done: Int, total: Int)?
    @ObservationIgnored var finishStarted = Date()
    var stopFinishing = false
    var showFinish = false
    var showImport = false
    var showID = false
    /// Putting the best face of everybody into one photo.
    var faces: BestFaces?
    /// Photos being made ready for Instagram.
    var post: InstagramPost?
    /// A gallery from which a couple chooses its favourites.
    var galleryJob: GalleryJob?
    /// Album pages being laid out.
    var albumJob: AlbumJob?
    /// A folder that is being sorted.
    var sortJob: SortJob?
    /// A memory card that was just plugged in.
    var card: URL?
    @ObservationIgnored var cardWatch: NSObjectProtocol?
    /// Six looks next to each other, in place of the photo.
    var wall: LookWall?
    /// The looks that suit the current photo, the best one first.
    var suitedLooks: [String] = []
    @ObservationIgnored var suitedFor: (photo: URL, edits: Adjustments)?
    @ObservationIgnored var suitedTask: Task<Void, Never>?
    var taste = Storage.loadTaste()
    /// The look the photo had when it was opened.
    @ObservationIgnored var lookAtFirst: String?
    var findingSky = false
    /// The versions of the current photo. The edits of the active one are in `adj`.
    var versions = Versions()
    var selectedMask: UUID? { didSet { if selectedMask != oldValue { redraw(); refreshFaces() } } }
    /// Red over the selected mask. Comes on when a mask is made and goes away once its sliders are used.
    var showMaskArea = false { didSet { redraw() } }
    var maskErases = false
    var findingMask: Mask.Kind?
    var facePictures: [CGImage] = []
    var importProgress: (done: Int, total: Int)?
    var showBefore = false { didSet { redraw() } }
    var showClipping = false { didSet { redraw() } }

    /// Screen pixels per photo pixel; nil fits the window.
    var zoom: CGFloat? { didSet { redraw() } }
    var pan = CGSize.zero { didSet { redraw() } }
    var canvasSize = CGSize.zero { didSet { loader.room = CGSize(width: (canvasSize.width - 40) * backing, height: (canvasSize.height - 40) * backing) } }
    var backing: CGFloat = 2

    var histogram: [[Float]] = []               // red, green, blue; 256 values, 0...1
    var lookThumbs: [String: CGImage] = [:]
    var export = ExportSettings() { didSet { saveExportSettings(); if export.space != oldValue.space { redraw() } } }
    var exportProgress: (done: Int, total: Int)?
    var showExport = false
    var exportsVersions = UserDefaults.standard.object(forKey: "exportsVersions") as? Bool ?? true { didSet { UserDefaults.standard.set(exportsVersions, forKey: "exportsVersions") } }
    var showPrint = false
    var askPresetName = false

    private(set) var canUndo = false
    private(set) var canRedo = false
    var clipboard: Adjustments?

    @ObservationIgnored var redrawCanvas: () -> Void = {}
    /// One undo step: this photo as it was, and any other photos that were changed with it.
    private final class Step {
        let adj: Adjustments
        /// The other photos that were changed with it, and how they were before. Filled while they are being changed.
        /// By content: two copies of the same photo share their edits, and only the oldest ones count.
        var others: [String: (url: URL, edits: Adjustments)] = [:], several = false
        func note(_ item: PhotoItem, _ key: String, _ old: Adjustments) { if others[key] == nil { others[key] = (item.url, old) } }
        init(_ a: Adjustments) { adj = a }
    }
    /// Changes to other photos: strictly one after the other, so that a newer one or an undo can't be overtaken by an older one.
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var unwritten = 0
    var openChanges: Int { unwritten + (later == nil ? 0 : 1) }
    @ObservationIgnored private(set) var closing = false
    @ObservationIgnored private var undoStack: [Step] = []
    @ObservationIgnored private var redoStack: [Step] = []
    @ObservationIgnored private var painting = false
    @ObservationIgnored private var preparingMasks = false
    /// Faces with skin to smooth in this photo; nil until that is known.
    var facesFound: Int?
    var findingFaces = false
    @ObservationIgnored private var laterTask: Task<Void, Never>?
    @ObservationIgnored private var later: (() -> Void)?
    @ObservationIgnored private var thumbJobs: [PhotoItem] = []
    @ObservationIgnored private var thumbJobTask: Task<Void, Never>?
    @ObservationIgnored private var lookWatch = PictureWatch()
    /// The photo in the small pictures of the looks.
    @ObservationIgnored private var lookThumbsOf: URL?
    @ObservationIgnored private var lastChange = Date.distantPast
    @ObservationIgnored private var quiet = false           // set while loading or undoing
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private var thumbsTask: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    @ObservationIgnored private var loadingFull = false
    @ObservationIgnored private let thumbQueue = OperationQueue()

    init() {
        thumbQueue.maxConcurrentOperationCount = 4
        thumbQueue.qualityOfService = .userInitiated
        // Checking mostly waits for the graphics and neural hardware, so eight at once still leave half the processor free.
        checkQueue.maxConcurrentOperationCount = 8
        checkQueue.qualityOfService = .utility
        if let d = UserDefaults.standard.data(forKey: "export"), let s = try? JSONDecoder().decode(ExportSettings.self, from: d) { export = s }
        watchMemory(); watchCards()
    }

    func item(_ u: URL) -> PhotoItem? { byURL[u] }
    func redraw() { redrawCanvas(); giveWay(); tidyLater() }
    /// A little after the last change, memory that was only needed for drawing goes back to macOS.
    func tidyLater() {
        lastWork = Date()
        if restTask == nil {
            restTask = Task {
                while Date().timeIntervalSince(lastWork) < 60 { try? await Task.sleep(for: .seconds(10)) }
                await Task.detached(priority: .utility) { Self.forgetNetworks() }.value
                restTask = nil
            }
        }
        guard tidyTask == nil else { return }
        tidyTask = Task {
            while Date().timeIntervalSince(lastWork) < 3 { try? await Task.sleep(for: .seconds(1)) }
            await Task.detached(priority: .utility) { Engine.shared.tidy() }.value
            tidyTask = nil
        }
    }
    /// The networks that find skies and noise take up to 300 MB. Loading them again takes a moment.
    nonisolated private static func forgetNetworks() { SceneAnalysis.forgetModel(); Cleaner.forgetModel(); DepthFinder.forgetModel() }
    /// macOS says when memory gets scarce, long before it would have to stop programs.
    private func watchMemory() {
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            let now = s?.data ?? .normal
            MainActor.assumeIsolated { self?.memoryChanged(scarce: !now.isDisjoint(with: [.warning, .critical]), critical: now.contains(.critical)) }
        }
        s.resume()
        pressure = s
    }
    func memoryChanged(scarce: Bool, critical: Bool) {
        // The check in the background then opens fewer photos at once.
        checkQueue.maxConcurrentOperationCount = critical ? 1 : scarce ? 3 : 8
        guard scarce else { return }
        loader.shrink()
        let shown = photo, zoomed = zoom != nil
        Task.detached(priority: .utility) {
            shown?.releaseScene()
            if critical, !zoomed { shown?.releaseFull() }
            Self.forgetNetworks()
            Engine.shared.tidy()
        }
    }
    /// The check waits while the photo on screen is changing, so that it never slows down what you are doing.
    private func giveWay() {
        guard isChecking else { return }
        checkQueue.isSuspended = true
        resumeTask?.cancel()
        resumeTask = Task { try? await Task.sleep(for: .seconds(0.5)); if !Task.isCancelled { checkQueue.isSuspended = false } }
    }

    func say(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { try? await Task.sleep(for: .seconds(max(3.5, Double(text.count) / 18))); if !Task.isCancelled { message = nil } }
    }

    /// A short note for something that is easy to see and to undo.
    func flash(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { message = nil } }
    }

    // MARK: Opening

    func chooseFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true
        p.allowedContentTypes = Photo.contentTypes
        p.message = "Choose photos, or a folder of photos"
        if p.runModal() == .OK { open(p.urls) }
    }

    /// `instead`: in place of the photos in the filmstrip, as from the home screen. Edits and ratings stay with every photo, so nothing is lost. Then the job begins.
    /// `from` is the folder they all belong to, if it isn't the one they lie in, as after sorting.
    func open(_ urls: [URL], instead: Bool = false, from folder: URL? = nil, then job: HomeJob = .edit) {
        let luts = urls.filter { ["cube", "3dl", "xmp", "lrtemplate", "zip"].contains($0.pathExtension.lowercased()) }
        if !luts.isEmpty { importLooks(luts) }
        let rest = urls.filter { !luts.contains($0) }
        guard !rest.isEmpty else { return }
        Task {
            // Reading a large folder happens off the main thread.
            let aside = SortJob.savedPlan.aside, before = recent
            let (found, list) = await Task.detached { () -> ([URL], [Recent]) in
                var out: [URL] = []
                for u in rest {
                    if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { out += Photo.inside(u, leaving: aside) } else if Photo.isPhoto(u) { out.append(u) }
                }
                out = out.map(\.standardizedFileURL)
                return (out, out.isEmpty ? before : Recent.adding(folder.map { [$0] } ?? rest, out, to: before))
            }.value
            guard !found.isEmpty else { if items.isEmpty { home = true }; say("No photos found there."); return }
            recent = list
            if instead { leaveOpenPhotos() }
            var seen = Set(instead ? [] : items.map(\.url))
            // Those that were open already go on as they are, with their pictures: for the filmstrip, a photo with the same address is the same one, so it wouldn't ask for its picture again.
            let new = found.filter { seen.insert($0).inserted }.map { byURL[$0] ?? PhotoItem(url: $0) }
            filter = .all
            if instead { items = new; thumbed.removeAll { byURL[$0.url] !== $0 } } else { items += new }
            home = false
            rememberSession()
            show(found[0])
            learn(new)
            if job != .edit { await begin(job, withOpenPhotosAs: .all) }
        }
    }
    /// Before other photos take the place of these: everything is saved, and nothing works on them any more.
    private func leaveOpenPhotos() {
        spreadNow(); learnTaste(); flush(); endChecking()
        duel = nil; wall = nil; picking = false; tool = .edit; allSeries = []
        loader.forget(Set(items.map(\.url))); selected = []
        // The series are found anew among the photos that come now.
        for i in items where i.seriesID != nil { i.seriesID = nil; i.seriesPlace = 0; i.seriesCount = 1; i.isBest = false }
        markSteps = []; markRedo = []; canUndoMark = false; canRedoMark = false; trash = []; canPutBack = false
        currentID = nil; photo = nil; setQuietly(Adjustments())
    }

    func restoreSession() {
        guard items.isEmpty, let paths = UserDefaults.standard.stringArray(forKey: "session") else { return }
        items = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }.map(PhotoItem.init)
        home = items.isEmpty || Self.startsAtHome
        // Until version 1.8 nobody kept what was opened before.
        if recent.isEmpty, !items.isEmpty { let u = items.map(\.url); recent = Recent.adding(u, u, to: []) }
        learn(items)
        if let last = UserDefaults.standard.string(forKey: "sessionCurrent").map({ URL(fileURLWithPath: $0) }), items.contains(where: { $0.url == last }) { show(last) }
        else if let f = items.first { show(f.url) }
    }
    private func rememberSession() { UserDefaults.standard.set(items.prefix(30_000).map(\.url.path), forKey: "session") }

    /// Finds out what Photery already knows about photos: ratings, edits and earlier checks.
    private func learn(_ new: [PhotoItem]) {
        guard !new.isEmpty else { return }
        let catalog = catalog, urls = new.map(\.url)
        Task {
            let (edited, several) = await Task.detached(priority: .userInitiated) { (Storage.edited(), Storage.versionCounts()) }.value
            @MainActor func take(_ keys: [URL: String], _ marks: [String: Int], _ checks: [String: ShotCheck], _ list: some Sequence<PhotoItem>) {
                for i in list {
                    guard let k = keys[i.url] else { continue }
                    i.key = k
                    if let n = several[k] { i.versions = n }
                    if let m = marks[k], i.mark == 0 { i.mark = m }
                    if let c = checks[k] { i.check = c }
                    if i.id != currentID { i.isEdited = edited.contains(k) }
                }
            }
            // Files that haven't changed since last time don't have to be read again.
            let known = await Task.detached(priority: .userInitiated) { () -> ([URL: String], [String: Int], [String: ShotCheck]) in
                let keys = catalog.keys(for: urls), k = Array(keys.values)
                return (keys, catalog.marks(for: k), catalog.checks(for: k))
            }.value
            take(known.0, known.1, known.2, new)
            refilter(); findSeries()
            let rest = new.filter { known.0[$0.url] == nil }
            for start in stride(from: 0, to: rest.count, by: 200) {
                let part = rest[start..<min(start + 200, rest.count)], files = part.map(\.url)
                let r = await Task.detached(priority: .utility) { () -> ([URL: String], [String: Int], [String: ShotCheck]) in
                    let found = Found(files.count)
                    DispatchQueue.concurrentPerform(iterations: files.count) { i in found.set(i, Photo.fingerprint(files[i])) }
                    let keys = Dictionary(uniqueKeysWithValues: zip(files, found.all).compactMap { u, k in k.map { (u, $0) } }), k = Array(keys.values)
                    catalog.remember(keys)
                    return (keys, catalog.marks(for: k), catalog.checks(for: k))
                }.value
                take(r.0, r.1, r.2, part)
            }
            if !rest.isEmpty { refilter(); findSeries() }
            canCheck = items.contains { $0.check == nil && !$0.unreadable }
            if picking, !checkStopped { checkPhotos() }
        }
    }
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var all: [String?]
        init(_ n: Int) { all = Array(repeating: nil, count: n) }
        func set(_ i: Int, _ k: String?) { lock.lock(); all[i] = k; lock.unlock() }
    }

    // MARK: Which photos are shown

    func refilter() {
        let new = filter == .all ? items : items.filter { matches($0, filter) }
        guard new.count != shown.count || places.isEmpty || !zip(new, shown).allSatisfy({ $0 === $1 }) else { return }
        shown = new
        places = Dictionary(zip(new.map(\.url), new.indices)) { a, _ in a }
    }
    func place(_ i: PhotoItem) -> Int? { places[i.url] }
    /// The photo `d` places further along the filmstrip, even if the current one isn't in it any more.
    func neighbour(_ d: Int) -> PhotoItem? {
        guard let id = currentID else { return shown.first }
        if let i = places[id] { return shown.indices.contains(i + d) ? shown[i + d] : nil }
        guard let at = items.firstIndex(where: { $0.id == id }) else { return shown.first }
        return d > 0 ? items[(at + 1)...].first { places[$0.url] != nil } : items[..<at].last { places[$0.url] != nil }
    }

    // MARK: Ratings

    /// Changes ratings as one undo step, and saves them.
    func change(_ marks: [URL: Int]) {
        let before = apply(marks)
        guard !before.isEmpty else { return }
        markSteps.append(before)
        if markSteps.count > 500 { markSteps.removeFirst() }
        markRedo = []; markedLast = true; canPutBack = false
        canUndoMark = true; canRedoMark = false
    }
    /// Returns the ratings as they were, for the photos that changed.
    private func apply(_ marks: [URL: Int]) -> [URL: Int] {
        var before: [URL: Int] = [:], touched: Set<Int> = [], save: [(URL, String?, Int)] = []
        for i in items { if let m = marks[i.url], m != i.mark {
            before[i.url] = i.mark
            i.mark = m
            save.append((i.url, i.key, m))
            if let s = i.seriesID { touched.insert(s) }
        } }
        guard !before.isEmpty else { return [:] }
        for s in touched { chooseBest(allSeries[s]) }
        if filter != .all { refilter() }
        let catalog = catalog, list = save
        saving.async { [weak self] in
            let known = list.map { u, k, m in (k ?? Photo.fingerprint(u), m) }
            let ok = catalog.mark(Dictionary(known.compactMap { k, m in k.map { ($0, m) } }) { _, b in b }) && !known.contains { $0.0 == nil } && catalog.isSaved
            if !ok { Task { @MainActor in self?.say("This rating couldn't be saved. It will be gone when Photery is closed.") } }
        }
        return before
    }
    private func stepMarks(_ from: ReferenceWritableKeyPath<AppModel, [[URL: Int]]>, _ to: ReferenceWritableKeyPath<AppModel, [[URL: Int]]>) {
        guard let s = self[keyPath: from].popLast() else { return }
        let back = apply(s)
        self[keyPath: to].append(back)
        canUndoMark = !markSteps.isEmpty; canRedoMark = !markRedo.isEmpty
        flash(s.count == 1 ? "Rating changed back" : "\(s.count) ratings changed back")
        // Show what changed, unless it is hidden or already there.
        if let c = current, s[c.url] == nil, let i = items.first(where: { s[$0.url] != nil && place($0) != nil }) { show(i.url) }
        markedLast = true
    }

    // MARK: Checking for closed eyes, focus and similar shots

    /// Looks at every photo that hasn't been checked, starting with the ones that come next. Works in the background.
    func checkPhotos() {
        guard !isChecking else { return }
        checkStopped = false
        let at = items.firstIndex { $0.id == currentID } ?? 0
        let todo = (items[at...] + items[..<at]).filter { $0.check == nil && !$0.unreadable }
        canCheck = !todo.isEmpty
        guard canCheck else { return }
        checkRun += 1
        isChecking = true; checkDone = 0; checkTotal = todo.count
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Checking photos") }
        giveWay()                                       // begins once the screen has settled
        let run = checkRun
        for item in todo {
            let url = item.url, known = item.key
            checkQueue.addOperation { [weak self] in
                let r = autoreleasepool { ShotCheck.examine(url) }, key = known ?? Photo.fingerprint(url)
                if let key, let p = r?.preview, !FileManager.default.fileExists(atPath: Storage.previewFile(key).path) { Storage.writePicture(p, Storage.previewFile(key)) }
                let check = r?.check
                Task { @MainActor in self?.checked(item, key, check, run) }
            }
        }
    }
    func stopChecking() { checkStopped = true; endChecking() }
    private func endChecking() {
        checkQueue.cancelAllOperations()
        checkQueue.isSuspended = false
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        checkRun += 1
        isChecking = false
        canCheck = items.contains { $0.check == nil && !$0.unreadable }
        saveChecks()
        findSeries()
    }
    private func checked(_ item: PhotoItem, _ key: String?, _ check: ShotCheck?, _ run: Int) {
        guard run == checkRun, isChecking else { return }
        if item.key == nil { item.key = key }
        item.check = check
        if check == nil { item.unreadable = true }
        if let key, let check { unsaved[key] = check }
        checkDone += 1
        if checkDone == checkTotal { endChecking() } else {
            if unsaved.count >= 60 { saveChecks() }
            findSeries()
        }
    }
    private func saveChecks() {
        guard !unsaved.isEmpty else { return }
        let list = unsaved, catalog = catalog
        unsaved = [:]
        saving.async { catalog.store(list) }
    }
    /// Everything is on disk when this returns.
    func finish() { learnTaste(); flush(); checkQueue.cancelAllOperations(); saveChecks(); saving.sync {} }
    /// Groups similar shots again. At most one run at a time; while photos are being checked, about once a second.
    private func findSeries() {
        guard seriesTask == nil else { seriesStale = true; return }
        let list = items, checks = list.map(\.check)
        guard checks.contains(where: { $0 != nil }) else { return }
        seriesTask = Task {
            let found = await Task.detached(priority: .utility) { Series.find(checks) }.value
            if list.count == items.count, zip(list, items).allSatisfy({ $0 === $1 }) { use(found, list) } else { seriesStale = true }
            if isChecking { try? await Task.sleep(for: .seconds(1)) }
            seriesTask = nil
            if seriesStale { seriesStale = false; findSeries() }
        }
    }
    private func use(_ found: [[Int]], _ list: [PhotoItem]) {
        var member = [Bool](repeating: false, count: list.count)
        allSeries = found.map { $0.map { list[$0] } }
        for (n, s) in found.enumerated() {
            for (k, i) in s.enumerated() {
                let item = list[i]
                member[i] = true
                if item.seriesID != n { item.seriesID = n }
                if item.seriesPlace != k { item.seriesPlace = k }
                if item.seriesCount != s.count { item.seriesCount = s.count }
            }
            chooseBest(allSeries[n])
        }
        for (i, item) in list.enumerated() where !member[i] && item.seriesID != nil { item.seriesID = nil; item.seriesPlace = 0; item.seriesCount = 1; item.isBest = false }
        if filter == .best { refilter() }
    }
    private func pickingChanged() {
        if picking {
            tool = .edit; selectedMask = nil; pickingWhite = false; pickingFocus = false; showBefore = false
            if !checkStopped { checkPhotos() }
        } else {
            duel = nil; duelSteps = []
            refreshStats(delay: 0); refreshLookThumbs(delay: 0)
        }
        setZoom(nil)
        redraw()
    }
    /// Opens an editing tool, from anywhere.
    func use(_ t: Tool) { picking = false; tool = t }

    /// Takes photos out of the filmstrip. Files and saved edits stay.
    func removeSelected() { takeOut(selected) }
    private func takeOut(_ gone: Set<URL>) {
        guard !gone.isEmpty else { return }
        flush()
        let stays = currentID.map { !gone.contains($0) } ?? false
        // The next one that stays, or else the last one before.
        let at = items.firstIndex { $0.id == currentID } ?? 0, next = items[min(at, items.count)...].first { !gone.contains($0.id) && place($0) != nil }
        items.removeAll { gone.contains($0.id) }
        loader.forget(gone); thumbed.removeAll { gone.contains($0.id) }
        if shown.isEmpty { filter = .all }
        choice.remove(gone, current: stays ? currentID : nil)
        if items.isEmpty { currentID = nil; photo = nil; picking = false; setQuietly(Adjustments()) }
        else if !stays { show((next ?? shown.last ?? items[0]).url) }
        rememberSession()
        findSeries()
    }

    /// Files have moved, for example because their folder was sorted. Their edits, stars and places in the filmstrip stay.
    func renamed(_ map: [URL: URL]) {
        if !map.isEmpty { recent = recent.map { $0.following(map) } }
        guard items.contains(where: { map[$0.url] != nil }) else { return }
        flush()
        let at = currentID, keys = Dictionary(items.compactMap { i in map[i.url].flatMap { u in i.key.map { (u, $0) } } }) { a, _ in a }
        let catalog = catalog; saving.async { catalog.remember(keys) }
        var gone = Set<URL>()
        items = items.map { i in
            guard let u = map[i.url] else { return i }
            let n = PhotoItem(url: u); gone.insert(i.url)
            n.thumb = i.thumb; n.isEdited = i.isEdited; n.key = i.key; n.mark = i.mark; n.check = i.check; n.versions = i.versions
            return n
        }
        loader.forget(gone); thumbed.removeAll { gone.contains($0.id) }
        rememberSession(); findSeries()
        var chosen = choice; chosen.follow(map)
        if let c = at, let u = map[c] { show(u) }
        choice = chosen
        // Those whose edits weren't found yet are looked up at their new place.
        learn(items.filter { $0.key == nil })
    }
    func startSort(_ folder: URL? = nil) {
        guard sortJob == nil else { return }
        let j = SortJob(near: current?.url.deletingLastPathComponent())
        sortJob = j
        if let folder { j.open(folder) }
    }

    /// Adds photos to the end of the filmstrip without showing them.
    func include(_ urls: [URL]) {
        var seen = Set(items.map(\.url))
        let new = urls.filter { seen.insert($0).inserted }.map(PhotoItem.init)
        items += new; rememberSession(); learn(new)
    }
    /// Puts a photo that was just made into the filmstrip, right after the one it comes from, with the same edits and stars, and shows it.
    /// `changed` are the parts that look different: what was repaired there by hand belongs to the old picture.
    func insert(_ url: URL, madeFrom source: URL, brighter stops: Double, changed: [CGRect]) async {
        let old = byURL[source], key = await Task.detached(priority: .userInitiated) { Photo.fingerprint(url) }.value
        guard let key else { say("The new photo couldn't be read."); return }
        var a = (source == currentID ? adj : old?.key.flatMap(Storage.loadEdits)) ?? Adjustments()
        a.exposure += stops
        func inside(_ x: Float, _ y: Float) -> Bool { changed.contains { $0.contains(CGPoint(x: CGFloat(x), y: CGFloat(y))) } }
        a.retouch.spots.removeAll { inside($0.x, $0.y) }
        a.retouch.removals.removeAll { r in let p = r.strokes.flatMap { s in stride(from: 0, to: s.points.count - 1, by: 2).map { inside(s.points[$0], s.points[$0 + 1]) } }; return p.filter { $0 }.count * 2 > p.count }
        if !a.isUntouched { do { try Storage.saveEdits(a, key) } catch { say("The edits couldn't be saved: \(error.localizedDescription)") } }
        let item = PhotoItem(url: url)
        item.key = key; item.isEdited = !a.isUntouched
        items.insert(item, at: items.firstIndex { $0.url == source }.map { $0 + 1 } ?? items.count)
        if let m = old?.mark, m > 0 { item.mark = m; let catalog = catalog; saving.async { catalog.mark([key: m]) } }
        if place(item) == nil { filter = .all }
        rememberSession()
        learn([item])
        show(url)
        say("Saved as “\(url.lastPathComponent)”.")
    }

    func show(_ url: URL) {
        guard let item = byURL[url] else { return }
        spreadNow()
        if currentID == url && photo?.url == url { choice.opened(url); isOpening = false; return }
        learnTaste()
        flush()
        giveWay()
        currentID = url
        choice.opened(url)
        // While picking, the zoom stays, so that the eyes of one shot after the other can be compared.
        let close = picking && zoom != nil
        if !close { zoom = nil; pan = .zero }
        focusMark = nil; pickingFocus = false
        selectedText = nil; selectedMask = nil; showMaskArea = false; draft = nil; filling = false; cleaning = false; recipe = nil; beforeRecipe = nil; paintsShape = false; findingMask = nil; facePictures = []; facesFound = nil; showBefore = false; pickingWhite = false
        UserDefaults.standard.set(url.path, forKey: "sessionCurrent")
        isOpening = true
        // Only say so if it takes a while; a spinner that flashes by at every step would only disturb.
        Task { try? await Task.sleep(for: .seconds(0.4)); if currentID == url, photo?.url != url { isLoading = true } }
        // Released once the next one is there. Until then this one is still on screen, and would only be loaded again.
        let left = photo
        let known = item.key, next = [direction, 2 * direction, 3 * direction, -direction].compactMap { neighbour($0)?.url }
        Task {
            let result: Result<(Photo, String?), Error>
            do {
                let p = try await loader.photo(url, then: next)
                let key = if let known { known } else { await Task.detached(priority: .userInitiated) { Photo.fingerprint(url) }.value }
                result = .success((p, key))
            } catch { result = .failure(error) }
            guard currentID == url else { return }
            if case .failure(let e) = result, e is CancellationError { return }
            isLoading = false; isOpening = false
            defer { if let left, left !== photo { Task.detached(priority: .utility) { left.releaseFull(); left.releaseScene() } } }
            switch result {
            case .failure(let e):
                photo = nil
                setQuietly(Adjustments())
                say(e.localizedDescription)
            case .success(let (p, key)):
                item.key = key
                photo = p
                if close { centreOnFace(); loader.fully = neighbour(direction)?.url }
                undoStack = []; redoStack = []; canUndo = false; canRedo = false
                versions = key.flatMap(Storage.loadVersions) ?? Versions()
                setQuietly(key.flatMap(Storage.loadEdits) ?? Adjustments())
                lookAtFirst = adj.look?.id
                refreshStats(delay: 0); refreshLookThumbs(delay: 0)
            }
            redraw()
        }
    }
    /// - repeated: the key is being held. Then no photo is skipped: the next step waits until this one can be seen.
    func step(_ d: Int, repeated: Bool = false) {
        guard !(repeated && isOpening), let n = neighbour(d) else { return }
        direction = d < 0 ? -1 : 1
        show(n.url)
    }

    func click(_ item: PhotoItem, modifiers: NSEvent.ModifierFlags) {
        spreadNow()
        if modifiers.contains(.command) { choice.toggle(item.id, current: currentID) }
        else if modifiers.contains(.shift) { choice.extend(to: item.id, current: currentID, order: shown.map(\.id)) }
        else { show(item.url) }
    }
    /// The checkbox in the corner of a picture. With Shift, everything from the last one on.
    func tick(_ item: PhotoItem, range: Bool) { spreadNow(); choice.tick(item.id, range: range, current: currentID, order: shown.map(\.id)) }
    /// Shift and an arrow key. Gives back the photo at the end of the range.
    @discardableResult func stretch(_ d: Int) -> URL? { spreadNow(); let u = choice.stretch(d, current: currentID, order: shown.map(\.id)); if u != nil { stretched = u }; return u }
    /// The end of the range, so that the filmstrip can follow.
    private(set) var stretched: URL?
    func deselect() { spreadNow(); choice.clear(currentID) }

    // MARK: The Trash

    private struct Trashed { let item: PhotoItem, place: Int, now: URL }
    @ObservationIgnored private var trash: [[Trashed]] = []
    @ObservationIgnored private var isTrashing = false
    /// The last thing that was done is moving photos to the Trash, so that is what undo takes back.
    private(set) var canPutBack = false

    /// What the Delete key and the button mean: the chosen photos, or the open one.
    func trashSelected() { askToTrash(items.filter { selected.contains($0.id) && (place($0) != nil || $0.id == currentID) }) }         // never one that the filter hides
    func trashRejected() {
        let list = items.filter(\.isRejected)
        if list.isEmpty { say("No photo is rejected. While picking, X rejects one.") } else { askToTrash(list) }
    }
    /// For checks without anybody at the Mac: answers questions in advance, and no window appears.
    static var answer: ((NSAlert) -> NSApplication.ModalResponse)?
    func askToTrash(_ list: [PhotoItem]) {
        guard !list.isEmpty, !isTrashing, duel == nil else { return }
        guard exportProgress == nil, finishing == nil, matching == nil else { say("Photery is still working on photos. Try again when it has finished."); return }
        let one = list.count == 1, a = NSAlert()
        a.messageText = one ? "Move “\(list[0].url.lastPathComponent)” to the Trash?" : "Move \(list.count.formatted()) photos to the Trash?"
        a.informativeText = "\(one ? "The file itself goes" : "The files themselves go") to the Trash. ⌘Z puts \(one ? "it" : "them") back right afterwards, and you can also get \(one ? "it" : "them") back from the Trash in Finder.\n\nTo keep \(one ? "the file" : "the files") and only tidy up here, click Remove from Filmstrip."
        a.addButton(withTitle: "Move to Trash"); a.addButton(withTitle: "Remove from Filmstrip"); a.addButton(withTitle: "Cancel")
        switch Self.answer?(a) ?? a.runModal() {
        case .alertFirstButtonReturn: moveToTrash(list)
        case .alertSecondButtonReturn: takeOut(Set(list.map(\.id)))
        default: break
        }
    }
    private func moveToTrash(_ list: [PhotoItem]) {
        flush(); isTrashing = true
        let files = list.map(\.url), wanted = Set(files), places = items.enumerated().filter { wanted.contains($1.url) }.map { ($1, $0) }
        if files.count > 100 { say("Moving \(files.count.formatted()) photos to the Trash…") }
        Task {
            let r = await Task.detached(priority: .userInitiated) { Trash.move(files) }.value
            isTrashing = false
            let step = places.compactMap { i, p in r.moved[i.url].map { Trashed(item: i, place: p, now: $0) } }
            takeOut(r.gone)
            if !step.isEmpty { trash.append(step); canPutBack = true }
            let n = r.gone.count - r.missing
            if let f = r.failed.first { say("\(r.failed.count == 1 ? "“\(f.name)” couldn't" : "\(r.failed.count.formatted()) photos couldn't") be moved to the Trash: \(f.why)") }
            else if n == 0 { say(r.missing == 1 ? "The file wasn't there any more." : "The files weren't there any more.") }
            else { say("\(n == 1 ? "The photo is" : "\(n.formatted()) photos are") in the Trash." + (step.count == n ? " ⌘Z puts \(n == 1 ? "it" : "them") back." : "")) }
        }
    }
    /// Takes the last move to the Trash back. Never writes over a file that is there by now.
    private func putBack() {
        guard let step = trash.last, !isTrashing else { return }
        isTrashing = true
        let files = step.map { ($0.now, $0.item.url) }
        Task {
            let (back, why) = await Task.detached(priority: .userInitiated) { Trash.putBack(files) }.value
            isTrashing = false; trash.removeLast(); canPutBack = !trash.isEmpty
            var new = items
            for t in step where back.contains(t.item.url) && !new.contains(where: { $0.url == t.item.url }) { new.insert(t.item, at: min(t.place, new.count)) }
            items = new; rememberSession(); findSeries()
            if let f = step.first(where: { back.contains($0.item.url) }) {
                if place(f.item) == nil { filter = .all }
                home = false; show(f.item.url); if back.count > 1 { selected = back }
            }
            let left = step.count - back.count
            say(left == 0 ? "\(back.count == 1 ? "The photo is" : "\(back.count.formatted()) photos are") back." : "\(left == 1 ? "One photo" : "\(left.formatted()) photos") couldn't be put back: \(why ?? "it isn't in the Trash any more")")
        }
    }

    // MARK: Editing

    func setQuietly(_ a: Adjustments) {
        quiet = true; adj = a; quiet = false
        current?.isEdited = !a.isUntouched
    }

    private func adjustmentsChanged(from old: Adjustments) {
        redraw()
        guard !quiet else { return }
        // A slider drag arrives as many small changes; keep one undo step for the whole drag.
        let now = Date()
        if now.timeIntervalSince(lastChange) > 0.6, !painting || lastChange == .distantPast {
            undoStack.append(Step(old))
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastChange = now
        redoStack = []; markedLast = false; canPutBack = false
        canUndo = true; canRedo = false
        if showMaskArea, !painting, let id = selectedMask, let a = old.masks.first(where: { $0.id == id }), let b = adj.masks.first(where: { $0.id == id }), a.strokes == b.strokes, a.faces == b.faces, a.inverted == b.inverted, a.shape == b.shape { showMaskArea = false }
        afterChange(lookOnly: { var a = old; a.look = adj.look; a.retouch = adj.retouch; return a == adj }())
    }
    private func afterChange(lookOnly: Bool) {
        current?.isEdited = !adj.isUntouched
        refreshStats(delay: 0.05)
        settleSoon()
        if !lookOnly { refreshLookThumbs(delay: 0.5) }
        scheduleSave()
    }

    /// Whether undo is about ratings: always while picking, and otherwise right after giving one.
    private var undoesMarks: Bool { picking || markedLast }
    var undoReady: Bool { canPutBack || (duel != nil ? !duelSteps.isEmpty : picking ? canUndoMark : canUndo || canUndoMark && markedLast) }
    var redoReady: Bool { duel != nil ? false : picking ? canRedoMark : canRedo || canRedoMark && markedLast }
    func undo() { if canPutBack { putBack(); return }; if duel != nil { undoDuel(); return }; if undoesMarks, !markSteps.isEmpty || picking { stepMarks(\.markSteps, \.markRedo); return }; forgetSpread(); if let s = undoStack.popLast() { redoStack.append(restore(s)); applyHistory(s) } }
    func redo() { if duel != nil { return }; if undoesMarks, !markRedo.isEmpty || picking { stepMarks(\.markRedo, \.markSteps); return }; forgetSpread(); if let s = redoStack.popLast() { undoStack.append(restore(s)); applyHistory(s) } }
    /// Puts the other photos of a step back, and returns the step that leads here again.
    private func restore(_ s: Step) -> Step {
        let back = Step(adj)
        guard s.several else { return back }
        back.several = true
        inTurn { [self] in
            for (key, old) in s.others {
                guard let item = byURL[old.url] else { continue }
                back.note(item, key, edits(key))
                write(old.edits, to: item, key)
            }
            if !s.others.isEmpty { say("Changed \(s.others.count + 1) photos.") }
        }
        return back
    }
    private func applyHistory(_ s: Step) {
        let a = s.adj
        setQuietly(a)
        canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty
        lastChange = .distantPast
        if let t = selectedText, !a.texts.contains(where: { $0.id == t }) { selectedText = nil }
        if let m = selectedMask, !a.masks.contains(where: { $0.id == m }) { selectedMask = nil }
        afterChange(lookOnly: false)
    }
    /// Makes the next change its own undo step.
    func newUndoStep() { lastChange = .distantPast }

    func resetAll() { newUndoStep(); adj = Adjustments(); selectedText = nil }
    func auto() { guard let photo else { return }; newUndoStep(); adj = engine.auto(photo, adj) }

    func pickWhite(at p: CGPoint) {
        guard let photo else { return }
        let c = engine.sampleForWhiteBalance(photo, adj, x: p.x, y: p.y)
        pickingWhite = false
        guard max(c.x, c.y, c.z) > 0.004 else { say("That spot is too dark to judge. Try something light grey or white."); return }
        let r = ColorMath.neutralising(c)
        newUndoStep()
        var a = adj; a.temperature = r.temperature; a.tint = r.tint; adj = a
    }

    func copyStyle() { clipboard = adj; say("Edits copied. Select photos and choose Paste Edits.") }

    /// Applies the copied look and sliders to every selected photo. Crops and text stay as they are.
    func pasteStyle() {
        guard let style = clipboard else { return }
        // Ticked photos are meant, not the one that is only being looked at.
        if choice.isMarked, !selected.contains(currentID ?? URL(fileURLWithPath: "/")) { spread(from: adj, toAll: true) { $0 = $0.copyingStyle(from: style) }; return }
        apply(style)
    }
    func apply(_ style: Adjustments) {
        newUndoStep()
        let before = adj
        adj = adj.copyingStyle(from: style)
        spread(from: before) { $0 = $0.copyingStyle(from: style) }
    }
    /// Gives every selected photo this photo's look and sliders.
    func syncSelection() { let style = adj; newUndoStep(); spread(from: adj, toAll: true) { $0 = $0.copyingStyle(from: style) } }

    /// Picks a look. With several photos selected, all of them get it.
    func chooseLook(_ look: LookSelection?) {
        guard photo != nil else { return }
        let before = adj
        newUndoStep()
        put(look)
        spread(from: before, sameLook())
    }
    private func put(_ look: LookSelection?) { if !isOn(look) { adj.take(look) } }
    func isOn(_ look: LookSelection?) -> Bool { if let look, let now = adj.look { now.isSame(as: look) } else { look == nil && adj.look == nil } }
    /// For the other selected photos: this photo's look with its strength.
    private func sameLook() -> (inout Adjustments) -> Void {
        let look = adj.look
        return { if let look, let old = $0.look, old.isSame(as: look) { $0.look?.strength = look.strength } else { $0.take(look) } }
    }

    /// Goes to the next or the previous look in the list on the left, in the groups that are open. Quick steps are undone together.
    func stepLook(_ d: Int) {
        guard photo != nil else { return }
        let list = lookRows.flatMap { r in r.pair.filter { $0.preset == nil }.map { (key: r.section.key($0), look: $0.selection) } }
        guard !list.isEmpty else { return }
        // The same look can be in Favourites and in its group: go on from where it was chosen.
        let at = list.firstIndex { $0.key == lookCursor && isOn($0.look) } ?? list.firstIndex { isOn($0.look) }
        guard let next = at.map({ $0 + d }) ?? (d > 0 ? 0 : list.count - 1) as Int?, list.indices.contains(next) else { return }
        if browsed == adj { lastChange = Date() } else { newUndoStep() }
        put(list[next].look)
        browsed = adj; lookCursor = list[next].key
        spreadSoon(sameLook())
    }
    func chooseLookForAll(_ look: LookSelection) { selected = Set(items.map(\.id)); chooseLook(look) }
    func setLookStrength(_ v: Double) {
        guard adj.look != nil, adj.look?.strength != v else { return }
        adj.look?.strength = v
        spreadSoon(sameLook())
    }

    /// Like `spread`, for sliders: waits until the slider rests, so the other photos are changed once.
    func spreadSoon(_ change: @escaping (inout Adjustments) -> Void) {
        guard spreads else { return }
        laterTask?.cancel()
        later = { [weak self] in guard let self else { return }; spread(from: undoStack.last?.adj ?? adj, change) }
        laterTask = Task {
            try? await Task.sleep(for: .seconds(0.5))
            if !Task.isCancelled { spreadNow() }
        }
    }
    /// Before the selection changes, so that the right photos are changed.
    private func spreadNow() { laterTask?.cancel(); laterTask = nil; let f = later; later = nil; f?() }
    /// Starts one undo step that also covers other photos. Their old edits are added as they change.
    func openStep(from before: Adjustments) -> (PhotoItem, String, Adjustments) -> Void {
        if undoStack.last?.adj != before { undoStack.append(Step(before)); canUndo = true }
        redoStack = []; canRedo = false
        guard let step = undoStack.last else { return { _, _, _ in } }
        step.several = true
        return step.note
    }
    func forgetHistory() { undoStack = []; redoStack = []; canUndo = false; canRedo = false; lastChange = .distantPast }
    private func forgetSpread() { laterTask?.cancel(); laterTask = nil; later = nil }

    /// Changes the other selected photos too, as part of the current undo step. `toAll`: asked for with a command of its own, so also if the open photo isn't one of them.
    func spread(from before: Adjustments, toAll: Bool = false, _ change: @escaping (inout Adjustments) -> Void) {
        guard toAll || spreads else { return }
        let others = items.filter { selected.contains($0.id) && $0.id != currentID }
        guard !others.isEmpty else { return }
        if undoStack.last?.adj != before { undoStack.append(Step(before)); canUndo = true }
        guard let step = undoStack.last else { return }
        step.several = true
        redoStack = []; canRedo = false
        inTurn { [self] in
            var n = 0
            for item in others {
                let url = item.url
                if item.key == nil { item.key = await Task.detached { Photo.fingerprint(url) }.value }
                guard let key = item.key else { continue }
                var old = edits(key), a = old
                change(&a)
                n += 1
                if a.masks != old.masks, a.masks.contains(where: \.automatic) {
                    let masks = a.masks
                    let fitted = await Task.detached(priority: .userInitiated) {
                        guard let photo = try? Photo(url: url, quick: true) else { return masks }
                        return masks.map { $0.automatic ? photo.suggestion(for: $0) : $0 }
                    }.value
                    // It can have been opened and edited in the meantime.
                    old = edits(key); a = old; change(&a); a.masks = fitted
                }
                guard a != old else { continue }
                step.note(item, key, old)
                write(a, to: item, key)
            }
            say("Applied to \(n + 1) photos. ⌘Z changes them all back.")
        }
    }
    func inTurn(_ work: @escaping @MainActor () async -> Void) {
        let earlier = writing
        unwritten += 1
        writing = Task { await earlier?.value; await work(); unwritten -= 1 }
    }
    /// The newest edits of a photo: those on screen if it is open, otherwise the saved ones.
    func edits(_ key: String) -> Adjustments { isOpen(key) ? adj : Storage.loadEdits(key) ?? Adjustments() }
    func write(_ a: Adjustments, to item: PhotoItem, _ key: String) { if isOpen(key) { newUndoStep(); adj = a } else { put(a, on: item, key) } }
    private func isOpen(_ key: String) -> Bool { photo != nil && photo?.url == currentID && current?.key == key }

    /// Before Photery closes: what still has to be written. Nil if nothing.
    func finishWriting() -> Task<Void, Never>? {
        closing = true
        spreadNow()
        guard unwritten > 0 || exportProgress != nil else { return nil }
        return Task { while unwritten > 0 || exportProgress != nil { try? await Task.sleep(for: .milliseconds(20)) } }
    }
    func put(_ a: Adjustments, on item: PhotoItem, _ key: String) {
        do { try Storage.saveEdits(a, key) } catch { say("An edit couldn't be saved: \(error.localizedDescription)"); return }
        item.isEdited = !a.isUntouched
        thumbJobs.removeAll { $0 === item }
        thumbJobs.append(item)
        guard thumbJobTask == nil else { return }
        thumbJobTask = Task {
            while !thumbJobs.isEmpty {
                let item = thumbJobs.removeFirst(), url = item.url
                guard let key = item.key else { continue }
                let a = Storage.loadEdits(key) ?? Adjustments()
                let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let p = try? Photo(url: url, quick: true) else { return nil }
                    return Engine.shared.thumbnail(p, a, longSide: 260, text: true)
                }.value
                if let cg { if a.isUntouched { setThumb(cg, item) } else { store(cg, for: item, key) } }
            }
            thumbJobTask = nil
        }
    }

    // MARK: Masks

    /// Whether dragging on the photo paints.
    var paints: Bool { tool == .retouch || tool == .heal || tool == .masks && maskIndex != nil && !shapes }
    /// Whether dragging on the photo places a gradient.
    var shapes: Bool { tool == .masks && !paintsShape && maskIndex.map { adj.masks[$0].kind.isGradient } == true }
    var maskIndex: Int? { adj.masks.firstIndex { $0.id == selectedMask } }

    func addMask(_ kind: Mask.Kind, blur: Double = 0) {
        guard let photo, findingMask == nil else { return }
        var m = Mask(kind)
        m.blur = blur
        paintsShape = false
        guard kind != .brush, !kind.isGradient else { newUndoStep(); adj.masks.append(m); selectedMask = m.id; maskErases = false; showMaskArea = true; return }
        findingMask = kind
        Task {
            let found = await Task.detached(priority: .userInitiated) { photo.finds(m) }.value
            findingMask = nil
            guard self.photo === photo else { return }
            guard found else {
                say(kind == .sky ? "No sky found in this photo. You can paint the area with Brush." : "No \(kind == .face ? "face" : "people") found in this photo. You can paint the area with Brush.")
                return
            }
            newUndoStep()
            adj.masks.append(m)
            selectedMask = m.id
            maskErases = false
            showMaskArea = blur == 0            // a blurred background can be seen without red
            refreshFaces()
        }
    }
    func removeMask(_ id: UUID) { newUndoStep(); adj.masks.removeAll { $0.id == id }; if selectedMask == id { selectedMask = nil } }
    func suggestMask() {
        guard let photo, let i = maskIndex else { return }
        let m = adj.masks[i]
        Task {
            let r = await Task.detached(priority: .userInitiated) { photo.suggestion(for: m) }.value
            guard let k = adj.masks.firstIndex(where: { $0.id == m.id }) else { return }
            newUndoStep()
            showMaskArea = false
            adj.masks[k] = r
            if m.kind == .sky, !r.changes { say("Most of this sky is burnt out to pure white, so there is little in it to bring back. Auto left it as it is.") }
        }
    }
    /// Called while drawing, when a mask in this photo hasn't been worked out yet.
    func needMasks() {
        // Not for a photo that is about to leave the screen.
        guard let photo, !preparingMasks, photo.url == currentID else { return }
        preparingMasks = true
        let a = adj
        filling = !photo.hasRemoved(a.retouch)
        cleaning = a.reducesNoise && !photo.knowsNoise
        Task {
            let faces = await Task.detached(priority: .userInitiated) { photo.prepare(a, noise: true); return a.retouch.faces ? photo.facesToSmooth() : nil }.value
            preparingMasks = false
            // If another photo is open by now, its memory isn't needed any more.
            if self.photo === photo { prepared(a, photo, faces) } else { Task.detached(priority: .utility) { photo.releaseFull(); photo.releaseScene() } }
            redraw()
        }
    }
    private func refreshFaces() {
        guard let photo, let i = maskIndex, adj.masks[i].kind == .face, facePictures.isEmpty else { return }
        Task {
            let pictures = await Task.detached(priority: .userInitiated) { () -> [CGImage] in
                guard let faces = photo.scene()?.faces, faces.count > 1, let whole = Engine.shared.thumbnail(photo, Adjustments(), longSide: 1600, text: false) else { return [] }
                return faces.compactMap { f in
                    let b = f.box.insetBy(dx: -f.box.width * 0.2, dy: -f.box.height * 0.2)
                    return whole.cropping(to: CGRect(x: b.minX * Double(whole.width), y: b.minY * Double(whole.height), width: b.width * Double(whole.width), height: b.height * Double(whole.height)).integral)
                }
            }.value
            if self.photo === photo { facePictures = pictures }
        }
    }
    func toggleFace(_ n: Int) {
        guard let i = maskIndex, !facePictures.isEmpty else { return }
        var f = adj.masks[i].faces ?? Set(facePictures.indices)
        if f.contains(n) { if f.count > 1 { f.remove(n) } } else { f.insert(n) }
        newUndoStep()
        adj.masks[i].faces = f.count == facePictures.count ? nil : f
        showMaskArea = true
    }

    // MARK: Retouching

    /// Smooths the skin of every face, in all selected photos.
    func smoothFaces(_ on: Bool) {
        guard let photo, !findingFaces, on != adj.retouch.faces else { return }
        func set() {
            let before = adj
            newUndoStep()
            adj.retouch.faces = on
            let r = adj.retouch
            spread(from: before) { $0.retouch = $0.retouch.takingFaces(from: r) }
        }
        guard on else { set(); return }
        findingFaces = true
        Task {
            let n = await Task.detached(priority: .userInitiated) { photo.facesToSmooth() }.value
            findingFaces = false
            guard self.photo === photo else { return }
            facesFound = n
            guard n > 0 || spreads else { say("No face found in this photo. You can paint over skin with the Smooth brush."); return }
            set()
        }
    }
    /// One of the three skin sliders. While faces are smoothed, the other selected photos follow.
    func setSkin(_ path: WritableKeyPath<Retouch, Double>, _ v: Double) {
        guard adj.retouch[keyPath: path] != v else { return }
        adj.retouch[keyPath: path] = v
        guard adj.retouch.faces else { return }
        let r = adj.retouch
        spreadSoon { $0.retouch = $0.retouch.takingFaces(from: r) }
    }

    func onPhoto(_ p: CGPoint) -> CGPoint? {
        guard let photo else { return nil }
        let r = imageRect
        return Engine.photoPoint(CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height), photo.size, displayed.geometry)
    }
    /// Screen points for a length given as a fraction of the photo's longer side.
    func onScreen(_ f: Double) -> CGFloat {
        guard let photo else { return 0 }
        return f * max(photo.size.width, photo.size.height) * imageRect.width / Engine.croppedSize(photo.size, displayed.geometry).width
    }
    func place(of s: Retouch.Spot) -> CGPoint {
        guard let photo else { return .zero }
        let q = Engine.shownPoint(CGPoint(x: Double(s.x), y: Double(s.y)), photo.size, displayed.geometry), r = imageRect
        return CGPoint(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height)
    }
    func brushDown(_ p: CGPoint, erase: Bool) {
        guard photo != nil, let q = onPhoto(p) else { return }
        brushAt = p
        if tool == .masks {
            guard let i = maskIndex else { return }
            newUndoStep()
            painting = true
            showMaskArea = true
            adj.masks[i].strokes.append(.init(points: [Float(q.x), Float(q.y)], radius: Float(brushSize), softness: Float(brushSoftness / 100), erases: erase != maskErases))
            return
        }
        if tool == .heal {
            if erase { bringBack(at: p); return }
            draft = Retouch.Removal(strokes: [.init(points: [Float(q.x), Float(q.y)], radius: Float(healRadius), softness: 0, erases: false)])
            return
        }
        newUndoStep()
        painting = true
        adj.retouch.strokes.append(.init(points: [Float(q.x), Float(q.y)], radius: Float(brushSize), softness: Float(brushSoftness / 100), erases: erase || brush == .erase))
    }
    func brushMove(_ p: CGPoint) {
        brushAt = p
        if draft != nil {
            guard let photo, let q = onPhoto(p), let last = draft?.strokes[0].points.suffix(2), last.count == 2 else { return }
            let a = Array(last), d = hypot((q.x - Double(a[0])) * photo.size.width, (q.y - Double(a[1])) * photo.size.height) / max(photo.size.width, photo.size.height)
            if d > healRadius * 0.12 { draft!.strokes[0].points += [Float(q.x), Float(q.y)] }
            return
        }
        let mask = tool == .masks ? maskIndex : nil
        guard painting, let photo, let q = onPhoto(p), let last = (tool == .masks ? mask.flatMap { adj.masks[$0].strokes.last } : adj.retouch.strokes.last)?.points.suffix(2), last.count == 2 else { return }
        let a = Array(last), long = max(photo.size.width, photo.size.height)
        let d = hypot((q.x - Double(a[0])) * photo.size.width, (q.y - Double(a[1])) * photo.size.height) / long
        guard d > brushSize * 0.12 else { return }
        if let m = mask { adj.masks[m].strokes[adj.masks[m].strokes.count - 1].points += [Float(q.x), Float(q.y)] } else { adj.retouch.strokes[adj.retouch.strokes.count - 1].points += [Float(q.x), Float(q.y)] }
    }
    func brushUp() { if let d = draft { draft = nil; remove(d) }; painting = false; newUndoStep() }
    func resizeBrush(_ k: Double) { if tool == .heal { healSize = min(max(healSize * k, 3), 120) } else { brushSize = min(max(brushSize * k, 0.002), 0.15) } }

    func store(_ cg: CGImage, for item: PhotoItem, _ key: String) {
        setThumb(cg, item)
        Task.detached(priority: .utility) { Storage.writePicture(cg, Storage.thumbFile(key)) }
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(for: .seconds(0.5)); if !Task.isCancelled { flush() } }
    }
    func flush() {
        guard saveTask != nil, let item = current, let key = item.key else { saveTask = nil; return }
        saveTask?.cancel(); saveTask = nil
        do { try Storage.saveEdits(adj, key) }
        catch { say("Your edits couldn't be saved: \(error.localizedDescription)") }
        if let photo, photo.url == item.url {
            let a = adj
            Task {
                let cg = await Task.detached(priority: .utility) { Engine.shared.thumbnail(photo, a, longSide: 260, text: true) }.value
                // Newer edits, or another version, bring their own picture.
                guard let cg, item.id != currentID || a == adj else { return }
                if a.isUntouched { setThumb(cg, item) } else { store(cg, for: item, key) }
            }
        }
    }
    private func saveExportSettings() {
        if let d = try? JSONEncoder().encode(export) { UserDefaults.standard.set(d, forKey: "export") }
    }

    // MARK: Thumbnails and histogram

    /// Shoots have thousands of photos, but only some fit on the screen: the pictures of the others are given back.
    func setThumb(_ cg: CGImage, _ item: PhotoItem) {
        if item.thumb != nil { thumbed.removeAll { $0 === item } }
        item.thumb = NSImage(cgImage: cg, size: .zero)
        thumbed.append(item)
        while thumbed.count > 600, let i = thumbed.firstIndex(where: { !$0.visible.isOn }) { let old = thumbed.remove(at: i); old.thumb = nil; old.requested = false }
    }
    func cellAppeared(_ item: PhotoItem) {
        item.visible.isOn = true
        guard item.thumb == nil, !item.requested else { return }
        item.requested = true
        let url = item.url, known = item.key, flag = item.visible, catalog = catalog
        thumbQueue.addOperation {
            // Scrolled past before its turn came.
            guard flag.isOn else { Task { @MainActor in item.requested = false; if flag.isOn { self.cellAppeared(item) } }; return }
            let key = known ?? Photo.fingerprint(url)
            if known == nil, let key { catalog.remember([url: key]) }
            let edited = key.map { FileManager.default.fileExists(atPath: Storage.editFile($0).path) } ?? false
            var image: CGImage?
            if edited, let key {
                if Storage.date(Storage.thumbFile(key)) >= Storage.date(Storage.editFile(key)) { image = Storage.readPicture(Storage.thumbFile(key)) }
                // Photery was closed before the picture could follow the edits.
                if image == nil, let a = Storage.loadEdits(key), let p = try? Photo(url: url, quick: true), let cg = Engine.shared.thumbnail(p, a, longSide: 260, text: true) { image = cg; Storage.writePicture(cg, Storage.thumbFile(key)) }
            }
            if image == nil, let key { image = Storage.readPicture(Storage.previewFile(key)) }
            if image == nil, let p = Photo.preview(url) { image = p; if let key { Storage.writePicture(p, Storage.previewFile(key)) } }
            let result = image
            Task { @MainActor in
                if item.key == nil { item.key = key }
                if item.thumb == nil, let result { self.setThumb(result, item) }
                if item.id != self.currentID { item.isEdited = edited }
            }
        }
    }
    func cellDisappeared(_ item: PhotoItem) { item.visible.isOn = false }

    func refreshAfterVersion() { refreshStats(delay: 0) }
    /// Whether the areas of the masks and the sky are known. Finding them takes a second or two, and must happen only once, and
    /// only for the photo on screen: a photo that is just passed by isn't worth it. `prepared` comes back here afterwards.
    private func hasMasks(_ photo: Photo, _ a: Adjustments) -> Bool { var m = Adjustments(); m.masks = a.masks; m.sky = a.sky; return photo.isPrepared(m) }

    func refreshStats(delay: Double) {
        guard statsTask == nil, !picking, let photo else { return }       // at most one running; it reads the newest values
        statsTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            let a = adj, space = export.space
            guard hasMasks(photo, a) else { statsTask = nil; return }
            let h = await Task.detached(priority: .userInitiated) { () -> [[Float]] in
                guard let (px, w, h) = try? Engine.shared.pixels(photo, a, longSide: 400, space: space, text: false) else { return [] }
                var bins = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 3)
                for k in 0..<(w * h) { for c in 0..<3 { bins[c][Int(px[k * 4 + c])] += 1 } }
                // Ignore the end bins when scaling, or a white sky would flatten everything else.
                let top = max(1, bins.map { $0[2..<254].max() ?? 1 }.max() ?? 1)
                return bins.map { $0.map { min(1, ($0 / top).squareRoot()) } }
            }.value
            histogram = h
            statsTask = nil
            if a != adj { refreshStats(delay: 0.03) }
        }
    }

    /// The photo or its edits changed: the small pictures of all looks are out of date.
    func refreshLookThumbs(delay: Double) { lookWatch.outdate(); drawLookThumbs(delay: delay) }
    /// Draws those that can be seen and aren't up to date.
    private func drawLookThumbs(delay: Double) {
        thumbsTask?.cancel(); thumbsTask = nil
        guard !picking, let photo else { return }
        thumbsTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            var base = adj
            guard hasMasks(photo, base) else {
                // They come once the masks are there. Until then, better none than those of the photo before.
                if lookThumbsOf != photo.url { lookThumbs = [:] }
                thumbsTask = nil; return
            }
            base.texts = []; base.grain = 0; base.sharpenAmount = 0; base.noiseColor = 0; base.noiseLuminance = 0; base.retouch = Retouch()
            lookThumbsOf = photo.url
            while let id = lookWatch.next {
                var a = base
                if let p = library.presets.first(where: { $0.look == id }) { a = base.copyingStyle(from: p.style); a.masks = []; a.retouch = Retouch(); a.grain = 0; a.sharpenAmount = 0; a.noiseLuminance = 0; a.noiseColor = 0 } else { a.look = LookSelection(id: id) }
                let look = a
                let cg = await Task.detached(priority: .utility) { Engine.shared.thumbnail(photo, look, longSide: 240, text: false) }.value
                if Task.isCancelled { return }
                lookThumbs[id] = cg; lookWatch.drew(id)
            }
            // The others still show the photo before this one, or an earlier edit. They are drawn when they come into view.
            if lookThumbs.keys.contains(where: { !lookWatch.fresh.contains($0) }) { lookThumbs = lookThumbs.filter { lookWatch.fresh.contains($0.key) } }
            thumbsTask = nil
        }
    }
    func lookAppeared(_ id: String) {
        lookWatch.appeared(id)
        if !lookWatch.fresh.contains(id), thumbsTask == nil { drawLookThumbs(delay: 0.02) }
    }
    func lookDisappeared(_ id: String) { lookWatch.disappeared(id) }

    // MARK: Looks

    /// Takes any mix of LUTs, Lightroom presets, archives and folders.
    func importLooks(_ urls: [URL]) {
        let cubes: Set<String> = ["cube", "3dl"], presets = Set(LightroomReader.extensions), pictures: Set<String> = ["png", "tif", "tiff"]
        Task {
            var luts: [URL] = [], lr: [URL] = []
            for u in urls {
                let e = u.pathExtension.lowercased()
                if cubes.contains(e) || pictures.contains(e) { luts.append(u) } else if presets.contains(e) { lr.append(u) }
                else if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let inside = await Task.detached { (FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map { $0.pathExtension.lowercased() } }.value
                    if inside.contains(where: cubes.contains) { luts.append(u) }
                    if inside.contains(where: presets.contains) { lr.append(u) }
                    if !inside.contains(where: { cubes.contains($0) || presets.contains($0) }) { say("There are no LUTs or presets in that folder.") }
                }
            }
            var notes: [String] = [], problems: [String] = []
            if !luts.isEmpty {
                let r = await library.importLUTs(luts)
                if !r.added.isEmpty { notes.append(r.added.count == 1 ? "Imported “\(r.added[0].name)”." : "Imported \(r.added.count) LUTs."); showMine(open: "Imported LUTs") }
                problems += r.problems
            }
            if !lr.isEmpty {
                importProgress = (0, 1)
                let files = lr
                let r = await Task.detached(priority: .userInitiated) {
                    LightroomReader.read(files) { n, total in Task { @MainActor in self.importProgress = n < total ? (n, total) : nil } }
                }.value
                importProgress = nil
                library.add(r.presets)
                let matched = r.presets.filter { $0.correction != nil }.count
                if !r.presets.isEmpty {
                    for g in Set(r.presets.map(\.group)) { showMine(open: g) }
                    notes.append(r.presets.count == 1 ? "Imported “\(r.presets[0].name)”." : "Imported \(r.presets.count) Lightroom presets.")
                    if matched > 0 { notes.append(matched == r.presets.count ? "Matched to Lightroom's own rendering." : "\(matched) are matched to Lightroom's own rendering.") }
                }
                problems += r.problems
            }
            refreshLookThumbs(delay: 0)
            if !notes.isEmpty { say(notes.joined(separator: " ")) }
            if !problems.isEmpty {
                let a = NSAlert()
                a.messageText = problems.count == 1 ? "One file couldn't be imported" : "\(problems.count) files couldn't be imported"
                a.informativeText = problems.prefix(8).joined(separator: "\n")
                a.runModal()
            }
        }
    }
    func chooseLooks() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true
        p.allowedContentTypes = (LUT3D.fileExtensions + LightroomReader.extensions).compactMap { .init(filenameExtension: $0) }
        p.message = "Choose Lightroom presets (.xmp, .lrtemplate, .dng), LUTs (.cube, .3dl), a .zip pack or a whole folder"
        p.prompt = "Import"
        if p.runModal() == .OK { importLooks(p.urls) }
    }
    /// Builds a look from any picture and applies it.
    func chooseMatch() {
        guard photo != nil else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.message = "Choose a picture whose colours you like, such as a saved post or a screenshot"
        p.prompt = "Match"
        if p.runModal() == .OK, let u = p.url { match(u) }
    }
    func match(_ url: URL) {
        guard let photo else { return }
        let a = adj
        Task {
            do {
                let lut = try await Task.detached(priority: .userInitiated) { try LookMatcher.match(photo, a, to: url) }.value
                let item = try library.addMatched(lut, name: "Like \(url.deletingPathExtension().lastPathComponent)")
                chooseLook(LookSelection(id: item.id))
                refreshLookThumbs(delay: 0)
                say("Made “\(item.name)”. You'll find it under Mine."); showMine(open: "Imported LUTs")
            } catch { say(error.localizedDescription) }
        }
    }
    func savePresetAsCube(_ p: LightroomPreset) {
        let s = NSSavePanel()
        s.nameFieldStringValue = "\(p.name).cube"
        s.message = "A LUT holds the colour and contrast. Grain, vignette and sharpening aren't included."
        guard s.runModal() == .OK, let url = s.url else { return }
        do { try engine.cube(from: p).writeCube(to: url, title: p.name); say("Saved “\(url.lastPathComponent)”.") } catch { say(error.localizedDescription) }
    }
    func saveLookAsCube(_ look: BuiltInLook) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(look.name).cube"
        p.message = "For Lightroom, Photoshop, DaVinci Resolve, Premiere and other apps"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try look.makeSRGBLUT().writeCube(to: url, title: look.name); say("Saved “\(url.lastPathComponent)”.") }
        catch { say(error.localizedDescription) }
    }

    func saveRecipeAsCube(_ r: FujiRecipe) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(r.name).cube"
        p.message = "A LUT holds the colour and contrast. Grain, clarity and sharpness aren't included."
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try r.makeSRGBLUT().writeCube(to: url, title: r.name); say("Saved “\(url.lastPathComponent)”.") } catch { say(error.localizedDescription) }
    }

    // MARK: Canvas layout, shared by the renderer and the on-screen handles

    /// What the canvas shows right now.
    var displayed: Adjustments {
        var a = adj
        if showBefore { a = Adjustments(); a.geometry = adj.geometry }
        if tool == .crop { a.geometry.crop = CGRect(x: 0, y: 0, width: 1, height: 1); a.texts = [] }
        return a
    }
    var fitZoom: CGFloat {
        guard let photo, canvasSize.width > 1 else { return 1 }
        let s = Engine.croppedSize(photo.size, displayed.geometry)
        let m: CGFloat = tool == .crop ? 36 : 20
        return min((canvasSize.width - m * 2) / s.width, (canvasSize.height - m * 2) / s.height) * backing
    }
    /// The photo's frame on the canvas in points, top-left origin.
    var imageRect: CGRect {
        guard let photo else { return .zero }
        let s = Engine.croppedSize(photo.size, displayed.geometry)
        let fitted = tool == .crop || zoom == nil
        let k = (fitted ? fitZoom : zoom!) / backing
        let w = s.width * k, h = s.height * k
        func place(_ size: CGFloat, _ room: CGFloat, _ p: CGFloat) -> CGFloat {
            size <= room ? (room - size) / 2 : min(max((room - size) / 2 + p, room - size - 20), 20)
        }
        let p = fitted ? .zero : pan
        return CGRect(x: place(w, canvasSize.width, p.width), y: place(h, canvasSize.height, p.height), width: w, height: h)
    }
    func setZoom(_ z: CGFloat?, around p: CGPoint? = nil) {
        guard tool != .crop, photo != nil else { return }
        guard let z else { zoom = nil; pan = .zero; return }
        let old = imageRect
        let focus = p ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let u = (focus.x - old.minX) / old.width, v = (focus.y - old.minY) / old.height
        let next = min(max(z, min(fitZoom, 1)), 8)
        if next <= fitZoom * 1.001 && z <= fitZoom * 1.001 { zoom = nil; pan = .zero; return }
        zoom = next
        pan = .zero
        let r = imageRect
        pan = CGSize(width: focus.x - u * r.width - (canvasSize.width - r.width) / 2, height: focus.y - v * r.height - (canvasSize.height - r.height) / 2)
    }
    func toggleZoom(at p: CGPoint? = nil) { zoom == nil ? setZoom(max(1, fitZoom * 1.5), around: p) : setZoom(nil) }

    /// Loads the full-size photo when the view needs more detail than the screen-size copy has.
    func needFull() {
        guard let photo, !loadingFull, photo.fullIfLoaded == nil else { return }
        loadingFull = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { _ = try photo.full() } }.value
            loadingFull = false
            // Without its file, as when a memory card was pulled out, the smaller copy stays on screen. The next change tries again.
            if case .failure(let e) = r { say(e.localizedDescription) } else { redraw() }
        }
    }

    // MARK: Exporting

    /// - with: other settings than those of the export window, for handing photos to another program.
    /// - then: gets the finished files. Without it, they are shown in Finder.
    func runExport(to folder: URL, with own: ExportSettings? = nil, then: (([URL]) -> Void)? = nil) {
        flush(); spreadNow()
        var chosen: [(item: PhotoItem, version: Int?)] = []
        for i in items where selected.contains(i.id) {
            if own == nil, exportsVersions, i.versions > 1, let v = i.id == currentID ? versions : i.key.flatMap(Storage.loadVersions) { chosen += v.names.indices.map { (i, $0) } } else { chosen.append((i, nil)) }
        }
        let settings = own ?? export
        exportProgress = (0, chosen.count)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Exporting photos")
        Task {
            defer { ProcessInfo.processInfo.endActivity(activity); exportProgress = nil }
            await writing?.value
            var problems: [String] = [], files: [URL] = []
            for (n, (item, version)) in chosen.enumerated() {
                if closing { return }
                let url = item.url, now = item.id == currentID && (version == nil || version == versions.active) ? adj : nil, cached = photo?.url == url ? photo : nil
                let r = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                    Result {
                        let p = try cached ?? Photo(url: url)
                        let key = Photo.fingerprint(url), all = version == nil ? nil : key.flatMap(Storage.loadVersions)
                        // The active version's edits are in the photo's own file.
                        let saved = if let n = version, let all, n != all.active { all.edits.indices.contains(n) ? all.edits[n] : nil } else { key.flatMap(Storage.loadEdits) }
                        let a = now ?? saved ?? Adjustments()
                        let name = url.deletingPathExtension().lastPathComponent + (version.flatMap { n in all.flatMap { $0.names.indices.contains(n) ? $0.names[n] : nil } }.map { " " + $0.replacingOccurrences(of: "/", with: "-") } ?? "")
                        let out = AppModel.freeName(name, settings.format.fileExtension, in: folder)
                        try Exporter().export(p, a, settings, to: out)
                        return out
                    }
                }.value
                switch r {
                case .success(let u): files.append(u)
                case .failure(let e): problems.append("\(url.lastPathComponent): \(e.localizedDescription)")
                }
                exportProgress = (n + 1, chosen.count)
            }
            exportProgress = nil
            tidyLater()
            if let then { then(files) } else if let last = files.last { NSWorkspace.shared.activateFileViewerSelecting([last]) }
            if problems.isEmpty { if then == nil { say(chosen.count == 1 ? "Photo exported." : "\(chosen.count) photos exported.") } }
            else {
                let a = NSAlert(); a.messageText = "\(problems.count) of \(chosen.count) photos couldn't be exported"
                a.informativeText = problems.prefix(8).joined(separator: "\n"); a.runModal()
            }
        }
    }
    /// Never replaces an existing file: "name.jpg", then "name-2.jpg", and so on.
    nonisolated static func freeName(_ base: String, _ ext: String, in folder: URL) -> URL {
        var n = 1
        while true {
            let u = folder.appendingPathComponent(n == 1 ? "\(base).\(ext)" : "\(base)-\(n).\(ext)")
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }
}
