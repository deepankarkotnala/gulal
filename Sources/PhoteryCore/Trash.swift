import Foundation

/// Moves files to the Trash of macOS and back. Nothing is ever deleted or written over here.
public enum Trash {
    public struct Report: Sendable {
        /// Where the files are now.
        public var moved: [URL: URL] = [:]
        /// Those that aren't in their folder any more, including the ones that were gone before.
        public var gone: Set<URL> = []
        public var missing = 0
        public var failed: [(name: String, why: String)] = []
    }
    /// The Trash of the disk a file is on. Gives back where the file is there.
    public static func system(_ u: URL) throws -> URL? { var now: NSURL?; try FileManager.default.trashItem(at: u, resultingItemURL: &now); return now as URL? }
    public static func move(_ files: [URL], using trash: (URL) throws -> URL? = system) -> Report {
        var r = Report()
        for u in files {
            do { let now = try trash(u); r.gone.insert(u); if let now { r.moved[u] = now } }
            catch {
                // Without its folder, for example because the disk was unplugged, nobody knows whether the file is gone.
                let f = FileManager.default
                if !f.fileExists(atPath: u.path), f.fileExists(atPath: u.deletingLastPathComponent().path) { r.gone.insert(u); r.missing += 1 } else { r.failed.append((u.lastPathComponent, error.localizedDescription)) }
            }
        }
        return r
    }
    /// Gives back the files that are in their old place again, and what was in the way of the first of the others.
    public static func putBack(_ files: [(now: URL, was: URL)]) -> (back: Set<URL>, why: String?) {
        var back = Set<URL>(), why: String?
        for (now, was) in files { do { try FileManager.default.moveItem(at: now, to: was); back.insert(was) } catch { why = why ?? error.localizedDescription } }
        return (back, why)
    }
}
