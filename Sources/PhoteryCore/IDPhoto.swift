import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import simd

/// A size and the rules that go with it, for passports, visas and forms.
public struct IDFormat: Identifiable, Equatable, Sendable {
    public let id: String, name: String
    /// Millimetres.
    public let width: Double, height: Double
    /// From the chin to the top of the hair, in millimetres.
    public let head: ClosedRange<Double>
    /// How high the eyes are above the lower edge, in millimetres.
    public var eyes: ClosedRange<Double>?
    /// For uploading, if the office names a size.
    public var pixels: CGSize?
    public var needsWhite = false
    /// The office wants a photo that no software has changed. Cutting it to size is fine, a new background isn't.
    public var untouched = false
    public let rules: String

    public static let all: [IDFormat] = [
        IDFormat(id: "india", name: "India: passport (35 × 45 mm)", width: 35, height: 45, head: 36...38.2, pixels: CGSize(width: 630, height: 810), needsWhite: true, untouched: true,
                 rules: "The face fills 80 to 85% of the photo, the background is white, and the photo must not be changed by software. 630 × 810 pixels for uploading. In force since 1 December 2025."),
        IDFormat(id: "oci", name: "India: OCI and visa (51 × 51 mm)", width: 51, height: 51, head: 25...35, eyes: 28.6...34.9, untouched: true,
                 rules: "Head 25 to 35 mm high, eyes 29 to 35 mm above the lower edge, a plain light background, no retouching."),
        IDFormat(id: "us", name: "USA: passport and visa (2 × 2 inches)", width: 50.8, height: 50.8, head: 25.4...34.9, eyes: 28.6...34.9, needsWhite: true, untouched: true,
                 rules: "Head 25 to 35 mm high, a white or off-white background, no filters and no changes."),
        IDFormat(id: "schengen", name: "Schengen visa (35 × 45 mm)", width: 35, height: 45, head: 32...36, untouched: true, rules: "Head 32 to 36 mm high, a plain light background."),
        IDFormat(id: "uk", name: "UK: passport (35 × 45 mm)", width: 35, height: 45, head: 30...34, untouched: true, rules: "Head 29 to 34 mm high, a plain cream or light grey background, not changed by software."),
        IDFormat(id: "pan", name: "PAN card (25 × 35 mm)", width: 25, height: 35, head: 22...27, untouched: true, rules: "A plain light background."),
        IDFormat(id: "form", name: "Forms, school, work (35 × 45 mm)", width: 35, height: 45, head: 30...35, rules: "The usual passport size, where a new background is no problem."),
        IDFormat(id: "stamp", name: "Stamp size (20 × 25 mm)", width: 20, height: 25, head: 16...19, rules: "Small, for cards and records."),
    ]
}

public enum IDPhoto {
    public struct Check: Identifiable, Equatable, Sendable {
        public enum State: Sendable { case good, warning, bad }
        public let id: String, text: String, state: State
    }
    public struct Paper: Identifiable, Equatable, Sendable {
        public let id: String, name: String, width: Double, height: Double
        public static let all = [Paper(id: "4x6", name: "4 × 6 in", width: 101.6, height: 152.4), Paper(id: "5x7", name: "5 × 7 in", width: 127, height: 177.8), Paper(id: "a4", name: "A4", width: 210, height: 297)]
    }

    /// Cuts the photo so that the head has the right size and place, and looks for what an office would reject.
    public static func place(_ photo: Photo, _ f: IDFormat, engine: Engine = .shared) -> (geometry: Geometry?, checks: [Check]) {
        var checks: [Check] = []
        func note(_ id: String, _ s: Check.State, _ t: String) { checks.append(Check(id: id, text: t, state: s)) }
        guard let head = photo.scene(engine: engine)?.head() else { return (nil, [Check(id: "face", text: "No face found in this photo.", state: .bad)]) }
        if head.faces > 1 { note("face", .warning, "There are \(head.faces) people in the photo. The largest face is used.") }

        // Turn it so that the head is upright. Which way round that is shows by trying.
        let size = photo.size
        func shown(_ g: Geometry, _ p: CGPoint) -> CGPoint { let q = Engine.shownPoint(p, size, g), t = Engine.turnedSize(size, g); return CGPoint(x: q.x * t.width, y: q.y * t.height) }
        func lean(_ g: Geometry) -> Double { let a = shown(g, head.top), b = shown(g, head.chin); return atan2(Double(a.x - b.x), Double(b.y - a.y)) * 180 / .pi }
        var g = Geometry()
        let tilt = lean(g)
        if abs(tilt) > 0.4 { g = [-tilt, tilt].map { t in var q = Geometry(); q.straighten = min(max(t, -20), 20); return q }.min { abs(lean($0)) < abs(lean($1)) }! }
        let top = shown(g, head.top), chin = shown(g, head.chin), eyes = shown(g, head.eyes), whole = Engine.turnedSize(size, g), tall = Double(chin.y - top.y)
        guard tall > 20 else { return (nil, checks + [Check(id: "face", text: "The face is too small.", state: .bad)]) }

        func frame(_ mm: Double) -> CGRect {
            let k = tall / mm, h = f.height * k, y = f.eyes.map { Double(eyes.y) + ($0.lowerBound + $0.upperBound) / 2 * k - h } ?? Double(top.y) - (f.height - mm) * 0.42 * k
            return CGRect(x: Double(eyes.x + (top.x + chin.x) / 2) / 2 - f.width * k / 2, y: y, width: f.width * k, height: h)
        }
        let all = CGRect(origin: .zero, size: whole), lo = f.head.lowerBound, hi = f.head.upperBound
        var r = frame(lo + (hi - lo) * 0.4)
        if !all.contains(r) { r = frame(hi) }
        if all.contains(r) { note("room", .good, "The head is \(Int((tall / Double(r.height) * f.height).rounded())) mm high, as it should be") } else {
            // Moved a little, it may still fit.
            let k = tall / hi, x = min(max(r.minX, 0), max(all.maxX - r.width, 0)), y = min(max(r.minY, 0), max(all.maxY - r.height, 0)), off = max(abs(x - r.minX), abs(y - r.minY)) / k
            r = CGRect(x: x, y: y, width: min(r.width, all.width), height: min(r.height, all.height))
            note("room", off < 1.5 && r.width == f.width * k && r.height == f.height * k ? .good : .bad, off < 1.5 ? "The head has the right size" : "There is too little room around the head. Take the photo from a little further away.")
        }
        g.crop = CGRect(x: r.minX / whole.width, y: r.minY / whole.height, width: r.width / whole.width, height: r.height / whole.height)

        if let face = ShotCheck.examine(photo.url)?.check.faces.max(by: { $0.box.width < $1.box.width }) {
            if let o = face.openness { note("eyes", o >= 0.16 ? .good : .bad, o >= 0.16 ? "The eyes are open" : "The eyes look closed") }
            note("ahead", abs(face.yaw) < 0.20 && abs(face.pitch) < 0.30 ? .good : .bad, abs(face.yaw) < 0.20 && abs(face.pitch) < 0.30 ? "Looks straight ahead" : "The head is turned or lowered. It has to face the camera.")
            if let m = face.mouth { note("mouth", m < 0.14 ? .good : .bad, m < 0.14 ? "The mouth is closed" : "The mouth is open") }
            if let b = face.blur, b >= ShotCheck.Face.soft { note("focus", .bad, "The face isn't in focus") }
        }
        if abs(tilt) > 12 { note("tilt", .bad, "The head is tilted a lot") } else if abs(tilt) > 2.5 { note("tilt", .warning, "The photo was turned by \(Int(abs(tilt).rounded()))° to level the head") }
        let dpi = Double(r.height) / (f.height / 25.4)
        note("size", dpi >= 290 ? .good : dpi >= 200 ? .warning : .bad, dpi >= 290 ? "Enough detail for a sharp print" : "Only \(Int(dpi)) dots per inch. Go closer or use a better camera.")
        var a = Adjustments(); a.geometry = g
        if let small = engine.thumbnail(photo, a, longSide: 420, text: false), let w = wall(small) {
            let plain = w.spread < 0.055, white = w.light > 0.93 && w.colour < 0.025
            if !plain { note("wall", .bad, "The background isn't plain. Stand in front of a \(f.needsWhite ? "white" : "light") wall, away from it, so that there is no shadow.") }
            else if f.needsWhite { note("wall", white ? .good : w.light > 0.86 && w.colour < 0.04 ? .warning : .bad, white ? "The background is white" : w.light > 0.86 && w.colour < 0.04 ? "The background is nearly white" : "The background isn't white") }
            else { note("wall", w.light > 0.72 ? .good : .bad, w.light > 0.72 ? "The background is plain and light" : "The background is too dark") }
        }
        return (g, checks)
    }

    /// The finished picture at the given resolution.
    /// - white: puts it in front of white, where that is allowed.
    public static func picture(_ photo: Photo, _ edits: Adjustments, _ f: IDFormat, _ g: Geometry, size: CGSize, white: Bool) throws -> CGImage {
        var a = edits
        a.geometry = g; a.texts = []; a.vignette = 0; a.grain = 0
        let cg = try Exporter().cgImage(photo, a, size: size)
        return white ? whitened(cg) ?? cg : cg
    }
    public static func size(_ f: IDFormat, dpi: Double) -> CGSize { CGSize(width: (f.width / 25.4 * dpi).rounded(), height: (f.height / 25.4 * dpi).rounded()) }

    /// How many fit on a sheet, and where: in millimetres, for the paper as it lies then.
    public static func layout(_ f: IDFormat, _ p: Paper) -> (paper: CGSize, places: [CGRect]) {
        let edge = 3.0, gap = 2.0
        func grid(_ w: Double, _ h: Double) -> (CGSize, [CGRect]) {
            let nx = Int((w - 2 * edge + gap) / (f.width + gap)), ny = Int((h - 2 * edge + gap) / (f.height + gap))
            guard nx > 0, ny > 0 else { return (CGSize(width: w, height: h), []) }
            let x0 = (w - Double(nx) * (f.width + gap) + gap) / 2, y0 = (h - Double(ny) * (f.height + gap) + gap) / 2
            return (CGSize(width: w, height: h), (0..<ny).flatMap { y in (0..<nx).map { x in CGRect(x: x0 + Double(x) * (f.width + gap), y: y0 + Double(y) * (f.height + gap), width: f.width, height: f.height) } })
        }
        let a = grid(p.width, p.height), b = grid(p.height, p.width)
        return b.1.count > a.1.count ? b : a
    }
    /// A sheet full of copies with thin grey lines for cutting.
    public static func sheet(_ cg: CGImage, _ f: IDFormat, _ p: Paper, copies: Int? = nil, dpi: Double = 600) -> CGImage? {
        let l = layout(f, p), k = dpi / 25.4, W = Int((l.paper.width * k).rounded()), H = Int((l.paper.height * k).rounded())
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.interpolationQuality = .high
        c.setStrokeColor(CGColor(gray: 0.72, alpha: 1)); c.setLineWidth(max(0.15 * k, 1))
        for r in l.places.prefix(copies ?? .max) {
            let q = CGRect(x: (r.minX * k).rounded(), y: (Double(H) - r.maxY * k).rounded(), width: (r.width * k).rounded(), height: (r.height * k).rounded())
            c.draw(cg, in: q); c.stroke(q.insetBy(dx: -0.1 * k, dy: -0.1 * k))
        }
        return c.makeImage()
    }

    /// Writes a JPEG that opens at the right size in print programs. With a limit, the quality is lowered until the file is small enough.
    public static func write(_ cg: CGImage, to url: URL, dpi: Double, maxKB: Int? = nil) throws {
        for q in [1.0, 0.95, 0.9, 0.85, 0.8, 0.72, 0.64, 0.55, 0.45, 0.35, 0.25] {
            let d = NSMutableData()
            guard let to = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(to, cg, [kCGImageDestinationLossyCompressionQuality: q, kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            guard CGImageDestinationFinalize(to) else { break }
            if maxKB == nil || d.length <= maxKB! * 1000 || q == 0.25 { try (d as Data).write(to: url, options: .atomic); return }
        }
        throw LUTError("The photo couldn't be saved.")
    }

    // MARK: The wall behind

    private static func matte(_ cg: CGImage) -> [Float]? {
        let r = VNGeneratePersonSegmentationRequest(); r.qualityLevel = .accurate; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform([r])
        guard let b = r.results?.first?.pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        guard let p = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var out = [Float](repeating: 0, count: cg.width * cg.height)
        for y in 0..<cg.height {
            let fy = max((Float(y) + 0.5) * Float(h) / Float(cg.height) - 0.5, 0), y0 = min(Int(fy), h - 1), y1 = min(y0 + 1, h - 1), ty = fy - Float(y0)
            for x in 0..<cg.width {
                let fx = max((Float(x) + 0.5) * Float(w) / Float(cg.width) - 0.5, 0), x0 = min(Int(fx), w - 1), x1 = min(x0 + 1, w - 1), tx = fx - Float(x0)
                func v(_ i: Int, _ j: Int) -> Float { Float(p[j * row + i]) / 255 }
                out[y * cg.width + x] = (v(x0, y0) * (1 - tx) + v(x1, y0) * tx) * (1 - ty) + (v(x0, y1) * (1 - tx) + v(x1, y1) * tx) * ty
            }
        }
        return out
    }
    private static func linear(_ cg: CGImage) -> [SIMD3<Float>]? {
        var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let c = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let table = (0...255).map { Float(ColorMath.decode(Double($0) / 255)) }
        return (0..<(cg.width * cg.height)).map { SIMD3(table[Int(px[$0 * 4])], table[Int(px[$0 * 4 + 1])], table[Int(px[$0 * 4 + 2])]) }
    }
    /// How light, how colourful and how uneven the wall is.
    static func wall(_ cg: CGImage) -> (light: Double, colour: Double, spread: Double)? {
        guard let m = matte(cg), let v = linear(cg) else { return nil }
        // Well away from the person, whose edge is always a little uncertain.
        let far = SceneAnalysis.box(m, cg.width, cg.height, max(cg.height / 40, 2)), lab = v.indices.filter { far[$0] < 0.02 }.map { ColorMath.srgbToOKLab(SIMD3<Double>(v[$0])) }
        guard lab.count > v.count / 60 else { return nil }
        let mean = lab.reduce(.zero, +) / Double(lab.count), s = (lab.reduce(0) { $0 + simd_length_squared($1 - mean) } / Double(lab.count)).squareRoot()
        return (mean.x, hypot(mean.y, mean.z), s)
    }
    /// The same picture in front of white. Hair and soft edges only give up the share of the wall that is in them.
    static func whitened(_ cg: CGImage) -> CGImage? {
        guard var m = matte(cg), let v = linear(cg) else { return nil }
        let w = cg.width, h = cg.height, n = w * h
        func blur(_ a: [Float], _ r: Int) -> [Float] { SceneAnalysis.box(SceneAnalysis.box(a, w, h, r), w, h, r) }
        // The mask follows the edges of the picture.
        let g = v.map { pow($0.x * 0.3 + $0.y * 0.6 + $0.z * 0.1, 1 / 2.2) }, r = max(h / 110, 2)
        let mg = blur(g, r), mm = blur(m, r), gg = blur(g.map { $0 * $0 }, r), gm = blur(zip(g, m).map { $0 * $1 }, r)
        var a = [Float](repeating: 0, count: n), b = a
        for i in 0..<n { a[i] = (gm[i] - mg[i] * mm[i]) / (gg[i] - mg[i] * mg[i] + 2e-4); b[i] = mm[i] - a[i] * mg[i] }
        a = blur(a, r); b = blur(b, r)
        for i in 0..<n { m[i] = min(max(a[i] * g[i] + b[i], 0), 1) }
        func around(_ pick: (Int) -> Bool, _ r: Int) -> [SIMD3<Float>?] {
            var c = (0..<4).map { _ in [Float](repeating: 0, count: n) }
            for i in 0..<n where pick(i) { c[0][i] = v[i].x; c[1][i] = v[i].y; c[2][i] = v[i].z; c[3][i] = 1 }
            c = c.map { blur($0, r) }
            return (0..<n).map { c[3][$0] > 1e-4 ? SIMD3(c[0][$0], c[1][$0], c[2][$0]) / c[3][$0] : nil }
        }
        // In front of plants or furniture there is no single colour to take out of the hair. There, the outline alone decides, and more firmly.
        let busy = (Self.wall(cg)?.spread ?? 1) > 0.055
        let wall = busy ? [] : around({ m[$0] < 0.03 }, h / 18), person = busy ? [] : around({ m[$0] > 0.97 }, max(h / 45, 2))
        var px = [UInt8](repeating: 255, count: n * 4)
        for i in 0..<n {
            var c = v[i]
            if busy {
                let t = min(max((m[i] - 0.34) / 0.46, 0), 1), s = t * t * (3 - 2 * t)
                c = c * s + SIMD3(repeating: 1 - s)
            } else if m[i] < 0.02 { c = SIMD3(repeating: 1) } else if m[i] < 0.995, let W = wall[i] {
                var share = 1 - m[i]
                if let F = person[i] {
                    let d = W - F, len = simd_length_squared(d), s = min(max(simd_dot(c - F, d) / max(len, 1e-4), 0), 1), t = min(max((len.squareRoot() - 0.10) / 0.30, 0), 1)
                    share += (s - share) * t
                }
                c = simd_clamp(c + (SIMD3(repeating: 1) - W) * share, SIMD3(repeating: 0), SIMD3(repeating: 1))
            }
            for k in 0..<3 { px[i * 4 + k] = UInt8(ColorMath.encode(Double(c[k])) * 255 + 0.5) }
        }
        return CGDataProvider(data: Data(px) as CFData).flatMap { CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
}

extension SceneAnalysis {
    /// The head of the largest face as shares of the photo: the top of the hair, the chin, and the middle between the eyes.
    func head() -> (top: CGPoint, chin: CGPoint, eyes: CGPoint, faces: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let f = faces.max(by: { $0.box.width < $1.box.width }), !f.outline.isEmpty else { return nil }
        let size = Float(f.box.width) * Float(width), across = SIMD2(-f.up.y, f.up.x), body = person()
        let low = f.outline.map { simd_dot($0 - f.centre, f.up) }.min()!
        // From between the eyes upwards, for as long as there is hair.
        var top = size * 0.55, t = size * 0.25
        while t < size * 1.35 {
            var hits = 0, seen = 0
            for k in -11...11 {
                let p = f.centre + f.up * t + across * (Float(k) / 11 * size * 0.24), x = Int(p.x), y = Int(p.y)
                if x >= 0, y >= 0, x < width, y < height { seen += 1; if body[y * width + x] > 0.5 { hits += 1 } }
            }
            guard seen > 0, Float(hits) > Float(seen) * 0.14 else { break }
            top = t; t += 1
        }
        func share(_ p: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x) / CGFloat(width), y: CGFloat(p.y) / CGFloat(height)) }
        let large = f.box.width
        return (share(f.centre + f.up * top), share(f.centre + f.up * low), share(f.centre), faces.filter { $0.box.width > large * 0.4 }.count)
    }
}
