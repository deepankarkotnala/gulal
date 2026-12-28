import XCTest
import CoreGraphics
import ImageIO
@testable import PhoteryCore

/// Photos for Instagram: one or several slides.
final class SlidesTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func photo(_ w: Int, _ h: Int) throws -> Photo { try Photo(url: core.write(masks.picture(w, h) { x, y in SIMD3(0.2 + 0.6 * Double(x) / Double(w), 0.3 + 0.4 * Double(y) / Double(h), 0.5 + 0.2 * sin(Double(x) / 40) * cos(Double(y) / 30)) }, "s.png")) }

    func testEverySlideHasTheSizeInstagramShows() throws {
        let p = try photo(2400, 1600)
        for shape in Slides.Shape.allCases { for ground in Slides.Ground.allCases {
            var s = Slides(); s.shape = shape; s.ground = ground; s.count = shape == .portrait ? 3 : 1; s.margin = 5
            let all = try Exporter().slides(p, Adjustments(), s, .init())
            XCTAssertEqual(all.count, s.count); for i in all { XCTAssertEqual(CGSize(width: i.width, height: i.height), shape.size) }
        } }
        XCTAssertEqual(Slides.Shape.portrait.size, CGSize(width: 1080, height: 1350)); XCTAssertEqual(Slides.Shape.tall.size, CGSize(width: 1080, height: 1440))
    }
    func testSlidesContinueEachOther() throws {
        // Put side by side again, they are the photo as it is made in one piece.
        let p = try photo(3240, 1350); var s = Slides(); s.count = 3
        let parts = try Exporter().slides(p, Adjustments(), s, .init()), whole = core.pixels(try Exporter().cgImage(p, Adjustments(), size: CGSize(width: 3240, height: 1350), sharpening: .screen))
        for (n, i) in parts.enumerated() {
            let v = core.pixels(i)
            for y in stride(from: 0, to: 1350, by: 45) { for x in [0, 1, 500, 1078, 1079] { for c in 0..<3 { XCTAssertEqual(Int(v[(y * 1080 + x) * 4 + c]), Int(whole[(y * 3240 + n * 1080 + x) * 4 + c]), accuracy: 1, "slide \(n + 1) at \(x), \(y)") } } }
        }
    }
    func testAWholePhotoStaysWhole() throws {
        let p = try photo(1500, 1000); var s = Slides(); s.ground = .white; s.margin = 4
        let f = s.frame(p.size, .init()); XCTAssertEqual(f.minX, 43.2, accuracy: 0.01); XCTAssertEqual(f.width / f.height, 1.5, accuracy: 1e-6); XCTAssertEqual(f.midY, 675, accuracy: 0.01)
        let v = core.pixels(try Exporter().slides(p, Adjustments(), s, .init())[0])
        func at(_ x: Int, _ y: Int) -> [UInt8] { Array(v[((y * 1080 + x) * 4)..<((y * 1080 + x) * 4 + 3)]) }
        XCTAssertEqual(at(10, 675), [255, 255, 255]); XCTAssertEqual(at(540, 20), [255, 255, 255]); XCTAssertNotEqual(at(60, 675), [255, 255, 255]); XCTAssertNotEqual(at(540, Int(f.minY) + 3), [255, 255, 255])
        s.ground = .black; XCTAssertEqual(core.pixels(try Exporter().slides(p, Adjustments(), s, .init())[0])[(675 * 1080 + 10) * 4], 0)
        // The blurred ground has the photo's colours, and no hard edges.
        s.ground = .blur
        let b = core.pixels(try Exporter().slides(p, Adjustments(), s, .init())[0])
        for x in stride(from: 1, to: 1080, by: 7) { XCTAssertLessThan(abs(Int(b[(60 * 1080 + x) * 4]) - Int(b[(60 * 1080 + x - 1) * 4])), 4) }
        XCTAssertGreaterThan(Int(b[(60 * 1080 + 1000) * 4]), Int(b[(60 * 1080 + 80) * 4]) + 30, "dark on the left, bright on the right, as in the photo")
    }
    func testNoCutGoesThroughAFace() {
        // Three people in a wide photo. Cut in the middle, the second one would be halved.
        let size = CGSize(width: 6000, height: 4000), faces = [CGRect(x: 0.14, y: 0.35, width: 0.08, height: 0.14), CGRect(x: 0.46, y: 0.34, width: 0.08, height: 0.14), CGRect(x: 0.78, y: 0.36, width: 0.08, height: 0.14)]
        var s = Slides(); s.count = 2
        XCTAssertEqual(s.crossed(faces, size, .init()), [1])
        let p = s.place(faces, size)
        XCTAssertEqual(s.crossed(faces, size, p), [], "somebody is still cut"); XCTAssertLessThan(p.zoom, 1.25)
        let f = s.frame(size, p); for face in faces { XCTAssertGreaterThanOrEqual(f.minX + face.minX * f.width, 0); XCTAssertLessThanOrEqual(f.minX + face.maxX * f.width, s.canvas.width) }
        s.count = 3; XCTAssertEqual(s.crossed(faces, size, s.place(faces, size)), [])
        // One slide from a wide photo shows the person, not the middle.
        s.count = 1; let one = [CGRect(x: 0.64, y: 0.3, width: 0.09, height: 0.15)], q = s.frame(size, s.place(one, size))
        XCTAssertEqual((q.minX + one[0].midX * q.width) / 1080, 0.5, accuracy: 0.05)
        XCTAssertEqual(s.place([], size), .init())
    }
    func testThePhotoIsNeverEnlargedMuch() {
        var s = Slides(); s.shape = .portrait
        XCTAssertEqual(s.enough(for: CGSize(width: 6192, height: 4128)), 7); XCTAssertEqual(s.enough(for: CGSize(width: 1200, height: 800)), 1); XCTAssertEqual(s.enough(for: CGSize(width: 40_000, height: 4000)), 20)
    }
    func testEmptySlidesAreNoticed() {
        var s = Slides(); s.shape = .square; s.count = 3; s.ground = .white
        XCTAssertEqual(s.empty(CGSize(width: 3000, height: 2000), .init()), [1, 3].filter { n in let f = s.frame(CGSize(width: 3000, height: 2000), .init()); return min(f.maxX, 1080 * CGFloat(n)) - max(f.minX, 1080 * CGFloat(n - 1)) < 43 })
        XCTAssertEqual(s.empty(CGSize(width: 1000, height: 1500), .init()), [1, 3]); XCTAssertEqual(s.empty(CGSize(width: 9000, height: 2000), .init()), [])
        s.ground = .fill; XCTAssertEqual(s.empty(CGSize(width: 1000, height: 1500), .init()), [])
    }
    func testPlaceReachesBothEnds() {
        var s = Slides(); s.shape = .square
        let size = CGSize(width: 3000, height: 1000)
        XCTAssertEqual(s.frame(size, .init(x: -1)).minX, 0, accuracy: 1e-6); XCTAssertEqual(s.frame(size, .init(x: 1)).maxX, 1080, accuracy: 1e-6)
        s.ground = .white
        XCTAssertEqual(s.frame(size, .init(y: -1)).minY, 0, accuracy: 1e-6); XCTAssertEqual(s.frame(size, .init(y: 1)).maxY, 1080, accuracy: 1e-6)
    }
    func testFilesAreInOrderAndCarryNoPlaces() throws {
        let p = try photo(2400, 1500); var s = Slides(); s.count = 2
        let u = try Exporter.write(try Exporter().slides(p, Adjustments(), s, .init()), named: ["a 1", "a 2"], to: core.dir, from: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(u.map(\.lastPathComponent), ["a 1.jpg", "a 2.jpg"])
        let m = u.map { CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL($0 as CFURL, nil)!, 0, nil) as! [String: Any] }, t = m.map { ($0[kCGImagePropertyExifDictionary as String] as! [String: Any])[kCGImagePropertyExifDateTimeOriginal as String] as! String }
        XCTAssertLessThan(t[0], t[1]); XCTAssertNil(m[0][kCGImagePropertyGPSDictionary as String]); XCTAssertEqual(m[0][kCGImagePropertyProfileName as String] as? String, "sRGB IEC61966-2.1")
        // An existing file is never replaced.
        XCTAssertEqual(try Exporter.write([core.load(u[0])], named: ["a 1"], to: core.dir)[0].lastPathComponent, "a 1-2.jpg")
    }
    func testOldSettingsStay() throws { var s = Slides(); s.shape = .story; s.count = 4; s.ground = .blur; XCTAssertEqual(try JSONDecoder().decode(Slides.self, from: JSONEncoder().encode(s)), s) }
}
