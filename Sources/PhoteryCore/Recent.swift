import Foundation

/// Photos that were opened before, for the home screen: a whole folder, or some photos in it.
public struct Recent: Codable, Hashable, Identifiable, Sendable {
    public var folder: String
    /// The files if only some of the folder were opened. Nil is the whole folder.
    public var names: [String]?
    public var count: Int
    /// The photo that stands for it.
    public var cover: String
    public var id: String { (names == nil ? "all " : "some ") + folder }
    public var urls: [URL] { let f = URL(fileURLWithPath: folder, isDirectory: true); return names.map { $0.map { f.appendingPathComponent($0) } } ?? [f] }
    public var title: String { guard let n = names else { return URL(fileURLWithPath: folder).lastPathComponent }; return n.count == 1 ? n[0] : "\(n.count.formatted()) photos" }
    public var line: String { names == nil ? "\(count.formatted()) photo\(count == 1 ? "" : "s")" : "in \(URL(fileURLWithPath: folder).lastPathComponent)" }

    static let most = 12, names = 500
    /// `chosen` is what was picked, files or folders, and `found` the photos in it. The newest comes first, and each folder only once.
    public static func adding(_ chosen: [URL], _ found: [URL], to list: [Recent]) -> [Recent] {
        let folders = Set(found.map { $0.deletingLastPathComponent().standardizedFileURL.path }), picked = Set(chosen.map(\.standardizedFileURL.path)), photos = Set(found.map(\.path))
        var new: [Recent] = [], loose: [String: [URL]] = [:], order: [String] = []
        for u in chosen.map(\.standardizedFileURL) where !photos.contains(u.path) {
            // The photos can also lie in folders inside of it.
            let p = u.path, inside = folders.contains(p) ? found.filter { $0.deletingLastPathComponent().path == p } : found.filter { $0.path.hasPrefix(p + "/") }
            if let f = inside.first { new.append(Recent(folder: p, names: nil, count: inside.count, cover: f.path)) }
        }
        for u in found where picked.contains(u.path) { let d = u.deletingLastPathComponent().path; if loose[d] == nil { order.append(d) }; loose[d, default: []].append(u) }
        for d in order { let l = loose[d]!; new.append(Recent(folder: d, names: l.count > names ? nil : l.map(\.lastPathComponent), count: l.count, cover: l[0].path)) }
        var seen = Set<String>()
        return Array((new + list).filter { seen.insert($0.id).inserted }.prefix(most))
    }
    /// After files were moved, as by sorting. Photos that were scattered over several folders can't be opened again as one.
    public func following(_ moved: [URL: URL]) -> Recent {
        var r = self; r.cover = moved[URL(fileURLWithPath: cover).standardizedFileURL]?.path ?? cover
        if names != nil {
            let new = urls.map { moved[$0.standardizedFileURL] ?? $0.standardizedFileURL }, folders = Set(new.map { $0.deletingLastPathComponent().path })
            if folders.count == 1 { r.folder = folders.first!; r.names = new.map(\.lastPathComponent) }
        }
        return r
    }
}

extension Photo {
    /// The photos in a folder. If it only holds other folders, as after it was sorted, those in the folders inside, down to `deep` levels; `leaving` are the names of folders to pass over.
    public static func inside(_ folder: URL, leaving: Set<String> = [], deep: Int = 2) -> [URL] {
        func list(_ u: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: .skipsHiddenFiles)) ?? [])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        let all = list(folder), own = all.filter(isPhoto)
        guard own.isEmpty, deep > 0 else { return own }
        return all.filter { u in
            guard let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
            return v.isDirectory == true && v.isPackage != true && !leaving.contains(u.lastPathComponent.lowercased())
        }.flatMap { inside($0, leaving: leaving, deep: deep - 1) }
    }
}

extension SortPlan {
    /// The folders for what is not good enough. Whoever opens a sorted folder doesn't want to see those photos again.
    public var aside: Set<String> { Set([blurred, faces, eyes].map { $0.folder.lowercased() }) }
}
