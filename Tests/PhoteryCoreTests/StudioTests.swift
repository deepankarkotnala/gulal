import XCTest
import CoreGraphics
import CoreImage
import ImageIO
import simd
@testable import PhoteryCore

/// Fujifilm recipes, perspective, gradients, blur, removing, noise, matching, paper and the finished file.
final class StudioTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Models").standardizedFileURL
    override func setUpWithError() throws { try core.setUpWithError(); SceneAnalysis.modelURL = Self.models.appendingPathComponent("Scene.mlmodelc") }
    override func tearDown() { core.tearDown() }

    private struct Dice { var s: UInt64; init(_ n: UInt64) { s = n &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s >> 11) / Double(1 << 53) }
        mutating func bell() -> Double { (-2 * log(max(next(), 1e-12))).squareRoot() * cos(2 * .pi * next()) } }
    private func photo(_ w: Int, _ h: Int, _ name: String = "p.png", _ f: (Int, Int) -> SIMD3<Double>) throws -> Photo { try Photo(url: core.write(masks.picture(w, h, f), name)) }
    private func at(_ v: [Float], _ w: Int, _ x: Int, _ y: Int) -> SIMD3<Float> { let i = (y * w + x) * 4; return SIMD3(v[i], v[i + 1], v[i + 2]) }

    // MARK: Fujifilm

    func testRecipesAreReadFromTheWebInMostSpellings() throws {
        let a = try XCTUnwrap(FujiRecipe.read("""
        Warm Negative 400 v2
        Film Simulation: Classic Chrome
        Dynamic Range: DR400
        Highlight: -1.5
        Shadow: −2
        Color: +4
        Noise Reduction: -4
        Sharpening: -2
        Clarity: -2
        Grain Effect: Strong, Small
        Color Chrome Effect: Strong
        Color Chrome Effect Blue: Weak
        White Balance: 5200K, +1 Red & -6 Blue
        ISO: Auto, up to ISO 6400
        """))
        XCTAssertEqual(a.film, .classicChrome); XCTAssertEqual(a.dynamicRange, 400); XCTAssertEqual(a.highlight, -1.5); XCTAssertEqual(a.shadow, -2); XCTAssertEqual(a.color, 4)
        XCTAssertEqual(a.noise, -4); XCTAssertEqual(a.sharpness, -2); XCTAssertEqual(a.clarity, -2); XCTAssertEqual(a.grain, .strong); XCTAssertFalse(a.largeGrain)
        XCTAssertEqual(a.chrome, .strong); XCTAssertEqual(a.chromeBlue, .weak); XCTAssertEqual(a.kelvin, 5200); XCTAssertEqual(a.red, 1); XCTAssertEqual(a.blue, -6)
        // One line, other words, other order.
        let b = try XCTUnwrap(FujiRecipe.read("Classic Neg • DR200 • WB: Daylight, R:+3 B:-5 • Highlights +1 • Shadows 0 • Colour -2 • Grain: Weak, Large • Sharpness +1"))
        XCTAssertEqual(b.film, .classicNeg); XCTAssertEqual(b.dynamicRange, 200); XCTAssertEqual(b.kelvin, 5500); XCTAssertEqual(b.red, 3); XCTAssertEqual(b.blue, -5)
        XCTAssertEqual(b.highlight, 1); XCTAssertEqual(b.shadow, 0); XCTAssertEqual(b.color, -2); XCTAssertEqual(b.grain, .weak); XCTAssertTrue(b.largeGrain); XCTAssertEqual(b.sharpness, 1)
        let c = try XCTUnwrap(FujiRecipe.read("Simulation: ACROS+R\nHighlight +2\nShadow +3\nWhite Balance: Auto"))
        XCTAssertEqual(c.film, .acrosRed); XCTAssertNil(c.kelvin); XCTAssertEqual(c.shadow, 3)
        // Values from nowhere are kept within what a camera offers; other text is no recipe.
        XCTAssertEqual(FujiRecipe.read("Film: Velvia\nColor: +99")?.color, 4)
        XCTAssertNil(FujiRecipe.read("Dear all, the meeting is at 5. Regards")); XCTAssertNil(FujiRecipe.read(""))
    }

    func testRecipesKeepTheirMeaning() throws {
        for r in FujiRecipe.readyMade {
            let back = try XCTUnwrap(FujiRecipe(id: r.id), r.name)
            XCTAssertEqual(back.id, r.id); XCTAssertEqual(back.makeLUT(size: 9).data, r.makeLUT(size: 9).data, r.name)
            XCTAssertEqual(try JSONDecoder().decode(FujiRecipe.self, from: JSONEncoder().encode(r)), r)
            let a = r.apply(to: Adjustments())
            XCTAssertEqual(a.look?.id, r.id); XCTAssertEqual(a.grain > 0, r.grain != .off)
        }
        XCTAssertEqual(Set(FujiRecipe.readyMade.map(\.id)).count, FujiRecipe.readyMade.count)
        XCTAssertNil(FujiRecipe(id: "fuji:nothing|d100")); XCTAssertNil(FujiRecipe(id: "petal"))
        // Applying another recipe leaves nothing of the first behind.
        let both = FujiRecipe.readyMade[1].apply(to: FujiRecipe.readyMade[0].apply(to: Adjustments()))
        XCTAssertEqual(both, FujiRecipe.readyMade[1].apply(to: Adjustments()))
    }

    func testGoingThroughLooksLosesNothing() throws {
        var mine = Adjustments(); mine.grain = 12; mine.clarity = 30; mine.sharpenAmount = 40; mine.exposure = 0.3
        var a = mine
        a.take(LookSelection(listed: "sn-KP1"))
        XCTAssertEqual([a.grain, a.grainSize, a.clarity, a.sharpenAmount, a.exposure], [25, 45, 30, 40, 0.3], "a film brings its grain and leaves the rest alone")
        // Through recipes, looks without grain and films, in any order: in the end everything is as before.
        for l in [FujiRecipe.readyMade[0].selection, LookSelection(listed: "petal"), FujiRecipe.readyMade[1].selection, FujiRecipe.readyMade[2].selection, LookSelection(listed: "sn-Y01"), LookSelection(listed: "sn-FS2")] {
            var fresh = mine; fresh.take(l); a.take(l)
            XCTAssertEqual(a, fresh, "\(l.id) looks the same whatever was there before")
        }
        a.take(nil)
        XCTAssertEqual(a, mine)
        // What was changed by hand while the look was on stays.
        a.take(FujiRecipe.readyMade[0].selection); a.clarity = 5; a.take(LookSelection(listed: "petal"))
        XCTAssertEqual([a.grain, a.clarity, a.sharpenAmount], [12, 5, 40])
        // It survives saving, copying to another photo and a change of strength.
        a = mine; a.take(FujiRecipe.readyMade[0].selection); a.look?.strength = 60
        let saved = try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(saved, a)
        var other = Adjustments().copyingStyle(from: saved); other.take(nil)
        XCTAssertEqual([other.grain, other.clarity, other.sharpenAmount], [12, 30, 40])
        // Edits from before looks remembered this still open.
        let old = try JSONDecoder().decode(LookSelection.self, from: Data(#"{"id":"petal","strength":40}"#.utf8))
        XCTAssertEqual(old, LookSelection(id: "petal", strength: 40))
    }

    func testRecipesWithTheSameColoursAreToldApart() {
        var plain = FujiRecipe.readyMade[0], grainy = plain
        plain.grain = .off; grainy.grain = .strong
        XCTAssertEqual(plain.id, grainy.id); XCTAssertFalse(plain.selection.isSame(as: grainy.selection))
        var weaker = grainy.selection; weaker.strength = 40
        XCTAssertTrue(weaker.isSame(as: grainy.selection))
        XCTAssertTrue(LookSelection(id: "sn-KP1").isSame(as: LookSelection(listed: "sn-KP1")))
        var a = plain.apply(to: Adjustments()); a.take(grainy.selection)
        XCTAssertEqual(a, grainy.apply(to: Adjustments()))
    }

    func testNoLookCarriesABrandOrAPerson() {
        let brands = ["kodak", "portra", "ektachrome", "ektar", "kodachrome", "tri-x", "gold 200", "fuji", "fujifilm", "superia", "provia", "velvia", "astia", "acros", "eterna", "reala", "pro neg", "pro 400", "classic chrome", "classic neg",
                      "agfa", "optima", "scala", "polaroid", "technicolor", "ilford", "cinestill", "snapseed", "google", "vsco", "adobe", "lightroom", "instagram"]
        let shown = BuiltInLook.all.flatMap { [$0.name, $0.note, $0.group] } + BuiltInLook.groups + FilmSimulation.allCases.map(\.name) + FujiRecipe.readyMade.map(\.name)
        for s in shown {
            for b in brands { XCTAssertNil(s.range(of: "\\b\(NSRegularExpression.escapedPattern(for: b))\\b", options: [.regularExpression, .caseInsensitive]), "“\(s)” contains \(b)") }
            XCTAssertFalse(s.contains("@") || s.contains("In the manner of"), s)
        }
        XCTAssertEqual(Set(BuiltInLook.all.map(\.name)).count, BuiltInLook.all.count, "two looks have the same name")
        XCTAssertTrue(BuiltInLook.all.allSatisfy { BuiltInLook.groups.contains($0.group) })
    }

    func testRecipesAreReadByTheCamerasNamesAndByOurs() {
        let camera: [(String, FilmSimulation)] = [("Provia/Standard", .provia), ("Velvia", .velvia), ("Astia/Soft", .astia), ("Classic Chrome", .classicChrome), ("Reala Ace", .realaAce), ("Pro Neg. Hi", .proNegHi), ("Pro Neg. Std", .proNegStd),
            ("Classic Negative", .classicNeg), ("Nostalgic Neg.", .nostalgicNeg), ("Eterna/Cinema", .eterna), ("Eterna Bleach Bypass", .bleachBypass), ("Acros", .acros), ("Acros+Ye", .acrosYellow), ("Acros + R", .acrosRed), ("Acros+G", .acrosGreen), ("Monochrome", .monochrome), ("Sepia", .sepia)]
        XCTAssertEqual(Set(camera.map(\.1)).count, FilmSimulation.allCases.count)
        for (s, f) in camera { XCTAssertEqual(FujiRecipe.read("Film Simulation: \(s)\nDynamic Range: DR400")?.film, f, s) }
        for f in FilmSimulation.allCases { XCTAssertEqual(FujiRecipe.read("Film Simulation: \(f.name)\nDynamic Range: DR400")?.film, f, f.name) }
    }

    func testFilmCodesAreCompleteAndDifferent() {
        let looks = BuiltInLook.all.filter { $0.group == "Film codes" }
        XCTAssertEqual(looks.count, 27); XCTAssertEqual(Set(BuiltInLook.all.map(\.id)).count, BuiltInLook.all.count)
        XCTAssertTrue(FilmCodes.films.allSatisfy { f in looks.contains { $0.id == "sn-" + f } })
        let luts = looks.map { $0.makeLUT(size: 9).data }
        for i in luts.indices { for j in 0..<i {
            let d = zip(luts[i], luts[j]).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(luts[i].count)
            XCTAssertGreaterThan(d, 0.004, "\(looks[i].name) and \(looks[j].name) are the same")
        } }
        for l in looks {
            let lut = l.makeLUT(), grey = lut.sample(SIMD3(repeating: 0.5)), skin = lut.sample(SIMD3(0.70, 0.52, 0.42))
            // Styles tint, but nothing gets a colour cast that no film has, and skin stays skin.
            XCTAssertLessThan(grey.max() - grey.min(), 0.12, l.name)
            if l.id == "sn-AS1" { XCTAssertEqual(skin.x, skin.z, accuracy: 0.002) } else { XCTAssertGreaterThan(skin.x, skin.y, l.name); XCTAssertGreaterThan(skin.y, skin.z, l.name) }
        }
    }

    func testPhotographerLooksKeepSkinAndDiffer() {
        let looks = BuiltInLook.all.filter { $0.id.hasPrefix("ph-") }
        XCTAssertEqual(looks.count, 42); XCTAssertEqual(Set(looks.map(\.name)).count, 42)
        XCTAssertFalse(looks.contains { ($0.name + $0.note + $0.id).contains("@") }, "looks are named after styles, never after people")
        let luts = looks.map { $0.makeLUT(size: 9).data }
        for i in luts.indices { for j in 0..<i { XCTAssertGreaterThan(zip(luts[i], luts[j]).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(luts[i].count), 0.004, "\(looks[i].name) and \(looks[j].name) are the same") } }
        // Light, medium and dark skin: hue and strength stay within what a camera's own settings do.
        for l in looks where !["ph-white-gallery", "ph-hard-shadow"].contains(l.id) {
            let lut = l.makeLUT()
            for s in [SIMD3(0.87, 0.70, 0.60), SIMD3(0.70, 0.50, 0.40), SIMD3(0.45, 0.30, 0.23)] {
                func lch(_ v: SIMD3<Double>) -> (Double, Double) { let c = ColorMath.srgbToOKLab(ColorMath.decode(v)); return (hypot(c.y, c.z), atan2(c.z, c.y) * 180 / .pi) }
                let a = lch(s), b = lch(SIMD3<Double>(lut.sample(s)))
                XCTAssertLessThan(abs(b.1 - a.1), 22, "\(l.name) turns skin \(s)"); XCTAssertGreaterThan(b.0, a.0 * 0.39, l.name); XCTAssertLessThan(b.0, a.0 * 1.6, l.name)
            }
        }
    }

    func testListsKeepTheOrderTheyWereDraggedInto() {
        let all = ["a", "b", "c", "d"]
        XCTAssertEqual(Arranged.by([], all) { $0 }, all)
        XCTAssertEqual(Arranged.by(["c", "a", "b", "d"], all) { $0 }, ["c", "a", "b", "d"])
        // Something new follows its natural neighbour; what is gone is forgotten.
        XCTAssertEqual(Arranged.by(["c", "x", "b", "a"], all) { $0 }, ["c", "d", "b", "a"])
        XCTAssertEqual(Arranged.by(["c", "b"], ["new"] + all) { $0 }, ["new", "a", "c", "d", "b"])
        XCTAssertEqual(Arranged.moved(all, "a", to: 2), ["b", "c", "a", "d"]); XCTAssertEqual(Arranged.moved(all, "d", to: 0), ["d", "a", "b", "c"])
        XCTAssertEqual(Arranged.moved(all, "b", to: 99), ["a", "c", "d", "b"]); XCTAssertEqual(Arranged.moved(all, "x", to: 1), all)
    }

    func testAPhotoLooksTheSameAfterItsMemoryWasGivenBack() throws {
        // Larger than the copy for the screen, which always stays.
        let p = try photo(3000, 200) { x, y in SIMD3(Double(x) / 3000, Double(y) / 200, Double((x / 40 + y / 40) % 2) * 0.5 + 0.2) }
        var a = Adjustments(); a.exposure = 0.2; a.clarity = 30; a.noiseLuminance = 40; a.take(LookSelection(listed: "sn-KG1"))
        var m = Mask(.linear); m.shape = [0.5, 0, 0.5, 0.5]; m.exposure = -1; a.masks = [m]
        let before = try core.values(p, a, .srgb), screen = p.screen
        XCTAssertNotNil(p.fullIfLoaded)
        p.releaseFull(); p.releaseScene(); Engine.shared.tidy()
        XCTAssertNil(p.fullIfLoaded)
        XCTAssertEqual(try core.values(p, a, .srgb), before)
        // Without the file, as when a memory card is pulled out: a message instead of a crash, and the photo stays on screen.
        p.releaseFull()
        try FileManager.default.removeItem(at: p.url)
        XCTAssertThrowsError(try p.full()); XCTAssertTrue(p.screen === screen)
    }

    func testRecipeSettingsPointTheRightWay() throws {
        let p = try photo(300, 100) { x, _ in x < 100 ? SIMD3(0.18, 0.18, 0.18) : x < 200 ? SIMD3(0.8, 0.8, 0.8) : SIMD3(0.72, 0.42, 0.36) }
        func shown(_ f: (inout FujiRecipe) -> Void) throws -> (dark: SIMD3<Float>, light: SIMD3<Float>, colour: SIMD3<Float>) {
            var r = FujiRecipe(name: "t", film: .provia); f(&r); var a = Adjustments(); a.look = LookSelection(id: r.id)
            let v = try core.values(p, a, .srgb); return (at(v, 300, 50, 50), at(v, 300, 150, 50), at(v, 300, 250, 50))
        }
        let plain = try shown { _ in }
        // Grey stays grey as long as the white balance isn't changed.
        XCTAssertLessThan(plain.dark.max() - plain.dark.min(), 0.012); XCTAssertLessThan(plain.light.max() - plain.light.min(), 0.012)
        XCTAssertGreaterThan(try shown { $0.highlight = 3 }.light.y, plain.light.y); XCTAssertLessThan(try shown { $0.highlight = -2 }.light.y, plain.light.y)
        XCTAssertLessThan(try shown { $0.shadow = 3 }.dark.y, plain.dark.y); XCTAssertGreaterThan(try shown { $0.shadow = -2 }.dark.y, plain.dark.y)
        let strong = try shown { $0.color = 4 }.colour, weak = try shown { $0.color = -4 }.colour
        XCTAssertGreaterThan(strong.max() - strong.min(), weak.max() - weak.min() + 0.04)
        let red = try shown { $0.red = 6 }.light, blue = try shown { $0.blue = 6 }.light
        XCTAssertGreaterThan(red.x - red.z, 0.02); XCTAssertGreaterThan(blue.z - blue.x, 0.02)
        let warm = try shown { $0.kelvin = 9000 }.light, cold = try shown { $0.kelvin = 3500 }.light
        XCTAssertGreaterThan(warm.x - warm.z, 0.02, "a high number warms, as on the camera"); XCTAssertGreaterThan(cold.z - cold.x, 0.02)
        for f in FilmSimulation.allCases where f.isMono && f != .sepia { let c = try shown { $0.film = f }.colour; XCTAssertLessThan(c.max() - c.min(), 0.012, f.name) }
    }

    // MARK: Colour

    func testBlackAndWhiteFadeAndSkinTone() throws {
        // Red, skin, leaf green, sky blue, grey, black
        let c: [SIMD3<Double>] = [SIMD3(0.75, 0.2, 0.18), SIMD3(0.78, 0.55, 0.44), SIMD3(0.3, 0.55, 0.2), SIMD3(0.4, 0.6, 0.85), SIMD3(0.5, 0.5, 0.5), SIMD3(0.02, 0.02, 0.02)]
        let p = try photo(600, 100) { x, _ in c[x / 100] }
        func shown(_ f: (inout Adjustments) -> Void) throws -> [SIMD3<Float>] { var a = Adjustments(); f(&a); let v = try core.values(p, a, .srgb); return (0..<6).map { at(v, 600, $0 * 100 + 50, 50) } }
        let plain = try shown { _ in }
        for f in MonoFilter.allCases {
            let m = try shown { $0.mono = f; $0.saturation = 80; $0.vibrance = 50 }
            for v in m { XCTAssertLessThan(v.max() - v.min(), 0.004, "\(f) must be grey") }
            XCTAssertEqual(m[4].y, plain[4].y, accuracy: 0.004, "\(f) leaves grey alone")
        }
        let none = try shown { $0.mono = MonoFilter.none }, red = try shown { $0.mono = .red }, blue = try shown { $0.mono = .blue }, green = try shown { $0.mono = .green }
        XCTAssertGreaterThan(red[0].y, none[0].y + 0.05); XCTAssertLessThan(red[3].y, none[3].y - 0.05, "a red filter darkens the sky")
        XCTAssertGreaterThan(blue[3].y, none[3].y + 0.03); XCTAssertLessThan(blue[1].y, none[1].y); XCTAssertGreaterThan(green[2].y, none[2].y + 0.02)
        let faded = try shown { $0.fade = 100 }
        XCTAssertGreaterThan(faded[5].y, plain[5].y + 0.1); XCTAssertLessThan(abs(faded[4].y - plain[4].y), 0.06)
        let gold = try shown { $0.skinTone = 80 }, pink = try shown { $0.skinTone = -80 }
        func hue(_ v: SIMD3<Float>) -> Double { let l = ColorMath.srgbToOKLab(ColorMath.decode(SIMD3<Double>(v))); return atan2(l.z, l.y) * 180 / .pi }
        XCTAssertGreaterThan(hue(gold[1]), hue(plain[1]) + 5); XCTAssertLessThan(hue(pink[1]), hue(plain[1]) - 5)
        for k in [2, 3, 4] { XCTAssertLessThan(simd_length(gold[k] - plain[k]), 0.02, "only skin colours move") }
    }

    func testFringesGoAndRealColoursStay() throws {
        // A dark branch in front of a white sky with a purple line along it, and a violet dress elsewhere.
        let p = try photo(400, 200) { x, y in
            if x > 260, y > 40, y < 160 { return SIMD3(0.55, 0.35, 0.70) }
            return x < 100 ? SIMD3(0.06, 0.06, 0.06) : x < 103 ? SIMD3(0.55, 0.30, 0.75) : SIMD3(0.96, 0.96, 0.96)
        }
        var a = Adjustments(); a.defringe = 100
        let old = try core.values(p, Adjustments(), .srgb), new = try core.values(p, a, .srgb)
        func strength(_ v: SIMD3<Float>) -> Float { v.max() - v.min() }
        XCTAssertLessThan(strength(at(new, 400, 101, 100)), strength(at(old, 400, 101, 100)) * 0.5)
        XCTAssertLessThan(simd_length(at(new, 400, 330, 100) - at(old, 400, 330, 100)), 0.02, "the dress keeps its colour")
        XCTAssertLessThan(simd_length(at(new, 400, 50, 100) - at(old, 400, 50, 100)), 0.01)
    }

    func testJPEGsWithStrongColoursComeOutAsTheyWentIn() throws {
        // Petals, lamps and silk: strong colours with fine edges. Stored as JPEG, they decode to values slightly outside sRGB.
        var d = Dice(3)
        let spots = (0..<500).map { _ in (d.next() * 900, d.next() * 600, 4 + d.next() * 26, [SIMD3(1, 0, 0), SIMD3(0.95, 0.6, 0), SIMD3(0, 0.1, 0.9), SIMD3(0.9, 0, 0.5), SIMD3(0, 0.75, 0.2), SIMD3(1, 1, 1), SIMD3(0, 0, 0)][Int(d.next() * 7)]) }
        let cg = masks.picture(900, 600) { x, y in spots.first { hypot(Double(x) - $0.0, Double(y) - $0.1) < $0.2 }?.3 ?? SIMD3(0.8, 0.1, 0.15) }
        for quality in [0.6, 0.92] {
            let url = core.write(cg, "petals\(quality).jpg", props: [kCGImageDestinationLossyCompressionQuality: quality]), p = try Photo(url: url)
            let image = try XCTUnwrap(CIImage(contentsOf: url)); var want = [UInt8](repeating: 0, count: 900 * 600 * 4)
            CIContext().render(image, toBitmap: &want, rowBytes: 3600, bounds: image.extent, format: .RGBA8, colorSpace: OutputSpace.srgb.cgColorSpace)
            let v = core.pixels(try Exporter().cgImage(p, Adjustments(), size: p.size))
            var far = 0
            for i in stride(from: 0, to: v.count, by: 4) { for c in 0..<3 where abs(Int(v[i + c]) - Int(want[i + c])) > 2 { far += 1 } }
            XCTAssertLessThan(far, 40, "quality \(quality)")
        }
    }

    // MARK: Geometry

    func testPerspectiveLeadsThereAndBackAndLeavesNoGaps() throws {
        var d = Dice(4)
        for _ in 0..<60 {
            var g = Geometry()
            g.quarterTurns = Int(d.next() * 4); g.flipped = d.next() < 0.5; g.straighten = d.next() * 40 - 20; g.vertical = d.next() * 200 - 100; g.horizontal = d.next() * 200 - 100
            g.crop = CGRect(x: d.next() * 0.3, y: d.next() * 0.3, width: 0.4 + d.next() * 0.3, height: 0.4 + d.next() * 0.3)
            let size = CGSize(width: 6000, height: 4000), p = CGPoint(x: d.next(), y: d.next())
            let q = Engine.shownPoint(Engine.photoPoint(p, size, g), size, g)
            XCTAssertEqual(q.x, p.x, accuracy: 1e-6); XCTAssertEqual(q.y, p.y, accuracy: 1e-6)
            g.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
            for c in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)] {
                let o = Engine.photoPoint(c, size, g)
                XCTAssertTrue(o.x > -1e-6 && o.x < 1 + 1e-6 && o.y > -1e-6 && o.y < 1 + 1e-6, "an empty corner at \(o) for \(g)")
            }
        }
        // Crops saved before there was perspective still open.
        let old = try JSONDecoder().decode(Geometry.self, from: Data(#"{"quarterTurns":1,"flipped":true,"straighten":2.5,"crop":[[0.1,0.2],[0.5,0.6]]}"#.utf8))
        XCTAssertEqual(old.straighten, 2.5); XCTAssertEqual(old.vertical, 0); XCTAssertEqual(old.crop, CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)); XCTAssertTrue(old.flipped)
    }

    func testAZoomedViewWithPerspectiveMatchesTheWholePicture() throws {
        let p = try Photo(url: core.write(core.chart(width: 900, height: 600), "z.png")), e = Engine.shared
        var a = Adjustments(); a.geometry.vertical = -60; a.geometry.horizontal = 35; a.geometry.straighten = 4; a.clarity = 40; a.fade = 30
        var g = Mask(.radial); g.shape = [0.4, 0.5, 0.2, 0.15, 0.6, 0.5]; g.exposure = 0.8; g.blur = 40; a.masks = [g]
        let p1 = try Pass(e.gpu), whole = try e.render(p1, p, a, base: p.full()).picture, w = try e.floats(p1, whole.tex)
        for r in [CGRect(x: 60, y: 80, width: 200, height: 150), CGRect(x: 420, y: 300, width: 220, height: 200)] {
            let p2 = try Pass(e.gpu), part = try e.render(p2, p, a, base: p.full(), region: r).picture, q = try e.floats(p2, part.tex)
            var worst: Float = 0
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { worst = max(worst, simd_reduce_max(abs(at(w, Int(whole.region.width), x, y) - at(q, Int(part.region.width), x - Int(part.region.minX), y - Int(part.region.minY))))) } }
            XCTAssertLessThan(worst, 0.006)
        }
    }

    func testStraightenerFindsHowABuildingLeans() throws {
        // A house with windows, photographed crooked and from below in known amounts.
        let w = 1500, h = 1000
        let house = try photo(w, h, "house.png") { x, y in
            let wall = x > 180 && x < 1320 && y > 120, window = wall && (x - 180) % 190 > 50 && (x - 180) % 190 < 140 && (y - 120) % 220 > 60 && (y - 120) % 220 < 170
            return window ? SIMD3(0.16, 0.2, 0.26) : wall ? SIMD3(0.78, 0.7, 0.55) : SIMD3(0.62, 0.78, 0.94)
        }
        for (turn, lean) in [(3.0, 0.0), (-2.2, 30.0), (1.4, -45.0), (0, 0)] {
            var a = Adjustments(); a.geometry.straighten = turn; a.geometry.vertical = lean
            let shot = try Exporter().cgImage(house, a, size: house.size), crooked = try Photo(url: core.write(shot, "c\(turn).png"))
            let g = try XCTUnwrap(Straightener.find(crooked, Geometry()), "\(turn) \(lean)")
            // Follow upright walls through both steps and see whether they end up upright.
            for x in stride(from: 0.2, through: 0.8, by: 0.15) {
                func end(_ y: Double) -> CGPoint { let p = Engine.shownPoint(CGPoint(x: x, y: y), house.size, a.geometry); return Engine.shownPoint(p, crooked.size, g) }
                let t = end(0.35), b = end(0.65), off = atan2((b.x - t.x) * Double(w), (b.y - t.y) * Double(h)) * 180 / .pi
                XCTAssertLessThan(abs(off), 0.45, "turned \(turn), leant \(lean): \(g.straighten) \(g.vertical)")
            }
        }
    }
    func testStraightenerSaysNothingWithoutLines() throws {
        var d = Dice(9)
        let blobs = (0..<90).map { _ in (d.next() * 1200, d.next() * 800, 20 + d.next() * 60, SIMD3(d.next(), d.next(), d.next())) }
        let p = try photo(1200, 800, "blobs.png") { x, y in blobs.first { hypot(Double(x) - $0.0, Double(y) - $0.1) < $0.2 }?.3 ?? SIMD3(0.5, 0.55, 0.45) }
        XCTAssertNil(Straightener.find(p, Geometry()))
    }

    // MARK: Gradients and blur

    func testGradientsReachExactlyAsFarAsTheyShould() throws {
        let w = 600, h = 400, p = try photo(w, h) { _, _ in SIMD3(0.4, 0.4, 0.4) }, plain = try core.values(p, Adjustments(), .srgb)
        var a = Adjustments(), m = Mask(.linear); m.shape = [0.5, 0.25, 0.5, 0.75]; m.exposure = 1; a.masks = [m]
        var v = try core.values(p, a, .srgb)
        let full = at(v, w, 300, 20).y
        XCTAssertGreaterThan(full, 0.53); XCTAssertEqual(at(v, w, 50, 90).y, full, accuracy: 0.003); XCTAssertEqual(at(v, w, 300, 320).y, at(plain, w, 300, 320).y, accuracy: 0.002)
        XCTAssertTrue((101..<299).allSatisfy { at(v, w, 300, $0).y <= at(v, w, 300, $0 - 1).y + 0.0005 }, "it only gets weaker")
        a.masks[0].inverted = true; v = try core.values(p, a, .srgb)
        XCTAssertEqual(at(v, w, 300, 20).y, at(plain, w, 300, 20).y, accuracy: 0.002); XCTAssertEqual(at(v, w, 300, 380).y, full, accuracy: 0.003)
        // A turned oval: long towards one diagonal.
        m = Mask(.radial); m.shape = [0.5, 0.5, 0.3, 0.1, .pi / 4, 0.3]; m.exposure = 1; a.masks = [m]; v = try core.values(p, a, .srgb)
        XCTAssertEqual(at(v, w, 300, 200).y, full, accuracy: 0.003); XCTAssertGreaterThan(at(v, w, 300 + 75, 200 + 75).y, 0.5); XCTAssertEqual(at(v, w, 300 + 75, 200 - 75).y, at(plain, w, 0, 0).y, accuracy: 0.002)
        // Gradients are copied to other photos with their shape.
        XCTAssertEqual(Adjustments().copyingStyle(from: a).masks.first?.shape, m.shape)
        XCTAssertEqual(try JSONDecoder().decode(Mask.self, from: JSONEncoder().encode(m)), m)
    }

    func testLightStringsAreNotPeople() {
        let w = 700, h = 500
        var m = [Float](repeating: 0, count: w * h)
        func fill(_ f: (Int, Int) -> Bool) { for y in 0..<h { for x in 0..<w where f(x, y) { m[y * w + x] = 1 } } }
        fill { x, y in hypot(Double(x) - 450, Double(y) - 200) < 60 || abs(x - 450) < 90 && y > 250 }                       // someone
        fill { x, y in abs(x - y - 250) < 2 && y < 160 && x > 260 }                                                         // a string that ends at the head
        fill { x, y in abs(x + y - 300) < 2 && x > 40 && x < 200 }                                                          // a loose one
        fill { x, y in abs(x - 450) < 2 && y > 128 && y < 142 }                                                             // a wisp of hair
        fill { x, y in abs(x - 620) < 4 && y > 300 && y < 330 }                                                             // someone far away
        let o = SceneAnalysis.withoutStrings(m, w, h)
        XCTAssertEqual(o[60 * w + 310], 0); XCTAssertEqual(o[200 * w + 100], 0); XCTAssertEqual(o[200 * w + 450], 1); XCTAssertEqual(o[400 * w + 380], 1)
        XCTAssertEqual(o[133 * w + 450], 1, "hair"); XCTAssertEqual(o[315 * w + 620], 1, "a small figure")
        XCTAssertEqual(SceneAnalysis.withoutStrings([Float](repeating: 1, count: 2000), 50, 40), [Float](repeating: 1, count: 2000))
    }

    func testBlurSoftensInsideAndKeepsTheRest() throws {
        let w = 800, h = 500, p = try photo(w, h) { x, y in (x / 4 + y / 4) % 2 == 0 ? SIMD3(0.8, 0.7, 0.6) : SIMD3(0.2, 0.25, 0.3) }, plain = try core.values(p, Adjustments(), .srgb)
        var a = Adjustments(), m = Mask(.linear); m.shape = [0.55, 0.5, 0.65, 0.5]; m.blur = 80; a.masks = [m]           // everything left of the middle
        let v = try core.values(p, a, .srgb)
        func rough(_ v: [Float], _ x0: Int) -> Float { var s: Float = 0; for y in 200..<260 { for x in x0..<(x0 + 60) { s += abs(at(v, w, x, y).y - at(v, w, x + 4, y).y) } }; return s / 3600 }
        XCTAssertLessThan(rough(v, 100), rough(plain, 100) * 0.05); XCTAssertEqual(rough(v, 650), rough(plain, 650), accuracy: 0.002)
        func mean(_ v: [Float], _ x0: Int) -> Float { var s: Float = 0; for y in 200..<264 { for x in x0..<(x0 + 64) { s += ColorMath.decode(Double(at(v, w, x, y).y)).f } }; return s / 4096 }
        XCTAssertEqual(mean(v, 100), mean(plain, 100), accuracy: 0.01, "blurring adds no light")
    }

    func testEyesAndTeethChangeOnlyWhereTheyAre() throws {
        let w = 700, h = 500, p = try photo(w, h) { x, y in hypot(Double(x) - 200, Double(y) - 200) < 40 ? SIMD3(0.5, 0.47, 0.45) : hypot(Double(x) - 450, Double(y) - 300) < 40 ? SIMD3(0.7, 0.62, 0.42) : SIMD3(0.6, 0.45, 0.38) }
        let s = try XCTUnwrap(p.scene()), k = Double(s.width) / Double(w)
        p._faceDetails = .some(try s.upload((0..<(s.width * s.height)).map { i in
            let x = Double(i % s.width) / k, y = Double(i / s.width) / k
            // Eyes, mouth, how light the skin is, and the size of the face.
            return SIMD4(hypot(x - 200, y - 200) < 40 ? 1 : 0, hypot(x - 450, y - 300) < 40 ? 1 : 0, 0.6, 0.3)
        }))
        let plain = try core.values(p, Adjustments(), .srgb)
        var a = Adjustments(); a.retouch.eyes = 80
        let eyes = try core.values(p, a, .srgb)
        XCTAssertGreaterThan(at(eyes, w, 200, 200).y, at(plain, w, 200, 200).y + 0.01); XCTAssertLessThan(simd_length(at(eyes, w, 450, 300) - at(plain, w, 450, 300)), 0.003); XCTAssertLessThan(simd_length(at(eyes, w, 600, 80) - at(plain, w, 600, 80)), 0.003)
        a.retouch.eyes = 0; a.retouch.teeth = 100
        let teeth = at(try core.values(p, a, .srgb), w, 450, 300), before = at(plain, w, 450, 300)
        XCTAssertLessThan(teeth.x - teeth.z, (before.x - before.z) * 0.8, "less yellow"); XCTAssertGreaterThanOrEqual(teeth.y, before.y)
        // They go along when edits are copied.
        XCTAssertEqual(Adjustments().copyingStyle(from: a).retouch.teeth, 100)
    }

    // MARK: Removing

    private func stroke(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ r: Double) -> Retouch.Stroke { .init(points: [Float(x0), Float(y0), Float(x1), Float(y1)], radius: Float(r), softness: 0, erases: false) }

    func testRemovedThingsAreReplacedByWhatIsAround() throws {
        let w = 900, h = 600
        // A sky that gets lighter, a wall with even stripes, and a red ball in front of each.
        func scene(_ x: Int, _ y: Int) -> SIMD3<Double> { y < 300 ? SIMD3(0.35, 0.55, 0.8) + 0.25 * Double(y) / 300 : (x / 12) % 2 == 0 ? SIMD3(0.7, 0.6, 0.5) : SIMD3(0.4, 0.32, 0.28) }
        func ball(_ x: Int, _ y: Int) -> Bool { hypot(Double(x) - 300, Double(y) - 140) < 34 || hypot(Double(x) - 600, Double(y) - 450) < 34 }
        let p = try photo(w, h, "ball.png") { x, y in ball(x, y) ? SIMD3(0.85, 0.1, 0.1) : scene(x, y) }, clean = try photo(w, h, "none.png", scene)
        var a = Adjustments()
        a.retouch.removals = [.init(strokes: [stroke(300 / 900, 140 / 600, 301 / 900, 140 / 600, 42 / 900)]), .init(strokes: [stroke(600 / 900, 450 / 600, 601 / 900, 450 / 600, 42 / 900)])]
        let t = Date()
        p.prepare(a)
        XCTAssertLessThan(Date().timeIntervalSince(t), 6)
        XCTAssertTrue(p.isPrepared(a)); XCTAssertTrue(p.failed(a.retouch).isEmpty)
        let v = try core.values(p, a, .srgb), want = try core.values(clean, Adjustments(), .srgb), old = try core.values(p, Adjustments(), .srgb)
        func off(_ v: [Float], _ cx: Int, _ cy: Int) -> Float { var s: Float = 0; for y in (cy - 30)...(cy + 30) { for x in (cx - 30)...(cx + 30) { s += simd_length(at(v, w, x, y) - at(want, w, x, y)) } }; return s / 3721 }
        XCTAssertLessThan(off(v, 300, 140), 0.012, "sky"); XCTAssertLessThan(off(v, 600, 450), 0.05, "the stripes go on"); XCTAssertGreaterThan(off(old, 300, 140), 0.3)
        // Nothing else changes, and in the zoomed view it is the same.
        for (x, y) in [(100, 100), (450, 300), (800, 500), (300, 200)] { XCTAssertLessThan(simd_length(at(v, w, x, y) - at(old, w, x, y)), 0.002) }
        let bytes = try JSONEncoder().encode(a); XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: bytes), a)
    }
    func testARoughStrokeOverSomeoneMeansTheWholePerson() throws {
        let w = 800, h = 600, p = try photo(w, h, "who.png") { x, y in x > 330 && x < 470 && y > 150 ? SIMD3(0.8, 0.15, 0.2) : SIMD3(0.4, 0.55, 0.42) }
        let s = try XCTUnwrap(p.scene()), k = Double(w) / Double(s.width)
        s._each = [(0..<(s.width * s.height)).map { let x = Double($0 % s.width) * k, y = Double($0 / s.width) * k; return x > 325 && x < 475 && y > 145 }, [Bool](repeating: false, count: s.width * s.height)]
        XCTAssertNotNil(s.person(under: [stroke(0.5, 0.35, 0.5, 0.95, 0.055)])); XCTAssertNil(s.person(under: [stroke(0.5, 0.4, 0.5, 0.42, 0.03)]), "a badge on a shirt"); XCTAssertNil(s.person(under: [stroke(0.1, 0.5, 0.35, 0.5, 0.08)]), "something else")
        var a = Adjustments(); a.retouch.removals = [.init(strokes: [stroke(0.5, 0.35, 0.5, 0.95, 0.055)])]
        p.prepare(a)
        let v = try core.values(p, a, .srgb)
        for (x, y) in [(400, 300), (340, 170), (462, 560), (335, 590)] { XCTAssertLessThan(at(v, w, x, y).x, 0.5, "\(x) \(y) is still there") }
    }
    func testNothingLeftToCopyFromIsReported() throws {
        let p = try photo(300, 200) { x, _ in SIMD3(Double(x) / 300, 0.4, 0.5) }
        var a = Adjustments(); a.retouch.removals = [.init(strokes: [stroke(0, 0.5, 1, 0.5, 2)])]
        p.prepare(a)
        XCTAssertEqual(p.failed(a.retouch), [a.retouch.removals[0].id]); XCTAssertTrue(p.isPrepared(a), "it isn't tried forever")
        XCTAssertEqual(try core.values(p, a, .srgb), try core.values(p, Adjustments(), .srgb))
    }

    // MARK: Noise

    func testNetworkRemovesNoiseAndKeepsEdges() throws {
        let model = Self.models.appendingPathComponent("Denoise.mlmodelc")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: model.path), "no network yet")
        Cleaner.modelURL = model
        let w = 1300, h = 900
        var d = Dice(21)
        func scene(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let u = Double(x) / Double(w), v = Double(y) / Double(h)
            if x > 700, y < 420 { return (x / 9) % 2 == 0 ? SIMD3(0.62, 0.55, 0.5) : SIMD3(0.35, 0.3, 0.32) }
            if hypot(Double(x) - 350, Double(y) - 600) < 170 { return SIMD3(0.7, 0.22, 0.3) }
            return SIMD3(0.18 + 0.4 * u, 0.24 + 0.3 * v, 0.4 - 0.15 * u)
        }
        var clean = [SIMD3<Double>](), dirty = clean
        for y in 0..<h { for x in 0..<w { let c = scene(x, y); clean.append(c); dirty.append(c + SIMD3(d.bell(), d.bell(), d.bell()) * 0.035) } }
        let p = try photo(w, h, "n.png") { x, y in dirty[y * w + x] }
        var a = Adjustments(); a.noiseLuminance = 100; a.noiseColor = 100
        p.prepare(a, noise: true)
        XCTAssertTrue(p.isPrepared(a))
        let v = try core.values(p, a, .srgb), old = try core.values(p, Adjustments(), .srgb)
        func error(_ v: [Float], _ x: Range<Int>, _ y: Range<Int>) -> Double { var s = 0.0, n = 0.0; for j in y { for i in x { s += simd_length_squared(SIMD3<Double>(at(v, w, i, j)) - simd_clamp(clean[j * w + i], .zero, .one)); n += 3 } }; return s / n }
        let gain = 10 * log10(error(old, 0..<w, 0..<h) / error(v, 0..<w, 0..<h))
        XCTAssertGreaterThan(gain, 6, "dB")
        XCTAssertGreaterThan(10 * log10(error(old, 710..<1290, 10..<410) / error(v, 710..<1290, 10..<410)), 3, "stripes stay")
        // No seam where tiles meet.
        for x in [464, 465, 488, 511] { XCTAssertLessThan(error(v, x..<(x + 2), 780..<895), error(v, 540..<w, 780..<895) * 2.5 + 1e-5) }
        // Half way is half way, and only colour noise is only colour.
        a.noiseLuminance = 0
        let colour = try core.values(p, a, .srgb)
        func light(_ v: SIMD3<Float>) -> Float { v.x * 0.299 + v.y * 0.587 + v.z * 0.114 }
        var l: Float = 0, c: Float = 0, c0: Float = 0
        for y in stride(from: 460, to: 880, by: 7) { for x in stride(from: 800, to: 1290, by: 7) { let n = at(colour, w, x, y), o = at(old, w, x, y); l += abs(light(n) - light(o)); let want = SIMD3<Float>(clean[y * w + x]); c += abs((n.x - n.z) - (want.x - want.z)); c0 += abs((o.x - o.z) - (want.x - want.z)) } }
        XCTAssertLessThan(l / 4200, 0.0015); XCTAssertLessThan(c, c0 * 0.5)
        let s = try XCTUnwrap(p.suggestedNoiseReduction()); XCTAssertGreaterThan(s.light, 50); XCTAssertGreaterThan(s.colour, 50)
    }
    func testCleanPhotosStayAsTheyAre() throws {
        let model = Self.models.appendingPathComponent("Denoise.mlmodelc")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: model.path), "no network yet")
        Cleaner.modelURL = model
        // Display P3 colours outside sRGB, on a picture smaller than a tile and of an odd size.
        let p = try Photo(url: core.write(core.chart(width: 401, height: 263, space: CGColorSpace.displayP3), "w.png"))
        var a = Adjustments(); a.noiseLuminance = 100; a.noiseColor = 100
        p.prepare(a, noise: true)
        let v = try core.values(p, a, .displayP3), old = try core.values(p, Adjustments(), .displayP3)
        XCTAssertFalse(v.contains { !$0.isFinite })
        var s: Float = 0; for i in v.indices { s += abs(v[i] - old[i]) }
        XCTAssertLessThan(s / Float(v.count), 0.006)
        let q = try XCTUnwrap(p.suggestedNoiseReduction()); XCTAssertLessThan(q.light, 30)
        p.releaseNoise(); XCTAssertFalse(p.isPrepared(a))
    }

    // MARK: Matching a set

    func testTheSamePlaceIsMatchedExactly() throws {
        var d = Dice(33)
        let spots = (0..<260).map { _ in (d.next() * 1200, d.next() * 800, 15 + d.next() * 70, SIMD3(0.1 + d.next() * 0.55, 0.1 + d.next() * 0.55, 0.1 + d.next() * 0.55)) }
        func room(_ x: Double, _ y: Double) -> SIMD3<Double> { spots.first { hypot(x - $0.0, y - $0.1) < $0.2 }?.3 ?? SIMD3(0.35, 0.33, 0.3) }
        let one = try photo(1200, 800, "1.png") { x, y in room(Double(x), Double(y)) }
        // The same room, darker, bluer and from a little further to the right.
        let light = SIMD3(0.52, 0.6, 0.78), two = try photo(1200, 800, "2.png") { x, y in ColorMath.encode(ColorMath.decode(room(Double(x) + 30, Double(y) + 12)) * light) }
        var a = Adjustments(); a.exposure = 0.2; a.temperature = 10; a.contrast = 10
        let r = try XCTUnwrap(SetMatcher.Reference(one, a)), (m, how) = SetMatcher.match(two, a, to: r)
        XCTAssertEqual("\(how)", "place"); XCTAssertGreaterThan(m.exposure, 0.75); XCTAssertGreaterThan(m.temperature, 20); XCTAssertEqual(m.contrast, 10)
        let v = try core.values(one, a, .srgb), n = try core.values(two, m, .srgb), before = try core.values(two, a, .srgb)
        var good: Float = 0, bad: Float = 0
        for y in stride(from: 100, to: 700, by: 23) { for x in stride(from: 100, to: 1100, by: 23) { good += simd_length(at(v, 1200, x + 30, y + 12) - at(n, 1200, x, y)); bad += simd_length(at(v, 1200, x + 30, y + 12) - at(before, 1200, x, y)) } }
        XCTAssertLessThan(good, bad * 0.25)
        // A photo matches itself without any change.
        let (same, _) = SetMatcher.match(one, a, to: r); XCTAssertEqual(same.exposure, a.exposure, accuracy: 0.02); XCTAssertEqual(same.temperature, a.temperature, accuracy: 1.5)
    }

    // MARK: Paper

    func testPaperIsNeverAsWhiteOrAsBlackAsTheScreen() throws {
        let cg = masks.picture(300, 100) { x, _ in x < 100 ? .one : x < 200 ? .zero : SIMD3(0.5, 0.5, 0.5) }
        for paper in [PaperProfile.glossy, .matte] + PaperProfile.installed().filter({ $0.printer.contains("L8050") }) {
            let q = try XCTUnwrap(Proof.picture(cg, on: paper), paper.paper), v = core.pixels(q.picture)
            let white = (0..<3).map { Int(v[(50 * 300 + 50) * 4 + $0]) }, black = (0..<3).map { Int(v[(50 * 300 + 150) * 4 + $0]) }, grey = (0..<3).map { Int(v[(50 * 300 + 250) * 4 + $0]) }
            XCTAssertTrue(white.allSatisfy { $0 > 205 && $0 < 254 }, "\(paper.paper) \(white)"); XCTAssertLessThan(white.max()! - white.min()!, 16, "paper isn't yellow: \(white)")
            XCTAssertTrue(black.allSatisfy { $0 > 3 && $0 < 90 }, "\(paper.paper) \(black)"); XCTAssertLessThan(grey.max()! - grey.min()!, 18)
            let w = Proof.white(of: paper); XCTAssertEqual(w.y * 255, Double(white[1]), accuracy: 2)
        }
        // Marking leaves everything that can be printed as it is.
        let plain = try XCTUnwrap(Proof.picture(cg, on: .matte, marking: true, paper: false)); XCTAssertEqual(plain.lost, 0); XCTAssertEqual(core.pixels(plain.picture)[0], 255)
    }

    // MARK: The finished file

    func testBorderIsPureAndTheFileHasTheRightSize() throws {
        let p = try Photo(url: core.write(core.chart(width: 1200, height: 800), "b.png"))
        var s = ExportSettings(); s.frame.isOn = true; s.frame.width = 5; s.frame.shape = .portrait; s.size = .longSide(1000)
        var place = Exporter.layout(p.size, Adjustments(), s)
        XCTAssertEqual(place.sheet, CGSize(width: 800, height: 1000)); XCTAssertEqual(place.photo.width / place.photo.height, 1.5, accuracy: 0.01)
        XCTAssertEqual(place.photo.minX, 800 - place.photo.maxX, accuracy: 1.01); XCTAssertGreaterThan(place.photo.minX, 30)
        for (format, dark) in [(ExportSettings.Format.jpeg, false), (.png, true), (.tiff, false)] {
            s.format = format; s.frame.isDark = dark
            let url = core.dir.appendingPathComponent("framed.\(format.fileExtension)")
            try Exporter().export(p, Adjustments(), s, to: url)
            let cg = core.load(url), v = core.pixels(cg), want: UInt8 = dark ? 0 : 255
            XCTAssertEqual(CGSize(width: cg.width, height: cg.height), place.sheet)
            for (x, y) in [(0, 0), (799, 999), (400, 100), (10, 500), (790, 500)] { for c in 0..<3 { XCTAssertEqual(v[(y * 800 + x) * 4 + c], want, "\(format) at \(x) \(y)") } }
            let i = (Int(place.photo.midY) * 800 + Int(place.photo.midX)) * 4; XCTAssertNotEqual(v[i], want)
        }
        // At full size the photo keeps every pixel and the border comes on top.
        s.size = .original; s.frame.shape = .photo; place = Exporter.layout(p.size, Adjustments(), s)
        XCTAssertEqual(place.photo.size, p.size); XCTAssertEqual(place.sheet, CGSize(width: 1320, height: 920))
        s.size = .paper(width: 4, height: 6); s.dpi = 100; place = Exporter.layout(p.size, Adjustments(), s); XCTAssertLessThanOrEqual(place.sheet.width, 600); XCTAssertLessThanOrEqual(place.sheet.height, 400)
        s.frame.isOn = false; s.size = .original; XCTAssertEqual(Exporter.outputSize(p.size, Adjustments(), s), p.size)
    }

    func testWatermarkSitsInItsCornerAndKeepsTheLogosColours() throws {
        let p = try photo(1000, 700, "g.png") { _, _ in SIMD3(0.4, 0.4, 0.4) }
        var s = ExportSettings(); s.watermark.isOn = true; s.watermark.text = "Neha & Aman"; s.watermark.font = "Didot"; s.watermark.size = 40; s.watermark.opacity = 100; s.format = .png
        func changed(_ s: ExportSettings) throws -> CGRect {
            let u = core.dir.appendingPathComponent("w.png"); try? FileManager.default.removeItem(at: u); try Exporter().export(p, Adjustments(), s, to: u)
            let v = core.pixels(core.load(u)); var r = CGRect.null
            for y in 0..<700 { for x in 0..<1000 where abs(Int(v[(y * 1000 + x) * 4]) - 102) > 40 { r = r.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
            return r
        }
        for n in 0..<9 {
            s.watermark.place = n
            let r = try changed(s)
            XCTAssertFalse(r.isNull); XCTAssertTrue(CGRect(x: 5, y: 5, width: 990, height: 690).contains(r), "place \(n): \(r)")
            if n % 3 == 0 { XCTAssertLessThan(r.minX, 60) } else if n % 3 == 2 { XCTAssertGreaterThan(r.maxX, 940) } else { XCTAssertEqual(r.midX, 500, accuracy: 25) }
            if n / 3 == 0 { XCTAssertLessThan(r.minY, 60) } else if n / 3 == 2 { XCTAssertGreaterThan(r.maxY, 640) } else { XCTAssertEqual(r.midY, 350, accuracy: 30) }
        }
        // A logo with a transparent background.
        let c = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.4, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        s.watermark.logo = core.write(c.makeImage()!, "logo.png").path; s.watermark.place = 0; s.watermark.size = 50
        let u = core.dir.appendingPathComponent("l.png"); try Exporter().export(p, Adjustments(), s, to: u)
        let v = core.pixels(core.load(u)), i = (50 * 1000 + 60) * 4
        XCTAssertEqual(Int(v[i]), 255, accuracy: 2); XCTAssertEqual(Int(v[i + 1]), 51, accuracy: 3); XCTAssertEqual(Int(v[i + 2]), 102, accuracy: 3)
        let clear = (50 * 1000 + 180) * 4; XCTAssertEqual(Int(v[clear]), 102, accuracy: 1, "the transparent half")
        s.watermark.logo = "/nowhere/logo.png"; XCTAssertThrowsError(try Exporter().export(p, Adjustments(), s, to: core.dir.appendingPathComponent("x.png")))
    }

    func testExportSettingsFromBeforeStayAndPreviewLooksLikeTheFile() throws {
        let old = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"jpeg","quality":92,"space":"displayP3","size":{"longSide":{"_0":1350}},"dpi":300,"sharpening":"screen","keepCameraInfo":false,"keepLocation":false}"#.utf8))
        XCTAssertEqual(old.quality, 92); XCTAssertEqual(old.size, .longSide(1350)); XCTAssertEqual(old.space, .displayP3); XCTAssertFalse(old.keepCameraInfo); XCTAssertFalse(old.frame.isOn)
        var s = ExportSettings(); s.frame.isOn = true; s.watermark.isOn = true; s.watermark.text = "A"
        XCTAssertEqual(try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(s)), s)
        let p = try Photo(url: core.write(core.chart(width: 1200, height: 800), "v.png"))
        let small = try XCTUnwrap(Exporter().preview(p, Adjustments(), s, longSide: 660)), place = Exporter.layout(p.size, Adjustments(), s)
        XCTAssertEqual(Double(small.width) / Double(small.height), place.sheet.width / place.sheet.height, accuracy: 0.01); XCTAssertEqual(max(small.width, small.height), 660)
    }

    func testBeforeAndAfterShareTheirPlace() throws {
        let e = Engine.shared, p = try photo(400, 300) { x, _ in SIMD3(repeating: 0.2 + 0.5 * Double(x) / 400) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 440, height: 340, mipmapped: false); d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        let t = try XCTUnwrap(e.gpu.device.makeTexture(descriptor: d)); var a = Adjustments(); a.exposure = 1
        func draw(_ before: (Adjustments, CGFloat)?) throws -> [Float16] { let q = try e.present(p, a, base: p.full(), rect: CGRect(x: 20, y: 20, width: 400, height: 300), on: t, space: .srgb, clipping: false, grey: 0.1, before: before); try q.finish(); var v = [Float16](repeating: 0, count: 440 * 340 * 4); t.getBytes(&v, bytesPerRow: 440 * 8, from: MTLRegionMake2D(0, 0, 440, 340), mipmapLevel: 0); return v }
        let after = try draw(nil), split = try draw((Adjustments(), 200)); a = Adjustments(); let before = try draw(nil)
        for y in stride(from: 5, to: 335, by: 11) { for x in stride(from: 3, to: 437, by: 7) { let i = (y * 440 + x) * 4; XCTAssertEqual(split[i], x < 200 ? before[i] : after[i], accuracy: 0.002, "\(x) \(y)") } }
    }
}
private extension Double { var f: Float { Float(self) } }
