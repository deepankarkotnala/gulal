import CryptoKit
import Foundation

/// A photo, a video or a file that belongs to one, on a memory card.
public struct CardFile: Equatable, Sendable {
    public let url: URL, size: Int64, date: Date, isPhoto: Bool
}

/// Finds memory cards and what is on them. Nothing on a card is ever changed.
public enum MemoryCard {
    /// Everything that is plugged in and has a folder for photos.
    public static func mounted() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []).filter { $0.path != "/" && dcim($0) != nil }
    }
    public static func name(_ card: URL) -> String {
        guard let v = try? card.resourceValues(forKeys: [.volumeNameKey, .volumeURLKey]), v.volume?.standardizedFileURL.path == card.standardizedFileURL.path, let n = v.volumeName else { return card.lastPathComponent }
        return n
    }
    private static func dcim(_ card: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: card, includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.uppercased() == "DCIM" }
    }
    static let videos: Set<String> = ["mp4", "mov", "mts", "m2ts", "avi", "mxf", "xml"]

    /// Photos from the folder of the camera, and videos from anywhere on the card. Small preview files are left out.
    public static func files(on card: URL) -> [CardFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], photos = dcim(card)?.standardizedFileURL.path ?? card.standardizedFileURL.path
        guard let all = FileManager.default.enumerator(at: card, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [CardFile] = []
        for case let u as URL in all {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let size = v.fileSize, size > 0 else { continue }
            let ext = u.pathExtension.lowercased(), folder = u.deletingLastPathComponent().lastPathComponent.uppercased(), inside = u.standardizedFileURL.path.hasPrefix(photos)
            let photo = inside && (Photo.isPhoto(u) || ext == "xmp"), video = videos.contains(ext) && !["SUB", "THMBNL", "GENERAL"].contains(folder)
            guard photo || video else { continue }
            out.append(CardFile(url: u, size: Int64(size), date: v.contentModificationDate ?? Date(), isPhoto: photo))
        }
        return out.sorted { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
    }
}

/// Copies a card, optionally to two places at once, and compares every copy with the original.
public final class CardCopy: @unchecked Sendable {
    public struct Plan: Equatable, Sendable {
        public var folder: URL
        /// A second copy, best on another disk.
        public var second: URL?
        /// Written behind the date of the folder, for example "Neha and Arjun".
        public var event = ""
        public var videos = true
        public init(folder: URL) { self.folder = folder }
    }
    public struct Progress: Equatable, Sendable { public var done = 0, total = 0; public var bytes: Int64 = 0, all: Int64 = 0; public var name = ""
        public init(total: Int = 0, all: Int64 = 0) { self.total = total; self.all = all }
    }
    public struct Report: Sendable {
        /// Where the photos are now, in the first folder. Includes those that had been copied before.
        public var photos: [URL] = [], copied = 0, already = 0, stopped = false
        public var failed: [(name: String, why: String)] = []
    }
    private let lock = NSLock()
    private var stopping = false
    private var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
    public init() {}
    public func stop() { lock.lock(); stopping = true; lock.unlock() }

    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
    /// One folder a day.
    public static func folder(_ f: CardFile, _ p: Plan, in root: URL) -> URL {
        let event = p.event.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return root.appendingPathComponent(day.string(from: f.date) + (event.isEmpty ? "" : " " + event), isDirectory: true)
    }
    /// Says so if a disk is too small.
    public static func problem(_ files: [CardFile], _ p: Plan) -> String? {
        let need = files.reduce(Int64(0)) { $0 + $1.size }
        for (n, root) in [p.folder, p.second].enumerated() {
            guard let root else { continue }
            var at = root
            while !FileManager.default.fileExists(atPath: at.path), at.pathComponents.count > 1 { at.deleteLastPathComponent() }
            guard let free = try? at.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { continue }
            let room = max(free.volumeAvailableCapacityForImportantUsage ?? 0, Int64(free.volumeAvailableCapacity ?? 0))
            if room < need + 500_000_000 { return "There isn't enough room \(n == 0 ? "in the folder" : "for the second copy"): \(size(need)) are needed and \(size(room)) are free." }
        }
        if let s = p.second, s.standardizedFileURL == p.folder.standardizedFileURL { return "The second copy needs a folder of its own." }
        return nil
    }
    public static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// The same file as one that is there already: same length, same beginning, same end.
    private static func same(_ a: URL, _ b: URL, _ size: Int64) -> Bool {
        guard let s = try? FileManager.default.attributesOfItem(atPath: b.path)[.size] as? Int64, s == size, let x = try? FileHandle(forReadingFrom: a), let y = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? x.close(); try? y.close() }
        let part = 512 * 1024
        guard (try? x.read(upToCount: part)) == (try? y.read(upToCount: part)) else { return false }
        if size > Int64(part) { let from = UInt64(size - Int64(part)); try? x.seek(toOffset: from); try? y.seek(toOffset: from); return (try? x.read(upToCount: part)) == (try? y.read(upToCount: part)) }
        return true
    }
    private enum Place { case there(URL), free(URL) }
    /// Never replaces a file: another photo with the same name gets a number.
    private static func place(_ f: CardFile, in folder: URL) -> Place {
        let base = f.url.deletingPathExtension().lastPathComponent, ext = f.url.pathExtension
        var n = 1
        while true {
            let u = folder.appendingPathComponent(n == 1 ? "\(base).\(ext)" : "\(base)-\(n).\(ext)")
            if !FileManager.default.fileExists(atPath: u.path) { return .free(u) }
            if same(f.url, u, f.size) { return .there(u) }
            n += 1
        }
    }

    public func run(_ files: [CardFile], _ plan: Plan, progress: (Progress) -> Void) -> Report {
        let list = files.filter { plan.videos || $0.isPhoto }
        var r = Report(), p = Progress(total: list.count, all: list.reduce(0) { $0 + $1.size })
        for f in list {
            if isStopping { r.stopped = true; break }
            p.name = f.url.lastPathComponent; progress(p)
            let from = p.bytes
            do {
                let new = try copy(f, plan) { p.bytes = from + $0; progress(p) }
                if new.copied { r.copied += 1 } else { r.already += 1 }
                if f.isPhoto, f.url.pathExtension.lowercased() != "xmp" { r.photos.append(new.url) }
                if let why = new.second { r.failed.append((f.url.lastPathComponent, "second copy: " + why)) }
            } catch is CancellationError { r.stopped = true; break } catch { r.failed.append((f.url.lastPathComponent, error.localizedDescription)) }
            p.bytes = from + f.size; p.done += 1; progress(p)
        }
        return r
    }

    /// Reads the card once and writes both copies at the same time. A file only gets its name after it was read back and compared.
    private func copy(_ f: CardFile, _ plan: Plan, _ moved: (Int64) -> Void) throws -> (url: URL, copied: Bool, second: String?) {
        let fm = FileManager.default
        var first: URL?, todo: [(at: URL, part: URL, file: FileHandle, main: Bool)] = [], problem: String?
        for (n, root) in [plan.folder, plan.second].enumerated() {
            guard let root else { continue }
            do {
                let folder = Self.folder(f, plan, in: root)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                switch Self.place(f, in: folder) {
                case .there(let u): if n == 0 { first = u }
                case .free(let u):
                    let part = folder.appendingPathComponent(".\(u.lastPathComponent).part")
                    try? fm.removeItem(at: part)
                    guard fm.createFile(atPath: part.path, contents: nil) else { throw LUTError("The folder “\(folder.lastPathComponent)” can't be written to.") }
                    todo.append((u, part, try FileHandle(forWritingTo: part), n == 0))
                    if n == 0 { first = u }
                }
            } catch { if n == 0 { throw error }; problem = error.localizedDescription }
        }
        guard let first else { throw LUTError("The copy couldn't be started.") }
        guard !todo.isEmpty else { return (first, false, problem) }
        defer { for t in todo { try? t.file.close(); try? fm.removeItem(at: t.part) } }

        let card = try FileHandle(forReadingFrom: f.url)
        defer { try? card.close() }
        var hash = SHA256(), done: Int64 = 0
        while let d = try autoreleasepool(invoking: { try card.read(upToCount: 4 << 20) }), !d.isEmpty {
            if isStopping { throw CancellationError() }
            hash.update(data: d)
            for i in todo.indices.reversed() { do { try todo[i].file.write(contentsOf: d) } catch { if todo[i].main { throw error }; problem = error.localizedDescription; try? todo[i].file.close(); try? fm.removeItem(at: todo[i].part); todo.remove(at: i) } }
            done += Int64(d.count); moved(done)
        }
        guard done == f.size else { throw LUTError("The card stopped answering in the middle of this file.") }
        let want = hash.finalize()
        for t in todo {
            do {
                try t.file.synchronize()
                let back = try FileHandle(forReadingFrom: t.part)
                defer { try? back.close() }
                // From the disk itself, not from memory.
                _ = fcntl(back.fileDescriptor, F_NOCACHE, 1)
                var h = SHA256()
                while let d = try autoreleasepool(invoking: { try back.read(upToCount: 4 << 20) }), !d.isEmpty { h.update(data: d) }
                guard h.finalize() == want else { throw LUTError("The copy isn't identical to the original.") }
                try fm.setAttributes([.modificationDate: f.date, .creationDate: f.date], ofItemAtPath: t.part.path)
                try fm.moveItem(at: t.part, to: t.at)
            } catch { if t.main { throw error }; problem = error.localizedDescription }
        }
        return (first, true, problem)
    }
}
