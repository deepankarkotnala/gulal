import XCTest
import CoreGraphics
import simd
@testable import PhoteryCore

/// The lens: everything is drawn here, with distances that are known.
final class LensTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func at(_ v: [Float], _ w: Int, _ x: Int, _ y: Int) -> SIMD3<Float> { let i = (y * w + x) * 4; return SIMD3(v[i], v[i + 1], v[i + 2]) }

    /// A drawn photo with a person-like shape and a distance for every place. `depth` is one over the distance.
    private func photo(_ w: Int, _ h: Int, person: @escaping (Double, Double) -> Bool, depth: @escaping (Double, Double) -> Float, _ f: (Int, Int) -> SIMD3<Double>) throws -> Photo {
        let p = try Photo(url: core.write(masks.picture(w, h, f), "\(UUID().uuidString).png")), s = try XCTUnwrap(p.scene())
        func map(_ g: (Double, Double) -> Float) -> [Float] { (0..<(s.width * s.height)).map { g((Double($0 % s.width) + 0.5) / Double(s.width), (Double($0 / s.width) + 0.5) / Double(s.height)) } }
        s._depth = map(depth); s._person = map { person($0, $1) ? 1 : 0 }
        return p
    }
    private func lens(_ n: Double = 1.4, _ f: (inout Lens) -> Void = { _ in }) -> Adjustments { var a = Adjustments(), l = Lens(aperture: n); l.focus = CGPoint(x: 0.5, y: 0.5); f(&l); a.lens = l; return a }
    private func inMiddle(_ x: Double, _ y: Double) -> Bool { abs(x - 0.5) < 0.12 && y > 0.2 }

    func testTheSubjectStaysAndDoesNotBleed() throws {
        let w = 1200, h = 800
        // A red shape in front of grey stripes.
        let p = try photo(w, h, person: inMiddle, depth: { self.inMiddle($0, $1) ? 1 : 0.1 }) { x, y in
            self.inMiddle((Double(x) + 0.5) / 1200, (Double(y) + 0.5) / 800) ? SIMD3(0.75, (x / 6 + y / 6) % 2 == 0 ? 0.15 : 0.25, 0.15) : SIMD3(repeating: (x / 4) % 2 == 0 ? 0.35 : 0.65)
        }
        let before = try core.values(p, Adjustments(), .srgb), v = try core.values(p, lens(), .srgb)
        for (x, y) in [(600, 400), (520, 300), (680, 700), (600, 200)] { let d = abs(at(v, w, x, y) - at(before, w, x, y)); XCTAssertLessThan(d.max(), 0.012, "the subject changed at \(x), \(y)") }
        // The stripes are gone, and close to the subject nothing is red.
        for y in [260, 400, 640] {
            var lo: Float = 1, hi: Float = 0
            for x in 100..<200 { let c = at(v, w, x, y); lo = min(lo, c.y); hi = max(hi, c.y) }
            XCTAssertLessThan(hi - lo, 0.045, "stripes are still there")
            for x in Array(400..<452) + Array(748..<800) { let c = at(v, w, x, y); XCTAssertLessThan(abs(c.x - c.y), 0.03, "red shines out at \(x), \(y)"); XCTAssertEqual(c.y, 0.52, accuracy: 0.06, "a rim at \(x), \(y)") }
        }
    }
    func testAPointBecomesADiscOfTheRightSize() throws {
        let w = 1500, h = 1000
        let p = try photo(w, h, person: { x, y in x > 0.8 }, depth: { x, _ in x > 0.8 ? 1 : 0 }) { x, y in abs(x - 600) < 3 && abs(y - 500) < 3 ? SIMD3(1, 1, 1) : x > 1200 ? SIMD3(0.5, 0.4, 0.3) : SIMD3(repeating: 0.02) }
        let a = lens(1.4) { $0.focus = CGPoint(x: 0.9, y: 0.5) }, l = a.lens!, v = try core.values(p, a, .srgb)
        let m = try XCTUnwrap(p.lensMap(l, wait: true, engine: .shared).map), r = p.lensRadius(l, m) * 1500
        XCTAssertGreaterThan(r, 8)
        // Its brightness is even inside, and ends where it should.
        let middle = at(v, w, 600, 500).y
        XCTAssertGreaterThan(middle, 0.2, "a lamp has to shine")
        var edge = 0
        while at(v, w, 600 + edge, 500).y > (middle + 0.02) / 2 { edge += 1 }
        XCTAssertEqual(Double(edge), r + 3, accuracy: max(r * 0.16, 2.5), "disc of \(edge) pixels")
        XCTAssertEqual(at(v, w, 600 + Int(r * 0.6), 500).y, middle, accuracy: 0.06)
    }
    func testBlurGrowsWithDistanceAndAperture() throws {
        let w = 1200, h = 800
        // Three strips further and further behind the person.
        let p = try photo(w, h, person: { x, _ in x > 0.75 }, depth: { x, y in x > 0.75 ? 1 : y < 0.33 ? 0.8 : y < 0.66 ? 0.5 : 0.1 }) { x, y in x > 900 ? SIMD3(0.6, 0.45, 0.35) : SIMD3(repeating: (x / 4) % 2 == 0 ? 0.3 : 0.7) }
        func contrast(_ v: [Float], _ y: Int) -> Float { var lo: Float = 1, hi: Float = 0; for x in 200..<500 { let c = at(v, w, x, y).y; lo = min(lo, c); hi = max(hi, c) }; return hi - lo }
        let f = CGPoint(x: 0.88, y: 0.5), v = try core.values(p, lens(2.8) { $0.focus = f }, .srgb), wide = try core.values(p, lens(1.2) { $0.focus = f }, .srgb), before = try core.values(p, Adjustments(), .srgb)
        XCTAssertLessThan(contrast(v, 130), contrast(before, 130) + 0.01)
        XCTAssertLessThan(contrast(v, 400), contrast(v, 130) - 0.03); XCTAssertLessThan(contrast(v, 720), contrast(v, 400) - 0.03)
        XCTAssertLessThan(contrast(wide, 130), contrast(v, 130) - 0.03, "wider open, softer")
        // Half the amount, and an aperture that is no wider than the photo's own.
        XCTAssertGreaterThan(contrast(try core.values(p, lens(1.2) { $0.focus = f; $0.strength = 40 }, .srgb), 400), contrast(wide, 400) + 0.03)
        XCTAssertEqual(p.lensRadius(Lens(aperture: 200), try XCTUnwrap(p.lensMap(Lens(aperture: 200), wait: true, engine: .shared).map)), 0)
    }
    func testWhatStandsInFrontCoversSoftly() throws {
        let w = 1200, h = 800
        // In focus: the wall. In front of it a blue post.
        let p = try photo(w, h, person: { _, _ in false }, depth: { x, _ in abs(x - 0.3) < 0.05 ? 1 : 0.4 }) { x, _ in abs(x - 360) < 60 ? SIMD3(0.1, 0.2, 0.8) : SIMD3(0.8, (x / 8) % 2 == 0 ? 0.7 : 0.8, 0.6) }
        let a = lens(1.2) { $0.focus = CGPoint(x: 0.8, y: 0.5) }, v = try core.values(p, a, .srgb), before = try core.values(p, Adjustments(), .srgb)
        XCTAssertLessThan(abs(at(v, w, 1000, 400) - at(before, w, 1000, 400)).max(), 0.02, "the wall stays sharp")
        let out = at(v, w, 432, 400), was = at(before, w, 432, 400)
        XCTAssertLessThan(out.x, was.x - 0.03, "the post spreads over the wall")
        // From the post outwards it only gets lighter: no rim.
        var last: Float = 0
        for x in stride(from: 380, to: 520, by: 6) { let c = at(v, w, x, 400).x; XCTAssertGreaterThan(c, last - 0.03, "rim at \(x)"); last = max(last, c) }
    }
    func testWithARealLensAPersonGetsSofterLittleByLittle() throws {
        let w = 1200, h = 800
        // Somebody who leans back: the top is in focus, the feet are a little further away, and the wall is far behind.
        let p = try photo(w, h, person: { x, _ in abs(x - 0.5) < 0.2 }, depth: { x, y in abs(x - 0.5) < 0.2 ? Float(1 - 0.35 * y) : 0.1 }) { x, y in
            abs(Double(x) / 1200 - 0.5) < 0.2 ? SIMD3(0.7, (x / 4) % 2 == 0 ? 0.3 : 0.6, 0.3) : SIMD3(repeating: (x / 4) % 2 == 0 ? 0.3 : 0.6)
        }
        func contrast(_ v: [Float], _ y: Int, _ xs: Range<Int>) -> Float { var lo: Float = 1, hi: Float = 0; for x in xs { let c = at(v, w, x, y).y; lo = min(lo, c); hi = max(hi, c) }; return hi - lo }
        let real = try core.values(p, lens(1.4) { $0.focus = CGPoint(x: 0.5, y: 0.05); $0.people = false }, .srgb), kept = try core.values(p, lens(1.4) { $0.focus = CGPoint(x: 0.5, y: 0.05) }, .srgb)
        let body = 520..<680, top = contrast(real, 50, body), middle = contrast(real, 380, body), feet = contrast(real, 760, body)
        XCTAssertGreaterThan(top, 0.25, "in focus"); XCTAssertLessThan(middle, top - 0.03); XCTAssertLessThan(feet, middle - 0.03)
        XCTAssertGreaterThan(feet, contrast(real, 760, 100..<200) + 0.02, "not as soft as the wall behind")
        XCTAssertGreaterThan(contrast(kept, 760, body), 0.27, "kept sharp as a whole")
        // The colours of the wall don't shine through the body.
        for y in [200, 400, 600, 760] { XCTAssertEqual(at(real, w, 600, y).x, 0.7, accuracy: 0.03, "see-through at \(y)") }
    }
    func testPiecesFitTogether() throws {
        // Larger than one piece, with fine detail and lights everywhere.
        let w = 4000, h = 2600
        let p = try photo(w, h, person: inMiddle, depth: { self.inMiddle($0, $1) ? 1 : Float(0.6 - 0.5 * $1) }) { x, y in
            x % 500 < 6 && y % 500 < 6 ? SIMD3(1, 0.95, 0.8) : SIMD3(0.3 + 0.2 * Double((x / 40 + y / 40) % 2), 0.4, 0.3 + 0.1 * Double((x / 9) % 2))
        }
        let a = lens(1.4), e = Engine.shared
        let one = try Pass(e.gpu), whole = try e.render(one, p, a, base: p.full()).picture, v = try e.floats(one, whole.tex)
        // The seams lie at 2048. Asked for a part that reaches across them, it is made in one piece.
        let two = try Pass(e.gpu), part = try e.render(two, p, a, base: p.full(), region: CGRect(x: 1900, y: 1900, width: 300, height: 300)).picture, u = try e.floats(two, part.tex)
        var worst: Float = 0
        for y in stride(from: 1905, to: 2195, by: 7) { for x in stride(from: 1905, to: 2195, by: 7) {
            let i = ((y - Int(part.region.minY)) * part.tex.width + x - Int(part.region.minX)) * 4, k = (y * w + x) * 4
            for c in 0..<3 { worst = max(worst, abs(u[i + c] - v[k + c])) }
        } }
        XCTAssertLessThan(worst, 0.012, "a seam, or a part that looks different from the whole")
        for i in stride(from: 0, to: v.count, by: 997) { XCTAssertTrue(v[i].isFinite) }
    }
    func testNothingStrangeInBlack() throws {
        // Black hair in front of a black sky once became coloured stripes, from rounding errors that were divided by almost nothing.
        let w = 900, h = 600
        let p = try photo(w, h, person: inMiddle, depth: { self.inMiddle($0, $1) ? 1 : 0 }) { x, y in SIMD3(repeating: 0.004 + 0.004 * Double((x * 7 + y * 13) % 3)) }
        let v = try core.values(p, lens(0.95), .srgb)
        for i in stride(from: 0, to: v.count, by: 4) { XCTAssertLessThan(max(abs(v[i] - v[i + 1]), abs(v[i + 1] - v[i + 2])), 0.02); if v[i] > 0.08 { XCTFail("light in the dark"); break } }
        // Averages must be exactly nothing where there is nothing, whatever went past before.
        let s = try XCTUnwrap(p.scene()), one = s.blur4((0..<(s.width * s.height)).map { $0 % s.width < 40 ? SIMD4(1234.567, 0.001, 1, 1) : .zero }, 12)
        XCTAssertLessThan(abs(one[s.width * 300 + 700].x), 1e-9)
    }
    func testLensIsSavedAndEveryPhotoKeepsItsOwnFocus() throws {
        var a = lens(1.2) { $0.lights = 80; $0.people = false; $0.strength = 140 }
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)), a)
        var other = Adjustments(); other.lens = Lens(aperture: 2); other.lens?.focus = CGPoint(x: 0.1, y: 0.9)
        let c = other.copyingStyle(from: a)
        XCTAssertEqual(c.lens?.aperture, 1.2); XCTAssertEqual(c.lens?.focus, CGPoint(x: 0.1, y: 0.9)); XCTAssertNil(Adjustments().copyingStyle(from: a).lens?.focus)
        // Edits from before there was a lens, and a lens with fewer settings.
        XCTAssertNil(try JSONDecoder().decode(Adjustments.self, from: Data(#"{"exposure":0.5}"#.utf8)).lens)
        a = try JSONDecoder().decode(Adjustments.self, from: Data(#"{"lens":{"aperture":1.8}}"#.utf8))
        XCTAssertEqual(a.lens, Lens(aperture: 1.8))
    }
    func testTheNetworkSeesWhatIsNear() throws {
        let u = StudioTests.models.appendingPathComponent("Depth.mlmodelc")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: u.path), "no network")
        DepthFinder.modelURL = u; defer { DepthFinder.forgetModel() }
        // A floor that runs towards the horizon: near below, far above.
        let cg = masks.picture(900, 600) { x, y in
            guard y > 300 else { return SIMD3(0.55, 0.7, 0.9) }
            let z = 300.0 / Double(y - 299), u = (Double(x) - 450) * z / 60
            return SIMD3(repeating: (Int(floor(u)) + Int(floor(z * 4))) % 2 == 0 ? 0.25 : 0.75)
        }
        let (v, n) = try XCTUnwrap(DepthFinder.depth(of: cg))
        func row(_ y: Double) -> Float { let j = Int(y * Double(n)) * n; return v[j..<(j + n)].reduce(0, +) / Float(n) }
        XCTAssertTrue(v.allSatisfy { $0.isFinite && $0 >= 0 })
        XCTAssertGreaterThan(row(0.97), row(0.7)); XCTAssertGreaterThan(row(0.7), row(0.2) + 0.05)
    }
}
