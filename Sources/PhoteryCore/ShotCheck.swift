import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import simd

/// What Photery found out about one photo to help choose between shots: whose eyes are open, who is in focus, and
/// what the picture looks like as a whole. It only points things out; the choice stays with the photographer.
public struct ShotCheck: Codable, Equatable, Sendable {
    /// Raise this when the checks change, so that older results are worked out again.
    public static let version = 1

    public struct Face: Codable, Equatable, Sendable {
        /// Fractions of the photo, origin at the top left.
        public var box: CGRect
        /// Height of the nearer eye as a share of its width: about 0.3 is wide open, below 0.13 is shut.
        public var openness: Float?
        /// Where the head is turned and how far it is lowered, in radians.
        public var yaw: Float, pitch: Float
        /// How wide edges at the eyes are blurred, in pixels of a copy 3096 pixels long.
        public var blur: Float?
        /// Apple's judgement of the face, 0...1: light, sharpness, expression and direction together.
        public var quality: Float
        /// Height of the open mouth as a share of its width. Above 0.4 someone laughs or talks.
        public var mouth: Float?

        /// Shut eyes on a face that looks straight ahead. Neither looking down on purpose, as brides often do,
        /// nor eyes narrowed by laughing are meant: those are often the best shots.
        public var blinks: Bool { (openness ?? 1) < 0.13 && pitch < 0.11 && (mouth ?? 0) < 0.4 }
        static let soft: Float = 1.1
    }

    /// Seconds, by the clock of the camera.
    public var taken: Double?
    public var camera: String?
    /// Width divided by height, upright.
    public var shape: Float = 0
    /// The people the photo is about, from left to right. Passers-by who are much smaller aren't listed.
    public var faces: [Face] = []
    /// Blur width of the sharpest spot. Only looked for when no face is in focus.
    public var sharpest: Float?
    /// How sharp the photo is as a whole (see `Sharpness`), and where the finest detail is. Checks from before version 1.7 don't have it.
    public var width: Float?
    public var spot: CGPoint?
    var signature: Signature?

    public var blinking: Int { faces.filter(\.blinks).count }
    /// Nobody is in focus, or nothing is if nobody is there. Or the camera was shaken.
    public var isSoft: Bool {
        if (width ?? 0) >= Sharpness.blurred { return true }
        if let best = faces.compactMap(\.blur).min() { return best >= Face.soft }
        return width == nil && (sharpest ?? 0) >= 1.3
    }
    /// Faces are there, and none of them is in focus, whatever else may be.
    public var facesAreSoft: Bool { faces.compactMap(\.blur).min().map { $0 >= Face.soft } ?? false }
    /// For ranking shots of the same moment. Means nothing between different pictures.
    public var score: Float {
        // A shaken shot of a series isn't its best one.
        let shaken = min(max((width ?? 0) - 0.5, 0) * 0.6, 0.5)
        guard !faces.isEmpty else { return -(sharpest ?? 1) - shaken }
        var sum: Float = 0, weight: Float = 0
        for f in faces {
            var s = f.quality
            if let o = f.openness, o < 0.14 { s -= 0.35 * min((0.14 - o) / 0.04, 1) }
            if let b = f.blur, b > 0.95 { s -= min((b - 0.95) * 0.6, 0.5) }
            sum += s * Float(f.box.width); weight += Float(f.box.width)
        }
        return sum / max(weight, 1e-6) - shaken
    }

    /// Apple's description of a picture as a list of numbers: similar pictures have similar numbers. Kept in one byte each.
    struct Signature: Codable, Equatable, Sendable {
        var values: Data, scale: Float
        init(_ v: [Float]) {
            let top = max(v.map(abs).max() ?? 0, 1e-6)
            scale = top / 127
            values = Data(v.map { UInt8(bitPattern: Int8(max(-127, min(127, ($0 / top * 127).rounded())))) })
        }
        func distance(to o: Signature) -> Float {
            guard values.count == o.values.count else { return 9 }
            var sum: Float = 0
            values.withUnsafeBytes { a in o.values.withUnsafeBytes { b in
                for i in 0..<a.count { let d = Float(Int8(bitPattern: a[i])) * scale - Float(Int8(bitPattern: b[i])) * o.scale; sum += d * d }
            } }
            return sum.squareRoot()
        }
    }
}

// MARK: - Looking at a photo

extension ShotCheck {
    /// Opens a photo and checks it. Also returns a small picture for the filmstrip, since the photo is open anyway.
    /// Takes about a tenth of a second; not for the main thread.
    public static func examine(_ url: URL, previewSide: Int = 320) -> (check: ShotCheck, preview: CGImage?)? { examine(url, previewSide: previewSide, keepLarge: false).map { ($0.check, $0.preview) } }

    /// Opens a photo at a size at which focus can be judged.
    static func opened(_ url: URL) -> (picture: CGImage, properties: [String: Any], side: Int)? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let at = CGImageSourceGetPrimaryImageIndex(s), isRaw = CGImageSourceGetType(s).flatMap { UTType($0 as String) }?.conforms(to: .rawImage) ?? false
        let p = CGImageSourceCopyPropertiesAtIndex(s, at, nil) as? [String: Any] ?? [:]
        // RAW files carry a large preview that opens much faster than the RAW data itself.
        var c = Photo.reduced(s, at: at, atLeast: 2000, properties: p, embedded: isRaw)
        if isRaw, max(c?.width ?? 0, c?.height ?? 0) < 1400 { c = Photo.reduced(s, at: at, atLeast: 2000, properties: p) ?? c }
        return c.map { ($0, p, max(p[kCGImagePropertyPixelWidth as String] as? Int ?? 0, p[kCGImagePropertyPixelHeight as String] as? Int ?? 0)) }
    }

    static func examine(_ url: URL, previewSide: Int = 320, keepLarge: Bool) -> (check: ShotCheck, preview: CGImage?, large: CGImage?)? {
        guard let (large, p, side) = opened(url), let small = large.shrunk(to: 1548), let picture = small.makeImage(), let px = small.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = small.width, h = small.height

        var c = ShotCheck()
        (c.taken, c.camera) = origin(p)
        c.shape = Float(w) / Float(h)

        // The whole picture is looked at once, for its faces and its signature together.
        let whole = VNImageRequestHandler(cgImage: picture), describe = VNGenerateImageFeaturePrintRequest(), first = faces(whole, also: describe)
        if let o = describe.results?.first, o.elementType == .float { c.signature = Signature(o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }) }
        let found = FaceFinder.search(picture, large: { picture }, share: 0.45, grids: [2, 3], enough: 0.035, look: { $0 === picture ? first : faces(VNImageRequestHandler(cgImage: $0)) }, isSkin: { b in
            FaceFinder.isSkin(b, w, h) { i in SIMD3<Float>(ColorMath.srgbToOKLab(ColorMath.decode(SIMD3(Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])) / 255))) }
        })
        let size = CGSize(width: w, height: h), top = found.map { FaceFinder.place($0.face, $0.piece, size).width }.max() ?? 0
        for f in found where FaceFinder.place(f.face, f.piece, size).width >= top * 0.45 && (f.face.faceCaptureQuality ?? 1) > 0.15 {
            c.faces.append(face(f.face, f.piece, size, large: large, zoom: CGFloat(large.width) / size.width))
        }
        c.faces.sort { $0.box.midX < $1.box.midX }
        if c.faces.compactMap(\.blur).min() ?? 9 >= Face.soft { c.sharpest = sharpest(large, px, w, h) }

        let sharp = Sharpness.look(large, of: side)
        (c.width, c.spot) = (sharp.width, sharp.spot)

        return (c, picture.shrunk(to: previewSide)?.makeImage(), keepLarge ? large : nil)
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()
    private static func origin(_ p: [String: Any]) -> (Double?, String?) {
        let exif = p[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let time = (exif[kCGImagePropertyExifDateTimeOriginal as String] as? String).flatMap { clock.date(from: $0) }?.timeIntervalSince1970
        let part = (exif[kCGImagePropertyExifSubsecTimeOriginal as String] as? String).flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0
        let camera = [tiff[kCGImagePropertyTIFFModel as String] as? String, exif[kCGImagePropertyExifBodySerialNumber as String] as? String].compactMap { $0 }.joined(separator: " ")
        return (time.map { $0 + part }, camera.isEmpty ? nil : camera)
    }

    /// Finds faces with their direction first, then the eyes and the quality of just those faces.
    private static func faces(_ handler: VNImageRequestHandler, also: VNRequest? = nil) -> [VNFaceObservation] {
        let find = VNDetectFaceRectanglesRequest()
        find.revision = VNDetectFaceRectanglesRequestRevision3
        try? handler.perform([find, also].compactMap { $0 })
        guard let all = find.results, !all.isEmpty else { return [] }
        let eyes = VNDetectFaceLandmarksRequest(), quality = VNDetectFaceCaptureQualityRequest()
        eyes.inputFaceObservations = all
        try? handler.perform([eyes])
        quality.inputFaceObservations = eyes.results ?? all
        try? handler.perform([quality])
        return quality.results ?? eyes.results ?? all
    }

    private static func face(_ f: VNFaceObservation, _ piece: CGRect, _ size: CGSize, large: CGImage, zoom: CGFloat) -> Face {
        var out = Face(box: FaceFinder.place(f, piece, size), openness: nil, yaw: f.yaw?.floatValue ?? 0, pitch: f.pitch?.floatValue ?? 0, blur: nil, quality: f.faceCaptureQuality ?? 0.5)
        /// The two ends of an eye or mouth in the large copy, how far apart they are, and how open it is.
        func measure(_ part: VNFaceLandmarkRegion2D?) -> (a: CGPoint, b: CGPoint, long: CGFloat, open: Float)? {
            guard let p = part?.pointsInImage(imageSize: piece.size).map({ CGPoint(x: (piece.minX + $0.x) * zoom, y: (piece.maxY - $0.y) * zoom) }), p.count > 3 else { return nil }
            var a = p[0], b = p[0], long: CGFloat = 0
            for i in p { for j in p { let d = hypot(i.x - j.x, i.y - j.y); if d > long { long = d; a = i; b = j } } }
            guard long > 0 else { return nil }
            let across = p.map { ($0.x - a.x) * -(b.y - a.y) / long + ($0.y - a.y) * (b.x - a.x) / long }
            return (a, b, long, Float((across.max()! - across.min()!) / long))
        }
        out.mouth = measure(f.landmarks?.innerLips)?.open
        var widest: CGFloat = 0
        for eye in [f.landmarks?.leftEye, f.landmarks?.rightEye] {
            guard let (a, b, long, open) = measure(eye) else { continue }
            // Seen from the side, the far eye is narrow and hard to judge. The nearer one counts.
            if long > widest { widest = long; out.openness = open }
            let r = max(long, 12), length = max(large.width, large.height), scale = length >= 2000 ? 3096 / Float(length) : 1
            if let g = grey(large, CGRect(x: (a.x + b.x) / 2 - r * 0.75, y: (a.y + b.y) / 2 - r * 0.5, width: r * 1.5, height: r)) {
                let m = blurWidth(g.values, g.width, g.height)
                // Without a clear edge there is only noise to measure.
                if m.edge >= 4 { out.blur = min(out.blur ?? .infinity, m.blur * scale) }
            }
        }
        return out
    }

    private static func grey(_ c: CGImage, _ r: CGRect) -> (values: [Float], width: Int, height: Int)? {
        guard let q = c.cropping(to: r.integral.intersection(CGRect(x: 0, y: 0, width: c.width, height: c.height))), q.width > 11, q.height > 9 else { return nil }
        var px = [UInt8](repeating: 0, count: q.width * q.height)
        guard let g = CGContext(data: &px, width: q.width, height: q.height, bitsPerComponent: 8, bytesPerRow: q.width, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        g.draw(q, in: CGRect(x: 0, y: 0, width: q.width, height: q.height))
        return (px.map(Float.init), q.width, q.height)
    }

    /// Blurs a piece of the picture a little more and sees how much its strongest edges lose. A crisp edge loses a
    /// lot, a soft one hardly anything, and from that follows how wide it was before. Contrast doesn't matter, and
    /// camera noise, measured where the picture is quiet, is taken off.
    static func blurWidth(_ v: [Float], _ w: Int, _ h: Int) -> (blur: Float, edge: Float) {
        let s: Float = 1.5, r = 4, n = w * h
        guard w > 2 * r, h > 2 * r, v.count == n else { return (0, 0) }
        var k = (-r...r).map { exp(-Float($0 * $0) / (2 * s * s)) }
        let sum = k.reduce(0, +)
        k = k.map { $0 / sum }
        var a = [Float](repeating: 0, count: n), b = a, before = a, after = a
        v.withUnsafeBufferPointer { v in a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in k.withUnsafeBufferPointer { k in
            for y in 0..<h { for x in 0..<w { var t: Float = 0; for i in -r...r { t += v[y * w + min(max(x + i, 0), w - 1)] * k[i + r] }; a[y * w + x] = t } }
            for y in 0..<h { for x in 0..<w { var t: Float = 0; for i in -r...r { t += a[min(max(y + i, 0), h - 1) * w + x] * k[i + r] }; b[y * w + x] = t } }
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let i = y * w + x, p = (b[i + 1] - b[i - 1]) / 2, q = (b[i + w] - b[i - w]) / 2, c = (v[i + 1] - v[i - 1]) / 2, d = (v[i + w] - v[i - w]) / 2
                after[i] = p * p + q * q; before[i] = c * c + d * d
            } }
        } } } }
        let order = after.sorted(), few = max(n / 100, 8), top = order.suffix(few).reduce(0, +) / Float(few), quiet = order[n * 3 / 10]
        // The strongest edges with everything within reach of them, so that each is seen from side to side.
        var near = [Bool](repeating: false, count: n), wide = near
        for y in 0..<h { for x in 0..<w where after[y * w + x] >= top * 0.25 { for i in max(x - r, 0)...min(x + r, w - 1) { near[y * w + i] = true } } }
        for y in 0..<h { for x in 0..<w where near[y * w + x] { for j in max(y - r, 0)...min(y + r, h - 1) { wide[j * w + x] = true } } }
        var x0: Float = 0, x1: Float = 0, count: Float = 0, n0: Float = 0, n1: Float = 0, calm: Float = 0
        for i in 0..<n {
            if wide[i] { x0 += before[i]; x1 += after[i]; count += 1 } else if after[i] <= quiet { n0 += before[i]; n1 += after[i]; calm += 1 }
        }
        if calm > 40 { x0 -= min(n0 / calm * count, x0 * 0.6); x1 -= min(n1 / calm * count, x1 * 0.6) }
        // An edge keeps its height, so the energy of its slope falls exactly as its width grows.
        let loss = max(x0 / max(x1, 1e-3), 1.0005)
        return (s / (loss * loss - 1).squareRoot(), top.squareRoot())
    }

    /// The blur width of the sharpest spot. Only the places with the most contrast are looked at closely.
    private static func sharpest(_ large: CGImage, _ px: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int) -> Float? {
        let nx = 12, ny = 8, cw = w / nx, ch = h / ny
        guard cw > 12, ch > 12 else { return nil }
        var places: [(contrast: Int, x: Int, y: Int)] = []
        for j in 0..<ny { for i in 0..<nx {
            var sum = 0
            for y in stride(from: j * ch + 1, to: (j + 1) * ch - 1, by: 2) { for x in stride(from: i * cw + 1, to: (i + 1) * cw - 1, by: 2) {
                let o = (y * w + x) * 4 + 1
                sum += abs(Int(px[o + 4]) - Int(px[o - 4])) + abs(Int(px[o + w * 4]) - Int(px[o - w * 4]))
            } }
            places.append((sum, i, j))
        } }
        let zoom = CGFloat(large.width) / CGFloat(w), length = max(large.width, large.height), scale = length >= 2000 ? 3096 / Float(length) : 1
        return places.sorted { $0.contrast > $1.contrast }.prefix(10).compactMap { p -> Float? in
            let c = CGPoint(x: (CGFloat(p.x) + 0.5) * CGFloat(cw) * zoom, y: (CGFloat(p.y) + 0.5) * CGFloat(ch) * zoom)
            guard let g = grey(large, CGRect(x: c.x - 80, y: c.y - 80, width: 160, height: 160)) else { return nil }
            let m = blurWidth(g.values, g.width, g.height)
            return m.edge >= 4 ? m.blur * scale : nil
        }.min()
    }
}

// MARK: - Series

/// Near-identical shots of the same moment.
public enum Series {
    /// Groups photos that were taken by the same camera within seconds and show the same pose.
    /// Returns positions in `shots`, each series in the order it was taken. Single shots are left out.
    public static func find(_ shots: [ShotCheck?]) -> [[Int]] {
        var cameras: [String: [(time: Double, index: Int)]] = [:]
        for (i, s) in shots.enumerated() { if let s, let t = s.taken, s.signature != nil { cameras[s.camera ?? "", default: []].append((t, i)) } }
        var out: [[Int]] = []
        for list in cameras.values {
            let sorted = list.sorted { ($0.time, $0.index) < ($1.time, $1.index) }
            var current = [sorted[0].index], last = sorted[0].time
            for (time, i) in sorted.dropFirst() {
                // Close to the shot before, and not drifted too far from where the series began.
                if time - last <= 12, unlike(shots[current.last!]!, shots[i]!) < 0.30, unlike(shots[current[0]]!, shots[i]!) < 0.39 { current.append(i) }
                else { if current.count > 1 { out.append(current) }; current = [i] }
                last = time
            }
            if current.count > 1 { out.append(current) }
        }
        return out.sorted { $0[0] < $1[0] }
    }

    /// How different two shots are: the picture as a whole, and which way the people face.
    static func unlike(_ a: ShotCheck, _ b: ShotCheck) -> Float {
        guard let p = a.signature, let q = b.signature else { return 9 }
        let turned: Float = a.faces.count == b.faces.count ? zip(a.faces, b.faces).map { abs($0.yaw - $1.yaw) }.max() ?? 0 : (a.faces.isEmpty || b.faces.isEmpty ? 0.8 : 0.6)
        return p.distance(to: q) + max(turned - 0.25, 0) * 0.35
    }
}
