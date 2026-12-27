import XCTest
import CoreGraphics
import ImageIO
import simd
@testable import PhoteryCore

final class MaskTests: XCTestCase {
    let core = CoreTests()
    override func setUpWithError() throws {
        try core.setUpWithError()
        SceneAnalysis.modelURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Models/Scene.mlmodelc").standardizedFileURL
    }
    override func tearDown() { core.tearDown() }

    func picture(_ w: Int, _ h: Int, _ f: (Int, Int) -> SIMD3<Double>) -> CGImage {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let c = simd_clamp(f(x, y), .zero, .one) * 255; for k in 0..<3 { px[(y * w + x) * 4 + k] = UInt8(c[k].rounded()) } } }
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    }
    func everything() -> Mask { var m = Mask(.brush); m.strokes = [.init(points: [0, 0.5, 1, 0.5], radius: 2, softness: 0, erases: false)]; return m }

    func testBrushChangesOnlyThePaintedArea() throws {
        let photo = try Photo(url: core.write(picture(400, 300) { _, _ in SIMD3(0.4, 0.42, 0.45) }, "b.png")), before = try core.values(photo, Adjustments(), .srgb)
        var a = Adjustments(), m = Mask(.brush)
        m.strokes = [.init(points: [0.25, 0.5], radius: 0.1, softness: 0.2, erases: false)]; m.exposure = 1
        a.masks = [m]
        func at(_ v: [Float], _ x: Int, _ y: Int) -> Float { v[(y * 400 + x) * 4 + 1] }
        var v = try core.values(photo, a, .srgb)
        XCTAssertGreaterThan(at(v, 100, 150), 0.55); XCTAssertEqual(at(v, 300, 150), at(before, 300, 150), accuracy: 1e-4)
        a.masks[0].inverted = true
        v = try core.values(photo, a, .srgb)
        XCTAssertGreaterThan(at(v, 300, 150), 0.55, "inverted")
        a.masks[0].inverted = false; a.masks[0].strokes.append(.init(points: [0.25, 0.5], radius: 0.14, softness: 0, erases: true))
        v = try core.values(photo, a, .srgb)
        XCTAssertEqual(at(v, 100, 150), at(before, 100, 150), accuracy: 1e-4, "erased")
        a.masks[0].strokes.removeLast(); a.masks[0].amount = 0
        XCTAssertEqual(at(try core.values(photo, a, .srgb), 100, 150), at(before, 100, 150), accuracy: 1e-4)
        a.masks[0].amount = 100; a.masks[0].isOn = false
        XCTAssertEqual(at(try core.values(photo, a, .srgb), 100, 150), at(before, 100, 150), accuracy: 1e-4)
    }

    func testNoMaskSliderBreaksAPicture() throws {
        let photo = try Photo(url: core.write(core.chart(width: 260, height: 200), "x.png"))
        let paths: [(String, WritableKeyPath<Mask, Double>, Double)] = [("exposure", \.exposure, 4), ("contrast", \.contrast, 100), ("highlights", \.highlights, 100), ("shadows", \.shadows, 100), ("temperature", \.temperature, 100),
            ("tint", \.tint, 100), ("saturation", \.saturation, 100), ("clarity", \.clarity, 100), ("dehaze", \.dehaze, 100)]
        var low = everything(), high = low
        func check(_ m: Mask, _ name: String, grey: Bool) throws {
            var a = Adjustments(); a.masks = [m]
            let v = try core.values(photo, a, .srgb)
            XCTAssertFalse(v.contains { !$0.isFinite || $0 < -0.01 || $0 > 1.01 }, name)
            if grey { for x in 25..<258 { let i = (12 * 260 + x) * 4; XCTAssertLessThan(max(v[i], v[i + 1], v[i + 2]) - min(v[i], v[i + 1], v[i + 2]), 0.012, "\(name) tints grey") } }
        }
        for (name, path, top) in paths {
            for s in [-top, top] { var m = everything(); m[keyPath: path] = s; try check(m, "\(name) \(s)", grey: !["temperature", "tint"].contains(name)) }
            low[keyPath: path] = -top; high[keyPath: path] = top
        }
        try check(low, "all low", grey: false); try check(high, "all high", grey: false)
    }

    /// Brightening a face must not turn it into a white patch, nor dim what is around it.
    func testBrighteningRollsOff() throws {
        let photo = try Photo(url: core.write(picture(256, 64) { x, _ in SIMD3(repeating: Double(x) / 255) }, "r.png"))
        var m = everything(), a = Adjustments(); m.exposure = 1.5; a.masks = [m]
        let v = try core.values(photo, a, .srgb)
        var last: Float = -1
        for x in 0..<256 { let y = v[(32 * 256 + x) * 4]; XCTAssertGreaterThan(y, last - 1e-4); last = y }
        XCTAssertLessThan(v[(32 * 256 + 200) * 4], 0.995); XCTAssertGreaterThan(v[(32 * 256 + 100) * 4], 0.55)
        m.strokes = [.init(points: [0.1, 0.5], radius: 0.05, softness: 0, erases: false)]; a.masks = [m]
        XCTAssertEqual(try core.values(photo, a, .srgb)[(32 * 256 + 250) * 4], 250.0 / 255, accuracy: 0.004, "the rest of the photo stays as it was")
    }

    /// Wires and twigs one or two pixels wide in front of a bright sky, darkened by two stops. The mask is made on a
    /// half-size copy, so this only works if the edges really are followed on the full-size photo.
    func testThinWiresLeaveNoHalo() throws {
        let w = 2800, h = 1200
        func wire(_ x: Int, _ y: Int) -> Bool { (x + y / 3) % 140 < 3 || y > 900 }
        let photo = try Photo(url: core.write(picture(w, h) { x, y in wire(x, y) ? SIMD3(0.16, 0.14, 0.12) : SIMD3(0.78, 0.86, 0.95) }, "w.png"))
        let scene = try XCTUnwrap(photo.scene())
        let k = Double(w) / Double(scene.width)
        var mask = [Float](repeating: 0, count: scene.width * scene.height)
        for y in 0..<scene.height { for x in 0..<scene.width { if !wire(Int((Double(x) + 0.5) * k), Int((Double(y) + 0.5) * k)) { mask[y * scene.width + x] = 1 } } }
        photo.masksReady["sky-"] = .some(try scene.upload(scene.follow(mask, radius: 4, epsilon: 4e-4)))
        var a = Adjustments(), m = Mask(.sky); m.exposure = -2; a.masks = [m]
        let v = try core.values(photo, a, .srgb), want = Float(ColorMath.encode(ColorMath.decode(0.86) / 4))
        var halo = 0, dark = 0, n = 0
        for y in stride(from: 100, to: 800, by: 13) { for x in 20..<(w - 20) {
            let g = v[(y * w + x) * 4 + 1]
            if wire(x, y) { if (x + y / 3) % 140 == 1, abs(g - 0.14) > 0.05 { dark += 1 } } else { n += 1; if g > want + 0.09 { halo += 1 } }
        } }
        XCTAssertLessThan(Double(halo) / Double(n), 0.002, "bright fringes next to the wires"); XCTAssertLessThan(dark, 20, "the wires themselves must not change")
        XCTAssertEqual(v[(1000 * w + 1400) * 4 + 1], 0.14, accuracy: 0.01)
    }

    func testFindsSkyInAPaintedLandscapeAndNothingInAWall() throws {
        var seed: UInt64 = 9
        func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
        let w = 1000, h = 700
        let ridge = (0..<w).map { 330 + 40 * sin(Double($0) / 90) + 14 * sin(Double($0) / 23) }
        let url = core.write(picture(w, h) { x, y in
            let n = r() * 0.05
            if Double(y) < ridge[x] { let t = Double(y) / 330, cloud = 0.16 * max(0, sin(Double(x) / 60 + Double(y) / 25) * cos(Double(y) / 40)); return SIMD3(0.35 + 0.35 * t + cloud, 0.56 + 0.24 * t + cloud, 0.86 + 0.06 * t + cloud) }
            if y < 480 { return SIMD3(0.16 + n, 0.27 + n * 1.5, 0.15 + n) }
            return SIMD3(0.36 + n * 2, 0.47 + n * 2, 0.20 + n)
        }, "land.png")
        let photo = try Photo(url: url)
        guard photo.finds(Mask(.sky)) else { throw XCTSkip("the scene model doesn't take this drawing for a landscape") }
        var a = Adjustments(), m = Mask(.sky); m.exposure = -2; a.masks = [m]
        let v = try core.values(photo, a, .srgb), p = try core.values(photo, Adjustments(), .srgb)
        XCTAssertLessThan(v[(120 * w + 500) * 4 + 1], p[(120 * w + 500) * 4 + 1] * 0.7); XCTAssertEqual(v[(600 * w + 500) * 4 + 1], p[(600 * w + 500) * 4 + 1], accuracy: 0.01)
        let wall = try Photo(url: core.write(picture(500, 400) { _, _ in SIMD3(0.7, 0.68, 0.64) }, "wall.png"))
        // (Not asked about sky: a picture of one plain colour could well be sky.)
        for k in [Mask.Kind.face, .skin, .person, .background] { XCTAssertFalse(wall.finds(Mask(k)), k.rawValue) }
        // A mask that finds nothing changes nothing, for example after copying edits to an indoor photo.
        var b = Adjustments(); m.kind = .face; b.masks = [m, Mask(.background)]
        XCTAssertEqual(try core.values(wall, b, .srgb), try core.values(wall, Adjustments(), .srgb))
    }

    /// Auto darkens a sky with clouds in it, but leaves one that is burnt out to plain white: that would only turn grey.
    func testAutoLeavesABurntSkyAlone() throws {
        func land(_ name: String, _ sky: @escaping (Int, Int) -> SIMD3<Double>) throws -> Photo {
            var seed: UInt64 = 9
            func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
            return try Photo(url: core.write(picture(1000, 700) { x, y in
                let n = r() * 0.05
                if Double(y) < 330 + 40 * sin(Double(x) / 90) + 14 * sin(Double(x) / 23) { return sky(x, y) }
                return y < 480 ? SIMD3(0.16 + n, 0.27 + n * 1.5, 0.15 + n) : SIMD3(0.36 + n * 2, 0.47 + n * 2, 0.20 + n)
            }, name))
        }
        let blue = try land("blue.png") { _, y in SIMD3(0.35 + 0.001 * Double(y), 0.56 + 0.0007 * Double(y), 0.86) }
        let white = try land("white.png") { _, _ in SIMD3(1, 1, 1) }
        let faint = try land("faint.png") { x, y in SIMD3(repeating: 0.955 + 0.045 * sin(Double(x) / 60 + Double(y) / 25)) }
        guard blue.finds(Mask(.sky)), white.finds(Mask(.sky)), faint.finds(Mask(.sky)) else { throw XCTSkip("the scene model doesn't take these drawings for landscapes") }
        XCTAssertLessThan(blue.suggestion(for: Mask(.sky)).exposure, -0.2)
        XCTAssertLessThan(faint.suggestion(for: Mask(.sky)).exposure, -0.2, "faint clouds are worth keeping")
        var m = Mask(.sky); m.exposure = -1; m.dehaze = 30
        let r = white.suggestion(for: m)
        XCTAssertFalse(r.changes); XCTAssertTrue(r.automatic); XCTAssertEqual(r.id, m.id)
    }

    func testMasksCopyToOtherPhotos() throws {
        var a = Adjustments(), face = Mask(.face), brush = Mask(.brush)
        face.exposure = 0.5; face.faces = [1]; face.strokes = [.init(points: [0.5, 0.5], radius: 0.1, softness: 0, erases: false)]; brush.exposure = 1; brush.strokes = face.strokes
        face.automatic = true; a.masks = [face, brush]; a.exposure = 0.2
        let b = Adjustments().copyingStyle(from: a)
        XCTAssertEqual(b.masks.count, 1); XCTAssertEqual(b.masks[0].exposure, 0.5); XCTAssertNil(b.masks[0].faces); XCTAssertTrue(b.masks[0].strokes.isEmpty); XCTAssertNotEqual(b.masks[0].id, face.id); XCTAssertTrue(b.masks[0].automatic)
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)), a)
        let old = try JSONDecoder().decode(Adjustments.self, from: Data(#"{"exposure":1,"masks":[{"kind":"sky","exposure":-0.5}]}"#.utf8))
        XCTAssertEqual(old.masks.first?.amount, 100); XCTAssertEqual(old.masks.first?.isOn, true)
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: Data(#"{"exposure":1,"masks":[{"kind":"moon"}]}"#.utf8)).exposure, 1)
    }

    func testZoomedMaskMatchesTheWholePictureAndTheCrop() throws {
        let photo = try Photo(url: core.write(core.chart(width: 900, height: 700), "z.png")), e = Engine.shared
        var a = Adjustments(), m = Mask(.brush)
        m.strokes = [.init(points: [0.2, 0.2, 0.7, 0.6], radius: 0.12, softness: 0.6, erases: false)]; m.exposure = 0.8; m.shadows = 40; m.clarity = 30; m.dehaze = 20; m.saturation = 30
        a.masks = [m]; a.highlights = -40; a.geometry.quarterTurns = 1; a.geometry.straighten = 3; a.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let p1 = try Pass(e.gpu), whole = try e.render(p1, photo, a, base: photo.full()).picture, w = try e.floats(p1, whole.tex)
        let p2 = try Pass(e.gpu), part = try e.render(p2, photo, a, base: photo.full(), region: CGRect(x: 150, y: 180, width: 200, height: 160)).picture, q = try e.floats(p2, part.tex)
        var worst: Float = 0
        for y in 180..<340 { for x in 150..<350 { for c in 0..<3 {
            worst = max(worst, abs(w[(y * Int(whole.region.width) + x) * 4 + c] - q[((y - Int(part.region.minY)) * Int(part.region.width) + x - Int(part.region.minX)) * 4 + c]))
        } } }
        XCTAssertLessThan(worst, 0.004)
    }

    func testMasksFromManyThreadsAgree() throws {
        let photo = try Photo(url: core.write(core.chart(width: 500, height: 400), "t.png"))
        var a = Adjustments(), m = everything(); m.exposure = 0.5; a.masks = [Mask(.sky), Mask(.person), m]
        let first = try core.values(photo, a, .srgb), wrong = NSMutableArray(), lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 24) { n in if (try? self.core.values(photo, a, .srgb)) != first { lock.lock(); wrong.add(n); lock.unlock() } }
        XCTAssertEqual(wrong.count, 0)
    }

    // MARK: Smoothing every face

    /// Blotchy skin with two "faces" of different size, put in by hand so that the test doesn't depend on finding any.
    private func twoFaces(_ name: String) throws -> (photo: Photo, w: Int, h: Int) {
        let w = 900, h = 600, photo = try Photo(url: core.write(LightroomTests().skin(w, h), name))
        func round(_ x: Int, _ y: Int, _ cx: Double, _ cy: Double, _ r: Double) -> Bool { hypot(Double(x) - cx, Double(y) - cy) < r }
        let v = (0..<(w * h)).map { i -> SIMD4<Float> in let x = i % w, y = i / w; return SIMD4(0, 0, 0, round(x, y, 200, 330, 130) || round(x, y, 520, 160, 45) ? 1 : 0) }
        let s = try XCTUnwrap(photo.scene())
        XCTAssertEqual(s.width, w)
        photo._faceSkin = .some(FaceSkin(area: try s.upload(v), faces: [SIMD4(200 / 900, 330 / 600, 260 / 900, 0), SIMD4(520 / 900, 160 / 600, 90 / 900, 1)], sizes: [0.010, 0.0035]))
        return (photo, w, h)
    }

    func testEveryFaceIsSmoothedAndNothingElse() throws {
        let (photo, w, _) = try twoFaces("f.png"), before = try core.values(photo, Adjustments(), .srgb)
        func change(_ v: [Float], _ cx: Int, _ cy: Int) -> Float { var s: Float = 0; for y in (cy - 20)...(cy + 20) { for x in (cx - 20)...(cx + 20) { s += abs(v[(y * w + x) * 4 + 1] - before[(y * w + x) * 4 + 1]) } }; return s / 1681 }
        var a = Adjustments(); a.retouch.faces = true; a.retouch.smoothing = 100
        let auto = try core.values(photo, a, .srgb)
        XCTAssertGreaterThan(change(auto, 200, 330), 0.008); XCTAssertGreaterThan(change(auto, 520, 160), 0.002)
        XCTAssertLessThan(change(auto, 420, 480), 1e-4); XCTAssertLessThan(change(auto, 60, 60), 1e-4)
        // Painting over a face that is already smooth doesn't smooth it twice; painting elsewhere adds to it.
        a.retouch.strokes = [.init(points: [200 / 900, 330 / 600, 420 / 900, 480 / 600], radius: 0.06, softness: 0.2, erases: false)]
        let both = try core.values(photo, a, .srgb)
        var worst: Float = 0
        for y in 310..<350 { for x in 180..<220 { worst = max(worst, abs(both[(y * w + x) * 4 + 1] - auto[(y * w + x) * 4 + 1])) } }
        XCTAssertLessThan(worst, 1e-4); XCTAssertGreaterThan(change(both, 420, 480), 0.004)
        // Erasing takes one face out and leaves the other.
        a.retouch.strokes = [.init(points: [520 / 900, 160 / 600], radius: 0.08, softness: 0, erases: true)]
        let less = try core.values(photo, a, .srgb)
        XCTAssertLessThan(change(less, 520, 160), 1e-4); XCTAssertEqual(change(less, 200, 330), change(auto, 200, 330), accuracy: 1e-5)
        // With all sliders at rest there is nothing to do.
        a.retouch = Retouch(); a.retouch.faces = true; a.retouch.smoothing = 0; a.retouch.evenness = 0; a.retouch.texture = 100
        XCTAssertEqual(try core.values(photo, a, .srgb), before)
    }

    func testZoomedFaceSmoothingMatchesTheWholePicture() throws {
        let (photo, _, _) = try twoFaces("g.png"), e = Engine.shared
        var a = Adjustments(); a.retouch.faces = true; a.retouch.smoothing = 90; a.geometry.quarterTurns = 1; a.geometry.crop = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        let p1 = try Pass(e.gpu), whole = try e.render(p1, photo, a, base: photo.full()).picture, w = try e.floats(p1, whole.tex)
        for at in [CGRect(x: 150, y: 120, width: 180, height: 160), CGRect(x: 330, y: 420, width: 150, height: 150)] {
            let p2 = try Pass(e.gpu), part = try e.render(p2, photo, a, base: photo.full(), region: at).picture, q = try e.floats(p2, part.tex)
            var worst: Float = 0
            for y in Int(at.minY)..<Int(at.maxY) { for x in Int(at.minX)..<Int(at.maxX) { for c in 0..<3 {
                worst = max(worst, abs(w[(y * Int(whole.region.width) + x) * 4 + c] - q[((y - Int(part.region.minY)) * Int(part.region.width) + x - Int(part.region.minX)) * 4 + c]))
            } } }
            XCTAssertLessThan(worst, 0.004)
        }
    }

    func testFaceSmoothingIsCopiedButBrushworkStays() throws {
        let stroke = Retouch.Stroke(points: [0.5, 0.5], radius: 0.1, softness: 0, erases: false)
        var from = Adjustments(), to = Adjustments()
        from.retouch.faces = true; from.retouch.smoothing = 35; from.retouch.spots = [.init(x: 0.1, y: 0.1, radius: 0.01, dx: 0.02, dy: 0)]
        to.retouch.strokes = [stroke]; to.retouch.smoothing = 90
        let r = to.copyingStyle(from: from).retouch
        XCTAssertTrue(r.faces); XCTAssertEqual(r.smoothing, 35); XCTAssertEqual(r.strokes, [stroke]); XCTAssertTrue(r.spots.isEmpty)
        // Copying from a photo without it switches it off, and leaves the sliders for the brushwork alone.
        let back = r.takingFaces(from: Retouch())
        XCTAssertFalse(back.faces); XCTAssertEqual(back.smoothing, 35)
        // Brushwork saved before faces could be smoothed is still there.
        let old = Data(#"{"retouch":{"strokes":[{"points":[0.5,0.5],"radius":0.1,"softness":0,"erases":false}],"spots":[],"smoothing":70,"texture":80,"evenness":50}}"#.utf8)
        let read = try JSONDecoder().decode(Adjustments.self, from: old).retouch
        XCTAssertEqual(read.strokes, [stroke]); XCTAssertEqual(read.smoothing, 70); XCTAssertFalse(read.faces)
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(from)), from)
        XCTAssertFalse(from.isUntouched)
    }

    func testNoFaceMeansNoChange() throws {
        let photo = try Photo(url: core.write(picture(500, 400) { x, y in SIMD3(0.7, 0.68, 0.64) * (0.8 + 0.2 * sin(Double(x * y) / 900)) }, "n.png"))
        var a = Adjustments(); a.retouch.faces = true
        XCTAssertFalse(photo.isPrepared(a)); XCTAssertEqual(photo.facesToSmooth(), 0); XCTAssertTrue(photo.isPrepared(a))
        XCTAssertEqual(try core.values(photo, a, .srgb), try core.values(photo, Adjustments(), .srgb))
    }
}
