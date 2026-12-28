import XCTest
import CoreGraphics
@testable import PhoteryCore

/// The gallery in which a couple chooses its favourites.
final class GalleryTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func gallery(_ n: Int) -> Gallery { var g = Gallery(id: "G7K2X"); g.title = "Aarav & Meera"; g.items = (0..<n).map { var i = Gallery.Item(file: "/a/\($0).jpg", key: "k\($0)"); i.width = $0 % 3 == 0 ? 1365 : 2048; i.height = $0 % 3 == 0 ? 2048 : 1365; return i }; return g }

    func testNumbersGoThereAndBack() {
        for l in [[1], [1, 2], [1, 4, 9, 10, 11, 12, 33], Array(1...318), [5, 7, 9]] { XCTAssertEqual(Gallery.read("photery G7K2X: " + Gallery.short(l)).numbers, l) }
        XCTAssertEqual(Gallery.short([12, 1, 4, 9, 10, 11, 33]), "1, 4, 9-12, 33"); XCTAssertEqual(Gallery.short([]), "")
    }
    func testFavouritesAreFoundInAnyMessage() {
        let m = "Hi! Here they are 😍\n♥ 7 / 318 · Aarav & Meera\nphotery g7k2x: 1, 4, 9-12, 33\n\nPlease make 12 brighter, and print 2 copies by 24.12."
        XCTAssertEqual(Gallery.read(m).id, "G7K2X"); XCTAssertEqual(Gallery.read(m).numbers, [1, 4, 9, 10, 11, 12, 33], "numbers in the note don't count")
        let own = Gallery.read("♥ 2 / 25\nphotery G7K2X/k3j9x2ab: 2, 4\n\nBride side first"); XCTAssertEqual(own.id, "G7K2X"); XCTAssertEqual(own.who, "k3j9x2ab"); XCTAssertEqual(own.numbers, [2, 4])
        // Written by hand, also with Hindi digits.
        XCTAssertEqual(Gallery.read("hum ko 3, 17 aur 20–22 pasand hai").numbers, [3, 17, 20, 21, 22]); XCTAssertNil(Gallery.read("3, 17").id)
        XCTAssertEqual(Gallery.read("१२, १५ और ३०").numbers, [12, 15, 30]); XCTAssertEqual(Gallery.read("Thank you!").numbers, [])
        XCTAssertEqual(Gallery.read("99999-1").numbers, [1, 99999], "a range the wrong way round isn't one")
    }
    func testHeartsOfSeveralPhonesAreJoined() { var g = gallery(10); g.hearts = ["a": [1, 2], "b": [2, 7, 99, 0]]; XCTAssertEqual(g.favourites, [1, 2, 7]) }
    func testThePageHoldsEveryPhotoAndNothingFromElsewhere() {
        var g = gallery(12); g.title = "A <script>alert(1)</script> & \"B\""; g.line = "12 & 13 <b>May</b>"; g.phone = "+91 98765 43210"
        let p = g.page()
        XCTAssertEqual(p.components(separatedBy: "<figure id=").count - 1, 12); XCTAssertTrue(p.contains("small/0012.jpg")); XCTAssertFalse(p.contains("{{"), "a place wasn't filled")
        XCTAssertFalse(p.contains("<script>alert")); XCTAssertFalse(p.contains("<b>May")); XCTAssertTrue(p.contains("phone='919876543210'"))
        // Only the link to WhatsApp leads out, and only when it is clicked.
        let links = p.components(separatedBy: "http").dropFirst().map { String($0.prefix(18)) }; XCTAssertEqual(links, ["s://wa.me/'+phone+"], "\(links)")
        XCTAssertTrue(p.contains("noindex")); XCTAssertTrue(p.contains("name=\"photery-live\" content=\"0\"")); XCTAssertTrue(g.page(live: true).contains("name=\"photery-live\" content=\"1\""))
        g.language = .hindi; XCTAssertTrue(g.page().contains("lang=\"hi\"")); XCTAssertTrue(g.page().contains("WhatsApp से भेजें"))
    }
    func testCoversSuitTheScreen() {
        let f = CGPoint(x: 0.4, y: 0.3), c = Gallery.covers([(1.5, 0.9, nil), (0.67, 0.5, f), (1.5, 0.4, f), (0.67, 0.8, f), (0.67, 0.95, nil)])
        XCTAssertEqual(c.phone.number, 4, "upright, with somebody in it"); XCTAssertEqual(c.wide.number, 3); XCTAssertEqual(c.wide.focus, f)
        XCTAssertEqual(Gallery.covers([(1.5, 0.2, nil), (1.5, 0.7, nil)]).phone.number, 2, "without an upright one, the best will do"); XCTAssertEqual(Gallery.covers([]).phone.number, 1)
    }
    func testNamesBecomeOutlines() {
        XCTAssertEqual(Gallery.names("Aarav & Meera"), ["Aarav", "&", "Meera"]); XCTAssertEqual(Gallery.names("आरव संग मीरा"), ["आरव", "संग", "मीरा"]); XCTAssertEqual(Gallery.names("Sandeep"), ["Sandeep"])
        let long = Gallery.lettering("AARAV & MEERA", font: "Didot", stacked: false), tall = Gallery.lettering("AARAV & MEERA", font: "Didot", stacked: true)
        XCTAssertGreaterThan(long.size.width / long.size.height, 6); XCTAssertLessThan(tall.size.width / tall.size.height, 2.6); XCTAssertTrue(long.d.hasPrefix("M")); XCTAssertTrue(long.d.hasSuffix("Z"))
        XCTAssertEqual(Gallery.lettering("  ", font: "Didot", stacked: true).d, "")
    }
    func testPhotosAreWrittenInTwoSizes() throws {
        for d in ["photos", "small"] { try FileManager.default.createDirectory(at: core.dir.appendingPathComponent(d), withIntermediateDirectories: true) }
        let p = try Photo(url: core.write(masks.picture(3000, 2000) { x, y in SIMD3(Double(x) / 3000, Double(y) / 2000, 0.5) }, "g.png")), cg = try Exporter().web(p, Adjustments())
        XCTAssertEqual([cg.width, cg.height], [2048, 1365])
        try Gallery.write(cg, number: 7, to: core.dir)
        XCTAssertEqual(core.load(core.dir.appendingPathComponent("photos/0007.jpg")).width, 2048); XCTAssertEqual(core.load(core.dir.appendingPathComponent("small/0007.jpg")).width, 760)
        // A tight crop is made from the full photo, not from the copy for the screen.
        var a = Adjustments(); a.geometry.crop = CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3); XCTAssertEqual(try Exporter().web(p, a).width, 900)
    }

    // MARK: In the same Wi-Fi

    private final class Came: @unchecked Sendable { private let lock = NSLock(); private var v: [(String, [Int])] = []; func add(_ w: String, _ p: [Int]) { lock.lock(); v.append((w, p)); lock.unlock() }; var all: [(String, [Int])] { lock.lock(); defer { lock.unlock() }; return v } }
    func testOnlyTheGalleryIsShownAndHeartsComeBack() async throws {
        let site = core.dir.appendingPathComponent("site"), fm = FileManager.default
        for d in ["photos", "small"] { try fm.createDirectory(at: site.appendingPathComponent(d), withIntermediateDirectories: true) }
        try Data("jpeg".utf8).write(to: site.appendingPathComponent("photos/0001.jpg")); try Data("secret".utf8).write(to: core.dir.appendingPathComponent("0002.jpg")); try Data("no".utf8).write(to: site.appendingPathComponent("gallery.json"))
        let came = Came(), web = try WebShare(folder: site, index: "<h1>hello</h1>") { came.add($0, $1) }
        let found: URL? = await withCheckedContinuation { c in let once = Came(); web.start { u in if once.all.isEmpty { once.add("", []); c.resume(returning: u) } } }
        defer { web.stop() }
        let shown = try XCTUnwrap(found, "this Mac has no network"), base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(shown.port!)\(shown.path)/"))
        func get(_ u: String) async throws -> (Int, String) { let (d, r) = try await URLSession(configuration: .ephemeral).data(from: URL(string: u)!); return ((r as! HTTPURLResponse).statusCode, String(decoding: d, as: UTF8.self)) }
        let page = try await get(base.absoluteString); XCTAssertEqual(page.0, 200); XCTAssertEqual(page.1, "<h1>hello</h1>")
        let short = try await get(String(base.absoluteString.dropLast())); XCTAssertEqual(short.1, "<h1>hello</h1>", "without the slash")
        let photo = try await get(base.absoluteString + "photos/0001.jpg"); XCTAssertEqual(photo.1, "jpeg")
        // Nothing else, whatever is asked for.
        for bad in ["photos/../../0002.jpg", "photos/%2e%2e/%2e%2e/0002.jpg", "gallery.json", "photos/0009.jpg", "photos/", "small/..%2f..%2f0002.jpg"] { let r = try await get(base.absoluteString + bad); XCTAssertNotEqual(r.1, "secret", bad); XCTAssertNotEqual(r.1, "no", bad) }
        for bad in ["/", "/photos/0001.jpg", "/abcdefghij/"] { let r = try await get("http://127.0.0.1:\(shown.port!)\(bad)"); XCTAssertEqual(r.0, 404, bad) }
        var q = URLRequest(url: base.appendingPathComponent("favourites")); q.httpMethod = "POST"; q.httpBody = Data(#"{"who":"phone1<x>","photos":[3,1]}"#.utf8)
        let (_, r) = try await URLSession(configuration: .ephemeral).data(for: q); XCTAssertEqual((r as! HTTPURLResponse).statusCode, 200)
        XCTAssertEqual(came.all.map(\.0), ["phone1x"]); XCTAssertEqual(came.all.map(\.1), [[3, 1]])
        q.httpBody = Data("nonsense".utf8); let (_, s) = try await URLSession(configuration: .ephemeral).data(for: q); XCTAssertEqual((s as! HTTPURLResponse).statusCode, 400)
    }
}
