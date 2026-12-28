import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How a folder is to be sorted. Every rule can be switched off, and the folders can have any name.
public struct SortPlan: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public var on: Bool, folder: String
        public init(_ on: Bool, _ folder: String) { self.on = on; self.folder = folder }
    }
    public var blurred = Rule(true, "Blurred"), faces = Rule(false, "Face not in focus"), eyes = Rule(false, "Eyes closed")
    public var raw = Rule(true, "RAW"), pictures = Rule(true, "Photos"), videos = Rule(true, "Videos")
    /// 0: only what is blurred beyond doubt, 100: everything that isn't really crisp.
    public var strictness = 50.0
    /// JPEG, PNG and HEIF get a folder each.
    public var splits = false
    /// RAW files and pictures are kept apart among the blurred ones, too.
    public var blurredByType = false
    /// Every folder inside is sorted as well, each in itself.
    public var subfolders = false
    public var copies = false
    public init() {}

    /// Settings from an earlier version still work: what they don't know stays as it is by default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = SortPlan()
        func get<T: Decodable>(_ k: CodingKeys, _ other: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? other }
        blurred = get(.blurred, d.blurred); faces = get(.faces, d.faces); eyes = get(.eyes, d.eyes); raw = get(.raw, d.raw); pictures = get(.pictures, d.pictures); videos = get(.videos, d.videos)
        strictness = get(.strictness, d.strictness); splits = get(.splits, d.splits); blurredByType = get(.blurredByType, d.blurredByType); subfolders = get(.subfolders, d.subfolders); copies = get(.copies, d.copies)
    }

    /// From this width of the sharpest edges on, a photo counts as blurred.
    public var limit: Float { Sharpness.blurred * pow(2, 1 - Float(min(max(strictness, 0), 100)) / 50) }
    /// Whether anybody has to look into the photos, and at the faces.
    public var looks: Bool { blurred.on || looksAtFaces }
    public var looksAtFaces: Bool { faces.on || eyes.on }

    /// Why a photo had better not be among the others. A photo with several faults goes where the first one sends it.
    public enum Fault: String, CaseIterable, Sendable { case blurred, face, eyes }

    /// A name that can be used for a folder. A slash makes a folder in a folder.
    static func clean(_ s: String, or other: String) -> String {
        let parts = s.components(separatedBy: CharacterSet(charactersIn: "/\\")).map { p -> String in
            var n = p.replacingOccurrences(of: ":", with: "-").components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
            while n.hasPrefix(".") { n.removeFirst() }
            return String(n.prefix(120))
        }.filter { !$0.isEmpty }
        return parts.isEmpty ? other : parts.joined(separator: "/")
    }

    /// The folder for a file, inside of the one that is sorted. Nil: it stays where it is.
    /// `judged`: what somebody decided by hand. True is blurred, false is good, whatever was found out about it.
    public func folder(for i: SortItem, _ look: SortLook?, judged: Bool? = nil) -> String? { Places(self).folder(for: i, look, judged: judged) }

    /// Knows for thousands of files at once where they go.
    public struct Places: Sendable {
        let plan: SortPlan
        public let limit: Float
        public let blurred: String, faces: String, eyes: String, raw: String, pictures: String, videos: String
        public init(_ p: SortPlan) {
            let d = SortPlan()
            func name(_ k: KeyPath<SortPlan, Rule>) -> String { SortPlan.clean(p[keyPath: k].folder, or: d[keyPath: k].folder) }
            plan = p; limit = p.limit
            blurred = name(\.blurred); faces = name(\.faces); eyes = name(\.eyes); raw = name(\.raw); pictures = name(\.pictures); videos = name(\.videos)
        }
        public func fault(of i: SortItem, _ look: SortLook?, judged: Bool? = nil) -> Fault? {
            if case .video = i.kind { return nil }
            if let judged { return judged && plan.blurred.on ? .blurred : nil }
            if plan.blurred.on, look?.isBlurred(limit) ?? false { return .blurred }
            if plan.faces.on, look?.faceIsSoft ?? false { return .face }
            if plan.eyes.on, look?.blinks ?? false { return .eyes }
            return nil
        }
        public func folder(_ f: Fault) -> String { switch f { case .blurred: blurred; case .face: faces; case .eyes: eyes } }
        public func folder(for i: SortItem, _ look: SortLook?, judged: Bool? = nil) -> String? {
            let type: String?, apart: String
            switch i.kind {
            case .video: return plan.videos.on ? videos : nil
            case .raw: type = plan.raw.on ? raw : nil; apart = raw
            case .picture(let n): apart = plan.splits ? n : pictures; type = plan.pictures.on ? apart : nil
            }
            guard let f = fault(of: i, look, judged: judged) else { return type }
            return f == .blurred && plan.blurredByType ? blurred + "/" + apart : folder(f)
        }
    }
    /// The folders this plan can make, by the first part of their names. They aren't sorted again.
    public var names: Set<String> {
        let d = SortPlan()
        var n: [String] = []
        for (r, o) in [(blurred, d.blurred), (faces, d.faces), (eyes, d.eyes), (raw, d.raw), (pictures, d.pictures), (videos, d.videos)] where r.on { n.append(Self.clean(r.folder, or: o.folder)) }
        if splits { n += ["JPEG", "PNG", "HEIF", "TIFF"] }
        return Set(n.map { String($0.prefix { $0 != "/" }).lowercased() })
    }
}

/// What was found out about a photo.
public struct SortLook: Codable, Equatable, Sendable {
    /// How wide its sharpest edges are. Nil if it has none at all, like a photo of the lens cap.
    public var width: Float?
    /// Where the finest detail is, as fractions from the top left.
    public var spot: CGPoint
    /// Faces are there, and none of them is in focus, although something else may be.
    public var faceIsSoft = false
    /// Somebody's eyes are shut.
    public var blinks = false
    /// The face that this is about, as fractions from the top left.
    public var face: CGRect?
    public init(width: Float?, spot: CGPoint, faceIsSoft: Bool = false, blinks: Bool = false, face: CGRect? = nil) { self.width = width; self.spot = spot; self.faceIsSoft = faceIsSoft; self.blinks = blinks; self.face = face }
    public init(_ c: ShotCheck) {
        let face = c.faces.first(where: \.blinks) ?? c.faces.max { $0.box.width < $1.box.width }
        self.init(width: c.width, spot: c.spot ?? CGPoint(x: 0.5, y: 0.5), faceIsSoft: c.facesAreSoft, blinks: c.blinking > 0, face: face?.box)
    }
    public func isBlurred(_ limit: Float) -> Bool { (width ?? 99) >= limit }
}

/// A photo or a video, with the small files that belong to it.
public struct SortItem: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case raw, picture(String), video }
    public let id: Int, url: URL, kind: Kind
    /// Edits of other programs, the film of a Live Photo, the data sheet of a video. They go wherever it goes.
    public let others: [URL]
    /// The same number for the RAW file and the JPEG of one shot.
    public let shot: Int
    public let size: Int64
    /// The folder it lies in, which is the one its new folder is made in.
    public var home: URL { url.deletingLastPathComponent() }
}

public enum FolderSort {
    static let videos: Set<String> = ["mp4", "mov", "m4v", "mts", "m2ts", "avi", "mxf", "mkv", "3gp", "3g2", "webm", "wmv", "mpg", "mpeg", "insv", "braw", "crm", "360"]
    /// Files that say something about another one with the same name, and what they belong to first of all.
    private enum Friend { case photo, picture, video }
    private static let friends: [String: Friend] = ["xmp": .photo, "dop": .photo, "pp3": .photo, "on1": .photo, "nksc": .photo, "aae": .picture, "wav": .picture, "thm": .video, "lrv": .video, "srt": .video, "xml": .video]

    static func kind(_ u: URL) -> SortItem.Kind? {
        let e = u.pathExtension.lowercased()
        if videos.contains(e) { return .video }
        if Photo.rawExtensions.contains(e) { return .raw }
        guard Photo.isPhoto(u) else { return nil }
        switch e {
        case "jpg", "jpeg", "jpe", "jfif": return .picture("JPEG")
        case "heic", "heif", "hif", "heics": return .picture("HEIF")
        case "tif", "tiff": return .picture("TIFF")
        default: return .picture(e.uppercased())
        }
    }

    /// Why a folder had better not be sorted. Not for the main thread: macOS may ask here whether Photery is allowed to see the folder, and waits for the answer.
    public static func problem(_ folder: URL) -> String? {
        let p = folder.standardizedFileURL.path
        if (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true || p.range(of: #"\.(photoslibrary|lrdata|lrlibrary|app|migratedphotolibrary)(/|$)"#, options: .regularExpression) != nil { return "This belongs to another app, which would lose its photos. Choose an ordinary folder." }
        if p == "/" || p == NSHomeDirectory() || p.hasPrefix("/System") || p.hasPrefix("/Library") || p == "/Applications" || p.hasPrefix(NSHomeDirectory() + "/Library") { return "This folder is needed by the Mac. Choose a folder with photos." }
        if !FileManager.default.fileExists(atPath: p) { return "This folder isn't there any more." }
        // Only trying to read it makes macOS ask.
        if (try? FileManager.default.contentsOfDirectory(atPath: p)) == nil { return "Photery may not look into this folder. Allow it in System Settings → Privacy & Security → Files and Folders." }
        if !FileManager.default.isWritableFile(atPath: p) { return "Photery can't change this folder. The disk may be locked, like a memory card with its switch on “Lock”. You can still copy the photos to your Mac and sort them there." }
        return nil
    }

    /// Everything in a folder that can be sorted, how many other files there are, which stay, and the folders that were left out.
    /// `skipping`: folders with these names look as if they had been made by sorting.
    public static func scan(_ folder: URL, subfolders: Bool = false, skipping: Set<String> = []) -> (items: [SortItem], rest: Int, skipped: [URL]) {
        var items: [SortItem] = [], rest = 0, shot = 0, skipped: [URL] = []
        func look(_ dir: URL) {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey]
            var files: [(url: URL, size: Int64)] = [], inside: [URL] = []
            for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? [] {
                guard let v = try? u.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
                if v.isDirectory == true { if v.isPackage != true { if skipping.contains(u.lastPathComponent.lowercased()) { skipped.append(u.standardizedFileURL) } else { inside.append(u) } } }
                else if v.isRegularFile == true { files.append((u.standardizedFileURL, Int64(v.fileSize ?? 0))) }
            }
            files.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            func stem(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
            // What has a picture of the same name is the film of a Live Photo.
            var stems: [String: [Int]] = [:]
            let found = files.map { ($0, kind($0.url)) }
            for (n, f) in found.enumerated() where f.1 != nil { stems[stem(f.0.url), default: []].append(n) }
            var goes: [Int: [URL]] = [:], taken = Set<Int>()
            for (n, f) in found.enumerated() where f.1 == .video && f.0.url.pathExtension.lowercased() == "mov" {
                if let p = stems[stem(f.0.url)]?.first(where: { if case .picture(let k)? = found[$0].1 { return k == "HEIF" || k == "JPEG" }; return false }) { goes[p, default: []].append(f.0.url); taken.insert(n) }
            }
            for (n, f) in found.enumerated() where f.1 == nil {
                guard let friend = friends[f.0.url.pathExtension.lowercased()] else { continue }
                // DSC1.xmp, DSC1.ARW.xmp, and C0001M01.XML for C0001.MP4.
                let s = stem(f.0.url)
                var list = stems[s] ?? []
                if list.isEmpty { list = found.indices.filter { found[$0].1 != nil && found[$0].0.url.lastPathComponent.lowercased() == s } }
                if list.isEmpty, let r = s.range(of: #"m\d\d$"#, options: .regularExpression) { list = stems[String(s[..<r.lowerBound])] ?? [] }
                func rank(_ i: Int) -> Int {
                    switch (friend, found[i].1!) { case (.photo, .raw), (.picture, .picture), (.video, .video): 0; case (.photo, .picture), (.picture, .raw), (.video, .picture): 1; default: 2 }
                }
                if let b = list.filter({ !taken.contains($0) }).min(by: { rank($0) < rank($1) }) { goes[b, default: []].append(f.0.url); taken.insert(n) }
            }
            var shots: [String: Int] = [:]
            for (n, f) in found.enumerated() where !taken.contains(n) {
                guard let k = f.1 else { rest += 1; continue }
                var number = shot
                if k == .video { shot += 1 } else if let same = shots[stem(f.0.url)] { number = same } else { shots[stem(f.0.url)] = shot; shot += 1 }
                items.append(SortItem(id: items.count, url: f.0.url, kind: k, others: goes[n] ?? [], shot: number, size: f.0.size))
            }
            if subfolders { for u in inside.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) { look(u) } }
        }
        look(folder.standardizedFileURL)
        return (items, rest, skipped.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
    }

    /// What somebody needs to judge a photo themselves: a small copy, the sharpest spot seen closely, and the face with closed or soft eyes, if that was looked for.
    public struct Pictures: Sendable {
        public var whole: CGImage, close: CGImage, face: CGImage?
        /// `side`: the longer side of the small copy, `closeSide`: that of the other two.
        init?(_ large: CGImage, _ look: SortLook, side: Int, closeSide: Int) {
            guard let w = large.shrunk(to: side)?.makeImage(), let c = FolderSort.closeUp(large, look.spot, closeSide) else { return nil }
            whole = w; close = c; face = look.faceIsSoft || look.blinks ? look.face.flatMap { FolderSort.closeUp(large, $0, closeSide) } : nil
        }
    }

    /// Opens a photo and looks how sharp it is.
    /// `faces` looks at the people as well, which takes twice as long. Not for the main thread.
    /// `keeps`: whether its pictures are wanted.
    public static func examine(_ url: URL, faces: Bool, side: Int = 260, keeps: (SortLook) -> Bool = { _ in true }) -> (look: SortLook, pictures: Pictures?, check: ShotCheck?)? {
        if faces {
            guard let r = ShotCheck.examine(url, keepLarge: true), let l = r.large else { return nil }
            let look = SortLook(r.check)
            return (look, keeps(look) ? Pictures(l, look, side: side, closeSide: side) : nil, r.check)
        }
        guard let o = ShotCheck.opened(url) else { return nil }
        let s = Sharpness.look(o.picture, of: o.side), look = SortLook(width: s.width, spot: s.spot)
        return (look, keeps(look) ? Pictures(o.picture, look, side: side, closeSide: side) : nil, nil)
    }
    /// The pictures of a photo that has been looked at before.
    public static func pictures(_ url: URL, _ look: SortLook?, side: Int = 260, closeSide: Int = 260) -> Pictures? {
        ShotCheck.opened(url).flatMap { Pictures($0.picture, look ?? SortLook(width: nil, spot: CGPoint(x: 0.5, y: 0.5)), side: side, closeSide: closeSide) }
    }
    /// A piece around a place, pixel for pixel.
    static func closeUp(_ c: CGImage, _ at: CGPoint, _ side: Int) -> CGImage? {
        let w = min(side, c.width), h = min(side * 2 / 3, c.height)
        let x = min(max(Int(at.x * CGFloat(c.width)) - w / 2, 0), c.width - w), y = min(max(Int(at.y * CGFloat(c.height)) - h / 2, 0), c.height - h)
        return piece(c, CGRect(x: x, y: y, width: w, height: h), w, h)
    }
    /// A face with a little room around it.
    static func closeUp(_ c: CGImage, _ face: CGRect, _ side: Int) -> CGImage? {
        let W = CGFloat(c.width), H = CGFloat(c.height)
        let w = min(max(face.width * W * 1.9, face.height * H * 1.9 * 1.5), W, H * 1.5).rounded(), h = (w / 1.5).rounded()
        guard w >= 8 else { return nil }
        return piece(c, CGRect(x: min(max(face.midX * W - w / 2, 0), W - w).rounded(), y: min(max(face.midY * H - h / 2, 0), H - h).rounded(), width: w, height: h), side, side * 2 / 3)
    }
    private static func piece(_ c: CGImage, _ r: CGRect, _ w: Int, _ h: Int) -> CGImage? {
        // Drawn anew, or the piece would keep the whole photo in memory.
        guard let p = c.cropping(to: r), let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        g.interpolationQuality = .high; g.draw(p, in: CGRect(x: 0, y: 0, width: w, height: h))
        return g.makeImage()
    }
}

/// Moves (or copies) files into their folders. Never replaces anything, and can put everything back.
public final class Sorter: @unchecked Sendable {
    public struct Move: Codable, Equatable, Sendable { public let from: String, to: String }
    /// Written before the first file moves, so that even a sorting that was cut short can be undone.
    public struct Log: Codable, Sendable {
        public var folder: String, date: Date, moves: [Move], made: [String]
    }
    public struct Report: Sendable {
        /// How many photos and videos went into which folder.
        public var folders: [String: Int] = [:]
        public var done = 0, stopped = false
        /// Copies that were there already, from the last time.
        public var kept = 0
        public var failed: [(name: String, why: String)] = []
        /// Where the files are now.
        public var moved: [URL: URL] = [:]
        public init() {}
    }
    private let lock = NSLock()
    private var stopping = false
    private var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
    public init() {}
    public func stop() { lock.lock(); stopping = true; lock.unlock() }

    /// What would have to be moved where. All files of one shot keep the same name, with a number if one of them is taken.
    /// Copies that are there already aren't made again.
    public static func moves(_ list: [(item: SortItem, folder: String)], copies: Bool = false) -> [(item: SortItem, folder: String, moves: [Move])] {
        let fm = FileManager.default
        func isCopy(_ a: String, _ b: String) -> Bool {
            guard copies, let p = try? fm.attributesOfItem(atPath: a), let q = try? fm.attributesOfItem(atPath: b), let d = p[.modificationDate] as? Date, let e = q[.modificationDate] as? Date else { return false }
            return p[.size] as? Int64 == q[.size] as? Int64 && abs(d.timeIntervalSince(e)) < 2.1
        }
        var used = Set<String>(), out: [(SortItem, String, [Move])] = []
        var shots: [Int: [Int]] = [:], order: [Int] = []
        for (n, e) in list.enumerated() { if shots[e.item.shot] == nil { order.append(e.item.shot) }; shots[e.item.shot, default: []].append(n) }
        for s in order {
            let group = shots[s]!.map { list[$0] }
            var number = 1
            while true {
                var plan: [(SortItem, String, [Move])] = [], free = true
                for e in group {
                    let dir = e.item.home.appendingPathComponent(e.folder, isDirectory: true)
                    let stem = e.item.url.deletingPathExtension().lastPathComponent
                    var m: [Move] = []
                    for u in [e.item.url] + e.item.others {
                        // The same number for everything that belongs together: DSC1-2.JPG and DSC1-2.xmp.
                        var name = u.lastPathComponent
                        if number > 1 {
                            if name.lowercased().hasPrefix(stem.lowercased()) { name = stem + "-\(number)" + name.dropFirst(stem.count) } else { name = u.deletingPathExtension().lastPathComponent + "-\(number)." + u.pathExtension }
                        }
                        let to = dir.appendingPathComponent(name).path
                        if to == u.path || isCopy(u.path, to) { continue }
                        if fm.fileExists(atPath: to) || used.contains(to.lowercased()) || m.contains(where: { $0.to.lowercased() == to.lowercased() }) { free = false; break }
                        m.append(Move(from: u.path, to: to))
                    }
                    if !free { break }
                    plan.append((e.item, e.folder, m))
                }
                // Two of one shot may want the same folder; their names differ in the ending.
                let all = plan.flatMap { $0.2.map { $0.to.lowercased() } }
                if free, Set(all).count == all.count { used.formUnion(all); out += plan; break }
                number += 1
            }
        }
        return out.map { (item: $0.0, folder: $0.1, moves: $0.2) }
    }
    /// Says so if there isn't enough room for copies.
    public static func problem(_ list: [(item: SortItem, folder: String)], in root: URL, copies: Bool) -> String? {
        guard copies, let v = try? root.resourceValues(forKeys: [.volumeSupportsFileCloningKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]), v.volumeSupportsFileCloning != true else { return nil }
        let need = list.reduce(Int64(0)) { $0 + $1.item.size }, room = max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
        return room < need + 200_000_000 ? "There isn't enough room for copies: \(CardCopy.size(need)) are needed and \(CardCopy.size(room)) are free. Move the files instead." : nil
    }

    /// `log`: where to write what is needed for putting everything back.
    public func run(_ list: [(item: SortItem, folder: String)], in root: URL, copies: Bool, log: URL?, progress: (Int, Int) -> Void = { _, _ in }) -> Report {
        let fm = FileManager.default, plan = Self.moves(list, copies: copies)
        var r = Report(), made: [String] = [], folders: [String] = []
        // The folders that aren't there yet, the outer ones first.
        for e in plan where !e.moves.isEmpty {
            var at = e.item.home
            for p in e.folder.split(separator: "/") { at = at.appendingPathComponent(String(p), isDirectory: true); if !folders.contains(at.path) { folders.append(at.path) } }
        }
        for f in folders where !fm.fileExists(atPath: f) { made.append(f) }
        if let log, !copies {
            do { try JSONEncoder().encode(Log(folder: root.path, date: Date(), moves: plan.flatMap(\.moves), made: made)).write(to: log, options: .atomic) }
            catch { r.failed.append((root.lastPathComponent, "Nothing was sorted, because Photery couldn't note down how to undo it: " + error.localizedDescription)); return r }
        }
        for (n, e) in plan.enumerated() {
            if isStopping { r.stopped = true; break }
            if copies || n % 20 == 0 { progress(n, plan.count) }
            guard !e.moves.isEmpty else { r.kept += 1; continue }
            var done: [Move] = []
            do {
                try fm.createDirectory(at: e.item.home.appendingPathComponent(e.folder, isDirectory: true), withIntermediateDirectories: true)
                for m in e.moves {
                    let a = URL(fileURLWithPath: m.from), b = URL(fileURLWithPath: m.to)
                    // Both fail if there is a file already, so nothing can be replaced.
                    if copies { try fm.copyItem(at: a, to: b) } else { try fm.moveItem(at: a, to: b) }
                    done.append(m)
                }
                r.done += 1; r.folders[e.folder, default: 0] += 1
                // The photo itself comes first, unless only something that belongs to it was missing.
                if e.moves[0].from == e.item.url.path { r.moved[e.item.url] = URL(fileURLWithPath: e.moves[0].to) }
            } catch {
                // What belongs together stays together.
                for m in done.reversed() { if copies { try? fm.removeItem(atPath: m.to) } else { try? fm.moveItem(atPath: m.to, toPath: m.from) } }
                r.failed.append((e.item.url.lastPathComponent, Self.why(error, e.item.url)))
            }
        }
        progress(plan.count, plan.count)
        return r
    }

    private static func why(_ e: Error, _ u: URL) -> String {
        if !FileManager.default.fileExists(atPath: u.path) { return "It isn't there any more." }
        if (try? u.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) == true { return "It is locked. Choose File → Get Info in Finder and turn off “Locked”." }
        return e.localizedDescription
    }

    /// Where files are now that were moved by sorting, perhaps more than once. `logs`: the oldest first.
    public static func follow(_ paths: [String], through logs: [Log]) -> [String: URL] {
        var now = Dictionary(paths.map { ($0, $0) }) { a, _ in a }
        for l in logs {
            let moves = Dictionary(l.moves.map { ($0.from, $0.to) }) { a, _ in a }
            // Whatever has been put back since then is still where it was.
            for (p, at) in now { if let to = moves[at], !FileManager.default.fileExists(atPath: at) { now[p] = to } }
        }
        return now.filter { $0.key != $0.value && FileManager.default.fileExists(atPath: $0.value) }.mapValues { URL(fileURLWithPath: $0) }
    }

    /// Puts everything back where it was, and takes away the folders that sorting made, if nothing else is in them.
    public static func undo(_ log: Log) -> Report {
        let fm = FileManager.default
        var r = Report()
        for m in log.moves.reversed() where fm.fileExists(atPath: m.to) {
            if fm.fileExists(atPath: m.from) { r.failed.append((URL(fileURLWithPath: m.from).lastPathComponent, "There is another file with this name now.")); continue }
            do {
                try fm.createDirectory(at: URL(fileURLWithPath: m.from).deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(atPath: m.to, toPath: m.from)
                r.done += 1; r.moved[URL(fileURLWithPath: m.to)] = URL(fileURLWithPath: m.from)
            } catch { r.failed.append((URL(fileURLWithPath: m.to).lastPathComponent, error.localizedDescription)) }
        }
        for f in log.made.reversed() {
            guard let inside = try? fm.contentsOfDirectory(atPath: f), inside.allSatisfy({ $0 == ".DS_Store" }) else { continue }
            try? fm.removeItem(atPath: f)
        }
        return r
    }
}
