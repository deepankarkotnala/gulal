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
