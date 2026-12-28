import AppKit
import ImageIO
import PhoteryCore

/// Where Photery keeps its own files. Photos are never copied or changed.
enum Storage {
    static let root: URL = {
        let base = ProcessInfo.processInfo.environment["PHOTERY_DATA"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery")
        return base
    }()
    static func folder(_ name: String) -> URL {
        let u = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func editFile(_ key: String) -> URL { folder("Edits").appendingPathComponent("\(key).json") }
    static func thumbFile(_ key: String) -> URL { folder("Thumbnails").appendingPathComponent("\(key).jpg") }
    /// Small pictures of photos without edits. They can be made again at any time, so they live where macOS may clear them.
    private static let previews: URL = {
        let base = ProcessInfo.processInfo.environment["PHOTERY_DATA"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photery")
        let u = base.appendingPathComponent("Previews")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func previewFile(_ key: String) -> URL { previews.appendingPathComponent("\(key).jpg") }
    static func readPicture(_ file: URL) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
    }
    static func writePicture(_ cg: CGImage, _ file: URL) {
        guard let d = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(d)
    }
    /// The photos that have edits.
    static func edited() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder("Edits").path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
    }
    static let catalog = Catalog(root.appendingPathComponent("Catalog.sqlite"))

    static func date(_ f: URL) -> Date { (try? FileManager.default.attributesOfItem(atPath: f.path)[.modificationDate]) as? Date ?? .distantPast }
    static func loadEdits(_ key: String) -> Adjustments? {
        (try? Data(contentsOf: editFile(key))).flatMap { try? JSONDecoder().decode(Adjustments.self, from: $0) }
    }
    static func saveEdits(_ a: Adjustments, _ key: String) throws {
        if a.isUntouched {
            try? FileManager.default.removeItem(at: editFile(key))
            try? FileManager.default.removeItem(at: thumbFile(key))
        } else {
            try JSONEncoder().encode(a).write(to: editFile(key), options: .atomic)
        }
    }
}

/// Several versions of the edits of one photo, such as one in colour and one in black and white.
/// The active one is in the photo's normal edit file; its place in `edits` is empty.
struct Versions: Codable, Equatable {
    var names = ["Version 1"]
    var edits: [Adjustments?] = [nil]
    var active = 0
}

extension Storage {
    static func versionFile(_ key: String) -> URL { folder("Versions").appendingPathComponent("\(key).json") }
    static func loadVersions(_ key: String) -> Versions? {
        guard let v = (try? Data(contentsOf: versionFile(key))).flatMap({ try? JSONDecoder().decode(Versions.self, from: $0) }), v.names.count == v.edits.count, v.names.indices.contains(v.active) else { return nil }
        return v
    }
    static func saveVersions(_ v: Versions, _ key: String) throws {
        if v.names.count < 2 { try? FileManager.default.removeItem(at: versionFile(key)) } else { try JSONEncoder().encode(v).write(to: versionFile(key), options: .atomic) }
    }
    /// For the photos that have more than one.
    static func versionCounts() -> [String: Int] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder("Versions").path)) ?? []
        return Dictionary(files.filter { $0.hasSuffix(".json") }.compactMap { f in let k = String(f.dropLast(5)); return loadVersions(k).map { (k, $0.names.count) } }) { a, _ in a }
    }
}

/// A Fujifilm recipe the user wrote or pasted.
struct OwnRecipe: Codable, Identifiable, Equatable {
    var id = UUID()
    var recipe: FujiRecipe
}

struct ImportedLUT: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var file: String
    var space: LUTSpace
}

struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var style: Adjustments
    /// How it is called in the list of looks.
    var look: String { "preset:\(id.uuidString)" }
}

/// Imported LUTs and the user's own presets.
@MainActor @Observable
final class Library {
    private(set) var luts: [ImportedLUT] = []
    private(set) var presets: [Preset] = []
    private(set) var lightroom: [LightroomPreset] = []
    private(set) var recipes: [OwnRecipe] = []
    /// Skies from the user's own photos.
    var skies: [OwnSky] = [] { didSet { if skies != oldValue { try? JSONEncoder().encode(skies).write(to: Storage.folder("Skies").appendingPathComponent("library.json"), options: .atomic) } } }
    private var recipeFile: URL { Storage.root.appendingPathComponent("recipes.json") }
    /// The user's own remarks on looks. They show up when pointing at a look, and the search finds them.
    var notes: [String: String] = [:] { didSet { if notes != oldValue { try? FileManager.default.createDirectory(at: Storage.root, withIntermediateDirectories: true); try? JSONEncoder().encode(notes).write(to: noteFile, options: .atomic) } } }
    private var noteFile: URL { Storage.root.appendingPathComponent("look-notes.json") }
    /// Looks with a star, in the user's order.
    var favourites = UserDefaults.standard.stringArray(forKey: "favourites") ?? [] { didSet { UserDefaults.standard.set(favourites, forKey: "favourites") } }
    /// Where looks and whole groups were dragged to. Groups that were never touched aren't in here.
    var order = UserDefaults.standard.dictionary(forKey: "lookOrder") as? [String: [String]] ?? [:] { didSet { UserDefaults.standard.set(order, forKey: "lookOrder") } }
    /// Built-in looks that the user doesn't want to see.
    var hidden = UserDefaults.standard.stringArray(forKey: "hiddenLooks") ?? [] { didSet { UserDefaults.standard.set(hidden, forKey: "hiddenLooks") } }
    var groupOrder = UserDefaults.standard.stringArray(forKey: "lookGroups") ?? [] { didSet { UserDefaults.standard.set(groupOrder, forKey: "lookGroups") } }

    /// Read by the engine from other threads.
    private final class Table: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: (URL, LUTSpace)] = [:]
        func set(_ v: [String: (URL, LUTSpace)]) { lock.lock(); items = v; lock.unlock() }
        func get(_ id: String) -> (URL, LUTSpace)? { lock.lock(); defer { lock.unlock() }; return items[id] }
    }
    private final class PresetTable: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: LightroomPreset] = [:]
        func set(_ v: [LightroomPreset]) { lock.lock(); items = Dictionary(uniqueKeysWithValues: v.map { ($0.id, $0) }); lock.unlock() }
        func get(_ id: String) -> LightroomPreset? { lock.lock(); defer { lock.unlock() }; return items[id] }
    }
    private let table = Table()
    private let presetTable = PresetTable()
    private var lightroomFile: URL { Storage.root.appendingPathComponent("lightroom.json") }
    private var lutIndex: URL { Storage.folder("LUTs").appendingPathComponent("library.json") }
    private var presetFile: URL { Storage.root.appendingPathComponent("presets.json") }

    init() {
        luts = (try? JSONDecoder().decode([ImportedLUT].self, from: Data(contentsOf: lutIndex))) ?? []
        presets = (try? JSONDecoder().decode([Preset].self, from: Data(contentsOf: presetFile))) ?? []
        lightroom = (try? JSONDecoder().decode([LightroomPreset].self, from: Data(contentsOf: lightroomFile))) ?? []
        recipes = (try? JSONDecoder().decode([OwnRecipe].self, from: Data(contentsOf: recipeFile))) ?? []
        // Two groups have had other names until version 1.1. They keep their place, and stay folded or open.
        for (old, new) in [("Fujifilm style", "Camera film"), ("Snapseed film", "Film codes")] {
            let d = UserDefaults.standard
            if let o = d.object(forKey: "looks.\(old)"), d.object(forKey: "looks.\(new)") == nil { d.set(o, forKey: "looks.\(new)") }
            groupOrder = groupOrder.map { $0 == old ? new : $0 }
            if let l = order.removeValue(forKey: old) { order[new] = l }
        }
        notes = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: noteFile))) ?? [:]
        skies = (try? JSONDecoder().decode([OwnSky].self, from: Data(contentsOf: Storage.folder("Skies").appendingPathComponent("library.json")))) ?? []
        Engine.shared.skyProvider = { id in let f = Storage.skyFile(id); return FileManager.default.fileExists(atPath: f.path) ? f : nil }
        presetTable.set(lightroom)
        let builtIn = Engine.shared.lutProvider, table = table, lr = presetTable
        Engine.shared.presetProvider = { lr.get($0) }
        Engine.shared.lutProvider = { id in
            if let (url, space) = table.get(id) { return (try? LUT3D(contentsOf: url)).map { ($0, space) } }
            return builtIn(id)
        }
        publish()
    }

    private func publish() {
        table.set(Dictionary(uniqueKeysWithValues: luts.map { ($0.id, (Storage.folder("LUTs").appendingPathComponent($0.file), $0.space)) }))
    }
    private func save() {
        publish()
        try? JSONEncoder().encode(luts).write(to: lutIndex, options: .atomic)
    }

    /// Copies LUT files into the library. Returns the new LUTs and a message for each file that couldn't be used.
    func importLUTs(_ urls: [URL]) async -> (added: [ImportedLUT], problems: [String]) {
        var files: [URL] = []
        for u in urls {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder), isFolder.boolValue {
                let all = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
                files += all.filter { ["cube", "3dl"].contains($0.pathExtension.lowercased()) }
            } else { files.append(u) }
        }
        var added: [ImportedLUT] = [], problems: [String] = []
        if files.isEmpty { problems.append("There are no .cube or .3dl files in that folder.") }
        let folder = Storage.folder("LUTs")
        for f in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let result = await Task.detached { Result { try LUT3D(contentsOf: f) } }.value
            switch result {
            case .failure(let e): problems.append("\(f.lastPathComponent): \(e.localizedDescription)")
            case .success:
                let id = "lut-\(UUID().uuidString)"
                let file = "\(id).\(f.pathExtension.lowercased())"
                do {
                    try FileManager.default.copyItem(at: f, to: folder.appendingPathComponent(file))
                    let lower = f.lastPathComponent.lowercased()
                    let guess: LUTSpace = lower.contains("slog3") || lower.contains("s-log3") || lower.contains("s_log3") ? .slog3 : .srgb
                    added.append(ImportedLUT(id: id, name: f.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " "), file: file, space: guess))
                } catch { problems.append("\(f.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        luts += added
        save()
        return (added, problems)
    }

    func update(_ lut: ImportedLUT) {
        guard let i = luts.firstIndex(where: { $0.id == lut.id }) else { return }
        luts[i] = lut
        save()
        Engine.shared.forgetLUT(lut.id)
    }
    func remove(_ lut: ImportedLUT) {
        luts.removeAll { $0.id == lut.id }
        // To the Trash, so a mistake can be undone in Finder.
        try? FileManager.default.trashItem(at: Storage.folder("LUTs").appendingPathComponent(lut.file), resultingItemURL: nil)
        save()
        Engine.shared.forgetLUT(lut.id)
    }

    var allRecipes: [FujiRecipe] { recipes.map(\.recipe) + FujiRecipe.readyMade }
    /// Adds a recipe, or changes the one with this id.
    func save(_ r: FujiRecipe, id: UUID?) {
        if let id, let i = recipes.firstIndex(where: { $0.id == id }) { recipes[i].recipe = r } else { recipes.append(OwnRecipe(recipe: r)) }
        saveRecipes()
    }
    func remove(_ r: OwnRecipe) { recipes.removeAll { $0.id == r.id }; saveRecipes() }
    private func saveRecipes() {
        try? FileManager.default.createDirectory(at: Storage.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(recipes).write(to: recipeFile, options: .atomic)
    }

    func addPreset(_ name: String, _ a: Adjustments) {
        presets.append(Preset(name: name, style: Adjustments().copyingStyle(from: a)))
        savePresets()
    }
    func removePreset(_ p: Preset) { presets.removeAll { $0.id == p.id }; favourites.removeAll { $0 == p.look }; savePresets() }
    func renamePreset(_ p: Preset, _ name: String) { if let i = presets.firstIndex(where: { $0.id == p.id }) { presets[i].name = name; savePresets() } }
    private func savePresets() {
        try? FileManager.default.createDirectory(at: Storage.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(presets).write(to: presetFile, options: .atomic)
    }

    /// The names of the packs, in alphabetical order.
    var lightroomGroups: [String] { Array(Set(lightroom.map(\.group))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Adds presets, replacing ones with the same name and pack so that importing twice doesn't double them.
    func add(_ new: [LightroomPreset]) {
        for p in new {
            if let i = lightroom.firstIndex(where: { $0.name == p.name && $0.group == p.group }) {
                var q = p; q.id = lightroom[i].id; lightroom[i] = q; Engine.shared.forgetLUT(q.id)
            } else { lightroom.append(p) }
        }
        saveLightroom()
    }
    func remove(_ ids: Set<String>) { lightroom.removeAll { ids.contains($0.id) }; favourites.removeAll(where: ids.contains); saveLightroom() }
    func rename(_ id: String, _ name: String) { if let i = lightroom.firstIndex(where: { $0.id == id }) { lightroom[i].name = name; saveLightroom() } }
    private func saveLightroom() {
        presetTable.set(lightroom)
        try? FileManager.default.createDirectory(at: Storage.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(lightroom).write(to: lightroomFile, options: .atomic)
    }
    func addMatched(_ lut: LUT3D, name: String) throws -> ImportedLUT {
        let id = "lut-\(UUID().uuidString)", item = ImportedLUT(id: id, name: name, file: "\(id).cube", space: .srgb)
        try lut.writeCube(to: Storage.folder("LUTs").appendingPathComponent(item.file), title: name)
        luts.append(item)
        save()
        return item
    }

    func name(for look: LookSelection) -> String {
        let id = look.id
        if id.hasPrefix(FujiRecipe.prefix) { return (allRecipes.first { $0.selection.isSame(as: look) } ?? allRecipes.first { $0.id == id })?.name ?? FujiRecipe(id: id).map { $0.film.name + " recipe" } ?? "Recipe" }
        return lightroom.first { $0.id == id }?.name ?? BuiltInLook.all.first { $0.id == id }?.name ?? luts.first { $0.id == id }?.name ?? "Missing LUT"
    }
}
