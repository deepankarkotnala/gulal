import XCTest
import CoreImage
import ImageIO
import simd
import UniformTypeIdentifiers
@testable import PhoteryCore

final class CoreTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("photery-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: Helpers

    /// A test chart: smooth colour ramps, neutral ramp, saturated patches, and a marker in the top-left corner.
    func chart(width: Int = 600, height: Int = 400, space: CFString = CGColorSpace.sRGB) -> CGImage {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, u = Double(x) / Double(width - 1)
                var c: (Double, Double, Double)
                switch y * 8 / height {
                case 0: c = (u, u, u)
                case 1: c = (1, u, u)
                case 2: c = (u, 1 - u, 0.5)
                case 3: c = (0.9, 0.62 * u + 0.2, 0.5 * u)
                case 4: c = (u, 0, 0)
                case 5: c = (0, u, u * 0.5)
                case 6: c = (u * 0.3, 0.1, u)
                default: let k = Double((x / 25 + y / 25) % 2); c = (k, k, k)
                }
                if x < 20 && y < 20 { c = (0, 1, 0) }
                px[i] = UInt8((c.0 * 255).rounded()); px[i + 1] = UInt8((c.1 * 255).rounded()); px[i + 2] = UInt8((c.2 * 255).rounded())
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    func write(_ cg: CGImage, _ name: String, props: [CFString: Any] = [:]) -> URL {
        let url = dir.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType(filenameExtension: url.pathExtension)!.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        return url
    }
    func pixels(_ cg: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let c = CGContext(data: &out, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                          space: cg.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return out
    }
    func load(_ url: URL) -> CGImage {
        CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
    }

    /// Finished values for the output space, before rounding to 8 or 16 bits.
    func values(_ photo: Photo, _ a: Adjustments, _ space: OutputSpace) throws -> [Float] {
        let e = Engine.shared, pass = try Pass(e.gpu)
        let (picture, small) = try e.render(pass, photo, a, base: try photo.full())
        let out = try e.output(pass, picture.tex, reach: e.reach(pass, small, space), space: space, format: .rgba32Float, dither: false, flatten: false)
        return try e.floats(pass, out)
    }

    // MARK: Fidelity

    func testUntouchedPhotoIsUnchanged() throws {
        for (space, out) in [(CGColorSpace.sRGB, OutputSpace.srgb), (CGColorSpace.displayP3, .displayP3), (CGColorSpace.adobeRGB1998, .adobeRGB)] {
            let cg = chart(space: space)
            let photo = try Photo(url: write(cg, "a.png"))
            let result = try Exporter().cgImage(photo, Adjustments(), size: photo.size, space: out, bits: 8)
            let a = pixels(cg), b = pixels(result)
            var worst = 0
            for i in stride(from: 0, to: a.count, by: 4) {
                for c in 0..<3 {
                    // Adobe RGB's curve is infinitely steep at black, so its last few codes there are far below visible.
                    if out == .adobeRGB && a[i + c] < 6 { XCTAssertLessThan(b[i + c], 10); continue }
                    worst = max(worst, abs(Int(a[i + c]) - Int(b[i + c])))
                }
            }
            XCTAssertLessThanOrEqual(worst, 1, "\(space)")     // 1 step is the dither
        }
    }

    func testSixteenBitExportKeepsMoreThanEightBits() throws {
        // A very gentle ramp: 8-bit would show about 10 steps.
        let w = 1000, h = 20
        var px = [UInt16](repeating: 65535, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { px[(y * w + x) * 4 + c] = UInt16(26000 + x * 2) } } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                         provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let photo = try Photo(url: write(cg, "ramp.png"))
        var s = ExportSettings(); s.format = .tiff
        let out = dir.appendingPathComponent("ramp-out.tif")
        try Exporter().export(photo, Adjustments(), s, to: out)
        let r = load(out)
        XCTAssertEqual(r.bitsPerComponent, 16)
        let row = r.dataProvider!.data! as Data
        let bpp = r.bitsPerPixel / 8, big = !r.bitmapInfo.contains(.byteOrder16Little)
        let values = Set((0..<w).map { x -> UInt16 in
            let i = 10 * r.bytesPerRow + x * bpp
            return big ? UInt16(row[i]) << 8 | UInt16(row[i + 1]) : UInt16(row[i + 1]) << 8 | UInt16(row[i])
        })
        XCTAssertGreaterThan(values.count, 150)   // 8-bit would give 8
    }

    func testOrientationTagIsApplied() throws {
        let photo = try Photo(url: write(chart(), "turned.jpg", props: [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1]))
        XCTAssertEqual(photo.size, CGSize(width: 400, height: 600))
        let r = try Exporter().cgImage(photo, Adjustments(), size: photo.size)
        let p = pixels(r)
        let topRight = (10 * 400 + 390) * 4        // the marker moves from top-left to top-right
        XCTAssertGreaterThan(p[topRight + 1], 200); XCTAssertLessThan(p[topRight], 60)
    }

    func testQuarterTurnFlipAndCrop() throws {
        let photo = try Photo(url: write(chart(), "g.png"))
        var a = Adjustments(); a.geometry.quarterTurns = 1
        var p = pixels(try Exporter().cgImage(photo, a, size: Engine.croppedSize(photo.size, a.geometry)))
        XCTAssertGreaterThan(p[(10 * 400 + 390) * 4 + 1], 200)
        a = Adjustments(); a.geometry.flipped = true
        p = pixels(try Exporter().cgImage(photo, a, size: photo.size))
        let k = (10 * 600 + 590) * 4
        XCTAssertGreaterThan(p[k + 1], 200); XCTAssertLessThan(p[k], 60)
        a = Adjustments(); a.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.25)
        let size = Engine.croppedSize(photo.size, a.geometry)
        XCTAssertEqual(size, CGSize(width: 300, height: 100))
        p = pixels(try Exporter().cgImage(photo, a, size: size))
        XCTAssertGreaterThan(p[(10 * 300 + 10) * 4 + 1], 200)
    }

    func testStraightenLeavesNoEmptyCorners() throws {
        var px = [UInt8](repeating: 200, count: 500 * 300 * 4)
        let c = CGContext(data: &px, width: 500, height: 300, bitsPerComponent: 8, bytesPerRow: 2000, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let photo = try Photo(url: write(c.makeImage()!, "flat.png"))
        for angle in [-45.0, -7, 3.3, 20, 45] {
            var a = Adjustments(); a.geometry.straighten = angle
            let p = pixels(try Exporter().cgImage(photo, a, size: photo.size))
            for i in stride(from: 0, to: p.count, by: 4) where abs(Int(p[i]) - 200) > 2 { XCTFail("edge at \(angle)"); break }
        }
    }

    // MARK: LUTs

    func testGPUMatchesReferenceInterpolation() throws {
        let lut = BuiltInLook.byID["sindoor"]!.makeSRGBLUT(size: 17)
        let engine = Engine.shared, old = engine.lutProvider
        defer { engine.lutProvider = old; engine.forgetLUT("test-lut") }
        engine.lutProvider = { _ in (lut, .srgb) }
        let cg = chart()
        let photo = try Photo(url: write(cg, "l.png"))
        var a = Adjustments(); a.look = LookSelection(id: "test-lut")
        let out = try values(photo, a, .srgb)
        let src = pixels(cg)
        var worst = 0.0
        for k in stride(from: 0, to: src.count, by: 4 * 37) {
            let want = lut.sample(SIMD3(Double(src[k]), Double(src[k + 1]), Double(src[k + 2])) / 255)
            for c in 0..<3 { worst = max(worst, abs(Double(out[k + c]) - want[c])) }
        }
        XCTAssertLessThan(worst, 0.004)
    }

    func testIdentityLUTChangesNothing() throws {
        let engine = Engine.shared, old = engine.lutProvider
        defer { engine.lutProvider = old }
        for space in [LUTSpace.srgb, .rec709] {
            let id = "identity-\(space.rawValue)"
            engine.lutProvider = { _ in (LUT3D(size: 33) { $0 }, space) }
            for gamut in [(CGColorSpace.sRGB, OutputSpace.srgb), (CGColorSpace.displayP3, .displayP3)] {
                let cg = chart(space: gamut.0)
                let photo = try Photo(url: write(cg, "i.png"))
                var a = Adjustments(); a.look = LookSelection(id: id)
                let p = pixels(try Exporter().cgImage(photo, a, size: photo.size, space: gamut.1)), q = pixels(cg)
                var worst = 0
                for i in stride(from: 0, to: q.count, by: 4) { for c in 0..<3 { worst = max(worst, abs(Int(p[i + c]) - Int(q[i + c]))) } }
                XCTAssertLessThanOrEqual(worst, 2, "\(space) \(gamut.0)")
            }
        }
    }

    func testCubeRoundTripAndFormats() throws {
        let lut = BuiltInLook.byID["ganga"]!.makeSRGBLUT(size: 9)
        let url = dir.appendingPathComponent("x.cube")
        try lut.writeCube(to: url, title: "x")
        let back = try LUT3D(contentsOf: url)
        XCTAssertEqual(back.size, 9)
        for (a, b) in zip(lut.data, back.data) { XCTAssertEqual(a, b, accuracy: 1e-5) }

        // Windows line endings, comments, scientific notation and a custom domain.
        let text = "\u{FEFF}# comment\r\nTITLE \"t\"\r\nLUT_3D_SIZE 2\r\nDOMAIN_MIN 0 0 0\r\nDOMAIN_MAX 2 2 2\r\n\r\n0 0 0\r\n1 0 0\r\n0 1e0 0\r\n1 1 0\r\n0 0 1\r\n1 0 1\r\n0 1 1\r\n1 1 1\r\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let half = try LUT3D(contentsOf: url).sample(SIMD3(1, 1, 1))
        XCTAssertEqual(half.x, 0.5, accuracy: 1e-5)

        try "LUT_3D_SIZE 3\n0 0 0\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try LUT3D(contentsOf: url))
        try "hello".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try LUT3D(contentsOf: url))

        // .3dl: blue fastest, 12-bit
        var t = "0 1023\n"
        for r in 0..<2 { for g in 0..<2 { for b in 0..<2 { t += "\(r * 4095) \(g * 4095) \(b * 4095)\n" } } }
        let u3 = dir.appendingPathComponent("x.3dl")
        try t.write(to: u3, atomically: true, encoding: .utf8)
        let id = try LUT3D(contentsOf: u3).sample(SIMD3(0.2, 0.5, 0.9))
        XCTAssertEqual(id.x, 0.2, accuracy: 1e-3); XCTAssertEqual(id.z, 0.9, accuracy: 1e-3)

        // HaldCLUT, level 4: 64×64 picture, 16³ table
        var px = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for i in 0..<4096 { px[i * 4] = UInt8(i % 16 * 17); px[i * 4 + 1] = UInt8(i / 16 % 16 * 17); px[i * 4 + 2] = UInt8(i / 256 * 17) }
        let c = CGContext(data: &px, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let h = try LUT3D(contentsOf: write(c.makeImage()!, "hald.png")).sample(SIMD3(0.3, 0.6, 0.8))
        XCTAssertEqual(h.x, 0.3, accuracy: 2e-3); XCTAssertEqual(h.y, 0.6, accuracy: 2e-3); XCTAssertEqual(h.z, 0.8, accuracy: 2e-3)
        XCTAssertThrowsError(try LUT3D(contentsOf: write(chart(), "photo.png")))
    }

    func testLooksAreSmooth() {
        // No built-in look may reverse a grey ramp or jump between neighbouring colours (that would show as banding).
        for look in BuiltInLook.all {
            let lut = look.makeLUT()
            var last = -1.0
            for i in 0...255 {
                let v = lut.sample(SIMD3(repeating: Double(i) / 255))
                let y = simd_dot(v, SIMD3(0.26, 0.68, 0.06))
                XCTAssertGreaterThanOrEqual(y, last - 0.0008, "\(look.name) reverses at \(i)")
                last = y
            }
            let n = lut.size
            var worst: Float = 0
            for b in 0..<n { for g in 0..<n { for r in 0..<(n - 1) {
                let k = (r + g * n + b * n * n) * 3
                for c in 0..<3 { worst = max(worst, abs(lut.data[k + c] - lut.data[k + 3 + c])) }
            } } }
            XCTAssertLessThan(worst, 0.16, look.name)
            if look.group == "Black & white" && !["selenium", "platinum"].contains(look.id) {
                let v = lut.sample(SIMD3(0.8, 0.2, 0.3))
                XCTAssertEqual(v.x, v.y, accuracy: 0.002); XCTAssertEqual(v.y, v.z, accuracy: 0.002)
            }
        }
    }

    // MARK: Tone and colour

    func testToneCurveNeverReverses() {
        for c in [-100.0, 0, 100] { for w in [-100.0, 0, 100] { for b in [-100.0, 0, 100] { for peak in [1.0, 2, 6] {
            var a = Adjustments(); a.contrast = c; a.whites = w; a.blacks = b
            guard let t = ToneTable(a, peak: peak) else { continue }
            for i in 1..<t.master.count { XCTAssertGreaterThanOrEqual(t.master[i], t.master[i - 1] - 1e-9, "c\(c) w\(w) b\(b) p\(peak) at \(i)") }
            XCTAssertLessThanOrEqual(t.master.last!, 1)
        } } } }
    }

    func testSlidersKeepGreyNeutral() throws {
        var px = [UInt8](repeating: 255, count: 256 * 64 * 4)
        for y in 0..<64 { for x in 0..<256 { for c in 0..<3 { px[(y * 256 + x) * 4 + c] = UInt8(x) } } }
        let c = CGContext(data: &px, width: 256, height: 64, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let photo = try Photo(url: write(c.makeImage()!, "grey.png"))
        var a = Adjustments()
        a.exposure = 0.7; a.contrast = 60; a.highlights = -80; a.shadows = 70; a.whites = 30; a.blacks = -20
        a.clarity = 50; a.texture = 40; a.dehaze = 30; a.vibrance = 80; a.saturation = 40
        a.mixer.saturation = [Double](repeating: 100, count: 8); a.mixer.hue = [Double](repeating: 60, count: 8)
        a.sharpenAmount = 80; a.noiseColor = 50; a.noiseLuminance = 30; a.vignette = -40; a.glow = 40; a.grain = 40
        let p = pixels(try Exporter().cgImage(photo, a, size: photo.size))
        for i in stride(from: 0, to: p.count, by: 4) {
            XCTAssertLessThanOrEqual(Int(max(p[i], p[i + 1], p[i + 2])) - Int(min(p[i], p[i + 1], p[i + 2])), 2)
        }
    }

    /// Every slider at both ends, alone and together, on a chart with pure white, pure black and pure primaries.
    func testNoSliderEverBreaksAPixel() throws {
        let photo = try Photo(url: write(chart(width: 420, height: 320), "x.png"))
        let paths: [(String, WritableKeyPath<Adjustments, Double>, Double, Double)] = [
            ("exposure", \.exposure, -5, 5), ("contrast", \.contrast, -100, 100), ("highlights", \.highlights, -100, 100), ("shadows", \.shadows, -100, 100),
            ("whites", \.whites, -100, 100), ("blacks", \.blacks, -100, 100), ("temperature", \.temperature, -100, 100), ("tint", \.tint, -100, 100),
            ("vibrance", \.vibrance, -100, 100), ("saturation", \.saturation, -100, 100), ("texture", \.texture, -100, 100), ("clarity", \.clarity, -100, 100),
            ("dehaze", \.dehaze, -100, 100), ("sharpen", \.sharpenAmount, 0, 150), ("noiseL", \.noiseLuminance, 0, 100), ("noiseC", \.noiseColor, 0, 100),
            ("glow", \.glow, 0, 100), ("vignette", \.vignette, -100, 100), ("grain", \.grain, 0, 100)]
        func check(_ a: Adjustments, _ name: String) throws {
            let out = try values(photo, a, .srgb)
            XCTAssertFalse(out.contains { !$0.isFinite }, "\(name) makes invalid pixels")
            XCTAssertFalse(out.contains { $0 < -0.05 || $0 > 1.05 }, "\(name) leaves the range: \(out.min()!) to \(out.max()!), \(out.filter { $0 < -0.05 || $0 > 1.05 }.count) values")
        }
        for look in [nil, "sindoor", "ink"] {
            var low = Adjustments(), high = Adjustments()
            low.look = look.map { LookSelection(id: $0) }; high.look = low.look
            for (name, path, lo, hi) in paths {
                if look == nil {
                    var a = Adjustments(); a[keyPath: path] = lo; try check(a, "\(name) \(lo)")
                    a[keyPath: path] = hi; try check(a, "\(name) \(hi)")
                    a.exposure = 1; try check(a, "\(name) \(hi) brighter")
                }
                low[keyPath: path] = lo; high[keyPath: path] = hi
            }
            try check(low, "everything low, look \(look ?? "none")"); try check(high, "everything high, look \(look ?? "none")")
            high.exposure = 1; high.grading.highlights = GradeWheel(hue: 200, amount: 100, luminance: 100); high.grading.shadows = GradeWheel(hue: 40, amount: 100, luminance: -100)
            high.mixer.saturation = [Double](repeating: 100, count: 8); high.mixer.luminance = [Double](repeating: -100, count: 8)
            try check(high, "everything high with colour tools, look \(look ?? "none")")
        }
    }

    /// The same edit must give the same pixels whatever was drawn before it, and from several threads at once.
    func testResultsNeverDependOnEarlierWork() throws {
        let photo = try Photo(url: write(chart(width: 420, height: 320), "o.png"))
        var edits: [Adjustments] = []
        for k in 0..<8 {
            var a = Adjustments()
            if k & 1 == 1 { a.exposure = 1 }
            if k & 2 == 2 { a.grain = 80; a.contrast = 30 }
            if k & 4 == 4 { a.glow = 50; a.vignette = 60; a.shadows = 40 }
            edits.append(a)
        }
        let first = try edits.map { try values(photo, $0, .srgb) }
        XCTAssertEqual(Set(first.map { $0.hashValue }).count, 8)
        for i in [5, 2, 7, 0, 3, 6, 1, 4, 4, 1] { XCTAssertEqual(try values(photo, edits[i], .srgb), first[i], "edit \(i)") }
        let wrong = NSMutableArray(), lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 48) { n in
            let v = try? self.values(photo, edits[n % 8], .srgb)
            if v != first[n % 8] { lock.lock(); wrong.add(n); lock.unlock() }
        }
        XCTAssertEqual(wrong.count, 0)
    }

    func testZoomedViewMatchesWholePicture() throws {
        // Drawing only the visible part must give the same pixels as cutting it out of the whole.
        let photo = try Photo(url: write(chart(width: 900, height: 700), "z.png"))
        var a = Adjustments(); a.shadows = 40; a.clarity = 30; a.texture = 30; a.sharpenAmount = 60; a.glow = 30; a.vignette = -40; a.grain = 30; a.noiseColor = 20
        a.geometry.straighten = 4; a.geometry.flipped = true; a.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let e = Engine.shared
        let p1 = try Pass(e.gpu), whole = try e.render(p1, photo, a, base: photo.full()).picture, w = try e.floats(p1, whole.tex)
        let p2 = try Pass(e.gpu), part = try e.render(p2, photo, a, base: photo.full(), region: CGRect(x: 200, y: 150, width: 220, height: 180)).picture, q = try e.floats(p2, part.tex)
        var worst: Float = 0
        for y in 160..<320 { for x in 210..<410 { for c in 0..<3 {
            let i = (y * Int(whole.region.width) + x) * 4 + c
            let j = ((y - Int(part.region.minY)) * Int(part.region.width) + x - Int(part.region.minX)) * 4 + c
            worst = max(worst, abs(w[i] - q[j]))
        } } }
        XCTAssertLessThan(worst, 0.008)      // less than one 8-bit step in the highlights
    }

    func testTextLandsWhereItShouldAtAnySize() throws {
        // A block of text centred at 30% / 70% must be centred there in a small and in a large picture.
        let cg = chart(width: 1200, height: 900)
        let photo = try Photo(url: write(cg, "t.png"))
        var a = Adjustments(); a.exposure = -5
        var t = TextLayer(text: "HHH", font: "Helvetica-Bold"); t.size = 0.1; t.x = 0.3; t.y = 0.7; t.shadow = 0
        a.texts = [t]
        for size in [CGSize(width: 400, height: 300), CGSize(width: 2400, height: 1800)] {
            let p = pixels(try Exporter().cgImage(photo, a, size: size)), w = Int(size.width), h = Int(size.height)
            var minX = w, maxX = 0, minY = h, maxY = 0
            for y in 0..<h { for x in 0..<w where p[(y * w + x) * 4] > 230 && p[(y * w + x) * 4 + 1] > 230 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
            XCTAssertEqual(Double(minX + maxX) / 2 / Double(w), 0.3, accuracy: 0.006)
            XCTAssertEqual(Double(minY + maxY) / 2 / Double(h), 0.7, accuracy: 0.006)
        }
    }

    func testWhiteBalanceDirectionAndPicker() {
        let warm = ColorMath.whiteBalance(temperature: 50, tint: 0) * SIMD3(0.5, 0.5, 0.5)
        XCTAssertGreaterThan(warm.x, warm.z)
        XCTAssertEqual(simd_dot(warm, ColorMath.luma), 0.5, accuracy: 1e-6)
        let magenta = ColorMath.whiteBalance(temperature: 0, tint: 50) * SIMD3(0.5, 0.5, 0.5)
        XCTAssertGreaterThan((magenta.x + magenta.z) / 2, magenta.y)
        for (t, n) in [(40.0, -20.0), (-35, 15), (10, 60)] {
            let cast = ColorMath.whiteBalance(temperature: t, tint: n) * SIMD3(0.4, 0.4, 0.4)
            let fix = ColorMath.neutralising(cast)
            let lab = ColorMath.workToOKLab(ColorMath.whiteBalance(temperature: fix.temperature, tint: fix.tint) * cast)
            XCTAssertLessThan(hypot(lab.y, lab.z), 0.006)
        }
    }

    func testPreviewMatchesExport() throws {
        // The small on-screen version and the full export must show the same tones.
        let photo = try Photo(url: write(chart(width: 5200, height: 3400), "big.jpg", props: [kCGImageDestinationLossyCompressionQuality: 1]))
        var a = Adjustments()
        a.highlights = -60; a.shadows = 60; a.clarity = 40; a.dehaze = 20; a.contrast = 20; a.vignette = -30; a.glow = 30; a.exposure = 0.4
        a.look = LookSelection(id: "ganga", strength: 80)
        a.geometry.crop = CGRect(x: 0.1, y: 0.05, width: 0.7, height: 0.8)
        let e = Engine.shared
        func small(_ base: Tex) throws -> (pixels: [UInt8], width: Int, height: Int) {
            let pass = try Pass(e.gpu), (picture, tiny) = try e.render(pass, photo, a, base: base)
            let t = try e.resize(pass, picture.tex, to: CGSize(width: 200, height: 155))
            let out = try e.output(pass, t, reach: e.reach(pass, tiny, .srgb), space: .srgb, format: .rgba8Unorm, dither: false, flatten: true)
            let (b, _) = try pass.readable(out.texture, bytesPerPixel: 4)
            try pass.finish()
            return (Array(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: UInt8.self), count: 200 * 155 * 4)), 200, 155)
        }
        let s = try small(photo.screen), f = try small(photo.full())
        XCTAssertEqual(s.width, f.width); XCTAssertEqual(s.height, f.height)
        var total = 0.0
        for i in 0..<s.pixels.count { total += abs(Double(s.pixels[i]) - Double(f.pixels[i])) }
        XCTAssertLessThan(total / Double(s.pixels.count), 1.0)
    }

    // MARK: Files

    func testExportsAreCorrectAndOriginalIsSafe() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 30.1, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 78.3, kCGImagePropertyGPSLongitudeRef: "E"]
        let url = write(chart(), "src.jpg", props: [kCGImagePropertyGPSDictionary: gps, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "TestCam"],
                                                    kCGImageDestinationLossyCompressionQuality: 1])
        let before = try Data(contentsOf: url)
        let photo = try Photo(url: url)
        var a = Adjustments(); a.contrast = 20
        a.texts = [TextLayer(text: "ONE\n&\nTWO", font: "Didot")]
        for f in ExportSettings.Format.allCases {
            var s = ExportSettings(); s.format = f; s.space = .displayP3; s.dpi = 300; s.quality = 100
            let out = dir.appendingPathComponent("out.\(f.fileExtension)")
            try Exporter().export(photo, a, s, to: out)
            let src = CGImageSourceCreateWithURL(out as CFURL, nil)!
            let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
            XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 600, f.rawValue)
            XCTAssertEqual(p[kCGImagePropertyProfileName] as? String, "Display P3", f.rawValue)
            XCTAssertNil(p[kCGImagePropertyGPSDictionary], "location must be left out unless asked for: \(f.rawValue)")
            XCTAssertEqual((p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String, "TestCam", f.rawValue)
            if f != .heic { XCTAssertEqual((p[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0, 300, accuracy: 0.1, f.rawValue) }
            if f == .heic || f == .png || f == .tiff { XCTAssertGreaterThan(p[kCGImagePropertyDepth] as? Int ?? 0, 8, f.rawValue) }
        }
        XCTAssertThrowsError(try Exporter().export(photo, a, ExportSettings(), to: url))
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix(".") })
    }

    func testBestJPEGKeepsFullColourDetail() throws {
        // 4:4:4 means colour is stored at full resolution, which matters for red embroidery and red text.
        let photo = try Photo(url: write(chart(), "c.png"))
        let out = dir.appendingPathComponent("c.jpg")
        let s = ExportSettings.fullQuality
        try Exporter().export(photo, Adjustments(), s, to: out)
        let d = [UInt8](try Data(contentsOf: out))
        var i = 2
        while i < d.count - 9 {
            let m = d[i + 1]
            if m == 0xC0 || m == 0xC1 || m == 0xC2 { XCTAssertEqual(d[i + 11], 0x11, "luma sampling factor"); return }
            i += 2 + Int(d[i + 2]) << 8 + Int(d[i + 3])
        }
        XCTFail("no frame header")
    }

    func testPaperSizeAndTransparentPNG() throws {
        var s = ExportSettings(); s.size = .paper(width: 4, height: 6); s.dpi = 300
        XCTAssertEqual(Exporter.outputSize(CGSize(width: 6000, height: 4000), Adjustments(), s), CGSize(width: 1800, height: 1200))
        s.size = .longSide(9000)
        XCTAssertEqual(Exporter.outputSize(CGSize(width: 6000, height: 4000), Adjustments(), s), CGSize(width: 6000, height: 4000))

        var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
        for y in 0..<64 { for x in 32..<64 { px[(y * 64 + x) * 4] = 255; px[(y * 64 + x) * 4 + 3] = 255 } }
        let c = CGContext(data: &px, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let photo = try Photo(url: write(c.makeImage()!, "alpha.png"))
        s = ExportSettings(); s.format = .png
        let out = dir.appendingPathComponent("alpha-out.png")
        try Exporter().export(photo, Adjustments(), s, to: out)
        let r = load(out)
        XCTAssertTrue(r.alphaInfo == .last || r.alphaInfo == .premultipliedLast)
    }

    func testSavedEditsFromOtherVersionsOpen() throws {
        let a = try JSONDecoder().decode(Adjustments.self, from: Data(#"{"exposure": 1.5, "somethingNew": 3}"#.utf8))
        XCTAssertEqual(a.exposure, 1.5); XCTAssertEqual(a.sharpenRadius, 1)
        var b = Adjustments(); b.texts = [TextLayer(text: "नेहा", font: "Didot")]; b.look = LookSelection(id: "petal", strength: 40); b.mixer.hue[3] = 5
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(b)), b)
    }
}
