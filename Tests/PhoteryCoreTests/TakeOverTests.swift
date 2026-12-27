import XCTest
@testable import PhoteryCore

/// What was kept under the old name has to be there under the new one, whatever happens on the way.
final class TakeOverTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws { dir = fm.temporaryDirectory.appendingPathComponent("takeover-\(UUID().uuidString)"); try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: dir) }
    private var old: URL { dir.appendingPathComponent("Gulal") }
    private var new: URL { dir.appendingPathComponent("Photery") }
    private func put(_ text: String, _ path: String, in u: URL) throws { let f = u.appendingPathComponent(path); try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(text.utf8).write(to: f) }
    private func all(_ u: URL) -> [String: Data] {
        var o: [String: Data] = [:]
        for p in (fm.enumerator(atPath: u.path)?.allObjects as? [String]) ?? [] where !p.hasPrefix("Catalog") { if let d = try? Data(contentsOf: u.appendingPathComponent(p)) { o[p] = d } }
        return o
    }
    private func makeOld() throws {
        try put(#"{"exposure":0.5}"#, "Edits/abc.json", in: old); try put(#"{"exposure":-1}"#, "Edits/def.json", in: old); try put("[]", "LUTs/library.json", in: old); try put("sky", "Skies/sky-1.jpg", in: old); try put("{}", "look-notes.json", in: old)
        let c = Catalog(old.appendingPathComponent("Catalog.sqlite"))
        XCTAssertTrue(c.mark(["abc": 5, "def": -1]))
    }

    func testEverythingIsTakenOverAndTheOldStays() throws {
        try makeOld()
        let before = all(old)
        XCTAssertTrue(try TakeOver.files(from: old, to: new))
        XCTAssertEqual(all(old), before, "the old data must not change")
        var there = all(new); XCTAssertNotNil(there.removeValue(forKey: TakeOver.mark))
        XCTAssertEqual(there, before)
        XCTAssertEqual(Catalog(new.appendingPathComponent("Catalog.sqlite")).marks(for: ["abc", "def", "x"]), ["abc": 5, "def": -1])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["Gulal", "Photery"], "nothing half finished is left")
    }
    func testItHappensOnceAndNeverOverwrites() throws {
        try makeOld(); XCTAssertTrue(try TakeOver.files(from: old, to: new))
        // Both apps go on being used.
        try put(#"{"exposure":2}"#, "Edits/abc.json", in: new); try put(#"{"exposure":3}"#, "Edits/ghi.json", in: old)
        XCTAssertFalse(try TakeOver.files(from: old, to: new))
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("Edits/abc.json"), encoding: .utf8), #"{"exposure":2}"#); XCTAssertFalse(fm.fileExists(atPath: new.appendingPathComponent("Edits/ghi.json").path))
        // Even without the mark: whoever has edits or ratings of their own keeps them.
        let other = dir.appendingPathComponent("Other"); try put("{}", "Edits/own.json", in: other); XCTAssertFalse(try TakeOver.files(from: old, to: other))
        let rated = dir.appendingPathComponent("Rated"); try fm.createDirectory(at: rated, withIntermediateDirectories: true); XCTAssertTrue(Catalog(rated.appendingPathComponent("Catalog.sqlite")).mark(["k": 3])); XCTAssertFalse(try TakeOver.files(from: old, to: rated))
        XCTAssertFalse(try TakeOver.files(from: dir.appendingPathComponent("nothing here"), to: dir.appendingPathComponent("New")))
    }
    func testAnInterruptedCopyIsNotTakenForAFinishedOne() throws {
        try makeOld()
        // As if the Mac had been switched off in the middle: half a copy, and the empty files of a first start.
        try put("half", "Edits/abc.json", in: dir.appendingPathComponent("Photery (being taken over)")); try put("[]", "LUTs/library.json", in: new); _ = Catalog(new.appendingPathComponent("Catalog.sqlite"))
        XCTAssertTrue(try TakeOver.files(from: old, to: new))
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("Edits/abc.json"), encoding: .utf8), #"{"exposure":0.5}"#)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["Gulal", "Photery", "Photery (empty)"])
    }
    func testSettingsAreTakenOverOnce() throws {
        let a = "photery.tests.old", b = "photery.tests.new", d = try XCTUnwrap(UserDefaults(suiteName: b))
        d.removePersistentDomain(forName: a); d.removePersistentDomain(forName: b)
        defer {
            d.removePersistentDomain(forName: a); d.removePersistentDomain(forName: b); d.synchronize()
            // macOS would leave two empty files behind.
            for n in [a, b] { try? fm.removeItem(at: fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Preferences/\(n).plist")) }
        }
        d.setPersistentDomain(["session": ["/a.jpg", "/b.jpg"], "looks.Wedding": false, "idPaper": "a4", "NSOSPLastRootDirectory": Data([1])], forName: a)
        d.set("4x6", forKey: "idPaper")
        XCTAssertEqual(TakeOver.settings(from: a, into: d, named: b), 2)
        XCTAssertEqual(d.stringArray(forKey: "session"), ["/a.jpg", "/b.jpg"]); XCTAssertEqual(d.object(forKey: "looks.Wedding") as? Bool, false); XCTAssertEqual(d.string(forKey: "idPaper"), "4x6", "a setting of its own stays")
        d.removeObject(forKey: "session"); XCTAssertEqual(TakeOver.settings(from: a, into: d, named: b), 0); XCTAssertNil(d.object(forKey: "session"))
    }
}
