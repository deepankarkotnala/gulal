import Foundation
import CoreGraphics
import CoreML
import Vision
import Metal
import simd

/// Finds the sky, people, faces and skin in a photo, and turns each into a mask with accurate edges.
/// Everything runs on this Mac. Results are worked out when first needed and kept with the photo.
public final class SceneAnalysis: @unchecked Sendable {
    public struct Face: Sendable {
        /// Fractions of the photo, top-left origin.
        public let box: CGRect
        let outline: [SIMD2<Float>], core: [SIMD2<Float>]
        let skin: SkinTone
        let eyes: [[SIMD2<Float>]], brows: [[SIMD2<Float>]], lips: [SIMD2<Float>], mouth: [SIMD2<Float>]
        let centre: SIMD2<Float>, up: SIMD2<Float>         // between the eyes, and towards the forehead
        /// Some places on bare skin, in pixels of the analysed copy.
        var cheeks: [SIMD2<Float>] {
            let shapes = eyes + brows + [lips]
            func inside(_ p: SIMD2<Float>, _ s: [SIMD2<Float>]) -> Bool {
                var odd = false, j = s.count - 1
                for i in s.indices { if (s[i].y > p.y) != (s[j].y > p.y), p.x < (s[j].x - s[i].x) * (p.y - s[i].y) / (s[j].y - s[i].y) + s[i].x { odd.toggle() }; j = i }
                return odd
            }
            guard core.count > 2 else { return [] }
            let lo = core.reduce(core[0]) { simd_min($0, $1) }, hi = core.reduce(core[0]) { simd_max($0, $1) }
            var out: [SIMD2<Float>] = []
            for y in 0..<18 { for x in 0..<18 { let p = lo + (hi - lo) * SIMD2((Float(x) + 0.5) / 18, (Float(y) + 0.5) / 18); if inside(p, core), !shapes.contains(where: { $0.count > 2 && inside(p, $0) }) { out.append(p) } } }
            return out
        }
    }
    struct SkinTone: Sendable { var L: Float, a: Float, b: Float, spread: Float }

    let width: Int, height: Int
    let rgb: [SIMD3<Float>]            // display values, 0...1
    let lab: [SIMD3<Float>]
    let picture: CGImage
    var _depth: [Float]?
    let gpu: GPU
    let engine: Engine, screen: Tex
    private let mini: Tex
    let lock = NSRecursiveLock()
    private var cache: [String: Tex] = [:], empty: Set<String> = []
    private var ratios: [Mask.Kind: Float] = [:]
    private var skyArea: [Float]?, _sky: SkyShape?
    /// Where the sky ends, its colour, and what is behind its edges. Nil without a sky. Only needed for laying in another one.
    var sky: SkyShape? {
        lock.lock(); defer { lock.unlock() }
        if _sky == nil, texture(.sky, faces: nil) != nil, let m = skyArea { _sky = skyShape(m); skyArea = nil }
        return _sky
    }
    /// Where the faces have bare skin, 0...1. Known once `faceSkin` has run.
    private(set) var skinMap: [Float]?
    private var _faces: [Face]?
    var _labels: [UInt8]?
    var _person: [Float]?, _edges: [SIMD4<Float>]?
    var _each: [[Bool]]?

    static let longSide: CGFloat = 1400
    /// Where the scene model is. The app sets this to the copy in its bundle.
    public nonisolated(unsafe) static var modelURL: URL?
    private static let modelLock = NSLock()
    private nonisolated(unsafe) static var model: MLModel?
    /// Gives its memory back, about 120 MB. It is loaded again when it is needed.
    public static func forgetModel() { modelLock.lock(); model = nil; modelLock.unlock() }
    private static let sky: UInt8 = 187, leafy: Set<UInt8> = [184, 193, 64, 185, 128]       // tree, grass, potted plant, fence, net

    init(_ photo: Photo, engine: Engine) throws {
        let p = try engine.pixels(photo, Adjustments(), longSide: Self.longSide, space: .srgb, text: false)
        width = p.width; height = p.height; gpu = engine.gpu
        self.engine = engine; screen = photo.screen; mini = photo.mini
        let n = p.width * p.height
        var c = [SIMD3<Float>](repeating: .zero, count: n), l = c
        c.withUnsafeMutableBufferPointer { cp in l.withUnsafeMutableBufferPointer { lp in
            nonisolated(unsafe) let cp = cp, lp = lp
            DispatchQueue.concurrentPerform(iterations: p.height) { y in
                for x in 0..<p.width {
                    let i = y * p.width + x
                    let v = SIMD3(Double(p.pixels[i * 4]), Double(p.pixels[i * 4 + 1]), Double(p.pixels[i * 4 + 2])) / 255
                    cp[i] = SIMD3<Float>(v); lp[i] = SIMD3<Float>(ColorMath.srgbToOKLab(ColorMath.decode(v)))
                }
            }
        } }
        rgb = c; lab = l
        guard let d = CGDataProvider(data: Data(p.pixels) as CFData),
              let g = CGImage(width: p.width, height: p.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: p.width * 4, space: OutputSpace.srgb.cgColorSpace,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw LUTError("This photo couldn't be analysed.") }
        picture = g
    }

    // MARK: What is in the photo

    public var faces: [Face] {
        lock.lock(); defer { lock.unlock() }
        if let f = _faces { return f }
        let W = Float(width), H = Float(height)
        let found = search().map { (o, area) -> Face in
            let box = FaceFinder.place(o, area, CGSize(width: width, height: height))
            func points(_ g: VNFaceLandmarkRegion2D?) -> [SIMD2<Float>] {
                (g?.pointsInImage(imageSize: area.size) ?? []).map { SIMD2(Float(area.minX + $0.x), Float(area.maxY - $0.y)) }
            }
            let jaw = points(o.landmarks?.faceContour), left = points(o.landmarks?.leftEye), right = points(o.landmarks?.rightEye)
            let brows: [SIMD2<Float>] = points(o.landmarks?.leftEyebrow) + points(o.landmarks?.rightEyebrow)
            let nose = points(o.landmarks?.nose), lips = points(o.landmarks?.outerLips)
            let c = SIMD2(Float(box.midX) * W, Float(box.midY) * H), rx = Float(box.width) * W / 2, ry = Float(box.height) * H / 2
            var outline: [SIMD2<Float>] = [], core: [SIMD2<Float>] = [], centre = SIMD2<Float>(c.x, c.y - ry * 0.2), top = SIMD2<Float>(0, -1)
            if jaw.count > 6, !left.isEmpty, !right.isEmpty {
                let l = left.reduce(SIMD2<Float>.zero, +) / Float(left.count), r = right.reduce(SIMD2<Float>.zero, +) / Float(right.count), eyes = (l + r) / 2
                var chin = jaw[0]
                for q in jaw where simd_distance(q, eyes) > simd_distance(chin, eyes) { chin = q }
                let up = simd_normalize(eyes - chin), tall = simd_distance(eyes, chin)
                centre = eyes; top = up
                // The jaw line, closed over the forehead with half an ellipse as high as the brow-to-hairline distance usually is.
                let a = jaw[0], z = jaw[jaw.count - 1], mid = (a + z) / 2, half = (z - a) / 2
                outline = jaw
                for i in 1..<14 {
                    let t = Float(i) / 14 * .pi, across: SIMD2<Float> = half * (cos(t) * 1.04), over: SIMD2<Float> = up * (sin(t) * tall * 0.92)
                    outline.append(mid + across + over)
                }
                let inside: [[SIMD2<Float>]] = [brows, nose, lips, left, right]
                core = Self.hull(inside.flatMap { $0 })
            } else {
                for i in 0..<28 { let t = Float(i) / 28 * 2 * .pi; outline.append(SIMD2<Float>(c.x + cos(t) * rx * 0.92, c.y + sin(t) * ry * 1.12 - ry * 0.1)) }
                for i in 0..<16 { let t = Float(i) / 16 * 2 * .pi; core.append(SIMD2<Float>(c.x + cos(t) * rx * 0.5, c.y + sin(t) * ry * 0.5)) }
            }
            // Skin colour, from the middle of the face where there is little hair.
            var s: [SIMD3<Float>] = []
            for j in 0..<17 { for i in 0..<21 {
                let dx: Float = rx * (Float(i) * 0.05 - 0.5), dy: Float = ry * (Float(j) * 0.05 - 0.35)
                let x = Int(c.x + dx), y = Int(c.y + dy)
                if x >= 0, y >= 0, x < width, y < height { s.append(lab[y * width + x]) }
            } }
            func median(_ v: [Float]) -> Float { let q = v.sorted(); return q.isEmpty ? 0 : q[q.count / 2] }
            var tone = SkinTone(L: 0.62, a: 0.05, b: 0.06, spread: 0.02)
            if s.count > 20 {
                tone.L = median(s.map(\.x)); tone.a = median(s.map(\.y)); tone.b = median(s.map(\.z))
                tone.spread = min(max(median(s.map { hypot($0.y - tone.a, $0.z - tone.b) }) * 1.6, 0.014), 0.032)
            }
            return Face(box: box, outline: outline, core: core, skin: tone, eyes: [left, right], brows: [points(o.landmarks?.leftEyebrow), points(o.landmarks?.rightEyebrow)], lips: lips, mouth: points(o.landmarks?.innerLips), centre: centre, up: top)
        }.sorted { $0.box.minX < $1.box.minX }
        _faces = found
        return found
    }

    /// Someone far behind the main people doesn't need smoothing, and anything that small is rarely a face.
    private func search() -> [FaceFinder.Found] {
        FaceFinder.search(picture, large: largePicture, share: 0.22, grids: [2, 3, 4, 6], look: { i in
            let r = VNDetectFaceLandmarksRequest()
            try? VNImageRequestHandler(cgImage: i, orientation: .up).perform([r])
            return r.results ?? []
        }, isSkin: { b in FaceFinder.isSkin(b, width, height) { lab[$0] } })
    }
    /// The photo at screen size, for finding small faces.
    private func largePicture() -> CGImage? {
        guard let pass = try? Pass(gpu), let reach = try? engine.reach(pass, mini, .srgb),
              let t = try? engine.output(pass, screen, reach: reach, space: .srgb, format: .rgba8Unorm, dither: false, flatten: true),
              let (b, row) = try? pass.readable(t.texture, bytesPerPixel: 4), (try? pass.finish()) != nil,
              let d = CGDataProvider(data: Data(bytes: b.contents(), count: row * t.height) as CFData) else { return nil }
        return CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    /// 0...1 for every pixel: how surely it belongs to a person.
    func person() -> [Float] {
        if let p = _person { return p }
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .accurate; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(cgImage: picture, orientation: .up).perform([r])
        var out = [Float](repeating: 0, count: width * height)
        if let b = r.results?.first?.pixelBuffer {
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
            if let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) { out = resample(w, h) { Float(base[$1 * row + $0]) / 255 } }
        }
        out = Self.withoutStrings(out, width, height)
        _person = out
        return out
    }
    /// Now and then a light string, a cable or a branch behind someone is taken for a part of them. People are never long and
    /// thin, so such pieces go. Hair and fingers stay, because they are close to the rest; so do small figures far away.
    static func withoutStrings(_ m: [Float], _ w: Int, _ h: Int) -> [Float] {
        let long = max(w, h), thin = max(long / 350, 2), near = max(long / 80, 6), on = m.map { $0 > 0.3 ? Float(1) : 0 }
        // What is left when everything thinner than twice `thin` is taken away, and the pixels close to that.
        let core = box(box(on, w, h, thin).map { $0 > 0.985 ? 1 : 0 }, w, h, thin).map { $0 > 0.001 ? Float(1) : 0 }, reach = box(core, w, h, near)
        var out = m, seen = [Bool](repeating: false, count: w * h), list: [Int32] = []
        for start in 0..<(w * h) where on[start] > 0 && !seen[start] {
            list.removeAll(keepingCapacity: true); list.append(Int32(start)); seen[start] = true
            var at = 0, solid = false, sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
            while at < list.count {
                let k = Int(list[at]), x = k % w, y = k / w
                at += 1
                if core[k] > 0 { solid = true }
                let X = Double(x), Y = Double(y); sx += X; sy += Y; xx += X * X; yy += Y * Y; xy += X * Y
                for j in max(y - 1, 0)...min(y + 1, h - 1) { for i in max(x - 1, 0)...min(x + 1, w - 1) { let q = j * w + i; if on[q] > 0, !seen[q] { seen[q] = true; list.append(Int32(q)) } } }
            }
            if solid { for k in list where reach[Int(k)] <= 0.0005 { out[Int(k)] = 0 }; continue }
            // A loose piece: how long and how wide it is follows from how its pixels are spread.
            let n = Double(list.count), a = xx / n - sx * sx / n / n, b = yy / n - sy * sy / n / n, c = xy / n - sx * sy / n / n
            let length = (12 * ((a + b) / 2 + (((a - b) / 2) * ((a - b) / 2) + c * c).squareRoot())).squareRoot() + 1
            if length > Double(long) * 0.022, n / length < length * 0.13 { for k in list { out[Int(k)] = 0 } }
        }
        // The faint rim of a piece goes with it.
        let left = box(zip(out, on).map { $0 > 0.3 && $1 > 0 ? 1 : 0 }, w, h, 3)
        for k in out.indices where out[k] > 0 && out[k] <= 0.3 && left[k] <= 0.0005 { out[k] = 0 }
        return out
    }

    private func labels() -> [UInt8]? {
        if let l = _labels { return l }
        Self.modelLock.lock(); defer { Self.modelLock.unlock() }
        if Self.model == nil, let u = Self.modelURL { let c = MLModelConfiguration(); c.computeUnits = .all; Self.model = try? MLModel(contentsOf: u, configuration: c) }
        guard let m = Self.model else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 448, 448, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        guard let b = buffer else { return nil }
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b), width: 448, height: 448, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: OutputSpace.srgb.cgColorSpace,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.interpolationQuality = .high
        ctx?.draw(picture, in: CGRect(x: 0, y: 0, width: 448, height: 448))
        CVPixelBufferUnlockBaseAddress(b, [])
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: b)]), let o = try? m.prediction(from: input),
              let a = o.featureValue(for: "semanticPredictions")?.multiArrayValue, a.count == 448 * 448 else { return nil }
        let l = (0..<(448 * 448)).map { UInt8(clamping: a[$0].intValue) }
        _labels = l
        return l
    }

    // MARK: Masks

    /// The mask for one kind of area as edge-following coefficients: coverage = dot(rgb, colour) + a.
    /// Nil when the photo has none of it.
    func texture(_ kind: Mask.Kind, faces chosen: Set<Int>?) -> Tex? {
        lock.lock(); defer { lock.unlock() }
        let key = "\(kind.rawValue)-\(kind == .face ? chosen.map { $0.sorted().map(String.init).joined(separator: ",") } ?? "all" : "")"
        if let t = cache[key] { return t }
        if empty.contains(key) { return nil }
        let made: [Float]? = switch kind {
        case .sky: skyMask()
        case .face: faceMask(chosen)
        case .skin: skinMask()
        case .person, .background: { let p = person(); return p.contains { $0 > 0.5 } ? p : nil }()
        case .brush, .linear, .radial: nil
        }
        guard let m = made, let t = try? upload(follow(m, radius: kind == .face || kind == .skin ? 3 : 4, epsilon: kind == .sky ? 4e-4 : 2e-4)) else { empty.insert(key); return nil }
        if kind == .sky || kind == .person || kind == .background { ratios[kind] = edgeRatio(m) }
        if kind == .sky { skyArea = m }
        cache[key] = t
        return t
    }
    /// How bright the surroundings are compared with the area, where the two meet. A pixel on the border mixes light
    /// from both sides; this says whose light it mostly is, which decides how far it should follow the edit.
    func ratio(_ kind: Mask.Kind) -> Float { lock.lock(); defer { lock.unlock() }; return ratios[kind] ?? 1 }
    private func edgeRatio(_ m: [Float]) -> Float {
        let near = blur(m, max(Int(Float(max(width, height)) * 0.012), 2))
        var a = SIMD2<Float>.zero, b = a
        for i in stride(from: 0, to: m.count, by: 3) where near[i] > 0.08 && near[i] < 0.92 {
            let c = ColorMath.decode(SIMD3<Double>(rgb[i])), y = Float(0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z)
            if m[i] > 0.97 { a += SIMD2(y, 1) } else if m[i] < 0.03 { b += SIMD2(y, 1) }
        }
        guard a.y > 20, b.y > 20 else { return 1 }
        return min(max((b.x / b.y) / max(a.x / a.y, 1e-4), 0.12), 6)
    }
    /// Whether most of the sky is plain white with nothing recorded in it. A RAW file can hold clouds above display white,
    /// so this looks at the photo darkened by a stop and a half: only what is still one flat tone is really lost.
    func skyIsBurnt(in photo: Photo, engine: Engine = .shared) -> Bool {
        lock.lock(); let l = labels(); lock.unlock()
        var white: [Int] = [], all = 0
        guard let l else { return false }
        for y in stride(from: 0, to: height, by: 5) { for x in stride(from: 0, to: width, by: 5) where l[(y * 448 / height) * 448 + x * 448 / width] == Self.sky {
            let i = y * width + x
            all += 1; if rgb[i].min() > 0.985 { white.append(i) }
        } }
        guard all > 0, white.count * 10 > all * 6 else { return false }
        var a = Adjustments(); a.exposure = -1.5
        guard let p = try? engine.pixels(photo, a, longSide: Self.longSide, space: .srgb, text: false), p.width == width, p.height == height else { return false }
        let tones = white.map { Int(p.pixels[$0 * 4 + 1]) }, top = tones.sorted()[tones.count * 9 / 10]
        return tones.count(where: { abs($0 - top) <= 3 }) * 10 > all * 6
    }
    /// Starting values that suit this photo: faces are brought towards a pleasant brightness, skies get more depth.
    func suggestion(for m: Mask, in photo: Photo) -> Mask {
        var r = m
        r.automatic = true
        switch m.kind {
        case .face, .skin, .person:
            let tones = faces.enumerated().filter { m.faces?.contains($0.offset) ?? true }.map { $0.element.skin.L }
            let L = tones.isEmpty ? 0.6 : Double(tones.reduce(0, +)) / Double(tones.count)
            r.exposure = (min(max(3 * log2(0.68 / max(L, 0.1)) * 0.42, -0.35), 0.85) * 20).rounded() / 20
            r.shadows = L < 0.6 ? 15 : 5; r.contrast = 0; r.clarity = -5
        case .sky:
            // Pure white holds no clouds to bring back; darkening it would only make it grey.
            if skyIsBurnt(in: photo) { for k in [\Mask.exposure, \.highlights, \.dehaze, \.saturation] { r[keyPath: k] = 0 } }
            else { r.exposure = -0.45; r.highlights = -25; r.dehaze = 18; r.saturation = 12 }
        case .background: r.exposure = -0.45; r.saturation = -12; r.clarity = -10
        case .brush: r.exposure = 0.4
        case .linear: r.exposure = -0.5; r.highlights = -20
        case .radial: r.exposure = 0.35; r.shadows = 10
        }
        return r
    }

    /// Trees, grass and plants, 0...1.
    func leafy() -> [Float] {
        guard let l = labels() else { return [Float](repeating: 0, count: width * height) }
        return resample(448, 448) { Self.leafy.contains(l[$1 * 448 + $0]) ? 1 : 0 }
    }
    func skyMask() -> [Float]? {
        guard let l = labels() else { return nil }
        let n = width * height, long = Float(max(width, height))
        let coarse = resample(448, 448) { l[$1 * 448 + $0] == Self.sky ? 1 : 0 }, leaves = resample(448, 448) { Self.leafy.contains(l[$1 * 448 + $0]) ? 1 : 0 }
        guard coarse.reduce(0, +) > Float(n) * 0.003 else { return nil }
        let near = blur(coarse, Int(long * 0.012)), around = blur(coarse, Int(long * 0.05))
        // Sure sky, surely not sky, and a band in between that is decided by colour. Trees next to sky are looked at
        // more widely, because sky shows through the leaves.
        var sure = [Float](repeating: 0, count: n), not = sure
        for i in 0..<n {
            if near[i] > 0.94 { sure[i] = 1 } else if near[i] < 0.05, leaves[i] < 0.3 || around[i] < 0.02 { not[i] = 1 }
        }
        let soft = blur4(each { SIMD4(rgb[$0], 1) }, 1)
        for (i, wrong) in wallPieces(sure, coarse, near, soft).enumerated() where wrong { sure[i] = 0; not[i] = 1 }
        let first = zip(matte(sure, not, fallback: near, around: around), clouds(sure, not, leaves, soft)).map { max($0, $1) }
        let grown = throughLeaves(first, sure: sure, not: not, leaves: leaves)
        // What was added is now known sky too. Go over the borders once more with it.
        let solid = blur(grown.map { $0 > 0.85 ? 1 : 0 }, 2), wide = blur(grown, max(Int(long * 0.008), 3))
        for i in 0..<n { if solid[i] > 0.95 { sure[i] = 1; not[i] = 0 } else if wide[i] > 0.03 { not[i] = 0 } }
        let near2 = blur(sure, Int(long * 0.012)), around2 = blur(sure, Int(long * 0.05))
        var out = matte(sure, not, fallback: near2, around: zip(around, around2).map { max($0, $1) })
        for i in 0..<n where leaves[i] > 0.25 { out[i] = max(out[i], grown[i]) }
        return out
    }

    /// The network works on a small copy, so its border sometimes runs through the middle of a wall. Such a piece has a colour that the rest of the sky
    /// has nowhere, while something close by that isn't sky has exactly that colour. It isn't taken for sky just because the network says so.
    private func wallPieces(_ sure: [Float], _ coarse: [Float], _ near: [Float], _ soft: [SIMD4<Float>]) -> [Bool] {
        let long = Float(max(width, height)), wide = blur(coarse, Int(long * 0.035)), colours = palette({ wide[$0] > 0.97 }, 9)
        guard !colours.isEmpty else { return [] }
        func colour(_ i: Int) -> SIMD3<Float> { SIMD3(soft[i].x, soft[i].y, soft[i].z) }
        let ring = around([0.010, 0.020, 0.032, 0.045, 0.060])
        let odd = each { i in near[i] >= 0.05 && wide[i] < 0.985 && !colours.contains { simd_distance_squared($0, colour(i)) < 0.022 } }
        let found: [Bool] = each { i in
            guard odd[i], sure[i] > 0 else { return false }
            var same = 0
            self.look(ring, i) { k in if near[k] < 0.05, simd_distance_squared(colour(i), colour(k)) < 0.0014 { same += 1 } }
            return same >= 3
        }
        guard found.contains(true) else { return [] }
        // The whole patch, not only the part that lies close enough.
        return spread(from: found, Int(long * 0.12)) { a, b in odd[b] && simd_distance_squared(colour(a), colour(b)) < 0.0006 }.map { $0 >= 0 }
    }
    /// A sky with clouds has many colours: next to a head it can be white, and grey all around that. So in the band between sure sky and
    /// surely not sky, every even patch is compared with the single colours of the sky close by. White hair and white walls are left out.
    private func clouds(_ sure: [Float], _ not: [Float], _ leaves: [Float], _ soft: [SIMD4<Float>]) -> [Float] {
        let w = width, h = height, long = Float(max(w, h)), body = person(), ring = around([0.010, 0.016, 0.025, 0.038, 0.055])
        func colour(_ i: Int) -> SIMD3<Float> { SIMD3(soft[i].x, soft[i].y, soft[i].z) }
        let like: [Float] = each { i in
            guard sure[i] == 0, not[i] == 0, body[i] < 0.5 else { return 0 }
            let x = i % w, y = i / w
            guard x > 2, y > 2, x < w - 3, y < h - 3 else { return 0 }
            let c = colour(i), step = max(simd_distance_squared(colour(i + 2), colour(i - 2)), simd_distance_squared(colour(i + 2 * w), colour(i - 2 * w))), even = exp(-step / (leaves[i] > 0.3 ? 0.0016 : 0.0025))
            guard even > 0.05 else { return 0 }
            // The second-closest colour of the sky, so that a single odd pixel doesn't decide.
            var a = Float.infinity, a2 = Float.infinity, b = Float(1)
            self.look(ring, i) { k in
                if sure[k] > 0 { let d = simd_distance_squared(c, colour(k)); if d < a { a2 = a; a = d } else if d < a2 { a2 = d } } else if not[k] > 0 { b = min(b, simd_distance_squared(c, colour(k))) }
            }
            let other = min(max((b.squareRoot() - 0.05) / 0.07, 0), 1), free = 1 - min(max((body[i] - 0.1) / 0.4, 0), 1)
            return exp(-a2 / 0.0032) * other * other * (3 - 2 * other) * even * free
        }
        // Only what the sky runs into without an edge. A light blue door has the colour of the sky too, but there is a wall in between.
        let reached = spread(from: sure.map { $0 > 0 }, Int(long * 0.035)) { a, b in like[b] > 0.4 && simd_distance_squared(colour(a), colour(b)) < 0.0012 }
        // Half sure would leave half of the old cloud behind.
        return each { i in guard sure[i] == 0, reached[i] >= 0 else { return 0 }; let t = min(max((like[i] - 0.25) / 0.35, 0), 1); return t * t * (3 - 2 * t) }
    }
    /// Places in circles around a pixel, at these shares of the longer side.
    private func around(_ radii: [Float]) -> [SIMD2<Int32>] {
        let long = Float(max(width, height))
        return radii.enumerated().flatMap { n, r in (0..<12).map { k in let a = (Float(k) + Float(n) * 0.4) / 12 * 2 * .pi; return SIMD2(Int32((cos(a) * r * long).rounded()), Int32((sin(a) * r * long).rounded())) } }
    }
    @inline(__always) private func look(_ ring: [SIMD2<Int32>], _ i: Int, _ at: (Int) -> Void) {
        let x = i % width, y = i / width
        for d in ring { let u = x + Int(d.x), v = y + Int(d.y); if u >= 0, v >= 0, u < width, v < height { at(v * width + u) } }
    }
    /// The main colours of the marked pixels, from dark to light.
    private func palette(_ pick: (Int) -> Bool, _ k: Int) -> [SIMD3<Float>] {
        var s: [SIMD3<Float>] = []
        for i in stride(from: 0, to: width * height, by: 23) where pick(i) { s.append(rgb[i]) }
        guard s.count >= k * 8 else { return [] }
        s.sort { $0.x + $0.y + $0.z < $1.x + $1.y + $1.z }
        var c = (0..<k).map { s[($0 * 2 + 1) * s.count / (k * 2)] }
        for _ in 0..<8 {
            var sum = [SIMD4<Float>](repeating: .zero, count: k)
            for v in s { var b = 0, d = Float.infinity; for j in 0..<k { let e = simd_distance_squared(v, c[j]); if e < d { d = e; b = j } }; sum[b] += SIMD4(v, 1) }
            for j in 0..<k where sum[j].w > 0 { c[j] = SIMD3(sum[j].x, sum[j].y, sum[j].z) / sum[j].w }
        }
        return c
    }
    /// Decides the band between sure sky and surely not sky. Every pixel is compared with the sky and the other colour nearby.
    private func matte(_ sure: [Float], _ not: [Float], fallback near: [Float], around: [Float]) -> [Float] {
        let n = width * height, long = Float(max(width, height))
        func local(_ k: [Float], _ r: Int) -> [SIMD4<Float>] {
            var v = [SIMD4<Float>](repeating: .zero, count: n)
            for i in 0..<n { v[i] = SIMD4(rgb[i] * k[i], k[i]) }
            return blur4(blur4(v, r), r)
        }
        let s1 = local(sure, Int(long * 0.03)), s2 = local(sure, Int(long * 0.16)), n1 = local(not, Int(long * 0.012)), n2 = local(not, Int(long * 0.06)), touching = blur(sure, 5)
        // How much the sky's own colour varies.
        var spread: Float = 0, count: Float = 0
        for i in stride(from: 0, to: n, by: 17) where sure[i] > 0 && s1[i].w > 0.05 { let d = rgb[i] - SIMD3(s1[i].x, s1[i].y, s1[i].z) / s1[i].w; spread += simd_length_squared(d); count += 1 }
        let sigma = (spread / max(count, 1)).squareRoot() + 0.055
        var out = near
        for i in 0..<n {
            if sure[i] > 0 { out[i] = 1; continue }
            if not[i] > 0 { out[i] = 0; continue }
            let a = s1[i].w > 0.004 ? s1[i] : s2[i], b = n1[i].w > 0.01 ? n1[i] : n2[i]
            guard a.w > 1e-5, b.w > 1e-5 else { continue }
            let S = SIMD3(a.x, a.y, a.z) / a.w, N = SIMD3(b.x, b.y, b.z) / b.w, d = S - N, len = simd_length_squared(d), c = rgb[i]
            let t = min(max(simd_dot(c - N, d) / max(len, 1e-5), 0), 1), off = simd_length_squared(c - S), like = exp(-off / (2 * sigma * sigma))
            let trust = min(max((len.squareRoot() - 0.05) / 0.12, 0), 1)
            // Right next to the sky, a colour on the line between the two is a blend of them, as at a soft or blurred edge.
            let blend = t * exp(-simd_length_squared(c - N - d * t) / 0.010) * min(touching[i] * 2.6, 1)
            let byColor = max(t * t * (3 - 2 * t) * min(like * 1.6 + 0.15, 1), like, blend)
            out[i] = near[i] * (1 - trust) + byColor * trust
            // Far from the sky the model saw, only near-certain sky colour counts.
            if around[i] < 0.15 { out[i] *= around[i] / 0.15 }
        }
        return out
    }

    /// The model calls a whole tree "tree", gaps and all. This lets the sky spread into gaps that have one of its colours,
    /// starting from sky that is certain and never jumping far.
    private func throughLeaves(_ mask: [Float], sure: [Float], not: [Float], leaves: [Float]) -> [Float] {
        let n = width * height
        var out = mask
        let above = palette({ sure[$0] > 0 }, 7)
        // Sky already showing between the branches must not be counted among the colours of the tree.
        let below = palette({ i in (not[i] > 0 || leaves[i] > 0.6 && mask[i] < 0.2) && !above.contains { simd_distance_squared($0, rgb[i]) < 0.012 } }, 9)
        guard !above.isEmpty, !below.isEmpty else { return mask }
        // Skies and leaves overlap most in brightness, so a gap must be at least as bright as the darker sky colours.
        let floor = (above.map { $0.x + $0.y + $0.z }.min() ?? 0) / 3 - 0.10
        var low = 0
        for y in stride(from: height - 1, through: 0, by: -1) { if (0..<width).contains(where: { sure[y * width + $0] > 0 }) { low = y; break } }
        let last = min(low + height / 40, height - 1)
        var like = [Float](repeating: 0, count: n)
        // Burnt-out sky is pure white, which walls and roofs hardly ever are, so it may be followed anywhere except onto people.
        let burnt = above.contains { $0.min() > 0.975 }, body = burnt ? person() : []
        for i in 0..<((last + 1) * width) {
            let c = rgb[i], white = burnt && c.min() > 0.975 && body[i] < 0.2
            guard leaves[i] > 0.25 || not[i] == 0 || white else { continue }
            guard (c.x + c.y + c.z) / 3 > floor else { continue }
            var a = Float.infinity, b = Float.infinity
            for v in above { a = min(a, simd_distance_squared(c, v)) }
            for v in below { b = min(b, simd_distance_squared(c, v)) }
            // Leaves in sun are yellow-green; skies never have green well above both other colours or blue far below them.
            let green = min(max((c.y - max(c.x, c.z)) / 0.05, 0), 1), yellow = min(max((min(c.x, c.y) - c.z - 0.05) / 0.10, 0), 1)
            like[i] = exp(-a / 0.012) * min(max((b / max(a, 1e-5) - 0.8) / 1.4, 0), 1) * (1 - max(green, yellow))
        }
        // Spread over a coarse grid.
        let g = max(max(width, height) / 220, 3), gw = (width + g - 1) / g, gh = (height + g - 1) / g
        var share = [Float](repeating: 0, count: gw * gh), reached = [Bool](repeating: false, count: gw * gh), todo: [Int] = []
        for y in 0..<height { for x in 0..<width { let i = y * width + x, c = (y / g) * gw + x / g; if like[i] > 0.5 || mask[i] > 0.6 { share[c] += 1 }; if sure[i] > 0, !reached[c] { reached[c] = true; todo.append(c) } } }
        let need = Float(g * g) * 0.10
        while let c = todo.popLast() {
            let x = c % gw, y = c / gw
            for j in max(y - 2, 0)...min(y + 2, gh - 1) { for i in max(x - 2, 0)...min(x + 2, gw - 1) where !reached[j * gw + i] && share[j * gw + i] > need { reached[j * gw + i] = true; todo.append(j * gw + i) } }
        }
        let open = blur(resampleGrid(reached, gw, gh, g), g)
        for i in 0..<n where like[i] > out[i] { out[i] = max(out[i], like[i] * min(open[i] * 1.6, 1)) }
        return out
    }
    private func resampleGrid(_ v: [Bool], _ w: Int, _ h: Int, _ g: Int) -> [Float] {
        var o = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width where v[(y / g) * w + x / g] { o[y * width + x] = 1 } }
        return o
    }

    private func faceMask(_ chosen: Set<Int>?) -> [Float]? {
        let list = faces.enumerated().filter { chosen?.contains($0.offset) ?? true }.map(\.element)
        guard !list.isEmpty else { return nil }
        let body = person()
        var out = [Float](repeating: 0, count: width * height)
        for f in list {
            let size = Float(f.box.width) * Float(width), r = bounds(f, 0.6), w = r.x.count
            func area(_ p: [SIMD2<Float>], _ soft: Float) -> [Float] { Self.box(drawn(r) { c, at in c.addLines(between: at(p)); c.closePath(); c.fillPath() }, w, r.y.count, max(1, Int(size * soft))) }
            let shape = area(f.outline, 0.035), core = area(f.core, 0.05)
            for y in r.y { for x in r.x {
                let i = y * width + x, k = (y - r.y.lowerBound) * w + x - r.x.lowerBound
                guard shape[k] > 0.003 else { continue }
                // Eyes, brows, nose and lips belong to the face whatever their colour; elsewhere hair and hats are left out.
                let v = shape[k] * max(core[k], likeness(lab[i], f.skin, loose: 1.35)) * min(body[i] * 1.6 + 0.1, 1)
                out[i] = max(out[i], v)
            } }
        }
        return out
    }

    private func skinMask() -> [Float]? {
        let list = faces, body = person()
        guard body.contains(where: { $0 > 0.5 }) else { return nil }
        let tones = list.isEmpty ? [SkinTone(L: 0.62, a: 0.045, b: 0.06, spread: 0.03)] : list.map(\.skin)
        let face = faceMask(nil)
        var out = [Float](repeating: 0, count: width * height), total: Float = 0
        for i in out.indices where body[i] > 0.05 {
            out[i] = tones.reduce(Float(0)) { max($0, likeness(lab[i], $1, loose: 1, strict: true)) } * min(body[i] * 1.3, 1)
        }
        // Arms and necks are areas; hair, embroidery and prints only have scattered pixels of the same colour.
        let r = max(Int(Float(max(width, height)) * 0.006), 2), solid = blur(out, r)
        for i in out.indices where body[i] > 0.05 {
            out[i] *= min(max((solid[i] - 0.34) / 0.28, 0), 1)
            if let face { out[i] = max(out[i], face[i]) }
            total += out[i]
        }
        return total > Float(out.count) * 0.0005 ? out : nil
    }
    /// The skin of every face without eyes, brows, lips, hair and beards. Unlike a colour mask, it includes the red and
    /// dark blotches that smoothing is for.
    func faceSkin() -> FaceSkin? {
        lock.lock(); defer { lock.unlock() }
        let list = Array(faces.prefix(200))
        guard !list.isEmpty else { return nil }
        let body = person(), W = Float(width), H = Float(height), long = max(W, H)
        let pieces = Pieces(count: list.count)
        DispatchQueue.concurrentPerform(iterations: list.count) { n in
            let f = list[n], r = bounds(f, 0.6), w = r.x.count, h = r.y.count, size = Float(f.box.width) * W
            guard w > 4, h > 4 else { return }
            let o = SIMD2(Float(r.x.lowerBound), Float(r.y.lowerBound))
            func soft(_ v: [Float], _ radius: Float) -> [Float] { let k = max(Int(radius.rounded()), 1); return Self.box(Self.box(v, w, h, k), w, h, k) }
            let shape = soft(drawn(r) { c, at in c.addLines(between: at(f.outline)); c.closePath(); c.fillPath() }, size * 0.022)
            // Foreheads, ears and the chin reach past the outline by an unknown amount: fade out over skin of the same colour.
            let further = f.outline.map { q -> SIMD2<Float> in let d = q - f.centre; return f.centre + d * (simd_dot(d, f.up) > 0 ? 1.26 : 1.06) }
            let wide = soft(drawn(r) { c, at in c.addLines(between: at(further)); c.closePath(); c.fillPath() }, size * 0.07)
            let features = soft(drawn(r) { c, at in
                for e in f.eyes where e.count > 2 { c.setLineWidth(Double(size) * 0.055); c.addLines(between: at(e)); c.closePath(); c.drawPath(using: .fillStroke) }
                for b in f.brows where b.count > 1 { c.setLineWidth(Double(size) * 0.05); c.addLines(between: at(b)); c.closePath(); c.drawPath(using: .fillStroke) }
                if f.lips.count > 2 { c.setLineWidth(Double(size) * 0.025); c.addLines(between: at(f.lips)); c.closePath(); c.drawPath(using: .fillStroke) }
            }, size * 0.012)
            var like = [Float](repeating: 0, count: w * h), light = like, plain = [SIMD3<Float>](repeating: .zero, count: w * h)
            // In a crowd, the outlines of people can miss someone; then the face itself has to be enough.
            var seen: Float = 0, area: Float = 0
            for y in 0..<h { for x in 0..<w { let s = shape[y * w + x]; seen += s * body[(y + r.y.lowerBound) * width + x + r.x.lowerBound]; area += s } }
            let missed = seen < area * 0.5
            for y in 0..<h { for x in 0..<w {
                let i = (y + r.y.lowerBound) * width + x + r.x.lowerBound, k = y * w + x
                like[k] = likeness(lab[i], f.skin, loose: 1.7) * (missed ? shape[k] : min(max(body[i] * 1.6 - 0.2, 0), 1)); light[k] = lab[i].x * like[k]; plain[k] = lab[i]
            } }
            // A gap that has skin all around it is a blotch or a shine, unless it is much darker: that is hair, a beard, a mole or glasses.
            let near = soft(like, size * 0.035), broad = soft(like, size * 0.09), tone = soft(light, size * 0.09)
            // Jewellery and glasses are full of small, strong contrasts; skin, even with spots, isn't.
            let fine = max(size * 0.014, 1), m0 = soft(plain.map { $0.x }, fine), m1 = soft(plain.map { $0.y }, fine), m2 = soft(plain.map { $0.z }, fine), power = soft(plain.map { simd_length_squared($0) }, fine)
            // A distinct dot in the middle of the forehead is a bindi, not a blemish.
            let about = max(size * 0.035, 2), a0 = soft(plain.map { $0.x }, about), a1 = soft(plain.map { $0.y }, about), a2 = soft(plain.map { $0.z }, about), across = SIMD2(-f.up.y, f.up.x)
            var bindi = [Float](repeating: 0, count: w * h)
            let reach = max(Int((size * 0.018).rounded()), 1)
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x, d = (SIMD2(Float(x), Float(y)) + o - f.centre) / size, tall = simd_dot(d, f.up)
                guard size > 40, tall > 0.06, tall < 0.42, abs(simd_dot(d, across)) < 0.075, like[k] + near[k] > 0.3 else { continue }
                let v = min(max((simd_length(plain[k] - SIMD3(a0[k], a1[k], a2[k])) - 0.028) / 0.022, 0), 1)
                guard v > 0 else { continue }
                for j in max(y - reach, 0)...min(y + reach, h - 1) { for i in max(x - reach, 0)...min(x + reach, w - 1) where (i - x) * (i - x) + (j - y) * (j - y) <= reach * reach + 1 { bindi[j * w + i] = max(bindi[j * w + i], v) } }
            } }
            var out = [Float](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x
                guard wide[k] > 0.003 else { continue }
                let busy = max(power[k] - simd_length_squared(SIMD3(m0[k], m1[k], m2[k])), 0).squareRoot()
                // Near the hairline, hair may be all there is around, and sunlit hair can be as bright as a shaded face.
                // There, compare with the face itself, and take only what is as smooth as a forehead.
                let height = simd_dot(SIMD2(Float(x), Float(y)) + o - f.centre, f.up) / size, high = max(min(max((height - 0.24) / 0.12, 0), 1), 1 - shape[k])
                // (In a tiny face everything is close together, so this says nothing there.)
                let calm = 1 - min(max((busy - 0.045 + 0.024 * high) / (0.035 - 0.018 * high), 0), 1) * min(max((size - 40) / 50, 0), 1)
                let here = tone[k] / max(broad[k], 0.02), usual = max(here, f.skin.L - 0.07), darker = here + (usual - here) * high - plain[k].x
                let hair = min(max((darker - 0.09) / 0.09, 0), 1), solid = min(max((near[k] - 0.40) / 0.25, 0), 1)
                out[k] = max(max(like[k], solid) * shape[k], like[k] * wide[k]) * (1 - hair) * (1 - features[k]) * calm * (1 - bindi[k])
            } }
            pieces.set(n, out, r.x.lowerBound, r.y.lowerBound, w)
        }
        var out = [Float](repeating: 0, count: width * height), found: [(face: Face, size: Double)] = []
        for (n, p) in pieces.all.enumerated() where !p.v.isEmpty {
            var total: Float = 0
            for k in p.v.indices where p.v[k] > 0 { let i = (p.y + k / p.w) * width + p.x + k % p.w; out[i] = max(out[i], p.v[k]); total += p.v[k] }
            let size = Float(list[n].box.width) * W
            if total > size * size * 0.06 { found.append((list[n], Double(size / long))) }
        }
        skinMap = out
        guard !found.isEmpty, let area = try? upload(follow(out, radius: 3, epsilon: 4e-4)) else { return nil }
        // Up to four groups of similar size, so that a small face behind isn't treated like the big one in front.
        let sizes = found.map(\.size), top = sizes.max()!, range = log(top / sizes.min()!), groups = min(max(Int((range / log(1.5)).rounded(.up)), 1), 4)
        let group = sizes.map { range < 1e-6 ? 0 : min(Int(log(top / $0) / range * Double(groups)), groups - 1) }
        let typical = (0..<groups).map { g -> Double in
            let l = zip(sizes, group).filter { $0.1 == g }.map { log($0.0) }
            return l.isEmpty ? 0 : exp(l.reduce(0, +) / Double(l.count)) * FaceSkin.feature
        }
        return FaceSkin(area: area, faces: zip(found, group).map { SIMD4(Float($0.face.box.midX), Float($0.face.box.midY), Float($0.size), Float($1)) }, sizes: typical)
    }
    /// Red: eyes. Green: the opening of the mouth. Blue: how light the skin of that face is. Alpha: how wide the face is.
    func faceDetails() -> Tex? {
        lock.lock(); defer { lock.unlock() }
        let list = Array(faces.prefix(200)), all = (x: 0...(width - 1), y: 0...(height - 1))
        guard !list.isEmpty else { return nil }
        func shapes(_ pick: (Face) -> [[SIMD2<Float>]], _ line: (Face) -> Double) -> [Float] {
            drawn(all) { c, at in for f in list { for p in pick(f) where p.count > 2 { c.setLineWidth(line(f)); c.addLines(between: at(p)); c.closePath(); c.drawPath(using: .fillStroke) } } }
        }
        let W = Double(width), eyes = shapes({ $0.eyes }) { Double($0.box.width) * W * 0.012 }, mouth = shapes({ [$0.mouth] }) { Double($0.box.width) * W * 0.004 }
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for f in list {
            let r = bounds(f, 0.15), skin = UInt8(min(max(f.skin.L, 0.1), 1) * 255), size = UInt8(min(max(Float(f.box.width) * 255, 1), 255))
            for y in r.y { for x in r.x { let i = (y * width + x) * 4; px[i + 2] = skin; px[i + 3] = size } }
        }
        for i in 0..<(width * height) { px[i * 4] = UInt8(eyes[i] * 255); px[i * 4 + 1] = UInt8(mouth[i] * 255) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: px, bytesPerRow: width * 4)
        return Tex(shared: t)
    }
    /// Where straight lines say nothing about how the camera was held: people and plants, and for level lines also the
    /// ground, whose lines run into the distance.
    func withoutWalls() -> (any: [Bool], ground: [Bool]) {
        lock.lock(); defer { lock.unlock() }
        let l = labels(), plants: Set<UInt8> = [64, 119, 184, 193, 192], floor: Set<UInt8> = [144, 145, 147, 149, 154, 161, 190, 191, 194, 200]
        func wide(_ v: [Float]) -> [Bool] { Self.box(v, width, height, max(width, height) / 200).map { $0 > 0.02 } }
        guard let l else { return (wide(person().map { $0 > 0.4 ? 1 : 0 }), [Bool](repeating: false, count: width * height)) }
        let p = person()
        func label(_ i: Int) -> UInt8 { l[(i / width) * 448 / height * 448 + (i % width) * 448 / width] }
        return (wide(p.indices.map { p[$0] > 0.4 || plants.contains(label($0)) ? 1 : 0 }), p.indices.map { floor.contains(label($0)) })
    }
    /// Some places on the bare skin of each face, as fractions of the photo. Faces far behind the others are left out.
    func cheeks() -> [[SIMD2<Float>]] {
        guard let largest = faces.map({ $0.box.width * $0.box.height }).max() else { return [] }
        let size = SIMD2(Float(width), Float(height))
        return faces.filter { $0.box.width * $0.box.height > largest * 0.2 }.map { $0.cheeks.map { $0 / size } }.filter { !$0.isEmpty }
    }
    /// Brightness as it is shown, 0...1.
    func gray() -> [Float] { lab.map { $0.x } }
    /// Everyone in the photo on their own, with a little room around them. macOS tells up to four people apart.
    private func eachPerson() -> [[Bool]] {
        if let e = _each { return e }
        let r = VNGeneratePersonInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: picture, orientation: .up)
        try? handler.perform([r])
        var out: [[Bool]] = []
        if let o = r.results?.first {
            for i in o.allInstances {
                guard let b = try? o.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler) else { continue }
                CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b) / 4
                guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent32Float, let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: Float.self) else { continue }
                let m = resample(w, h) { base[$1 * row + $0] }
                out.append(Self.box(m.map { $0 > 0.35 ? 1 : 0 }, width, height, max(width, height) / 160).map { $0 > 0.001 })
            }
        }
        _each = out
        return out
    }
    /// The whole person, when someone was painted over roughly. Nil when the strokes mean something else.
    func person(under strokes: [Retouch.Stroke]) -> [Bool]? {
        lock.lock(); defer { lock.unlock() }
        let size = CGSize(width: width, height: height), paint = RetouchMask.area(strokes, photo: size, rect: CGRect(origin: .zero, size: size)).map { $0 > 0.3 }
        let painted = paint.lazy.filter { $0 }.count
        // Something small on a person, like a spot or a badge, needs no search.
        guard painted > width * height / 700 else { return nil }
        for p in eachPerson() {
            var both = 0, all = 0
            for i in p.indices where p[i] { all += 1; if paint[i] { both += 1 } }
            // A good part of this person, and mostly this person.
            if all > 0, both * 100 > all * 38, both * 100 > painted * 45 { return p }
        }
        return nil
    }
    /// Which pixels of a part of the photo belong to people, roughly.
    func people(in area: CGRect, of photo: CGSize, _ w: Int, _ h: Int) -> [Bool] {
        lock.lock(); defer { lock.unlock() }
        let p = person()
        return (0..<(w * h)).map { i in
            let x = min(Int((area.minX + CGFloat(i % w)) / photo.width * CGFloat(width)), width - 1), y = min(Int((area.minY + CGFloat(i / w)) / photo.height * CGFloat(height)), height - 1)
            return p[y * width + x] > 0.4
        }
    }
    func readyForPeople() { lock.lock(); defer { lock.unlock() }; if _edges == nil { _edges = follow(person(), radius: 4, epsilon: 2e-4) } }
    /// Which pixels of a part of the photo belong to people. `colours` are the photo's display values there: with them the outline follows the edges in it exactly.
    func people(in area: CGRect, of photo: CGSize, _ w: Int, _ h: Int, colours c: [SIMD3<Float>]) -> [Bool] {
        lock.lock(); defer { lock.unlock() }
        readyForPeople()
        let k = _edges!, kx = Float(width) / Float(photo.width), ky = Float(height) / Float(photo.height), x0 = Float(area.minX), y0 = Float(area.minY)
        return [Bool](unsafeUninitializedCapacity: w * h) { out, n in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let v = min(max((y0 + Float(y) + 0.5) * ky - 0.5, 0), Float(height) - 1.001), j = Int(v), fy = v - Float(j)
                for x in 0..<w {
                    let u = min(max((x0 + Float(x) + 0.5) * kx - 0.5, 0), Float(width) - 1.001), i = Int(u), fx = u - Float(i), q = j * width + i
                    let a = k[q] + (k[q + 1] - k[q]) * fx, b = k[q + width] + (k[q + width + 1] - k[q + width]) * fx, e = a + (b - a) * fy, p = c[y * w + x]
                    (out.baseAddress! + y * w + x).initialize(to: e.x * p.x + e.y * p.y + e.z * p.z + e.w > 0.45)
                }
            }
            n = w * h
        }
    }
    private final class Pieces: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var all: [(v: [Float], x: Int, y: Int, w: Int)]
        init(count: Int) { all = Array(repeating: ([], 0, 0, 1), count: count) }
        func set(_ n: Int, _ v: [Float], _ x: Int, _ y: Int, _ w: Int) { lock.lock(); all[n] = (v, x, y, w); lock.unlock() }
    }
    /// Box average of a small window.
    static func box(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        func pass(_ v: [Float], _ n: Int, _ step: Int, _ lines: Int, _ jump: Int) -> [Float] {
            var o = v
            for l in 0..<lines {
                let s = l * jump
                var sum = 0.0, count = 0.0
                for i in 0..<min(r, n) { sum += Double(v[s + i * step]); count += 1 }
                for i in 0..<n {
                    if i + r < n { sum += Double(v[s + (i + r) * step]); count += 1 }
                    if i - r - 1 >= 0 { sum -= Double(v[s + (i - r - 1) * step]); count -= 1 }
                    o[s + i * step] = Float(sum / count)
                }
            }
            return o
        }
        return pass(pass(v, w, 1, h, w), h, w, w, 1)
    }

    func likeness(_ c: SIMD3<Float>, _ s: SkinTone, loose: Float, strict: Bool = false) -> Float {
        var d = hypot(c.y - s.a, c.z - s.b) / (s.spread * loose * 1.7)
        if strict {
            // Light changes how strong skin colour is far more than which colour it is.
            let C = max(hypot(s.a, s.b), 0.01), along = ((c.y - s.a) * s.a + (c.z - s.b) * s.b) / C, across = ((c.y - s.a) * -s.b + (c.z - s.b) * s.a) / C
            d = hypot(along / (along > 0 ? 0.062 : 0.040), across / 0.027)
        }
        let dl = c.x - s.L
        let light = strict ? (dl < 0 ? min(max((dl + 0.27) / 0.11, 0), 1) : min(max((0.31 - dl) / 0.10, 0), 1))
                           : (dl < 0 ? min(max((dl + 0.34) / 0.14, 0), 1) : min(max((0.42 - dl) / 0.12, 0), 1))
        return exp(-d * d * 0.7) * light
    }

    // MARK: Pixels

    func bounds(_ f: Face, _ grow: CGFloat) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let b = f.box.insetBy(dx: -f.box.width * grow, dy: -f.box.height * grow)
        let x0 = max(Int(b.minX * CGFloat(width)), 0), x1 = min(Int(b.maxX * CGFloat(width)), width - 1), y0 = max(Int(b.minY * CGFloat(height)), 0), y1 = min(Int(b.maxY * CGFloat(height)), height - 1)
        return (min(x0, x1)...max(x0, x1), min(y0, y1)...max(y0, y1))
    }
    /// Draws shapes given in pixels of the photo into a small window of it.
    func drawn(_ r: (x: ClosedRange<Int>, y: ClosedRange<Int>), _ body: (CGContext, ([SIMD2<Float>]) -> [CGPoint]) -> Void) -> [Float] {
        let w = r.x.count, h = r.y.count, ox = Float(r.x.lowerBound), oy = Float(r.y.lowerBound)
        var px = [UInt8](repeating: 0, count: w * h)
        if let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            c.setFillColor(gray: 1, alpha: 1); c.setStrokeColor(gray: 1, alpha: 1); c.setLineJoin(.round); c.setLineCap(.round)
            body(c) { $0.map { CGPoint(x: Double($0.x - ox), y: Double(h) - Double($0.y - oy)) } }
        }
        return px.map { Float($0) / 255 }
    }
    private static func hull(_ p: [SIMD2<Float>]) -> [SIMD2<Float>] {
        let s = p.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func half(_ q: [SIMD2<Float>]) -> [SIMD2<Float>] {
            var h: [SIMD2<Float>] = []
            for c in q { while h.count > 1, simd_cross(SIMD3(h[h.count - 1] - h[h.count - 2], 0), SIMD3(c - h[h.count - 1], 0)).z <= 0 { h.removeLast() }; h.append(c) }
            return Array(h.dropLast())
        }
        return half(s) + half(s.reversed())
    }
    func resample(_ w: Int, _ h: Int, _ f: (Int, Int) -> Float) -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height) * Float(h) - 0.5, j = max(Int(v), 0), k = min(j + 1, h - 1), t = min(max(v - Float(j), 0), 1)
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width) * Float(w) - 0.5, i = max(Int(u), 0), m = min(i + 1, w - 1), s = min(max(u - Float(i), 0), 1)
                out[y * width + x] = (f(i, j) * (1 - s) + f(m, j) * s) * (1 - t) + (f(i, k) * (1 - s) + f(m, k) * s) * t
            }
        }
        return out
    }
    func blur(_ v: [Float], _ r: Int) -> [Float] {
        let b = blur4([SIMD4<Float>](unsafeUninitializedCapacity: v.count) { p, n in for i in 0..<v.count { p.initializeElement(at: i, to: SIMD4(v[i], 0, 0, 0)) }; n = v.count }, r)
        return [Float](unsafeUninitializedCapacity: b.count) { p, n in for i in 0..<b.count { p.initializeElement(at: i, to: b[i].x) }; n = b.count }
    }
    /// Box average with running sums; the cost doesn't grow with the radius. Edges use what is there.
    /// The sums are kept in double precision: with less, a trace of what has left them stays behind, and where there should be nothing, dividing by it makes up colours.
    func blur4(_ v: [SIMD4<Float>], _ r: Int) -> [SIMD4<Float>] {
        guard r > 0 else { return v }
        let w = width, h = height
        var a = [SIMD4<Float>](repeating: .zero, count: w * h), b = a
        v.withUnsafeBufferPointer { v in a.withUnsafeMutableBufferPointer { a in
            nonisolated(unsafe) let v = v, a = a
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let o = y * w
                var s = SIMD4<Double>.zero, n = 0.0
                for x in 0..<min(r, w) { s += SIMD4<Double>(v[o + x]); n += 1 }
                for x in 0..<w {
                    if x + r < w { s += SIMD4<Double>(v[o + x + r]); n += 1 }
                    if x - r - 1 >= 0 { s -= SIMD4<Double>(v[o + x - r - 1]); n -= 1 }
                    a[o + x] = SIMD4<Float>(s / n)
                }
            }
        } }
        let strips = 16, step = (w + strips - 1) / strips
        a.withUnsafeBufferPointer { a in b.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let a = a, b = b
            DispatchQueue.concurrentPerform(iterations: strips) { k in
                let x0 = k * step, x1 = min(x0 + step, w)
                guard x0 < x1 else { return }
                var s = [SIMD4<Double>](repeating: .zero, count: x1 - x0), n = 0.0
                s.withUnsafeMutableBufferPointer { s in
                    for y in 0..<min(r, h) { for x in x0..<x1 { s[x - x0] += SIMD4<Double>(a[y * w + x]) }; n += 1 }
                    for y in 0..<h {
                        if y + r < h { for x in x0..<x1 { s[x - x0] += SIMD4<Double>(a[(y + r) * w + x]) }; n += 1 }
                        if y - r - 1 >= 0 { for x in x0..<x1 { s[x - x0] -= SIMD4<Double>(a[(y - r - 1) * w + x]) }; n -= 1 }
                        for x in x0..<x1 { b[y * w + x] = SIMD4<Float>(s[x - x0] / n) }
                    }
                }
            }
        } }
        return b
    }

    /// Expresses the mask as a function of colour within small neighbourhoods (a guided filter with a colour guide).
    /// Evaluated on the full-size photo, it follows single hairs and leaves that this smaller copy can't show.
    func follow(_ m: [Float], radius r: Int, epsilon e: Float) -> [SIMD4<Float>] {
        let n = width * height
        var A = [SIMD4<Float>](repeating: .zero, count: n), B = A, C = A, D = A
        for i in 0..<n {
            let c = rgb[i], p = m[i]
            A[i] = SIMD4(c, p); B[i] = SIMD4(c * p, 0); C[i] = SIMD4(c.x * c.x, c.x * c.y, c.x * c.z, 0); D[i] = SIMD4(c.y * c.y, c.y * c.z, c.z * c.z, 0)
        }
        A = blur4(A, r); B = blur4(B, r); C = blur4(C, r); D = blur4(D, r)
        for i in 0..<n {
            let u = SIMD3(A[i].x, A[i].y, A[i].z), p = A[i].w, k = SIMD3(B[i].x, B[i].y, B[i].z) - u * p
            let xx = C[i].x - u.x * u.x + e, xy = C[i].y - u.x * u.y, xz = C[i].z - u.x * u.z, yy = D[i].x - u.y * u.y + e, yz = D[i].y - u.y * u.z, zz = D[i].z - u.z * u.z + e
            let s = simd_float3x3(columns: (SIMD3(xx, xy, xz), SIMD3(xy, yy, yz), SIMD3(xz, yz, zz)))
            let a = s.inverse * k
            B[i] = SIMD4(a, p - simd_dot(a, u))
        }
        return blur4(B, r)
    }
    func upload(_ v: [SIMD4<Float>]) throws -> Tex {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory for a mask.") }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: v, bytesPerRow: width * 16)
        return Tex(shared: t)
    }
}

/// The skin of every face in a photo, ready for smoothing.
struct FaceSkin: @unchecked Sendable {
    /// Edge-following coefficients, as for masks.
    let area: Tex
    /// Centre (fractions of the photo), width (fraction of the longer side) and size group of each face.
    let faces: [SIMD4<Float>]
    /// The size of blotch to work on for each group, as a fraction of the longer side.
    let sizes: [Double]
    /// The same as a share of the width of a face.
    static let feature = 0.035
}
