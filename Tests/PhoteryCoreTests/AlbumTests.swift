import XCTest
import CoreGraphics
@testable import PhoteryCore

/// Pages for printing.
final class AlbumTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func album(_ n: Int, _ f: (Int) -> Album.Picture = { i in Album.Picture(file: "/p/\(i).jpg", ratio: i % 3 == 0 ? 2.0 / 3 : 1.5, value: 0.4 + Double(i * 37 % 10) / 20, taken: Double(i * 40)) }) -> Album { var a = Album(); a.pictures = (0..<n).map(f); return a }

    func testEveryWayIsListedOnce() {
        XCTAssertEqual(Album.trees.map(\.count), [0, 1, 2, 6, 22, 90, 394])
        let r = [1.5, 0.7, 1.5, 1], all = Album.trees[4].map { Album.cut($0, r, CGRect(x: 0, y: 0, width: 10, height: 8), gap: 0.1).map { "\(Int($0.minX * 50)) \(Int($0.minY * 50)) \(Int($0.width * 50)) \(Int($0.height * 50))" }.joined(separator: "|") }
        XCTAssertEqual(Set(all).count, all.count)
    }
    func testPhotosFillThePageWithoutTouching() {
        for paper in Album.Paper.all { for amount in Album.Amount.allCases {
            var a = album(40); a.paper = paper; a.amount = amount; a.title = "A & B"; a.arrange()
            let page = CGRect(x: 0, y: 0, width: paper.width, height: paper.height)
            XCTAssertEqual(a.pages.filter { !$0.isTitle }.flatMap(\.photos), Array(0..<40), "each once, in the order they were taken")
            for p in a.pages where !p.isTitle {
                let l = a.places(p); XCTAssertEqual(l.map(\.photo), p.photos)
                for (i, x) in l.enumerated() {
                    XCTAssertTrue(page.insetBy(dx: -1e-6, dy: -1e-6).contains(x.rect)); let r = a.pictures[x.photo].ratio * Double(x.crop.width / x.crop.height); XCTAssertEqual(r, Double(x.rect.width / x.rect.height), accuracy: 0.01, "stretched")
                    XCTAssertGreaterThan(Double(x.crop.width * x.crop.height), 0.62, "too much is cut off"); for y in l[(i + 1)...] { XCTAssertTrue(x.rect.insetBy(dx: -a.gap / 25.4 / 2.02, dy: -a.gap / 25.4 / 2.02).intersection(y.rect.insetBy(dx: -a.gap / 25.4 / 2.02, dy: -a.gap / 25.4 / 2.02)).isNull) }
                }
            }
        } }
    }
    func testMostPhotosStayNearlyWhole() {
        var a = album(60); a.arrange()
        let kept = a.pages.flatMap { a.places($0) }.map { Double($0.crop.width * $0.crop.height) }.sorted()
        XCTAssertGreaterThan(kept[kept.count / 2], 0.93); XCTAssertGreaterThan(kept[kept.count / 10], 0.80)
    }
    func testNoHeadIsCut() {
        // People at the rims, where cropping hurts.
        var a = album(30) { i in Album.Picture(file: "\(i)", ratio: i % 2 == 0 ? 1.5 : 0.667, value: 0.5, taken: Double(i), faces: [CGRect(x: i % 4 < 2 ? 0.04 : 0.80, y: 0.08, width: 0.14, height: 0.16)]) }
        a.arrange()
        for l in a.pages.flatMap({ a.places($0) }) { XCTAssertLessThan(Album.crop(a.pictures[l.photo], Double(l.rect.width / l.rect.height)).lost, 0.02) }
        let c = Album.crop(Album.Picture(file: "", ratio: 0.667, faces: [CGRect(x: 0.4, y: 0.05, width: 0.2, height: 0.15)]), 1.5).part; XCTAssertLessThan(c.minY, 0.01); XCTAssertEqual(c.width, 1)
    }
    func testMomentsStayTogetherAndTheBestGetAPage() {
        // Two groups with three hours between them. Number 5 is by far the best.
        var a = album(14) { i in Album.Picture(file: "\(i)", ratio: 1.5, value: i == 5 ? 1.5 : 0.4, taken: Double(i * 60 + (i >= 8 ? 10_800 : 0))) }
        a.arrange()
        XCTAssertFalse(a.pages.contains { $0.photos.contains(7) && $0.photos.contains(8) }, "two moments on one page"); XCTAssertEqual(a.pages.first { $0.photos.contains(5) }?.photos, [5])
        let few = { () -> Int in var b = a; b.amount = .few; b.arrange(); return b.pages.count }(), many = { () -> Int in var b = a; b.amount = .many; b.arrange(); return b.pages.count }(); XCTAssertGreaterThan(few, many)
        // Without times, the order stays.
        a = album(9) { i in Album.Picture(file: "\(i)", ratio: 1.5) }; a.arrange(); XCTAssertEqual(a.pages.flatMap(\.photos), Array(0..<9))
    }
    func testChangesByHandKeepEveryPhoto() {
        var a = album(20); a.title = "A & B"; a.arrange()
        func all() -> [Int] { a.pages.filter { !$0.isTitle }.flatMap(\.photos).sorted() }
        a.more(1); XCTAssertEqual(all(), Array(0..<20)); a.fewer(1); a.fewer(2); XCTAssertEqual(all(), Array(0..<20))
        let x = a.pages[1].photos[0], y = a.pages[3].photos.last!; a.swap((1, x), (3, y)); XCTAssertEqual(a.pages[1].photos[0], y); XCTAssertEqual(all(), Array(0..<20))
        // The photo of the title is in the album as well, so exchanging it takes nothing away.
        a.swap((0, a.pages[0].photos[0]), (2, a.pages[2].photos[0])); XCTAssertEqual(all(), Array(0..<20)); XCTAssertEqual(a.pages[0].photos, [a.pages[2].photos[0]])
        let last = a.pages.count - 1; a.more(last); a.remove(a.pages[last].photos[0], from: last); XCTAssertEqual(all().count, 19)
        for v in 0..<30 { a.pages[1].variant = v; XCTAssertEqual(a.places(a.pages[1]).count, a.pages[1].photos.count) }
        a.pages[1].heading = "हल्दी"; XCTAssertGreaterThanOrEqual(a.places(a.pages[1]).map(\.rect.minY).min()!, a.margin / 25.4 + a.headingHeight - 1e-6)
    }
    func testFoldedSheetsHoldTwoPages() {
        var a = album(12); a.paper = Album.Paper.all.last!; a.title = "A & B"; a.arrange()
        XCTAssertEqual(a.paper.sheet, CGSize(width: 36, height: 12)); XCTAssertNil(a.sheets[0][0]); XCTAssertTrue(a.sheets[0][1]!.isTitle); XCTAssertEqual(a.sheets.flatMap { $0 }.compactMap { $0 }.count, a.pages.count)
        XCTAssertEqual(try JSONDecoder().decode(Album.self, from: JSONEncoder().encode(a)), a)
        var none = album(0); none.arrange(); XCTAssertTrue(none.pages.isEmpty)
    }
    func testAPageIsPrintedAsItIsShown() throws {
        // Red, green and blue photos, so that each can be recognised on the page.
        let colours = [SIMD3(0.8, 0.1, 0.1), SIMD3(0.1, 0.7, 0.1), SIMD3(0.1, 0.2, 0.8)]
        let photos = try colours.enumerated().map { n, c in try Photo(url: core.write(masks.picture(900, 600) { _, _ in c }, "a\(n).png")) }
        var a = Album(); a.pictures = photos.map { Album.Picture(file: $0.url.path, ratio: 1.5) }; a.pages = [Album.Page([0, 1, 2])]; a.ground = .ivory; a.pages[0].heading = "Mehendi"
        let cg = try Exporter().sheet(a, 0, dpi: 60) { p in (photos.first { $0.url.path == p.file }!, Adjustments()) }
        XCTAssertEqual([cg.width, cg.height], [Int((11.693 * 60).rounded()), Int((8.268 * 60).rounded())])
        let v = core.pixels(cg); func at(_ x: Double, _ y: Double) -> SIMD3<Double> { let i = (Int(y * 60) * cg.width + Int(x * 60)) * 4; return SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) / 255 }
        for p in a.places(a.pages[0]) { let c = at(p.rect.midX, p.rect.midY), w = colours[p.photo]; XCTAssertLessThan(max(abs(c.x - w.x), abs(c.y - w.y), abs(c.z - w.z)), 0.03) }
        XCTAssertLessThan(abs(at(0.1, 0.1).z - 0.925), 0.01, "the paper is ivory")
        // The heading is there, above the photos.
        let top = Int((a.margin / 25.4 + a.headingHeight * 0.8) * 60); var ink = 0; for y in 0..<top { for x in 0..<cg.width where v[(y * cg.width + x) * 4] < 90 { ink += 1 } }; XCTAssertGreaterThan(ink, 60)
        let u = core.dir.appendingPathComponent("1.jpg"), pdf = core.dir.appendingPathComponent("a.pdf")
        try Album.write(cg, dpi: 60, to: u); try Album.pdf([u, u], size: a.paper.sheet, title: "x", to: pdf)
        let doc = try XCTUnwrap(CGPDFDocument(pdf as CFURL)); XCTAssertEqual(doc.numberOfPages, 2); XCTAssertEqual(doc.page(at: 1)!.getBoxRect(.mediaBox).width, 11.693 * 72, accuracy: 0.1)
        XCTAssertLessThan(try Data(contentsOf: pdf).count, try Data(contentsOf: u).count * 2 + 20_000, "the pages were packed again")
    }
    func testTheNamesStandOnTheTitle() throws {
        let photo = try Photo(url: core.write(masks.picture(900, 600) { _, _ in SIMD3(0.4, 0.4, 0.4) }, "t.png"))
        for paper in [Album.Paper.all[0], Album.Paper.all[1], Album.Paper.all.last!] {
            var a = Album(); a.paper = paper; a.title = "आरव संग मीरा"; a.line = "4 November 2026"; a.pictures = [Album.Picture(file: "", ratio: 1.5)]; a.arrange()
            let cg = try Exporter().sheet(a, 0, dpi: 40) { _ in (photo, Adjustments()) }, v = core.pixels(cg)
            // White letters on the photo, dark ones on paper.
            var n = 0; for i in stride(from: 0, to: v.count, by: 4) where paper.fold ? (i / 4 % cg.width < cg.width / 2 && v[i] < 60) : v[i] > 245 && i / 4 / cg.width > cg.height / 2 && i / 4 / cg.width < cg.height * 95 / 100 { n += 1 }
            XCTAssertGreaterThan(n, 300, paper.name)
        }
        XCTAssertEqual(Album.font("Didot", for: "Mehendi"), "Didot"); XCTAssertEqual(Album.font("Didot", for: "हल्दी"), "TiroDevanagariHindi-Regular")
    }
    func testAlbumsOfHundredsAreQuick() { var a = album(300); let t = Date(); a.arrange(); XCTAssertLessThan(Date().timeIntervalSince(t), 4); XCTAssertGreaterThan(a.pages.count, 60) }
}
