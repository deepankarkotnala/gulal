import XCTest
import CoreGraphics
import ImageIO
import simd
@testable import PhoteryCore

/// Picking the best shots: focus, blinks, series and ratings.
final class PickTests: XCTestCase {
    let core = CoreTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }

    private func soften(_ v: [Float], _ w: Int, _ h: Int, _ s: Float) -> [Float] {
        let r = Int((s * 4).rounded(.up)), k = (-r...r).map { exp(-Float($0 * $0) / (2 * s * s)) }, sum = k.reduce(0, +)
        var a = v, b = v
        for y in 0..<h { for x in 0..<w { a[y * w + x] = (-r...r).reduce(Float(0)) { $0 + v[y * w + min(max(x + $1, 0), w - 1)] * k[$1 + r] } / sum } }
        for y in 0..<h { for x in 0..<w { b[y * w + x] = (-r...r).reduce(Float(0)) { $0 + a[min(max(y + $1, 0), h - 1) * w + x] * k[$1 + r] } / sum } }
        return b
    }
    /// Dark ellipses on a light ground, like eyes: edges in every direction.
    private func shapes(_ w: Int, _ h: Int) -> [Float] {
        (0..<(w * h)).map { i in
            let x = Float(i % w), y = Float(i / w), a = hypot((x - Float(w) * 0.35) / 22, (y - Float(h) / 2) / 12), b = hypot((x - Float(w) * 0.72) / 9, (y - Float(h) / 2) / 14)
            return a < 1 || b < 1 ? 50 : 190
        }
    }

    func testMeasuresHowWideEdgesAreBlurred() {
        let w = 140, h = 90, plain = shapes(w, h)
        var last: Float = 0, seed: UInt64 = 3
        func noise() -> Float { (0..<6).reduce(Float(0)) { t, _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return t + Float(seed >> 40) / Float(1 << 24) - 0.5 } }
        for s: Float in [0.8, 1.2, 1.9, 2.8, 4] {
            let v = soften(plain, w, h, s), m = ShotCheck.blurWidth(v, w, h)
            // Measuring between neighbouring pixels adds a little blur of its own.
            XCTAssertEqual(m.blur, (s * s + 0.33).squareRoot(), accuracy: s * 0.2, "blur \(s)")
            XCTAssertGreaterThan(m.blur, last); last = m.blur
            // The same picture much flatter, and with the noise of a high ISO.
            XCTAssertEqual(ShotCheck.blurWidth(v.map { 100 + $0 * 0.3 }, w, h).blur, m.blur, accuracy: 0.02)
            XCTAssertEqual(ShotCheck.blurWidth(v.map { $0 + noise() * 3 }, w, h).blur, m.blur, accuracy: m.blur * 0.25, "noise \(s)")
        }
        XCTAssertLessThan(ShotCheck.blurWidth(plain, w, h).blur, 0.7, "hard edges are crisp")
        XCTAssertLessThan(ShotCheck.blurWidth([Float](repeating: 90, count: w * h), w, h).edge, 0.1, "nothing to measure")
        XCTAssertEqual(ShotCheck.blurWidth([1, 2, 3, 4], 2, 2).edge, 0)
    }

    private func shot(_ time: Double?, _ look: [Float], camera: String = "A", faces: [ShotCheck.Face] = []) -> ShotCheck {
        var c = ShotCheck(); c.taken = time; c.camera = camera; c.faces = faces
        let n = look.map { $0 * $0 }.reduce(0, +).squareRoot(); c.signature = .init(look.map { $0 / n })
        return c
    }
    private func face(open: Float = 0.28, yaw: Float = 0, pitch: Float = 0, blur: Float = 0.6, quality: Float = 0.6, mouth: Float = 0.1, width: Double = 0.2) -> ShotCheck.Face {
        .init(box: CGRect(x: 0.4, y: 0.2, width: width, height: width), openness: open, yaw: yaw, pitch: pitch, blur: blur, quality: quality, mouth: mouth)
    }

    func testFindsSeriesOfTheSameMoment() {
        var seed: UInt64 = 7
        func r() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) - 0.5 }
        let a = (0..<768).map { _ in r() }, b = (0..<768).map { _ in r() }
        func near(_ v: [Float]) -> [Float] { v.map { $0 + r() * 0.12 } }
        // Two photographers at once: their photos lie between each other, but each camera has its own series.
        let shots: [ShotCheck?] = [
            shot(100, near(a)), shot(100.2, near(b), camera: "B"), shot(100.5, near(a)), shot(100.7, near(b), camera: "B"), shot(101, near(a)),
            shot(140, near(a)),                              // the same view, but much later
            shot(141, near(b)),                              // straight after, but another view
            nil, shot(nil, near(b)),                         // not checked yet; no time in the file
        ]
        XCTAssertEqual(Series.find(shots), [[0, 2, 4], [1, 3]])
        XCTAssertEqual(Series.find([]), []); XCTAssertEqual(Series.find([nil]), [])
        // The same view, but the person turned from the camera: another pose.
        let turned = [shot(0, near(a), faces: [face()]), shot(1, near(a), faces: [face(yaw: 0.1)]), shot(2, near(a), faces: [face(yaw: 1.3)])]
        XCTAssertEqual(Series.find(turned), [[0, 1]])
        // One byte per number is exact enough.
        let s = near(a), t = near(a), n = { (v: [Float]) in v.map { $0 * $0 }.reduce(0, +).squareRoot() }
        let exact = zip(s, t).map { ($0 / n(s) - $1 / n(t)) * ($0 / n(s) - $1 / n(t)) }.reduce(0, +).squareRoot()
        XCTAssertEqual(shot(0, s).signature!.distance(to: shot(0, t).signature!), exact, accuracy: 0.01)
    }

    func testPrefersOpenEyesAndFocus() {
        func c(_ f: ShotCheck.Face...) -> ShotCheck { shot(0, [1, 2, 3], faces: f) }
        XCTAssertEqual(c(face(open: 0.08)).blinking, 1)
        XCTAssertEqual(c(face(open: 0.08, pitch: 0.25)).blinking, 0, "looking down on purpose")
        XCTAssertEqual(c(face(open: 0.08, mouth: 0.7)).blinking, 0, "laughing")
        XCTAssertEqual(c(face(), face(open: 0.05), face(open: 0.07)).blinking, 2)
        XCTAssertGreaterThan(c(face()).score, c(face(open: 0.08)).score)
        XCTAssertGreaterThan(c(face(quality: 0.55)).score, c(face(blur: 1.6, quality: 0.6)).score)
        XCTAssertTrue(c(face(blur: 1.4)).isSoft); XCTAssertFalse(c(face(blur: 0.9)).isSoft)
        // One person sharp and one soft is how portraits look.
        XCTAssertFalse(c(face(blur: 0.8), face(blur: 4)).isSoft)
        var empty = shot(0, [1]); empty.sharpest = 3
        XCTAssertTrue(empty.isSoft); empty.sharpest = 1; XCTAssertFalse(empty.isSoft)
    }

    func testChecksAPhotoFile() throws {
        let w = 2400, h = 1600
        let shape = shapes(120, 80)
        func picture(_ blur: Float) -> CGImage {
            let soft = blur > 0 ? soften(shape, 120, 80, blur) : shape
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h { for x in 0..<w { let v = UInt8(soft[(y % 80) * 120 + x % 120]); for k in 0..<3 { px[(y * w + x) * 4 + k] = v } } }
            return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        let info: [CFString: Any] = [kCGImagePropertyOrientation: 6, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
                                     kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:24 10:00:01", kCGImagePropertyExifSubsecTimeOriginal: "25"]]
        let crisp = try XCTUnwrap(ShotCheck.examine(core.write(picture(0), "crisp.jpg", props: info))), soft = try XCTUnwrap(ShotCheck.examine(core.write(picture(4), "soft.jpg", props: info)))
        XCTAssertFalse(crisp.check.isSoft); XCTAssertTrue(soft.check.isSoft)
        XCTAssertTrue(crisp.check.faces.isEmpty); XCTAssertEqual(crisp.check.camera, "Test Camera")
        XCTAssertEqual(try XCTUnwrap(crisp.check.taken).truncatingRemainder(dividingBy: 60), 1.25, accuracy: 0.001)
        XCTAssertEqual(crisp.check.shape, 2.0 / 3, accuracy: 0.001); XCTAssertEqual(crisp.preview?.width, 213); XCTAssertEqual(crisp.preview?.height, 320, "upright")
        XCTAssertNil(ShotCheck.examine(core.dir.appendingPathComponent("missing.jpg")))
    }

    func testSmallCopiesAreUprightAndBigEnough() throws {
        for (w, h) in [(3000, 2000), (1601, 900), (700, 1100), (4032, 3024)] {
            let url = core.write(core.chart(width: w, height: h), "r\(w).jpg", props: [kCGImagePropertyOrientation: 8]), s = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let c = try XCTUnwrap(Photo.reduced(s, at: 0, atLeast: 700))
            XCTAssertGreaterThanOrEqual(max(c.width, c.height), 700); XCTAssertEqual(Double(c.width) / Double(c.height), Double(h) / Double(w), accuracy: 0.01)
            let p = try XCTUnwrap(Photo.preview(url)); XCTAssertEqual(max(p.width, p.height), 320)
        }
        XCTAssertNil(Photo.preview(core.dir.appendingPathComponent("missing.jpg")))
    }

    func testRatingsSurviveARestartAndARename() throws {
        let file = core.dir.appendingPathComponent("Deep/Catalog.sqlite"), photo = core.write(core.chart(width: 300, height: 200), "one.png"), key = try XCTUnwrap(Photo.fingerprint(photo))
        var c: Catalog? = Catalog(file)
        XCTAssertTrue(c!.isSaved); XCTAssertEqual(c!.keys(for: [photo]), [:])
        c!.remember([photo: key]); XCTAssertEqual(c!.keys(for: [photo]), [photo: key])
        XCTAssertTrue(c!.mark([key: 4, "other": -1, "none": 0])); XCTAssertTrue(c!.mark(["other": 2])); XCTAssertTrue(c!.mark([:]))
        let check = shot(12.5, [1, -2, 3], faces: [face()])
        XCTAssertTrue(c!.store([key: check]))
        c = nil
        c = Catalog(file)
        XCTAssertEqual(c!.marks(for: [key, "other", "none", "never"]), [key: 4, "other": 2])
        XCTAssertEqual(c!.checks(for: [key, "never"]), [key: check])
        c!.mark([key: 0]); XCTAssertEqual(c!.marks(for: [key]), [:], "taking a mark away")
        // A renamed photo is found again by its contents; a changed file isn't taken for the old one.
        let moved = core.dir.appendingPathComponent("two.png")
        try FileManager.default.moveItem(at: photo, to: moved)
        XCTAssertEqual(c!.keys(for: [photo, moved]), [:]); XCTAssertEqual(Photo.fingerprint(moved), key)
        c!.remember([moved: key]); try (Data(contentsOf: moved) + Data([1])).write(to: moved)
        XCTAssertEqual(c!.keys(for: [moved]), [:])
        // Without a usable file, everything still works until the app quits.
        let lost = Catalog(URL(fileURLWithPath: "/dev/null/no/Catalog.sqlite"))
        XCTAssertFalse(lost.isSaved); XCTAssertTrue(lost.mark(["a": 3])); XCTAssertEqual(lost.marks(for: ["a"]), ["a": 3])
    }
}
