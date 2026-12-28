import XCTest
@testable import PhoteryCore

final class ChoiceTests: XCTestCase {
    private let p = (0..<10).map { URL(fileURLWithPath: "/x/\($0).jpg") }
    private func names(_ c: PhotoChoice) -> String { c.ids.map { $0.deletingPathExtension().lastPathComponent }.sorted().joined() }

    func testClickAndShiftClickChooseEverythingInBetween() {
        var c = PhotoChoice(); c.opened(p[2]); XCTAssertFalse(c.isMarked); XCTAssertFalse(c.marks(p[2]), "the open photo alone has no tick")
        c.extend(to: p[5], current: p[2], order: p); XCTAssertEqual(names(c), "2345"); XCTAssertTrue(c.marks(p[2])); XCTAssertTrue(c.marks(p[4])); XCTAssertFalse(c.ticked)
        XCTAssertTrue(c.spreads(from: p[2]))
        c.opened(p[7]); XCTAssertEqual(names(c), "7", "the next click ends it"); XCTAssertFalse(c.isMarked)
        c.extend(to: p[4], current: p[7], order: p); XCTAssertEqual(names(c), "4567", "backwards, too")
    }
    func testOnlyWhatIsTickedIsChosen() {
        // Photo 0 is only open. Whoever ticks 5 and 6 to delete them doesn't mean it.
        var c = PhotoChoice(); c.opened(p[0]); c.tick(p[5], range: false, current: p[0], order: p); XCTAssertEqual(names(c), "5"); XCTAssertTrue(c.marks(p[5])); XCTAssertFalse(c.marks(p[0]))
        c.tick(p[6], range: false, current: p[0], order: p); XCTAssertEqual(names(c), "56"); XCTAssertFalse(c.spreads(from: p[0]), "an edit of photo 0 stays there"); XCTAssertTrue(c.spreads(from: p[5]))
        c.opened(p[8]); XCTAssertEqual(names(c), "56", "ticks stay while one looks at other photos")
        c.tick(p[5], range: false, current: p[8], order: p); c.tick(p[6], range: false, current: p[8], order: p); XCTAssertEqual(names(c), "8"); XCTAssertFalse(c.isMarked, "without ticks it is as before")
    }
    func testShiftWithACheckbox() {
        var c = PhotoChoice(); c.opened(p[0]); c.tick(p[3], range: false, current: p[0], order: p); c.tick(p[6], range: true, current: p[0], order: p); XCTAssertEqual(names(c), "3456")
        c.tick(p[4], range: false, current: p[0], order: p); XCTAssertEqual(names(c), "356", "one of them taken out again")
        // From the open photo, if nothing was ticked before.
        var d = PhotoChoice(); d.opened(p[1]); d.tick(p[3], range: true, current: p[1], order: p); XCTAssertEqual(names(d), "123"); XCTAssertTrue(d.ticked)
        // A photo that the filter hides can't be the beginning.
        var e = PhotoChoice(); e.opened(p[1]); e.tick(p[3], range: true, current: p[1], order: Array(p[2...])); XCTAssertEqual(names(e), "3")
    }
    func testTickingTheOpenPhotoAndChangingAnotherChoice() {
        var c = PhotoChoice(); c.opened(p[1]); c.tick(p[1], range: false, current: p[1], order: p); XCTAssertEqual(names(c), "1"); XCTAssertTrue(c.marks(p[1]))
        c.tick(p[1], range: false, current: p[1], order: p); XCTAssertFalse(c.isMarked); XCTAssertEqual(names(c), "1")
        // Everything chosen, then one of them not.
        c.choose(Set(p)); XCTAssertFalse(c.ticked); c.tick(p[3], range: false, current: p[1], order: p); XCTAssertEqual(names(c), "012456789"); c.opened(p[5]); XCTAssertEqual(c.ids.count, 9)
    }
    func testCommandClick() {
        var c = PhotoChoice(); c.opened(p[1]); c.toggle(p[4], current: p[1]); XCTAssertEqual(names(c), "14"); c.toggle(p[1], current: p[1]); XCTAssertEqual(names(c), "14", "the open photo stays")
        c.toggle(p[4], current: p[1]); XCTAssertEqual(names(c), "1"); c.toggle(p[4], current: p[1]); c.extend(to: p[6], current: p[1], order: p); XCTAssertEqual(names(c), "1456", "a range goes on from there")
    }
    func testShiftWithTheArrowKeys() {
        var c = PhotoChoice(); c.opened(p[4]); XCTAssertEqual(c.stretch(1, current: p[4], order: p), p[5]); XCTAssertEqual(c.stretch(1, current: p[4], order: p), p[6]); XCTAssertEqual(names(c), "456")
        XCTAssertEqual(c.stretch(-1, current: p[4], order: p), p[5]); XCTAssertEqual(names(c), "45"); for _ in 0..<2 { _ = c.stretch(-1, current: p[4], order: p) }; XCTAssertEqual(names(c), "34", "over the beginning to the other side")
        c.opened(p[9]); XCTAssertNil(c.stretch(1, current: p[9], order: p)); XCTAssertEqual(names(c), "9")
    }
    func testPhotosThatGoAway() {
        var c = PhotoChoice(); c.opened(p[0]); for i in [2, 3, 4] { c.tick(p[i], range: false, current: p[0], order: p) }
        c.remove([p[2], p[3]], current: p[0]); XCTAssertEqual(names(c), "4"); XCTAssertTrue(c.ticked); c.remove([p[4]], current: p[0]); XCTAssertEqual(names(c), "0"); XCTAssertFalse(c.isMarked)
        c.tick(p[7], range: false, current: p[0], order: p); let new = URL(fileURLWithPath: "/x/Photos/7.jpg"); c.follow([p[7]: new]); XCTAssertEqual(c.ids, [new]); XCTAssertTrue(c.marks(new))
        c.clear(nil); XCTAssertTrue(c.ids.isEmpty)
    }
    func testWhatTheFilterHidesIsNoLongerChosen() {
        var c = PhotoChoice(); c.opened(p[0]); for i in [2, 3, 4] { c.tick(p[i], range: false, current: p[0], order: p) }
        c.keep([p[0], p[3], p[4]], current: p[0]); XCTAssertEqual(names(c), "34"); XCTAssertTrue(c.ticked); c.keep([p[0]], current: p[0]); XCTAssertEqual(names(c), "0"); XCTAssertFalse(c.isMarked)
        c.keep([p[5]], current: p[0]); XCTAssertEqual(names(c), "0", "the open photo stays open")
    }

    // MARK: The Trash

    func testMovingToTheTrashAndBack() throws {
        let f = FileManager.default, dir = f.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)"); try f.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? f.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg"), gone = dir.appendingPathComponent("never there.jpg"), away = URL(fileURLWithPath: "/Volumes/not plugged in/c.jpg")
        try Data("a".utf8).write(to: a); try Data("b".utf8).write(to: b)
        // A folder of its own instead of the real Trash.
        let bin = dir.appendingPathComponent("bin"); try f.createDirectory(at: bin, withIntermediateDirectories: true)
        let r = Trash.move([a, b, gone, away]) { u in let n = bin.appendingPathComponent(u.lastPathComponent); try f.moveItem(at: u, to: n); return n }
        XCTAssertEqual(r.gone, [a, b, gone]); XCTAssertEqual(r.missing, 1, "a file that somebody else deleted"); XCTAssertEqual(r.failed.map(\.name), ["c.jpg"], "a disk that isn't there says nothing about its files"); XCTAssertFalse(r.failed[0].why.isEmpty)
        XCTAssertFalse(f.fileExists(atPath: a.path)); XCTAssertEqual(r.moved.count, 2); XCTAssertTrue(f.fileExists(atPath: r.moved[a]!.path))
        // Somebody has put another file there meanwhile: it isn't written over.
        try Data("new".utf8).write(to: b)
        let (back, why) = Trash.putBack([(r.moved[a]!, a), (r.moved[b]!, b)])
        XCTAssertEqual(back, [a]); XCTAssertNotNil(why); XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8)); XCTAssertEqual(try Data(contentsOf: b), Data("new".utf8)); XCTAssertTrue(f.fileExists(atPath: r.moved[b]!.path), "and the old one stays in the Trash")
    }
}
