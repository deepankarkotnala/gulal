import XCTest
import CoreGraphics
import ImageIO
import simd
@testable import PhoteryCore

/// Best faces: somebody is taken over from another shot. Everything is drawn here, so it is known what the wall behind the old head looks like.
final class GroupTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }

    private let w = 1200, h = 900, F = 140.0, x0 = 600.0, y0 = 400.0
    /// How one shot was taken. All in pixels: where the camera pointed, where the person sat, and how the head was held.
    private struct Shot { var camera = SIMD2<Double>(0, 0), seat = SIMD2<Double>(0, 0), head = SIMD2<Double>(0, 0), eyesOpen = true, light = 1.0, shirt = 0, scarf = false }

    private func wall(_ x: Double, _ y: Double) -> SIMD3<Double> {
        // A ribbon with a pattern in front of a curtain, and a wire across.
        if y > 210, y < 300 { return sin(x / 19) * sin(y / 13) > 0.3 ? SIMD3(0.84, 0.68, 0.14) : SIMD3(0.17, 0.17, 0.19) }
        if abs(y - 520 - x * 0.12) < 2 { return SIMD3(0.75, 0.42, 0.2) }
        return SIMD3(1.0, 0.9, 0.72) * (0.52 + 0.10 * sin(x / 23) + 0.05 * sin(x / 6.7 + 1) + 0.03 * sin(y / 31))
    }
    /// Fabric: patches of different brightness that never repeat.
    private func cloth(_ x: Double, _ y: Double) -> Double {
        func dot(_ i: Int, _ j: Int) -> Double { var s = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ j &* 19_349_663) &* 0x9E37_79B9_7F4A_7C15; s ^= s >> 31; s = s &* 0xBF58_476D_1CE4_E5B9; return Double(s >> 11) / Double(1 << 53) - 0.5 }
        func at(_ x: Double, _ y: Double) -> Double {
            let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), a = x - Double(i), b = y - Double(j), u = a * a * (3 - 2 * a), v = b * b * (3 - 2 * b)
            return (dot(i, j) * (1 - u) + dot(i + 1, j) * u) * (1 - v) + (dot(i, j + 1) * (1 - u) + dot(i + 1, j + 1) * u) * v
        }
        return at(x / 11, y / 11) + 0.8 * at(x / 40 + 7, y / 40)
    }
    /// The person: colour, and how much of the pixel they cover.
    private func person(_ x: Double, _ y: Double, _ s: Shot) -> (SIMD3<Double>, Double) {
        let q = SIMD2(x, y) - s.camera - s.seat, c = q - SIMD2(x0, y0) - s.head
        func edge(_ d: Double) -> Double { min(max(0.5 - d, 0), 1) }                       // d: pixels outside
        let head = (hypot(c.x / (0.54 * F), c.y / ((c.y < 0 ? 0.80 : 0.64) * F)) - 1) * 0.54 * F
        // Some hairs stand out from the head.
        var hair = 0.0
        for k in 0..<7 { let a = -2.5 + Double(k) * 0.32, u = SIMD2(cos(a), sin(a)), t = simd_dot(c, u), side = abs(c.x * u.y - c.y * u.x); if t > 0, t < 0.80 * F + 9 { hair = max(hair, edge(side - 1)) } }
        let cover = max(edge(head), hair)
        if cover > 0 {
            var v = SIMD3(0.74, 0.52, 0.42) + 0.04 * sin(c.x / 17) * cos(c.y / 23)
            if c.y < -0.30 * F || cover <= hair && head > -2 { v = SIMD3(0.10, 0.08, 0.08) + 0.05 * sin(atan2(c.y, c.x) * 60) }
            for e in [-1.0, 1.0] {
                let d = c - SIMD2(e * 0.2 * F, -0.06 * F)
                if s.eyesOpen, hypot(d.x / 14, d.y / 8) < 1 { v = hypot(d.x, d.y) < 5 ? SIMD3(0.05, 0.05, 0.06) : SIMD3(0.95, 0.96, 0.97) } else if !s.eyesOpen, abs(d.x) < 14, abs(d.y) < 1.6 { v = SIMD3(0.25, 0.1, 0.1) }
            }
            if abs(c.x) < 0.17 * F, abs(c.y - 0.42 * F) < 4 { v = SIMD3(0.7, 0.25, 0.28) }
            return (v, cover)
        }
        let neck = max(abs(q.x - x0 - s.head.x * 0.5) - 0.30 * F, y0 + 0.4 * F - q.y, q.y - y0 - 1.3 * F), body = (hypot((q.x - x0) / (1.35 * F), (q.y - y0 - 2.1 * F) / (1.1 * F)) - 1) * 1.1 * F
        if body < 0.5 || s.scarf { let k = s.shirt == 0 ? cloth(q.x, q.y) : sin((q.x + q.y) / 29); return (s.shirt == 0 ? SIMD3(0.24, 0.36, 0.62) + 0.25 * k : SIMD3(0.75, 0.3, 0.25) + 0.2 * k, max(edge(body), s.scarf ? edge(neck) : 0)) }
        return (SIMD3(0.70, 0.48, 0.39), edge(neck))
    }
    private func scene(_ s: Shot, _ x: Int, _ y: Int, people: Bool = true) -> SIMD3<Double> {
        let X = Double(x) + 0.5, Y = Double(y) + 0.5, b = wall(X - s.camera.x, Y - s.camera.y), (c, a) = people ? person(X, Y, s) : (.zero, 0)
        return (b + (c - b) * a) * s.light
    }
    private func group(_ shots: [Shot], props: [CFString: Any] = [:]) throws -> GroupShot {
        let photos = try shots.enumerated().map { n, s in try Photo(url: core.write(masks.picture(w, h) { self.scene(s, $0, $1) }, "group \(n).png", props: props)) }
        let looks = shots.map { s -> GroupShot.Look? in
            let c = SIMD2(x0, y0) + s.camera + s.seat + s.head
            return GroupShot.Look(box: CGRect(x: (c.x - F / 2) / Double(w), y: (c.y - F * 0.65) / Double(h), width: F / Double(w), height: F * 1.3 / Double(h)), score: s.eyesOpen ? 0.6 : -0.4, closed: !s.eyesOpen, soft: false, picture: nil, openness: s.eyesOpen ? 0.3 : 0.05)
        }
        return try GroupShot(photos, people: [GroupShot.Person(id: 0, looks: looks)]) { _, n, x, y in SIMD2(Float(self.person(Double(x), Double(y), shots[n]).1), 0) }
    }
    private func rgb(_ px: [UInt8], _ x: Int, _ y: Int) -> SIMD3<Double> { let i = (y * w + x) * 4; return SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2])) / 255 }
    private func far(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { let d = abs(a - b); return max(d.x, d.y, d.z) }
    /// Where the eyes are, and how many white pixels they have.
    private func eyes(_ px: [UInt8]) -> (at: SIMD2<Double>, count: Int) { var n = 0, c = SIMD2<Double>.zero; for y in 310..<480 { for x in 460..<740 where rgb(px, x, y).min() > 0.88 { n += 1; c += SIMD2(Double(x) + 0.5, Double(y) + 0.5) } }; return (c / Double(max(n, 1)), n) }
    /// How much of the wall is wrong where nobody is any more: the share of pixels, and how far off they are on average.
    private func wrong(_ px: [UInt8], _ shots: [Shot]) -> (share: Double, mean: Double, count: Int) {
        // The new head where it came to lie, with some room, because it may be turned or enlarged a little.
        var there = shots[0]; there.head = eyes(px).at - SIMD2(x0, y0 - 0.06 * F) - there.seat - there.camera
        func near(_ x: Int, _ y: Int, _ s: Shot, _ r: Double) -> Bool { for a in stride(from: 0.0, to: 6.28, by: 0.52) { if person(Double(x) + 0.5 + cos(a) * r, Double(y) + 0.5 + sin(a) * r, s).1 > 0.02 { return true } }; return person(Double(x) + 0.5, Double(y) + 0.5, s).1 > 0.02 }
        var bad = 0, sum = 0.0, n = 0
        for y in stride(from: 250, to: 460, by: 2) { for x in stride(from: 440, to: 760, by: 2) where near(x, y, shots[0], 2) && !near(x, y, there, 8) {
            let d = far(rgb(px, x, y), scene(shots[0], x, y, people: false)); n += 1; sum += d; if d > 0.12 { bad += 1 }
        } }
        return (Double(bad) / Double(max(n, 1)), sum / Double(max(n, 1)), n)
    }

    func testAFaceFromAnotherShotGoesInWithoutATrace() throws {
        // The camera moved a little, the light changed, and the head was held differently.
        let shots = [Shot(eyesOpen: false), Shot(camera: SIMD2(9, -5), seat: SIMD2(4, 1), head: SIMD2(-34, 6), light: 0.93)]
        let g = try group(shots)
        XCTAssertEqual(g.suggestion(main: 0), [0: 1]); XCTAssertEqual(g.match(person: 0, from: 1, into: 0), .good)
        let before = core.pixels(try XCTUnwrap(g.preview(main: 0, [:]))), px = core.pixels(try XCTUnwrap(g.preview(main: 0, [0: 1])))
        XCTAssertEqual(eyes(before).count, 0); XCTAssertGreaterThan(eyes(px).count, 250, "the eyes aren't open")
        // Where the old head was, there is the wall, with ribbon and curtain in their places.
        let v = wrong(px, shots)
        XCTAssertGreaterThan(v.count, 150); XCTAssertLessThan(v.share, 0.01, "something of the old head is left"); XCTAssertLessThan(v.mean, 0.01)
        // Nothing else changes, not even by one step.
        let r = try XCTUnwrap(g.changed(main: 0, [0: 1]).first)
        XCTAssertTrue(r.contains(CGPoint(x: x0 / Double(w), y: y0 / Double(h))))
        var other = 0
        for y in 0..<h { for x in 0..<w where !r.contains(CGPoint(x: (Double(x) + 0.5) / Double(w), y: (Double(y) + 0.5) / Double(h))) { let i = (y * w + x) * 4; if px[i] != before[i] || px[i + 1] != before[i + 1] || px[i + 2] != before[i + 2] { other += 1 } } }
        XCTAssertEqual(other, 0)
    }
    func testAThirdShotShowsWhatIsHiddenInBoth() throws {
        // The person moved with the seat, so that both shots hide the same bit of the wall. The third one shows it.
        let shots = [Shot(eyesOpen: false), Shot(camera: SIMD2(3, 2), seat: SIMD2(34, 0), head: SIMD2(-34, 2)), Shot(camera: SIMD2(-4, 1), seat: SIMD2(-8, 0), head: SIMD2(-120, 8), eyesOpen: false)]
        let v = wrong(core.pixels(try XCTUnwrap(try group(shots).preview(main: 0, [0: 1]))), shots)
        XCTAssertGreaterThan(v.count, 150); XCTAssertLessThan(v.share, 0.01); XCTAssertLessThan(v.mean, 0.01)
    }
    /// Several people in every shot, the last one in front.
    private func scene(_ s: [Shot], _ x: Int, _ y: Int, without: Int? = nil) -> SIMD3<Double> {
        let X = Double(x) + 0.5, Y = Double(y) + 0.5
        return s.indices.filter { $0 != without }.reduce(wall(X - s[0].camera.x, Y - s[0].camera.y)) { let (c, a) = person(X, Y, s[$1]); return $0 + (c - $0) * a }
    }
    private func crowd(_ shots: [[Shot]]) throws -> GroupShot {
        let photos = try shots.enumerated().map { n, s in try Photo(url: core.write(masks.picture(w, h) { self.scene(s, $0, $1) }, "crowd \(n).png")) }
        let people = shots[0].indices.map { p in GroupShot.Person(id: p, looks: shots.map { s in
            let c = SIMD2(x0, y0) + s[p].camera + s[p].seat + s[p].head
            return GroupShot.Look(box: CGRect(x: (c.x - F / 2) / Double(w), y: (c.y - F * 0.65) / Double(h), width: F / Double(w), height: F * 1.3 / Double(h)), score: s[p].eyesOpen ? 0.6 : -0.4, closed: !s[p].eyesOpen, soft: false, picture: nil, openness: s[p].eyesOpen ? 0.3 : 0.05)
        }) }
        return try GroupShot(photos, people: people) { p, n, x, y in
            // How much of everybody can be seen here: whoever sits in front hides the others.
            var free = 1.0, mine = 0.0
            for q in shots[n].indices.reversed() { let c = self.person(Double(x), Double(y), shots[n][q]).1 * free; free -= c; if q == p { mine = c } }
            return SIMD2(Float(1 - free), free < 1 ? Float(1 - mine / (1 - free)) : 0)
        }
    }
    private func off(_ a: [UInt8], _ b: [UInt8], _ i: Int) -> Int { max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2]))) }

    func testNeighboursCanBeTakenFromOtherShotsTogether() throws {
        // Two who sit close together, the right one in front. Both sat differently in the other shots.
        let left = SIMD2(-88.0, 0), right = SIMD2(88.0, 12)
        let shots: [[Shot]] = [
            [Shot(seat: left, eyesOpen: false), Shot(seat: right, eyesOpen: false)],
            [Shot(camera: SIMD2(5, -3), seat: left + SIMD2(-14, 5), head: SIMD2(-22, 3)), Shot(camera: SIMD2(5, -3), seat: right + SIMD2(12, 4), head: SIMD2(20, 2))],
            [Shot(camera: SIMD2(-6, 2), seat: left + SIMD2(9, -4), head: SIMD2(-28, 0)), Shot(camera: SIMD2(-6, 2), seat: right + SIMD2(10, -5), head: SIMD2(24, 5))]]
        let g = try crowd(shots)
        for p in 0..<2 { for n in 1...2 { XCTAssertNotEqual(g.match(person: p, from: n, into: 0), .no, "person \(p) from shot \(n)") } }
        let main = core.pixels(try XCTUnwrap(g.preview(main: 0, [:])))
        for (m, n) in [(1, 1), (1, 2), (2, 1)] {
            let one = core.pixels(try XCTUnwrap(g.preview(main: 0, [0: m]))), two = core.pixels(try XCTUnwrap(g.preview(main: 0, [1: n]))), both = core.pixels(try XCTUnwrap(g.preview(main: 0, [0: m, 1: n])))
            let areas = [0: m, 1: n].flatMap { g.changed(main: 0, [$0.key: $0.value]) }, shared = areas[0].intersection(areas[1])
            var wrong = 0, met = 0, lost = 0
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4, a = off(one, main, i), b = off(two, main, i), at = CGPoint(x: (Double(x) + 0.5) / Double(w), y: (Double(y) + 0.5) / Double(h))
                // What only one of them changes looks as if nobody else had been exchanged. A strip that no shot shows is made up, and never comes out quite the same.
                if a > 0, b == 0 { if off(both, one, i) > 16 { wrong += 1 }; if a > 12, shared.contains(at) { met += 1 } }
                if b > 0, a == 0 { if off(both, two, i) > 16 { wrong += 1 }; if b > 12, shared.contains(at) { met += 1 } }
                if a == 0, b == 0, off(both, main, i) > 0 { lost += 1 }
            } }
            XCTAssertGreaterThan(met, 400, "they don't come close enough to test anything"); XCTAssertLessThan(wrong, 12, "\(m), \(n): one of them brings the old neighbour back"); XCTAssertEqual(lost, 0)
            // Nobody loses a part of the face to the wall behind the other one.
            for p in 0..<2 {
                let s = shots[p == 0 ? m : n][p], v = p == 0 ? one : two, c = SIMD2(x0, y0) + s.seat + s.head
                var bad = 0; for y in Int(c.y - 0.6 * F)..<Int(c.y + 0.45 * F) { for x in Int(c.x - 0.35 * F)..<Int(c.x + 0.35 * F) where off(both, v, (y * w + x) * 4) > 1 { bad += 1 } }
                XCTAssertEqual(bad, 0, "the face of person \(p)")
            }
        }
        // At full size it is the same picture.
        let u = g.freeName(main: 0); try g.write(main: 0, [0: 1, 1: 2], to: u)
        let a = core.pixels(try XCTUnwrap(g.preview(main: 0, [0: 1, 1: 2]))), b = try Engine.shared.pixels(try Photo(url: u), Adjustments(), longSide: CGFloat(w), space: .srgb, text: false).pixels
        var sum = 0.0, far = 0; for i in stride(from: 0, to: a.count, by: 4) { let d = off(a, b, i); sum += Double(d); if d > 24 { far += 1 } }
        XCTAssertLessThan(sum / Double(w * h), 0.4, "it doesn't look like the preview"); XCTAssertLessThan(far, 60)
    }
    func testWhoeverStandsBehindIsNotSeenTwice() throws {
        // The shoulder of somebody behind is partly hidden by the old head. In the other shot it shows more, but in another place.
        let shots: [[Shot]] = [
            [Shot(seat: SIMD2(128, -96)), Shot(eyesOpen: false)],
            [Shot(camera: SIMD2(4, -2), seat: SIMD2(140, -112)), Shot(camera: SIMD2(4, -2), seat: SIMD2(2, 1), head: SIMD2(-36, 5))]]
        let g = try crowd(shots); XCTAssertNotEqual(g.match(person: 1, from: 1, into: 0), .no)
        let px = core.pixels(try XCTUnwrap(g.preview(main: 0, [1: 1])))
        XCTAssertGreaterThan(eyes(px).count, 250)
        var there = shots[0][1]; there.head = eyes(px).at - SIMD2(x0, y0 - 0.06 * F)
        func near(_ x: Int, _ y: Int, _ s: Shot, _ r: Double) -> Bool { stride(from: 0.0, to: 6.28, by: 0.52).contains { person(Double(x) + 0.5 + cos($0) * r, Double(y) + 0.5 + sin($0) * r, s).1 > 0.02 } }
        // Where the old head was, there is what stood behind it in this shot: shoulder and wall, each in its place.
        var bad = 0, n = 0, shoulder = 0
        for y in stride(from: 250, to: 470, by: 2) { for x in stride(from: 440, to: 760, by: 2) where near(x, y, shots[0][1], 2) && !near(x, y, there, 8) {
            n += 1; if person(Double(x), Double(y), shots[0][0]).1 > 0.5 { shoulder += 1 }
            if far(rgb(px, x, y), scene(shots[0], x, y, without: 1)) > 0.14 { bad += 1 }
        } }
        XCTAssertGreaterThan(n, 150); XCTAssertGreaterThan(shoulder, 60, "nobody stands behind")
        // The tips of two hairs may stay on the other face.
        XCTAssertLessThan(Double(bad) / Double(n), 0.08)
    }
    func testNobodyIsPutTogetherFromTwoPoses() throws {
        // Something that reaches up to the chin and lies quite differently.
        let g = try group([Shot(eyesOpen: false, scarf: true), Shot(camera: SIMD2(5, 0), seat: SIMD2(25, 10), head: SIMD2(20, 5), shirt: 1, scarf: true)])
        XCTAssertEqual(g.match(person: 0, from: 1, into: 0), .no); XCTAssertEqual(g.suggestion(main: 0), [:], "that would show")
        XCTAssertEqual(g.match(person: 0, from: 0, into: 0), .good)
        // Once nobody waits for it any more, nothing new is worked out.
        g.end(); XCTAssertEqual(g.match(person: 0, from: 0, into: 1), .no)
    }
    func testTheNewPhotoIsWrittenAtFullSizeWithItsCameraData() throws {
        let shots = [Shot(eyesOpen: false), Shot(camera: SIMD2(6, -3), head: SIMD2(-20, 4))]
        let g = try group(shots, props: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test 1", kCGImagePropertyTIFFOrientation: 1], kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [320]]])
        let u = g.freeName(main: 0)
        XCTAssertEqual(u.lastPathComponent, "group 0 best faces.tif", "from a photo without losses comes one without losses"); XCTAssertEqual(u.deletingLastPathComponent().path, g.urls[0].deletingLastPathComponent().path)
        XCTAssertEqual(try g.write(main: 0, [0: 1], to: u), 0)
        XCTAssertEqual(g.freeName(main: 0).lastPathComponent, "group 0 best faces 2.tif")
        let p = try Photo(url: u); XCTAssertEqual(p.size, CGSize(width: w, height: h))
        XCTAssertEqual((p.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] as? String, "Test 1")
        let a = core.pixels(try XCTUnwrap(g.preview(main: 0, [0: 1]))), b = try Engine.shared.pixels(p, Adjustments(), longSide: CGFloat(w), space: .srgb, text: false).pixels
        var sum = 0.0; for i in stride(from: 0, to: a.count, by: 4) { sum += Double(abs(Int(a[i]) - Int(b[i]))) }
        XCTAssertLessThan(sum / Double(w * h), 0.35, "it doesn't look like the preview")
        // The same part as in the window, seen closely.
        let d = try XCTUnwrap(try g.detail(main: 0, [0: 1], person: 0)); XCTAssertEqual(Double(d.after.width), d.area.width * Double(w), accuracy: 1.5); XCTAssertNotEqual(core.pixels(d.before), core.pixels(d.after))
        XCTAssertEqual(try core.pixels(XCTUnwrap(try g.detail(main: 0, [:], person: 0)).after), core.pixels(d.before))
    }
    func testAPhotoOfSomethingElseIsLeftOut() throws {
        func write(_ n: String, _ s: Shot) -> URL { core.write(masks.picture(w, h) { self.scene(s, $0, $1) }, n) }
        let a = write("a.png", Shot()), b = write("b.png", Shot(camera: SIMD2(14, -9), head: SIMD2(10, 0))), c = write("c.png", Shot(camera: SIMD2(-12, 6)))
        let odd = core.write(masks.picture(w, h) { x, y in SIMD3(0.3, 0.5, 0.8) * (0.5 + 0.5 * sin(Double(x * x) / 40_000 + Double(y) / 90)) }, "odd.png")
        for list in [[odd, a, b, c], [a, odd, b, c], [a, b, c, odd]] { let g = try GroupShot(list); XCTAssertEqual(g.others, [odd]); XCTAssertEqual(g.urls, list.filter { $0 != odd }) }
        XCTAssertThrowsError(try GroupShot([a, odd]))
    }

    // MARK: Movement

    func testMovementIsMeasuredToAFractionOfAPixel() {
        let w = 260, h = 200
        func v(_ x: Double, _ y: Double) -> Float { Float(0.5 + 0.2 * sin(x / 5.1) * cos(y / 6.3) + 0.2 * sin((x + y) / 13)) }
        let a = (0..<(w * h)).map { v(Double($0 % w), Double($0 / w)) }, b = (0..<(w * h)).map { v(Double($0 % w) - 7.4, Double($0 / w) + 3.2) }
        let f = Motion.flow(a, b, w, h).flow
        for y in stride(from: 30, to: 170, by: 10) { for x in stride(from: 30, to: 230, by: 10) { XCTAssertLessThan(simd_distance(f[y * w + x], SIMD2(7.4, -3.2)), 0.15) } }
    }
    func testTheWallIsMeasuredWithoutThePersonInFrontOfIt() {
        let w = 260, h = 200
        func wall(_ x: Double, _ y: Double) -> Float { Float(0.5 + 0.2 * sin(x / 5.1) * cos(y / 6.3) + 0.2 * sin((x + y) / 13)) }
        func shot(_ dx: Double, _ px: Double) -> ([Float], [Float]) {
            var v: [Float] = [], use: [Float] = []
            for i in 0..<(w * h) { let x = Double(i % w), y = Double(i / w), on = hypot(x - px, y - 110) < 48; v.append(on ? Float(0.5 + 0.4 * sin((x - px) / 3) * sin(y / 4)) : wall(x - dx, y)); use.append(hypot(x - px, y - 110) < 50 ? 0 : 1) }
            return (v, use)
        }
        // The wall goes one way, the person the other way.
        let (a, ua) = shot(0, 130), (b, ub) = shot(3, 118), f = Motion.flow(a, b, w, h, use: (ua, ub)).flow
        for (x, y) in [(40, 60), (76, 110), (184, 110), (130, 50), (220, 160)] { XCTAssertLessThan(simd_distance(f[y * w + x], SIMD2(3, 0)), 0.35, "at \(x), \(y)") }
    }
}
