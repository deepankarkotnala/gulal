import XCTest
import CoreGraphics
import simd
@testable import PhoteryCore

/// Looks that suit a photo, and what is learned from choices.
final class AdvisorTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private typealias T = LookAdvisor.Traits
    private let portrait = T([0.9, 0.2, 0.6, 0.7, 0.6, 0.4, 0.1, 0, 0.1, 0.2]), night = T([0, 0, 0.15, 0.8, 0.4, 0.3, 0.8, 0.3, 0, 0])
    /// Somebody in front of leaves and a white wall.
    private func photo() throws -> Photo {
        try Photo(url: core.write(masks.picture(900, 600) { x, y in
            if hypot(Double(x) - 450, (Double(y) - 260) * 0.8) < 130 { return SIMD3(0.76, 0.56, 0.44) + 0.03 * sin(Double(x) / 20) }
            return x < 300 ? SIMD3(0.92, 0.92, 0.91) : SIMD3(0.25, 0.42, 0.20) + 0.12 * sin(Double(x) / 13) * cos(Double(y) / 17)
        }, "p.png"))
    }
    private let faces = [CGRect(x: 0.38, y: 0.23, width: 0.24, height: 0.42)]

    func testGreenSkinAndLostLightCount() throws {
        let p = try photo(), px = try Engine.shared.pixels(p, Adjustments(), longSide: 96, space: .srgb, text: false), s = LookAdvisor.sample(px.pixels, px.width, px.height, faces: faces), t = LookAdvisor.traits(s, faces: faces)
        XCTAssertGreaterThan(s.skin.filter { $0 }.count, 60); XCTAssertGreaterThan(t.v[0], 0.8); XCTAssertGreaterThan(t.v[8], 0.3, "leaves")
        func judge(_ f: (SIMD3<Float>, Bool) -> SIMD3<Float>) -> Float { LookAdvisor.judge(s, zip(s.lab, s.skin).map(f), t, group: "Portrait") }
        let gentle = judge { p, _ in SIMD3(p.x, p.y + 0.01, p.z + 0.02) }
        XCTAssertGreaterThan(gentle, judge { p, _ in p }, "a look that does nothing isn't needed")
        XCTAssertGreaterThan(gentle, judge { p, k in k ? SIMD3(p.x, p.y - 0.09, p.z) : SIMD3(p.x, p.y + 0.01, p.z + 0.02) } + 0.3, "green skin"); XCTAssertGreaterThan(gentle, judge { p, _ in SIMD3(min(p.x * 1.35, 1), p.y, p.z) }, "burnt out")
        XCTAssertGreaterThan(gentle, judge { p, _ in SIMD3(p.x, p.y - 0.02, p.z - 0.06) }, "a white wall turned blue"); XCTAssertGreaterThan(gentle, judge { p, _ in SIMD3(p.x * 0.55, p.y, p.z) }, "too dark to see who it is")
    }
    func testSixDifferentLooksAreSuggestedQuickly() throws {
        let p = try photo(), list = BuiltInLook.all.map { LookAdvisor.Candidate(id: $0.id, group: $0.group, selection: LookSelection(listed: $0.id)) }
        _ = LookAdvisor.suggest(p, Adjustments(), faces: faces, from: Array(list.prefix(5)), taste: Taste())
        let t = Date(), r = try XCTUnwrap(LookAdvisor.suggest(p, Adjustments(), faces: faces, from: list, taste: Taste()))
        XCTAssertLessThan(Date().timeIntervalSince(t), 4); XCTAssertEqual(r.count, 18); XCTAssertEqual(Set(r).count, 18)
        XCTAssertLessThanOrEqual(r.prefix(6).filter { id in BuiltInLook.all.first { $0.id == id }?.group == "Black & white" }.count, 2)
        // What was often chosen for such photos comes to the front.
        var taste = Taste(); let own = try XCTUnwrap(LookAdvisor.traits(of: p, Adjustments(), faces: faces)), late = r[12]
        for i in 0..<20 { taste.chose(late, for: "\(i)", own) }
        XCTAssertTrue(try XCTUnwrap(LookAdvisor.suggest(p, Adjustments(), faces: faces, from: list, taste: taste)).prefix(3).contains(late))
        XCTAssertNil(LookAdvisor.suggest(p, Adjustments(), faces: faces, from: list, taste: Taste(), wanted: { false }), "nobody waits for it any more")
    }
    func testTasteKeepsPortraitsAndNightsApart() throws {
        var t = Taste(); XCTAssertTrue(t.liking(portrait).isEmpty)
        for i in 0..<10 { t.chose("sindoor", for: "p\(i)", portrait); t.chose("neon", for: "n\(i)", night) }
        let a = t.liking(portrait), b = t.liking(night)
        XCTAssertGreaterThan(a["sindoor"]!, a["neon"]! * 2); XCTAssertGreaterThan(b["neon"]!, b["sindoor"]! * 2); XCTAssertLessThan(a.values.max()!, 1.01)
        // One choice is only a hint.
        var one = Taste(); one.chose("x", for: "1", portrait); XCTAssertLessThan(one.liking(portrait)["x"]!, 0.4)
        // Another choice for the same photo replaces the first; none takes it back.
        t.chose("petal", for: "p0", portrait); XCTAssertEqual(t.choices.count, 20); t.chose(nil, for: "p0", portrait); XCTAssertEqual(t.choices.count, 19)
        for i in 0..<700 { t.chose("a", for: "x\(i)", night, at: Date(timeIntervalSinceNow: Double(i))) }; XCTAssertEqual(t.choices.count, 600); XCTAssertNotNil(t.choices["x699"])
        XCTAssertEqual(try JSONDecoder().decode(Taste.self, from: JSONEncoder().encode(t)), t)
        XCTAssertEqual(portrait.alike(portrait), 1); XCTAssertLessThan(portrait.alike(night), 0.05); XCTAssertEqual(portrait.alike(T([])), 0)
    }
}
