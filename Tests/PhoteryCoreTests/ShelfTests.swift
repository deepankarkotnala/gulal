import XCTest
@testable import PhoteryCore

/// The tabs of the list of looks.
final class ShelfTests: XCTestCase {
    func testEveryLookIsInExactlyOneTab() {
        let groups = LookShelf.allCases.flatMap(\.groups) + ["Black & white"]
        XCTAssertEqual(Set(groups), Set(BuiltInLook.groups)); XCTAssertEqual(groups.count, Set(groups).count, "a group is in two tabs")
        XCTAssertTrue(Set(BuiltInLook.all.map(\.group)).isSubset(of: groups), "a look that can't be found any more")
        // The black-and-white ones have no group of their own there: all of them are among the best.
        XCTAssertTrue(Set(BuiltInLook.all.filter { $0.group == "Black & white" }.map(\.id)).isSubset(of: LookShelf.mono.best))
    }
    func testTheBestExistAndBelongThere() {
        let looks = Dictionary(uniqueKeysWithValues: BuiltInLook.all.map { ($0.id, $0) }), recipes = Set(FujiRecipe.readyMade.map(\.name))
        for s in LookShelf.allCases {
            XCTAssertEqual(s.best.count, 12, s.title); XCTAssertEqual(Set(s.best).count, 12, "twice in \(s.title)")
            for id in s.best {
                if recipes.contains(id) { XCTAssertEqual(s, .film); continue }
                guard let l = looks[id] else { XCTFail("no look called \(id)"); continue }
                if s != .mono { XCTAssertTrue(s.groups.contains(l.group), "\(l.name) isn't from \(s.title)") }
            }
        }
        for id in LookShelf.moreMono { XCTAssertNotNil(looks[id]) }
    }
    func testBlackAndWhiteHasNoColour() throws {
        for id in LookShelf.mono.best {
            let l = try XCTUnwrap(BuiltInLook.all.first { $0.id == id }), lut = l.makeLUT()
            // Red, green and blue of the same lightness differ in nothing but how light they become. A tint is the same for all.
            func hue(_ c: SIMD3<Double>) -> SIMD2<Double> { let v = ColorMath.srgbToOKLab(ColorMath.decode(lut.sample(c))); return SIMD2(v.y, v.z) }
            let a = hue(SIMD3(0.7, 0.3, 0.3)), b = hue(SIMD3(0.3, 0.55, 0.3)), c = hue(SIMD3(0.35, 0.4, 0.8))
            for d in [a - b, a - c] { XCTAssertLessThan(max(abs(d.x), abs(d.y)), 0.02, "\(l.name) still has colours") }
        }
    }
}

/// The small pictures in the list of looks.
final class PictureWatchTests: XCTestCase {
    private func drawAll(_ w: inout PictureWatch) -> [String] { var out: [String] = []; while let n = w.next { out.append(n); w.drew(n) }; return out }

    func testALookThatMovesToAnotherListIsDrawnAgain() {
        // Searched for, and then the search is cleared: the new cell comes before the old one goes.
        var w = PictureWatch(); w.appeared("royal"); XCTAssertEqual(drawAll(&w), ["royal"])
        w.appeared("cloud"); w.appeared("royal"); w.disappeared("royal"); XCTAssertEqual(drawAll(&w), ["cloud"], "royal is still right")
        w.outdate(); XCTAssertEqual(drawAll(&w), ["cloud", "royal"], "with another photo, both are drawn anew")
    }
    func testOnlyWhatIsOnScreenIsDrawn() {
        var w = PictureWatch(); for i in ["b", "a", "c"] { w.appeared(i) }; w.disappeared("c")
        XCTAssertEqual(drawAll(&w), ["a", "b"]); XCTAssertNil(w.next); XCTAssertEqual(w.fresh, ["a", "b"])
        w.outdate(); w.disappeared("a"); XCTAssertEqual(drawAll(&w), ["b"]); XCTAssertEqual(w.fresh, ["b"])
        w.appeared("a"); XCTAssertEqual(w.next, "a", "scrolled back into view")
    }
    func testALookThatIsListedTwice() {
        var w = PictureWatch(); w.appeared("a"); w.appeared("a"); w.disappeared("a"); XCTAssertEqual(w.next, "a"); w.disappeared("a"); XCTAssertNil(w.next)
        w.disappeared("a"); w.disappeared("never seen"); w.appeared("a"); XCTAssertEqual(w.next, "a", "leaving once too often does no harm")
    }
}
