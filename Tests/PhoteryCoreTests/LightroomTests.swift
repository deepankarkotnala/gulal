import XCTest
import Compression
import CoreImage
import ImageIO
import simd
@testable import PhoteryCore

final class LightroomTests: XCTestCase {
    let core = CoreTests()
    var dir: URL { core.dir }
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }

    func xmp(_ attributes: String, _ inside: String = "", name: String = "Test") -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(attributes)>
        <crs:Name><rdf:Alt><rdf:li xml:lang="x-default">\(name)</rdf:li></rdf:Alt></crs:Name>\(inside)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }
    func read(_ text: String, _ file: String = "a.xmp") throws -> LightroomPreset {
        let u = dir.appendingPathComponent(file)
        try text.write(to: u, atomically: true, encoding: .utf8)
        let r = LightroomReader.read([u])
        guard let p = r.presets.first else { throw LUTError(r.problems.first ?? "nothing") }
        return p
    }

    // MARK: Reading

    func testReadsXMP() throws {
        let p = try read(xmp(#"crs:Exposure2012="+0.45" crs:Contrast2012="-12" crs:HueAdjustmentOrange="+8" crs:SplitToningShadowHue="220" crs:SplitToningShadowSaturation="14""#,
            #"<crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 18</rdf:li><rdf:li>128, 130</rdf:li><rdf:li>255, 240</rdf:li></rdf:Seq></crs:ToneCurvePV2012><crs:Look crs:Name="Modern 05" crs:Amount="1"><crs:Parameters crs:Contrast2012="+99"/></crs:Look>"#, name: "Golden &amp; Soft"))
        XCTAssertEqual(p.name, "Golden & Soft")
        XCTAssertEqual(p.values["Exposure2012"], 0.45); XCTAssertEqual(p.values["Contrast2012"], -12, "values of the nested look must not leak out")
        XCTAssertEqual(p.values["HueAdjustmentOrange"], 8); XCTAssertEqual(p.curves[0].count, 3); XCTAssertEqual(p.curves[0][0].y, 18.0 / 255, accuracy: 1e-9)
        XCTAssertEqual(p.profile, "Modern 05"); XCTAssertTrue(p.missing.contains { $0.contains("Modern 05") })
    }

    func testReadsSettingsWrittenAsElements() throws {
        let p = try read(xmp("", "<crs:Exposure2012>-0.30</crs:Exposure2012><crs:Vibrance>+25</crs:Vibrance><crs:ConvertToGrayscale>True</crs:ConvertToGrayscale>"))
        XCTAssertEqual(p.values["Exposure2012"], -0.3); XCTAssertEqual(p.values["Vibrance"], 25); XCTAssertTrue(p.isBlackAndWhite)
    }

    func testReadsOldTemplates() throws {
        let p = try read("""
        s = { id = "X", title = "Old one", type = "Develop", value = { settings = {
            Contrast2012 = 22, Exposure2012 = -0.25, ConvertToGrayscale = false,
            GradientBasedCorrections = { { LocalExposure2012 = 0.5, Contrast2012 = 77 } },
            ToneCurvePV2012 = { 0, 10, 255, 250 }, HueAdjustmentGreen = -40, WhiteBalance = "As Shot" }, uuid = "Y" }, version = 0 }
        """, "old.lrtemplate")
        XCTAssertEqual(p.name, "Old one"); XCTAssertEqual(p.values["Contrast2012"], 22); XCTAssertEqual(p.values["HueAdjustmentGreen"], -40)
        XCTAssertEqual(p.curves[0].count, 2); XCTAssertTrue(p.missing.contains { $0.contains("masks") })
    }

    func testTranslatesVeryOldPresets() throws {
        let p = try read(xmp(#"crs:Exposure="+0.50" crs:Brightness="+50" crs:Contrast="+45" crs:HighlightRecovery="30" crs:FillLight="20" crs:Shadows="15""#))
        XCTAssertEqual(p.values["Exposure2012"], 0.5); XCTAssertEqual(p.values["Contrast2012"], 20); XCTAssertEqual(p.values["Highlights2012"], -30); XCTAssertEqual(p.values["Shadows2012"], 20)
        XCTAssertFalse(p.missing.isEmpty)
    }

    func testBadFilesAreReportedNotCrashed() throws {
        let files: [(String, Data)] = [("empty.xmp", Data()), ("junk.xmp", Data((0..<4000).map { UInt8($0 % 251) })), ("cut.xmp", Data(xmp(#"crs:Exposure2012="+1""#).utf8.prefix(260))), ("nothing.xmp", Data(xmp("").utf8)),
            ("bomb.xmp", Data(#"<?xml version="1.0"?><!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><x:xmpmeta xmlns:x="a"><b>&x;</b></x:xmpmeta>"#.utf8)),
            ("junk.lrtemplate", Data("settings = { { { = = , }".utf8)), ("open.lrtemplate", Data("s = { settings = { A = { 1, 2".utf8)), ("junk.dng", Data([73, 73, 42, 0, 255, 255, 255, 127] + [UInt8](repeating: 7, count: 300))), ("tiny.dng", Data([73, 73])),
            ("loop.dng", Data([73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 74, 1, 4, 0, 1, 0, 0, 0, 8, 0, 0, 0, 8, 0, 0, 0])), ("fake.zip", Data("not a zip".utf8))]
        var urls: [URL] = []
        for (n, d) in files { let u = dir.appendingPathComponent(n); try d.write(to: u); urls.append(u) }
        let r = LightroomReader.read(urls)
        XCTAssertEqual(r.presets.count, 0); XCTAssertEqual(r.problems.count, files.count)
        XCTAssertFalse(r.problems.contains { $0.contains("root:") })
        // Absurd numbers are held in range.
        let p = try read(xmp(#"crs:Exposure2012="1e300" crs:Contrast2012="nan" crs:Vibrance="+10""#))
        XCTAssertLessThanOrEqual(p.values["Exposure2012"] ?? 0, 50000); XCTAssertNil(p.values["Contrast2012"])
    }

    func testZipFolderAndRepeats() throws {
        let pack = dir.appendingPathComponent("My_Pack"), inner = pack.appendingPathComponent("Warm")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try xmp(#"crs:Exposure2012="+0.45""#, name: "One").write(to: inner.appendingPathComponent("one.xmp"), atomically: true, encoding: .utf8)
        try xmp(#"crs:Exposure2012="+0.45""#, name: "One again").write(to: inner.appendingPathComponent("copy.xmp"), atomically: true, encoding: .utf8)
        try xmp(#"crs:Exposure2012="-0.45""#, name: "Two").write(to: pack.appendingPathComponent("two.xmp"), atomically: true, encoding: .utf8)
        let zip = dir.appendingPathComponent("pack.zip"), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-c", "-k", "--keepParent", pack.path, zip.path]
        try p.run(); p.waitUntilExit()
        for source in [pack, zip] {
            let r = LightroomReader.read([source])
            XCTAssertEqual(r.presets.count, 2); XCTAssertEqual(r.repeats, 1); XCTAssertEqual(Set(r.presets.map(\.group)), ["My Pack", "Warm"])
        }
        XCTAssertEqual(LightroomReader.tidy("Marc Tutorial Presets-20261105T112232Z-1-001"), "Marc Tutorial Presets")
    }

    // MARK: Profile tables

    /// Writes a table the way Adobe's published format describes, to check the reader against it.
    func encode(_ n: Int, _ f: (SIMD3<Double>) -> SIMD3<Double>) -> String {
        var b: [UInt8] = []
        func u32(_ v: Int) { for k in 0..<4 { b.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
        [1, 1, 3, n].forEach(u32)
        let nop = (0..<n).map { ($0 * 0xFFFF + (n >> 1)) / (n - 1) }
        for r in 0..<n { for g in 0..<n { for bl in 0..<n {
            let c = f(SIMD3(Double(r), Double(g), Double(bl)) / Double(n - 1))
            for (k, i) in [r, g, bl].enumerated() { let v = UInt16(min(max(c[k], 0), 1) * 65535) &- UInt16(nop[i]); b.append(UInt8(v & 255)); b.append(UInt8(v >> 8)) }
        } } }
        [0, 1, 0].forEach(u32); b += [UInt8](repeating: 0, count: 16)
        var z = [UInt8](repeating: 0, count: b.count + 1000)
        let m = compression_encode_buffer(&z, z.count, b, b.count, nil, COMPRESSION_ZLIB)
        var all: [UInt8] = []
        for k in 0..<4 { all.append(UInt8(truncatingIfNeeded: b.count >> (8 * k))) }
        all += [0x78, 0x9C] + z.prefix(m) + [0, 0, 0, 0]
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz.-:+=^!/*?`'|()[]{}@%$#".utf8)
        var out: [UInt8] = []
        for i in stride(from: 0, to: all.count, by: 4) {
            let part = Array(all[i..<min(i + 4, all.count)])
            var v = part.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            for _ in 0..<(part.count + 1) { out.append(digits[Int(v % 85)]); v /= 85 }
        }
        return String(decoding: out, as: UTF8.self)
    }
    func testReadsEmbeddedProfileTables() throws {
        let t = try XCTUnwrap(ProfileTable(encoded: encode(9) { SIMD3($0.y, $0.x, $0.z * 0.5) }))
        let x = ColorMath.encode(ColorMath.srgbToWork * ColorMath.decode(SIMD3(0.7, 0.4, 0.6)))
        let y = ColorMath.encode(ColorMath.workToSRGB * ColorMath.decode(t.lut(size: 65).sample(x)))
        XCTAssertEqual(y.x, 0.4, accuracy: 0.02); XCTAssertEqual(y.y, 0.7, accuracy: 0.02); XCTAssertEqual(y.z, 0.3, accuracy: 0.02)
        XCTAssertNil(ProfileTable(encoded: "hello")); XCTAssertNil(ProfileTable(encoded: String(repeating: "aB3#", count: 5000)))
    }

    // MARK: The picture

    func values(_ photo: Photo, _ p: LightroomPreset, _ change: (inout Adjustments) -> Void = { _ in }) throws -> [Float] {
        Engine.shared.presetProvider = { [p.id: p][$0] }
        var a = Adjustments(); a.look = LookSelection(id: p.id); change(&a)
        return try core.values(photo, a, .srgb)
    }

    func testEmptyPresetChangesNothing() throws {
        let photo = try Photo(url: core.write(core.chart(width: 420, height: 320), "n.png")), plain = try core.values(photo, Adjustments(), .srgb)
        let v = try values(photo, LightroomPreset(name: "n", group: "g"))
        var worst: Float = 0
        for i in v.indices { worst = max(worst, abs(v[i] - plain[i])) }
        XCTAssertLessThan(worst, 0.016)
    }

    /// Every Lightroom slider at both ends: no broken pixels, greys stay grey unless tinting was asked for, and never reversed.
    func testNoPresetBreaksAPicture() throws {
        let photo = try Photo(url: core.write(core.chart(width: 260, height: 200), "x.png"))
        let tints: Set<String> = ["IncrementalTemperature", "IncrementalTint", "ShadowTint", "SplitToningShadowSaturation", "SplitToningHighlightSaturation", "ColorGradeMidtoneSat", "ColorGradeGlobalSat"]
        let skip: Set<String> = ["Temperature", "Tint", "ConvertToGrayscale", "GrainAmount", "PostCropVignetteAmount", "Sharpness", "LuminanceSmoothing", "ColorNoiseReduction"]
        for k in LightroomPreset.known.sorted() where !skip.contains(k) && !k.hasSuffix("Split") && !k.hasPrefix("SharpenE") {
            for s in [-100.0, 100] {
                var p = LightroomPreset(name: k, group: "g")
                p.values[k] = k == "Exposure2012" ? s / 25 : s
                let v = try values(photo, p)
                XCTAssertFalse(v.contains { !$0.isFinite || $0 < -0.01 || $0 > 1.01 }, "\(k) \(s)")
                var last: Float = -1
                for x in 25..<258 {
                    let i = (12 * 260 + x) * 4                       // the grey ramp
                    if !tints.contains(k) { XCTAssertLessThan(max(v[i], v[i + 1], v[i + 2]) - min(v[i], v[i + 1], v[i + 2]), 0.012, "\(k) \(s) tints grey at \(x)") }
                    if !["Clarity2012", "Texture", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012", "Dehaze"].contains(k) { XCTAssertGreaterThan(v[i + 1], last - 0.012, "\(k) \(s) reverses at \(x)") }
                    last = v[i + 1]
                }
            }
        }
        var all = LightroomPreset(name: "all", group: "g")
        for k in LightroomPreset.known where !k.hasSuffix("Split") { all.values[k] = k.hasPrefix("Exposure") ? 2 : 100 }
        all.values["ConvertToGrayscale"] = 0; all.values["Temperature"] = nil
        XCTAssertFalse(try values(photo, all).contains { !$0.isFinite })
        all.values["ConvertToGrayscale"] = 1; all.values["SplitToningShadowSaturation"] = 0; all.values["SplitToningHighlightSaturation"] = 0; all.values["ColorGradeMidtoneSat"] = 0; all.values["ColorGradeGlobalSat"] = 0
        let g = try values(photo, all)
        for i in stride(from: 0, to: g.count, by: 4 * 53) { XCTAssertLessThan(max(g[i], g[i + 1], g[i + 2]) - min(g[i], g[i + 1], g[i + 2]), 0.012) }
    }

    func testStrengthAndCurveEnds() throws {
        let photo = try Photo(url: core.write(core.chart(width: 260, height: 200), "c.png"))
        var p = LightroomPreset(name: "c", group: "g")
        p.curves[0] = [CurvePoint(0, 40.0 / 255), CurvePoint(1, 220.0 / 255)]
        let v = try values(photo, p), i = (12 * 260 + 22) * 4, j = (12 * 260 + 259) * 4
        XCTAssertEqual(v[j], 220.0 / 255, accuracy: 0.006); XCTAssertEqual(v[i], 0.157 + 22.0 / 259 * 0.70, accuracy: 0.04)
        let none = try values(photo, p) { $0.look?.strength = 0 }, half = try values(photo, p) { $0.look?.strength = 50 }
        XCTAssertEqual(none[j], 1, accuracy: 0.004); XCTAssertEqual(half[j], (1 + 220.0 / 255) / 2, accuracy: 0.01)
    }

    func testPresetAsCubeMatchesPreset() throws {
        var p = LightroomPreset(name: "k", group: "g")
        p.values = ["Vibrance": 30, "HueAdjustmentGreen": -40, "SaturationAdjustmentBlue": -50, "SplitToningShadowSaturation": 15, "SplitToningShadowHue": 220]
        p.curves[0] = [CurvePoint(0, 0.06), CurvePoint(0.5, 0.52), CurvePoint(1, 0.96)]
        let photo = try Photo(url: core.write(core.chart(width: 260, height: 200), "k.png")), direct = try values(photo, p)
        let lut = try Engine.shared.cube(from: p, size: 48), px = core.pixels(core.chart(width: 260, height: 200))
        var sum = 0.0, n = 0.0
        for i in stride(from: 0, to: px.count, by: 4 * 41) {
            let y = lut.sample(SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2])) / 255)
            for c in 0..<3 { sum += abs(y[c] - Double(direct[i + c])); n += 1 }
        }
        XCTAssertLessThan(sum / n, 0.006)
    }

    /// The correction solver must recover a difference it was built for, and stay calm about colours it never saw.
    func testCorrectionSolver() {
        var pairs: [(SIMD3<Double>, SIMD3<Double>)] = []
        var seed: UInt64 = 7
        func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
        for i in 0..<6000 {
            let x = SIMD3(0.1 + 0.8 * r(), 0.05 * r(), 0.08 * r())
            var y = x + SIMD3(0.03 * sin(x.x * 4), 0.01, -0.006)
            if i % 40 == 0 { y = SIMD3(1, 0, 0) }                 // lettering
            pairs.append((x, y))
        }
        let c = LightroomCalibration.solve(pairs, monochrome: false)
        XCTAssertEqual(c.levels.count, 48); XCTAssertEqual(c.zones.count, 72)
        let mid = 7 * 3
        XCTAssertEqual(Double(c.levels[mid]), 0.03 * sin(7.0 / 15 * 4), accuracy: 0.008); XCTAssertEqual(c.levels[mid + 1], 0.01, accuracy: 0.006)
        for k in stride(from: 5 * 3 * 3, to: 6 * 3 * 3, by: 1) { XCTAssertLessThan(abs(c.zones[k]), 0.08, "blue was never seen, so it must hardly change") }
    }

    // MARK: Retouching

    func skin(_ w: Int, _ h: Int) -> CGImage {
        var px = [UInt8](repeating: 255, count: w * h * 4), seed: UInt32 = 5
        for y in 0..<h { for x in 0..<w {
            seed = seed &* 1664525 &+ 1013904223
            let pore = Double(Int(seed >> 24) - 128) / 128 * 5, blotch = 9 * sin(Double(x) / 6) * cos(Double(y) / 7), i = (y * w + x) * 4
            var c = SIMD3(198 + blotch + pore, 152 + blotch * 1.2 + pore, 128 + blotch + pore)
            if hypot(Double(x - w / 4), Double(y - h / 4)) < 4 { c = SIMD3(90, 55, 45) }          // a mole
            if x > w * 3 / 4 { c = SIMD3(40, 28, 25) }                                            // hair
            for k in 0..<3 { px[i + k] = UInt8(min(max(c[k], 0), 255)) }
        } }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return ctx.makeImage()!
    }

    func testSmoothingOnlyWherePaintedAndKeepsPores() throws {
        let w = 600, h = 400, photo = try Photo(url: core.write(skin(w, h), "s.png")), before = try core.values(photo, Adjustments(), .srgb)
        var a = Adjustments()
        a.retouch.strokes = [.init(points: [0.35, 0.65, 0.72, 0.65], radius: 0.10, softness: 0.3, erases: false)]
        a.retouch.smoothing = 100
        let after = try core.values(photo, a, .srgb)
        func at(_ v: [Float], _ x: Int, _ y: Int) -> Float { v[(y * w + x) * 4 + 1] }
        for y in stride(from: 0, to: 180, by: 7) { for x in stride(from: 0, to: w, by: 7) { XCTAssertEqual(at(after, x, y), at(before, x, y), accuracy: 0.002, "outside the brush nothing may change") } }
        // Blotches: variation between small averages. Pores: variation between neighbouring pixels.
        func blotches(_ v: [Float]) -> Float {
            var m: [Float] = []
            for y in stride(from: 236, to: 284, by: 8) { for x in stride(from: 220, to: 400, by: 8) { var s: Float = 0; for j in 0..<8 { for i in 0..<8 { s += at(v, x + i, y + j) } }; m.append(s / 64) } }
            let a = m.reduce(0, +) / Float(m.count); return (m.reduce(0) { $0 + ($1 - a) * ($1 - a) } / Float(m.count)).squareRoot()
        }
        func pores(_ v: [Float]) -> Float { var s: Float = 0; for y in 236..<284 { for x in 220..<400 { s += abs(at(v, x, y) - at(v, x + 1, y)) } }; return s }
        XCTAssertLessThan(blotches(after), blotches(before) * 0.45); XCTAssertGreaterThan(pores(after), pores(before) * 0.55)
        // The hairline inside the brush stays put.
        XCTAssertEqual(at(after, 470, 260), at(before, 470, 260), accuracy: 0.03)
        a.retouch.strokes.append(.init(points: [0.35, 0.65, 0.72, 0.65], radius: 0.14, softness: 0.1, erases: true))
        XCTAssertEqual(try core.values(photo, a, .srgb)[(260 * w + 300) * 4], before[(260 * w + 300) * 4], accuracy: 0.002, "erasing brings the photo back")
    }

    func testSpotIsReplacedWithoutASeamAndFollowsTheCrop() throws {
        let w = 600, h = 400, photo = try Photo(url: core.write(skin(w, h), "m.png"))
        var a = Adjustments()
        a.retouch.spots = [Engine.shared.spot(photo, x: 0.25, y: 0.25, radius: 0.012)]
        for turned in [false, true] {
            if turned { a.geometry.quarterTurns = 1; a.geometry.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.6) }
            let v = try core.values(photo, a, .srgb), s = Engine.croppedSize(photo.size, a.geometry)
            let c = Engine.shownPoint(CGPoint(x: 0.25, y: 0.25), photo.size, a.geometry), cx = Int(c.x * s.width), cy = Int(c.y * s.height)
            for y in (cy - 10)...(cy + 10) { for x in (cx - 10)...(cx + 10) { XCTAssertGreaterThan(v[(y * Int(s.width) + x) * 4], 0.66, "the mole is gone \(turned)") } }
            let back = Engine.photoPoint(c, photo.size, a.geometry)
            XCTAssertEqual(back.x, 0.25, accuracy: 1e-6); XCTAssertEqual(back.y, 0.25, accuracy: 1e-6)
        }
    }

    func testPaintingInStepsEqualsPaintingAtOnce() throws {
        let gpu = Engine.shared.gpu, size = CGSize(width: 1500, height: 1000)
        func bytes(_ t: Tex) -> [UInt8] { var b = [UInt8](repeating: 0, count: t.width * t.height); t.texture.getBytes(&b, bytesPerRow: t.width, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0); return b }
        let first = Retouch.Stroke(points: [0.1, 0.1, 0.4, 0.3], radius: 0.03, softness: 0.5, erases: false)
        var second = Retouch.Stroke(points: [0.5, 0.5], radius: 0.05, softness: 0.8, erases: false)
        let live = RetouchMask()
        _ = try live.texture(for: [first], photo: "a", size: size, gpu: gpu)
        for p in [[0.52, 0.55], [0.6, 0.6], [0.7, 0.4]] as [[Float]] { second.points += p; _ = try live.texture(for: [first, second], photo: "a", size: size, gpu: gpu) }
        let once = try RetouchMask().texture(for: [first, second], photo: "a", size: size, gpu: gpu)
        XCTAssertEqual(bytes(try live.texture(for: [first, second], photo: "a", size: size, gpu: gpu)), bytes(once))
        XCTAssertEqual(bytes(try live.texture(for: [first], photo: "a", size: size, gpu: gpu)), bytes(try RetouchMask().texture(for: [first], photo: "a", size: size, gpu: gpu)), "undo")
    }

    func testZoomedRetouchAndPresetMatchTheWholePicture() throws {
        let photo = try Photo(url: core.write(skin(900, 700), "z.png")), e = Engine.shared
        var p = LightroomPreset(name: "z", group: "g"); p.values = ["Highlights2012": -60, "Shadows2012": 50, "Clarity2012": 20, "Dehaze": 15, "Contrast2012": 20]
        e.presetProvider = { [p.id: p][$0] }
        var a = Adjustments(); a.look = LookSelection(id: p.id); a.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        a.retouch.strokes = [.init(points: [0.2, 0.2, 0.6, 0.6], radius: 0.12, softness: 0.5, erases: false)]; a.retouch.spots = [e.spot(photo, x: 0.25, y: 0.25, radius: 0.012)]
        let p1 = try Pass(e.gpu), whole = try e.render(p1, photo, a, base: photo.full()).picture, w = try e.floats(p1, whole.tex)
        let p2 = try Pass(e.gpu), part = try e.render(p2, photo, a, base: photo.full(), region: CGRect(x: 120, y: 90, width: 260, height: 200)).picture, q = try e.floats(p2, part.tex)
        var worst: Float = 0
        for y in 90..<290 { for x in 120..<380 { for c in 0..<3 {
            worst = max(worst, abs(w[(y * Int(whole.region.width) + x) * 4 + c] - q[((y - Int(part.region.minY)) * Int(part.region.width) + x - Int(part.region.minX)) * 4 + c]))
        } } }
        XCTAssertLessThan(worst, 0.004)
    }

    // MARK: Other

    func testQuickPhotoLooksLikeTheRealOne() throws {
        let url = core.write(core.chart(width: 3000, height: 2000), "q.jpg", props: [kCGImageDestinationLossyCompressionQuality: 1, kCGImagePropertyOrientation: 6])
        let full = try Photo(url: url), quick = try Photo(url: url, quick: true)
        XCTAssertEqual(full.size, quick.size)
        var a = Adjustments(); a.look = LookSelection(id: "tealorange"); a.shadows = 30; a.geometry.crop = CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
        let x = try Engine.shared.pixels(full, a, longSide: 120, space: .srgb, text: false), y = try Engine.shared.pixels(quick, a, longSide: 120, space: .srgb, text: false)
        XCTAssertEqual(x.width, y.width); XCTAssertEqual(x.height, y.height)
        XCTAssertLessThan(zip(x.pixels, y.pixels).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.pixels.count), 3)
    }

    func testMatchingMovesTowardsTheReferenceAndStaysSmooth() throws {
        let photo = try Photo(url: core.write(core.chart(), "p.png"))
        var warm = Adjustments(); warm.temperature = 40; warm.exposure = -0.6
        let ref = core.write(try Exporter().cgImage(photo, warm, size: photo.size), "ref.png"), lut = try LookMatcher.match(photo, Adjustments(), to: ref)
        let g = lut.sample(SIMD3(repeating: 0.6))
        XCTAssertGreaterThan(g.x, g.z + 0.01); XCTAssertLessThan(g.y, 0.6)
        var last = -1.0
        for i in 0...200 { let y = lut.sample(SIMD3(repeating: Double(i) / 200)).y; XCTAssertGreaterThanOrEqual(y, last - 0.002); last = y }
        XCTAssertThrowsError(try LookMatcher.match(photo, Adjustments(), to: dir.appendingPathComponent("missing.jpg")))
    }

    func testEveryBuiltInLookIsListedOnce() {
        XCTAssertEqual(Set(BuiltInLook.all.map(\.id)).count, BuiltInLook.all.count); XCTAssertEqual(Set(BuiltInLook.all.map(\.name)).count, BuiltInLook.all.count)
        XCTAssertEqual(Set(BuiltInLook.all.map(\.group)), Set(BuiltInLook.groups))
        XCTAssertFalse(BuiltInLook.all.contains { $0.id.hasPrefix("lr-") })
    }
}
