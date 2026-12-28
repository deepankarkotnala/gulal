import XCTest
import CoreGraphics
import simd
@testable import PhoteryCore

/// The healing brush. Every picture is drawn here, so that what lies behind a flaw is known.
final class HealTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func photo(_ w: Int, _ h: Int, _ f: (Int, Int) -> SIMD3<Double>) throws -> Photo {
        let p = try Photo(url: core.write(masks.picture(w, h, f), "\(UUID().uuidString).png"))
        // Nobody is in it, unless a test puts someone there.
        if let s = p.scene() { s._person = [Float](repeating: 0, count: s.width * s.height); s._each = [] }
        return p
    }
    private func put(_ p: Photo, _ who: (Double, Double) -> Bool) throws {
        let s = try XCTUnwrap(p.scene())
        s._person = (0..<(s.width * s.height)).map { who((Double($0 % s.width) + 0.5) / Double(s.width), (Double($0 / s.width) + 0.5) / Double(s.height)) ? 1 : 0 }
    }
    private func at(_ v: [Float], _ w: Int, _ x: Int, _ y: Int) -> SIMD3<Float> { let i = (y * w + x) * 4; return SIMD3(v[i], v[i + 1], v[i + 2]) }
    private func far(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = abs(a - b); return max(d.x, d.y, d.z) }
    /// Painted in a spiral around a place, in pixels.
    private func scribble(_ x: Double, _ y: Double, _ r: Double, brush: Double, _ w: Int, _ h: Int) -> Retouch.Removal {
        var p: [Float] = []
        for i in 0..<30 { let t = Double(i) / 29, a = t * 12; p += [Float((x + cos(a) * r * t) / Double(w)), Float((y + sin(a) * r * t) / Double(h))] }
        return .init(strokes: [.init(points: p, radius: Float(brush / Double(max(w, h))), softness: 0, erases: false)])
    }
    private func dab(_ x: Double, _ y: Double, _ r: Double, _ w: Int, _ h: Int) -> Retouch.Removal { .init(strokes: [.init(points: [Float(x / Double(w)), Float(y / Double(h))], radius: Float(r / Double(max(w, h))), softness: 0, erases: false)]) }
    private func grain(_ x: Int, _ y: Int) -> Double { var s = UInt64(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663) &* 0x9E37_79B9_7F4A_7C15; s ^= s >> 31; s = s &* 0xBF58_476D_1CE4_E5B9; return Double(s >> 11) / Double(1 << 53) - 0.5 }
    private func healed(_ p: Photo, _ r: [Retouch.Removal], _ f: (inout Adjustments) -> Void = { _ in }) throws -> [Float] { var a = Adjustments(); f(&a); a.retouch.removals = r; p.prepare(a); return try core.values(p, a, .srgb) }
    private func fade(_ d: Double, _ r: Double) -> Double { let t = min(max((1 - d / r) / 0.65, 0), 1); return t * t * (3 - 2 * t) }

    func testTheFaintGlowOfASpotGoesToo() throws {
        let w = 900, h = 700
        func sky(_ x: Int, _ y: Int) -> SIMD3<Double> { SIMD3(0.35, 0.52, 0.75) + 0.2 * Double(y) / 700 }
        let p = try photo(w, h) { x, y in let k = self.fade(hypot(Double(x) - 450, Double(y) - 330), 90); return sky(x, y) * (1 - k) + k }
        // Only the bright middle is painted. What is left outside would be a ring.
        let v = try healed(p, [scribble(450, 330, 40, brush: 30, w, h)]), clean = try core.values(photo(w, h, sky), Adjustments(), .srgb)
        for x in stride(from: 340, through: 560, by: 5) { XCTAssertLessThan(far(at(v, w, x, 330), at(clean, w, x, 330)), 0.015, "something is left at \(x)") }
    }
    func testAGlowIsFoundInFrontOfClouds() throws {
        let w = 1000, h = 800
        func clouds(_ x: Int, _ y: Int) -> SIMD3<Double> { let a = Double(x) / 71, b = Double(y) / 47; return SIMD3(0.55, 0.66, 0.8) + 0.10 * sin(a + sin(b)) * cos(b * 1.3 - a * 0.4) }
        let p = try photo(w, h) { x, y in let k = self.fade(hypot(Double(x) - 500, Double(y) - 400), 85); return clouds(x, y) * (1 - k) + SIMD3(1, 0.45, 0.15) * k }
        let v = try healed(p, [scribble(500, 400, 38, brush: 28, w, h)])
        // Clouds may come out differently, but nothing may be orange, inside or around.
        for y in stride(from: 300, through: 500, by: 10) { for x in stride(from: 400, through: 600, by: 10) { let c = at(v, w, x, y); XCTAssertGreaterThan(c.z - c.x, 0.17, "orange at \(x), \(y)") } }
    }
    func testADabTakesTheFlawAndLeavesTheRimBesideIt() throws {
        let w = 800, h = 600
        func skin(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let line = abs(Double(y) - 280 - 0.004 * pow(Double(x) - 400, 2)) < 4
            return (line ? SIMD3(0.2, 0.26, 0.24) : SIMD3(0.82, 0.62, 0.52) - 0.05 * Double(x) / 800) + 0.02 * self.grain(x, y)
        }
        // A mole that touches the rim of a pair of glasses, and a click that covers both.
        let p = try photo(w, h) { x, y in hypot(Double(x) - 400, Double(y) - 293) < 9 && y > 285 ? SIMD3(0.28, 0.16, 0.12) : skin(x, y) }
        let v = try healed(p, [dab(402, 291, 19, w, h)]), clean = try core.values(photo(w, h, skin), Adjustments(), .srgb)
        for x in stride(from: 380, through: 424, by: 4) { XCTAssertLessThan(at(v, w, x, 280).x, 0.4, "the rim is broken at \(x)") }
        for (x, y) in [(400, 294), (396, 297), (404, 298)] { XCTAssertLessThan(far(at(v, w, x, y), at(clean, w, x, y)), 0.08, "the mole is still there") }
        // Painted once more, everything goes: now the rim is meant.
        let again = Retouch.Removal(strokes: dab(402, 291, 19, w, h).strokes + dab(400, 283, 17, w, h).strokes), u = try healed(p, [again])
        XCTAssertGreaterThan(far(at(u, w, 400, 293), at(v, w, 400, 293)) + far(at(u, w, 400, 281), at(v, w, 400, 281)) + Float(try XCTUnwrap(p.patch(for: again, wait: true, engine: .shared)).hole.count(where: { $0 })) / 2000, 0.3)
    }
    func testWhoStandsBesideItStaysExactlyAsTheyAre() throws {
        let w = 1000, h = 800
        // Dark hair in front of a light sky, with an edge two pixels wide, and an orange glow behind it.
        func hair(_ x: Int, _ y: Int) -> Double { min(max((240 - hypot(Double(x) - 500, Double(y) - 640)) / 2 + 0.5, 0), 1) }
        func scene(_ x: Int, _ y: Int, glow: Bool) -> SIMD3<Double> {
            let k = glow ? self.fade(hypot(Double(x) - 520, Double(y) - 380), 80) : 0, sky = ColorMath.decode(SIMD3(0.86, 0.9, 0.95)) * (1 - k) + ColorMath.decode(SIMD3(1, 0.55, 0.2)) * k, own = ColorMath.decode(SIMD3(0.13, 0.11, 0.1) + 0.05 * self.grain(x / 2, y))
            return ColorMath.encode(sky * (1 - hair(x, y)) + own * hair(x, y))
        }
        let p = try photo(w, h) { x, y in scene(x, y, glow: true) }, clean = try core.values(photo(w, h) { x, y in scene(x, y, glow: false) }, Adjustments(), .srgb)
        // The outline is only known roughly.
        try put(p) { hypot($0 * 1000 - 500, $1 * 800 - 640) < 243 }
        let v = try healed(p, [scribble(520, 380, 36, brush: 30, w, h)])
        for a in stride(from: -0.35, through: 0.55, by: 0.05) { for r in [200.0, 228, 236, 239, 241, 244, 252, 275, 300, 330] {
            let x = Int(500 + sin(a) * r), y = Int(640 - cos(a) * r)
            XCTAssertLessThan(far(at(v, w, x, y), at(clean, w, x, y)), r > 230 && r < 246 ? 0.16 : 0.05, "at \(x), \(y), \(r) from the middle")
        } }
    }
    func testHealingReachesWhatOnlyAnEditShows() throws {
        let w = 1000, h = 700
        // The photo itself is clean. A small round mask makes a bright spot in it.
        let p = try photo(w, h) { x, y in SIMD3(0.35, 0.5, 0.42) + 0.12 * Double(x) / 1000 + 0.02 * self.grain(x, y) }, plain = try core.values(p, Adjustments(), .srgb)
        var m = Mask(.radial); m.exposure = 1.8; m.shape = [0.5, 0.5, 0.05, 0.05, 0, 0.6]
        var a = Adjustments(); a.masks = [m]
        XCTAssertGreaterThan(at(try core.values(p, a, .srgb), w, 500, 350).y, at(plain, w, 500, 350).y + 0.2)
        a.retouch.removals = [scribble(500, 350, 30, brush: 26, w, h)]
        XCTAssertFalse(p.isSettled(a)); p.prepare(a); XCTAssertTrue(p.isSettled(a)); XCTAssertTrue(p.isHealed(a.retouch.removals[0], a))
        let v = try core.values(p, a, .srgb)
        for x in stride(from: 430, through: 570, by: 10) { XCTAssertLessThan(far(at(v, w, x, 350), at(plain, w, x, 350)), 0.05, "the spot is still there at \(x)") }
        // When the mask is changed it is worked out again; until then the last result is shown.
        a.masks[0].exposure = 1; XCTAssertFalse(p.isSettled(a)); p.settle(a); XCTAssertTrue(p.isSettled(a))
        // Without anything on top, one repair is enough.
        a.masks = []; XCTAssertTrue(p.isSettled(a))
    }
    func testNoOldSkyIsLeftInTheNewOne() throws {
        let w = 900, h = 600
        // A bird in front of a grey sky. The mask of the sky has a gap where it is.
        func bird(_ x: Double, _ y: Double) -> Bool { hypot((x - 450) / 40, (y - 160) / 18) < 1 }
        let p = try photo(w, h) { x, y in bird(Double(x), Double(y)) ? SIMD3(0.12, 0.12, 0.14) : y < 380 ? SIMD3(0.72, 0.74, 0.77) : SIMD3(0.2, 0.28, 0.16) }
        let s = try XCTUnwrap(p.scene()), m = (0..<(s.width * s.height)).map { i -> Float in let x = (Double(i % s.width) + 0.5) / Double(s.width) * 900, y = (Double(i / s.width) + 0.5) / Double(s.height) * 600; return y < 378 && !bird(x, y) ? 1 : 0 }
        p.masksReady["sky-"] = .some(try s.upload(s.follow(m, radius: 4, epsilon: 4e-4))); p._skyInfo = s.skyShape(m)
        let v = try healed(p, [scribble(450, 160, 24, brush: 26, w, h)]) { $0.sky = Sky(id: "plain-blue"); $0.sky?.light = 0 }
        for x in stride(from: 380, through: 520, by: 10) { XCTAssertLessThan(far(at(v, w, x, 160), at(v, w, 200, 160)), 0.02, "a piece of the old sky at \(x)") }
    }
    func testPiecesMeetWithoutASeam() throws {
        let w = 1000, h = 700
        func clouds(_ x: Int, _ y: Int) -> SIMD3<Double> { SIMD3(0.5, 0.62, 0.78) + 0.12 * sin(Double(x) / 90 + 2 * sin(Double(y) / 60)) + 0.05 * cos(Double(y) / 35) }
        let p = try photo(w, h) { x, y in hypot(Double(x) - 500, Double(y) - 350) < 70 ? SIMD3(0.1, 0.1, 0.1) : clouds(x, y) }, v = try healed(p, [scribble(500, 350, 60, brush: 24, w, h)])
        var step: Float = 0
        for y in 240..<460 { for x in 380..<620 { step = max(step, far(at(v, w, x, y), at(v, w, x + 1, y)), far(at(v, w, x, y), at(v, w, x, y + 1))) } }
        XCTAssertLessThan(step, 0.03, "there is an edge in the clouds")
    }
    func testOneFlawIsNeverRepairedWithAnother() throws {
        let w = 700, h = 500, dots = [(200.0, 250.0), (260.0, 250.0), (320.0, 250.0), (230.0, 300.0), (290.0, 300.0)]
        let p = try photo(w, h) { x, y in dots.contains { hypot(Double(x) - $0.0, Double(y) - $0.1) < 7 } ? SIMD3(0.75, 0.25, 0.22) : SIMD3(0.8, 0.62, 0.52) + 0.03 * self.grain(x, y) }
        let v = try healed(p, dots.map { dab($0.0 + 2, $0.1 - 1, 13, w, h) })
        for y in 235...315 { for x in 185...335 { XCTAssertGreaterThan(at(v, w, x, y).y, 0.5, "red at \(x), \(y)") } }
    }

    // MARK: What brought the spots

    func testAWhiteCloudNextToAHeadIsSky() throws {
        let w = 1200, h = 900
        func head(_ x: Double, _ y: Double) -> Bool { hypot(x - 0.5, (y - 0.75) * 0.75) < 0.2 || y > 0.9 }
        // Grey clouds with a white band that ends at the head, and a light door in a brown house that has the colour of the sky.
        let p = try photo(w, h) { x, y in
            let u = Double(x) / 1200, v = Double(y) / 900
            if head(u, v) { return SIMD3(0.12, 0.1, 0.1) }
            if u > 0.8, v > 0.5 { return u > 0.86 && u < 0.93 && v > 0.6 && v < 0.8 ? SIMD3(0.62, 0.7, 0.8) : SIMD3(0.45, 0.33, 0.25) }
            let band = exp(-pow((v - 0.68) / 0.035, 2)); return SIMD3(0.62, 0.70, 0.80) * (1 - band) + SIMD3(0.93, 0.96, 0.99) * band
        }
        try put(p, head)
        let s = try XCTUnwrap(p.scene())
        // What the network would say: roughly right, with a border that is a little off.
        s._labels = (0..<(448 * 448)).map { let u = (Double($0 % 448) + 0.5) / 448, v = (Double($0 / 448) + 0.5) / 448; return hypot(u - 0.5, (v - 0.75) * 0.75) < 0.205 || v > 0.9 ? 1 : u > 0.8 && v > 0.5 ? 2 : 187 }
        let m = try XCTUnwrap(s.skyMask())
        func value(_ u: Double, _ v: Double) -> Float { m[Int(v * Double(s.height)) * s.width + Int(u * Double(s.width))] }
        for u in stride(from: 0.05, through: 0.29, by: 0.01) { XCTAssertGreaterThan(value(u, 0.68), 0.97, "the cloud isn't sky at \(u)") }
        XCTAssertLessThan(value(0.5, 0.7), 0.02); XCTAssertLessThan(value(0.895, 0.7), 0.05, "the door"); XCTAssertLessThan(value(0.83, 0.7), 0.05)
    }
    func testCloudsAndSkyBesideAHeadDoNotGlow() throws {
        let w = 1200, h = 800
        func head(_ x: Double, _ y: Double) -> Bool { hypot(x - 0.5, y - 0.7) < 0.22 }
        let p = try photo(w, h) { x, y in head(Double(x) / 1200, Double(y) / 800) ? SIMD3(0.1, 0.09, 0.09) : y > 90 && y < 130 ? SIMD3(0.95, 0.97, 1.0) : SIMD3(0.90, 0.92, 0.95) }
        try put(p, head); let s = try XCTUnwrap(p.scene())
        s._depth = (0..<(s.width * s.height)).map { head((Double($0 % s.width) + 0.5) / Double(s.width), (Double($0 / s.width) + 0.5) / Double(s.height)) ? 1 : 0.02 }
        var a = Adjustments(), l = Lens(aperture: 1.2); l.focus = CGPoint(x: 0.5, y: 0.7); a.lens = l
        p.prepare(a)
        let v = try core.values(p, a, .srgb)
        for (x, y) in [(100, 110), (300, 110), (600, 260), (600, 330), (300, 500), (330, 560)] { let c = at(v, w, x, y); XCTAssertLessThan(c.x, 0.965, "it glows at \(x), \(y)"); XCTAssertGreaterThan(c.x, 0.87) }
        XCTAssertLessThan(far(at(v, w, 600, 340), at(v, w, 60, 400)), 0.03, "a ring around the head")
    }
    func testEditsFromEarlierVersionsStillWork() throws {
        let old = #"{"retouch":{"removals":[{"id":"6E1C9B6A-0000-4000-8000-000000000001","strokes":[{"points":[0.5,0.5],"radius":0.02,"softness":0,"erases":false}]}],"spots":[{"id":"6E1C9B6A-0000-4000-8000-000000000002","x":0.2,"y":0.2,"radius":0.01,"dx":0.03,"dy":0}]}}"#
        let a = try JSONDecoder().decode(Adjustments.self, from: Data(old.utf8))
        XCTAssertEqual(a.retouch.removals.count, 1); XCTAssertEqual(a.retouch.spots.count, 1); XCTAssertFalse(a.retouch.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)), a)
    }
}
