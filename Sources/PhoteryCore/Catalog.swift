import Foundation
import SQLite3

/// Photery's memory of photos: your ratings, and what the check found. Photos are known by their contents, so both
/// survive moving or renaming a file. Nothing is written into the photos.
public final class Catalog: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    /// False if the file can't be used. Ratings then only last until Photery quits.
    public let isSaved: Bool

    public init(_ file: URL?) {
        var ok = false
        if let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            ok = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK && Self.prepare(db)
            if !ok { sqlite3_close(db); db = nil }
        }
        if db == nil { sqlite3_open(":memory:", &db); _ = Self.prepare(db) }
        isSaved = ok
    }
    deinit { sqlite3_close(db) }

    private static func prepare(_ db: OpaquePointer?) -> Bool {
        sqlite3_busy_timeout(db, 2000)
        return sqlite3_exec(db, """
            PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS files (path TEXT PRIMARY KEY, size INTEGER NOT NULL, changed REAL NOT NULL, key TEXT NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS marks (key TEXT PRIMARY KEY, mark INTEGER NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS checks (key TEXT PRIMARY KEY, version INTEGER NOT NULL, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS looks (key TEXT PRIMARY KEY, version INTEGER NOT NULL, data BLOB NOT NULL);
            """, nil, nil, nil) == SQLITE_OK
    }

    // MARK: Which photo is which

    /// The fingerprints of files that haven't changed since they were last read. Much faster than reading them again.
    public func keys(for files: [URL]) -> [URL: String] {
        var out: [URL: String] = [:]
        let facts = files.map { ($0, Self.facts($0)) }
        run("SELECT size, changed, key FROM files WHERE path = ?") { q in
            for (url, f) in facts {
                guard let f else { continue }
                bind(q, 1, url.path)
                if sqlite3_step(q) == SQLITE_ROW, sqlite3_column_int64(q, 0) == f.size, abs(sqlite3_column_double(q, 1) - f.changed) < 0.001 { out[url] = text(q, 2) }
                sqlite3_reset(q)
            }
        }
        return out
    }
    public func remember(_ keys: [URL: String]) {
        let facts = keys.compactMap { url, key in Self.facts(url).map { (url.path, $0, key) } }
        write("INSERT OR REPLACE INTO files (path, size, changed, key) VALUES (?, ?, ?, ?)", facts) { q, v in
            bind(q, 1, v.0); sqlite3_bind_int64(q, 2, v.1.size); sqlite3_bind_double(q, 3, v.1.changed); bind(q, 4, v.2)
        }
    }
    private static func facts(_ url: URL) -> (size: Int64, changed: Double)? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return (Int64(s.st_size), Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
    }

    // MARK: Ratings

    /// 1...5 stars, or -1 for rejected. Photos without a mark aren't listed.
    public func marks(for keys: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        run("SELECT mark FROM marks WHERE key = ?") { q in
            for k in keys { bind(q, 1, k); if sqlite3_step(q) == SQLITE_ROW { out[k] = Int(sqlite3_column_int(q, 0)) }; sqlite3_reset(q) }
        }
        return out
    }
    /// Returns false if the marks couldn't be written.
    @discardableResult public func mark(_ marks: [String: Int]) -> Bool {
        write("INSERT OR REPLACE INTO marks (key, mark) VALUES (?, ?)", marks.filter { $0.value != 0 }.map { ($0.key, $0.value) }) { q, v in bind(q, 1, v.0); sqlite3_bind_int(q, 2, Int32(v.1)) }
            && write("DELETE FROM marks WHERE key = ?", marks.filter { $0.value == 0 }.map(\.key)) { q, k in bind(q, 1, k) }
    }

    // MARK: Checks

    public func checks(for keys: [String]) -> [String: ShotCheck] { read("checks", keys, ShotCheck.version) }
    @discardableResult public func store(_ checks: [String: ShotCheck]) -> Bool { save("checks", checks, ShotCheck.version) }
    /// How sharp photos are, which sorting a folder asks for.
    public func looks(for keys: [String]) -> [String: SortLook] { read("looks", keys, Sharpness.version) }
    @discardableResult public func store(_ looks: [String: SortLook]) -> Bool { save("looks", looks, Sharpness.version) }

    private func read<T: Decodable>(_ table: String, _ keys: [String], _ version: Int) -> [String: T] {
        var blobs: [(String, Data)] = []
        run("SELECT data FROM \(table) WHERE key = ? AND version = ?") { q in
            for k in keys {
                bind(q, 1, k); sqlite3_bind_int(q, 2, Int32(version))
                if sqlite3_step(q) == SQLITE_ROW, let p = sqlite3_column_blob(q, 0) { blobs.append((k, Data(bytes: p, count: Int(sqlite3_column_bytes(q, 0))))) }
                sqlite3_reset(q)
            }
        }
        let d = PropertyListDecoder()
        return Dictionary(blobs.compactMap { k, b in (try? d.decode(T.self, from: b)).map { (k, $0) } }) { a, _ in a }
    }
    private func save<T: Encodable>(_ table: String, _ list: [String: T], _ version: Int) -> Bool {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        return write("INSERT OR REPLACE INTO \(table) (key, version, data) VALUES (?, ?, ?)", list.compactMap { k, c in (try? e.encode(c)).map { (k, $0) } }) { q, v in
            bind(q, 1, v.0); sqlite3_bind_int(q, 2, Int32(version))
            _ = v.1.withUnsafeBytes { sqlite3_bind_blob(q, 3, $0.baseAddress, Int32($0.count), Self.copied) }
        }
    }

    // MARK: SQLite

    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)         // SQLITE_TRANSIENT
    private func bind(_ q: OpaquePointer?, _ n: Int32, _ s: String) { sqlite3_bind_text(q, n, s, -1, Self.copied) }
    private func text(_ q: OpaquePointer?, _ n: Int32) -> String? { sqlite3_column_text(q, n).map { String(cString: $0) } }
    private func run(_ sql: String, _ body: (OpaquePointer?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var q: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return }
        body(q)
        sqlite3_finalize(q)
    }
    /// All or nothing.
    private func write<T>(_ sql: String, _ rows: [T], _ fill: (OpaquePointer?, T) -> Void) -> Bool {
        if rows.isEmpty { return true }
        lock.lock(); defer { lock.unlock() }
        var q: OpaquePointer?
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var ok = sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK
        if ok { for r in rows { fill(q, r); if sqlite3_step(q) != SQLITE_DONE { ok = false; break }; sqlite3_reset(q) } }
        sqlite3_finalize(q)
        if ok, sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK { return true }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        return false
    }
}
