import Foundation
import SQLite3

/// Photery was called Gulal until version 1.1. The first time it starts, it takes over everything that was kept under the old name: edits,
/// ratings, versions, looks, skies and settings. The old data is only read. It stays where it is, and the old app goes on working with it.
public enum TakeOver {
    /// Written once everything is there.
    static let mark = "Taken over from Gulal"

    /// Whether anything of the user's is in a data folder: not only the empty files that every start makes.
    static func isUsed(_ folder: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent(mark).path) { return true }
        for name in ["Edits", "Versions", "Skies"] where !((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty { return true }
        if ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("LUTs").path)) ?? []).contains(where: { !$0.hasPrefix(".") && $0 != "library.json" }) { return true }
        return ratings(folder.appendingPathComponent("Catalog.sqlite")) > 0
    }
    private static func ratings(_ file: URL) -> Int { rows(file, "SELECT COUNT(*) FROM marks") }
    private static func rows(_ file: URL, _ question: String) -> Int {
        guard FileManager.default.fileExists(atPath: file.path) else { return 0 }
        var db: OpaquePointer?, s: OpaquePointer?
        defer { sqlite3_finalize(s); sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, sqlite3_prepare_v2(db, question, -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(s, 0))
    }
    /// Puts what is still in the log into the file itself, and checks that the file is whole.
    private static func isWhole(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        var db: OpaquePointer?, s: OpaquePointer?
        defer { sqlite3_finalize(s); sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return false }
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        guard sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW, let t = sqlite3_column_text(s, 0) else { return false }
        return String(cString: t) == "ok"
    }

    /// Copies the old data folder. False if there is nothing to take over, or if the new one is in use already.
    /// The copy is made under another name and only gets the right one when it is complete, so it may be interrupted at any moment.
    @discardableResult public static func files(from old: URL, to new: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), old.standardizedFileURL != new.standardizedFileURL, !isUsed(new) else { return false }
        let coming = new.deletingLastPathComponent().appendingPathComponent(new.lastPathComponent + " (being taken over)"), catalog = coming.appendingPathComponent("Catalog.sqlite")
        // The old app may be open and writing at this very moment. Then the copy is made again.
        for attempt in 1...4 {
            // Only ever a copy of ours that wasn't finished.
            if fm.fileExists(atPath: coming.path) { try fm.removeItem(at: coming) }
            try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: old, to: coming)
            if isWhole(catalog) { break }
            if attempt == 4 { try? fm.removeItem(at: coming); throw LUTError("The list of ratings couldn't be read.") }
            Thread.sleep(forTimeInterval: 0.3)
        }
        try Data("Copied from \(old.path) on \(Date().formatted(.iso8601))\n".utf8).write(to: coming.appendingPathComponent(mark))
        if fm.fileExists(atPath: new.path) {
            // Nothing of the user's is in it. It is kept all the same, under another name.
            var aside = new.deletingLastPathComponent().appendingPathComponent(new.lastPathComponent + " (empty)"), n = 2
            while fm.fileExists(atPath: aside.path) { aside = new.deletingLastPathComponent().appendingPathComponent("\(new.lastPathComponent) (empty \(n))"); n += 1 }
            try fm.moveItem(at: new, to: aside)
        }
        try fm.moveItem(at: coming, to: new)
        return true
    }

    /// Copies the settings, except those that Photery has already. Does it once.
    @discardableResult public static func settings(from old: String, into d: UserDefaults, named name: String) -> Int {
        let done = "tookOverSettings"
        guard d.object(forKey: done) == nil else { return 0 }
        let own = d.persistentDomain(forName: name) ?? [:]
        var n = 0
        for (k, v) in d.persistentDomain(forName: old) ?? [:] where own[k] == nil && !k.hasPrefix("NSOSPLastRoot") { d.set(v, forKey: k); n += 1 }
        d.set(true, forKey: done)
        return n
    }
}
