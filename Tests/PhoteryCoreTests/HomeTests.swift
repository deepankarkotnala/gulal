import XCTest
@testable import PhoteryCore

final class HomeTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)").resolvingSymlinksInPath(); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }
    @discardableResult private func put(_ p: String) throws -> URL {
        let u = root.appendingPathComponent(p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("x".utf8).write(to: u); return u.standardizedFileURL
    }

    func testAFolderIsOpenedAsAWhole() throws {
        try put("Trip/b 10.jpg"); try put("Trip/b 9.JPG"); try put("Trip/a.arw"); try put("Trip/notes.txt"); try put("Trip/RAW/c.arw")
        XCTAssertEqual(Photo.inside(root.appendingPathComponent("Trip")).map(\.lastPathComponent), ["a.arw", "b 9.JPG", "b 10.jpg"], "folders inside aren't mixed in")
    }
    func testASortedFolderStillOpens() throws {
        try put("Trip/Photos/1.jpg"); try put("Trip/RAW/1.arw"); try put("Trip/Blurred/2.jpg"); try put("Trip/Videos/3.mov"); try put("Trip/Day 2/Photos/4.jpg"); try put("Trip/Day 2/Blurred/6.jpg"); try put("Trip/x/y/z/7.jpg"); try put("Trip/Old.photoslibrary/5.jpg"); try put("Trip/notes.txt")
        let t = root.appendingPathComponent("Trip")
        XCTAssertEqual(Photo.inside(t, leaving: SortPlan().aside).map { $0.pathComponents.suffix(2).joined(separator: "/") }, ["Photos/4.jpg", "Photos/1.jpg", "RAW/1.arw"], "also if every day was sorted by itself")
        XCTAssertEqual(Photo.inside(t.appendingPathComponent("Blurred"), leaving: SortPlan().aside).count, 1, "chosen by itself, the blurred ones open")
        XCTAssertTrue(Photo.inside(root.appendingPathComponent("nowhere")).isEmpty)
        var p = SortPlan(); p.blurred.folder = "Unscharf"; XCTAssertEqual(p.aside, ["unscharf", "face not in focus", "eyes closed"])
    }
    func testWhatWasOpenedLastComesFirst() throws {
        let a = [try put("A/1.jpg"), try put("A/2.jpg")], b = [try put("B/1.jpg")], fa = root.appendingPathComponent("A").standardizedFileURL, fb = root.appendingPathComponent("B").standardizedFileURL
        var l = Recent.adding([fa], a, to: []); XCTAssertEqual(l.count, 1); XCTAssertEqual(l[0].title, "A"); XCTAssertEqual(l[0].line, "2 photos"); XCTAssertEqual(l[0].cover, a[0].path); XCTAssertNil(l[0].names)
        l = Recent.adding([fb], b, to: l); XCTAssertEqual(l.map(\.title), ["B", "A"]); XCTAssertEqual(l[0].line, "1 photo")
        l = Recent.adding([fa], a, to: l); XCTAssertEqual(l.map(\.title), ["A", "B"], "not listed twice")
        XCTAssertEqual(l[0].urls.map(\.standardizedFileURL.path), [fa.path])
        // Two of its photos are something else than the whole folder.
        l = Recent.adding([a[1]], [a[1]], to: l); XCTAssertEqual(l.map(\.title), ["2.jpg", "A", "B"]); XCTAssertEqual(l[0].line, "in A"); XCTAssertEqual(l[0].urls.map(\.path), [a[1].path])
        l = Recent.adding(a, a, to: l); XCTAssertEqual(l.map(\.title), ["2 photos", "A", "B"])
        // A folder and a photo from another one, both at once.
        l = Recent.adding([fa, b[0]], a + b, to: []); XCTAssertEqual(l.map(\.title), ["A", "1.jpg"])
        XCTAssertEqual(try JSONDecoder().decode([Recent].self, from: JSONEncoder().encode(l)), l)
    }
    func testASortedFolderIsRememberedByItsOwnName() throws {
        let p = [try put("Trip/Photos/1.jpg"), try put("Trip/RAW/1.arw")], t = root.appendingPathComponent("Trip").standardizedFileURL
        let l = Recent.adding([t], p, to: []); XCTAssertEqual(l.map(\.title), ["Trip"]); XCTAssertEqual(l[0].count, 2); XCTAssertEqual(l[0].cover, p[0].path)
    }
    func testPhotosAreFoundAgainAfterSorting() {
        let f = URL(fileURLWithPath: "/x/Trip", isDirectory: true); func u(_ s: String) -> URL { f.appendingPathComponent(s).standardizedFileURL }
        let map = [u("1.jpg"): u("Photos/1.jpg"), u("2.jpg"): u("Photos/2.jpg"), u("3.arw"): u("RAW/3.arw")]
        let whole = Recent.adding([f], [u("1.jpg"), u("2.jpg")], to: [])[0].following(map)
        XCTAssertEqual(whole.cover, "/x/Trip/Photos/1.jpg"); XCTAssertEqual(whole.folder, "/x/Trip"); XCTAssertNil(whole.names)
        let two = Recent.adding([u("1.jpg"), u("2.jpg")], [u("1.jpg"), u("2.jpg")], to: [])[0].following(map)
        XCTAssertEqual(two.urls.map(\.path), ["/x/Trip/Photos/1.jpg", "/x/Trip/Photos/2.jpg"]); XCTAssertEqual(two.line, "in Photos")
        let apart = Recent.adding([u("1.jpg"), u("3.arw")], [u("1.jpg"), u("3.arw")], to: [])[0]
        XCTAssertEqual(apart.following(map).names, ["1.jpg", "3.arw"]); XCTAssertEqual(apart.following(map).cover, "/x/Trip/Photos/1.jpg")
        XCTAssertEqual(apart.following([:]), apart)
    }
    func testTheListStaysShort() {
        var l: [Recent] = []
        for i in 0..<40 { let f = URL(fileURLWithPath: "/x/\(i)", isDirectory: true); l = Recent.adding([f], [f.appendingPathComponent("a.jpg")], to: l) }
        XCTAssertEqual(l.count, 12); XCTAssertEqual(l[0].title, "39")
        let f = URL(fileURLWithPath: "/x/many", isDirectory: true), many = (0..<4000).map { f.appendingPathComponent("\($0).jpg") }, t = Date()
        l = Recent.adding(many, many, to: l); XCTAssertNil(l[0].names, "thousands of names aren't kept"); XCTAssertLessThan(Date().timeIntervalSince(t), 0.5)
    }
}
