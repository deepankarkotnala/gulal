import Foundation
import CoreImage
import Metal
import simd

public enum OutputSpace: String, Codable, CaseIterable, Sendable {
    case srgb, displayP3, adobeRGB
    public var title: String {
        switch self { case .srgb: "sRGB"; case .displayP3: "Display P3"; case .adobeRGB: "Adobe RGB" }
    }
    public var cgColorSpace: CGColorSpace {
        switch self {
        case .srgb: CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        }
    }
    var code: Float { switch self { case .srgb: 0; case .displayP3: 1; case .adobeRGB: 2 } }
}

/// Turns a photo plus its adjustments into a finished picture. The screen, the thumbnails, the exporter
/// and the printer all go through `render`, so what you see is what gets saved.
///
/// Coordinates are in pixels with the origin at the top left throughout.
public final class Engine: @unchecked Sendable {
    public static let shared = Engine()

    public let gpu = GPU()
    /// Used only to decode photos and to write 10-bit HEIC files.
    let decoder: CIContext
    let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    /// Finds the LUT for a look. Set by the library so that imported LUTs work everywhere.
    public var lutProvider: @Sendable (String) -> (LUT3D, LUTSpace)? = { id in
        BuiltInLook.byID[id].map { ($0.makeLUT(), .wide) }
    }
    /// Finds an imported Lightroom preset. Its looks have ids that start with "lr-".
    public var presetProvider: @Sendable (String) -> LightroomPreset? = { _ in nil }
    /// Where the pictures of the user's own skies are.
    public var skyProvider: @Sendable (String) -> URL? = { _ in nil }
    let skyShelf = SkyShelf()
    private var lutCache: [String: (cube: MTLBuffer, size: Int, space: LUTSpace)] = [:]
    private let lock = NSLock()
    let retouchMask = RetouchMask()
    private var paint: [UUID: RetouchMask] = [:]
    func paintMask(_ id: UUID) -> RetouchMask {
        lock.lock(); defer { lock.unlock() }
        if let m = paint[id] { return m }
        if paint.count > 16 { paint = [:] }
        let m = RetouchMask()
        paint[id] = m
        return m
    }

    init() {
        decoder = CIContext(mtlDevice: gpu.device, options: [.workingColorSpace: workingSpace, .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false, .name: "decoder"])
    }

    /// How far a picture is worked out: the photo without noise and flaws; with its new sky, lens and masks; or everything.
    enum Stage { case cleaned, composed, finished }
    /// Part of a finished picture. `region` says which part, inside a picture of `size` pixels.
    struct Picture { var tex: Tex; var region: CGRect; var size: CGSize }

    /// Gives back memory that is only kept for the next piece of work. Without this, macOS goes on counting it for Photery:
    /// picture buffers wait in a pool, and large blocks that were freed stay assigned to the app.
    public func tidy() {
        gpu.trim()
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: Helpers

    /// Decodes an image into GPU memory: linear light, wide colour, 16-bit float.
    func load(_ image: CIImage) throws -> Tex {
        let t = try gpu.make(Int(image.extent.width.rounded()), Int(image.extent.height.rounded()))
        let d = CIRenderDestination(mtlTexture: t.texture, commandBuffer: nil)
        d.colorSpace = workingSpace
        d.isFlipped = true
        d.isClamped = false
        d.alphaMode = .unpremultiplied
        _ = try decoder.startTask(toRender: image, from: image.extent, to: d, at: .zero).waitUntilCompleted()
        return t
    }

    /// The colours a file can hold. JPEG and HEIC store brightness and colour apart, and putting them together again gives values
    /// slightly outside: every program cuts those off, and so does Photery, or they would count as colours that need room.
    struct Gamut {
        let into: ColorMath.M3, back: ColorMath.M3, top: Float
        /// Nil for colour spaces that aren't simply three primaries.
        init?(_ space: CGColorSpace) {
            guard space.model == .rgb, let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) else { return nil }
            func colour(_ v: [CGFloat]) -> SIMD3<Double>? {
                guard let c = CGColor(colorSpace: space, components: v + [1])?.converted(to: linear, intent: .relativeColorimetric, options: nil)?.components, c.count >= 3 else { return nil }
                return SIMD3(Double(c[0]), Double(c[1]), Double(c[2]))
            }
            guard let r = colour([1, 0, 0]), let g = colour([0, 1, 0]), let b = colour([0, 0, 1]), let w = colour([1, 1, 1]), simd_length(r + g + b - w) < 0.03, simd_length(w - .one) < 0.03 else { return nil }
            let m = ColorMath.M3(columns: (r, g, b))
            guard abs(m.determinant) > 0.01 else { return nil }
            back = m; into = m.inverse; top = CGColorSpaceUsesITUR_2100TF(space) ? 100 : 1
        }
    }
    func keep(_ pass: Pass, _ t: Tex, inside g: Gamut) throws {
        func rows(_ m: ColorMath.M3) -> Light { let t = m.transpose; func r(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }; return (r(t.columns.0), r(t.columns.1), r(t.columns.2)) }
        try pass.run("keepInside", [t.texture], (rows(g.into), rows(g.back), SIMD4<Float>(g.top, 0, 0, 0)), over: (t.width, t.height))
    }

    func resize(_ pass: Pass, _ t: Tex, to size: CGSize) throws -> Tex {
        if t.size == size { return t }
        let w = Int(size.width), h = Int(size.height)
        let across = try pass.make("resize", w, t.height, [t], SIMD4<Float>(Float(w) / Float(t.width), 0, 0, 0))
        return try pass.make("resize", w, h, [across], SIMD4<Float>(Float(h) / Float(t.height), 1, 0, 0))
    }
    private func blur(_ pass: Pass, _ t: Tex, _ sigma: Double) throws -> Tex {
        let f = t.texture.pixelFormat
        let a = try pass.make("blur", t.width, t.height, [t], SIMD4<Float>(Float(sigma), 1, 0, 0), format: f)
        return try pass.make("blur", t.width, t.height, [a], SIMD4<Float>(Float(sigma), 0, 1, 0), format: f)
    }
    private func buffer(_ v: [SIMD4<Float>]) throws -> MTLBuffer {
        guard let b = v.withUnsafeBytes({ gpu.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else {
            throw LUTError("There isn't enough free memory for this photo.")
        }
        return b
    }
    private lazy var nothing: MTLBuffer = gpu.device.makeBuffer(length: 16, options: .storageModeShared)!

    func retouchBlur(_ pass: Pass, _ t: Tex, _ sigma: Double) throws -> Tex { try blur(pass, t, sigma) }
    func retouchBuffer(_ v: [SIMD4<Float>]) throws -> MTLBuffer { try buffer(v) }

    public func forgetLUT(_ id: String) { lock.lock(); lutCache[id] = nil; lock.unlock() }
    private func lut(_ id: String) throws -> (cube: MTLBuffer, size: Int, space: LUTSpace)? {
        lock.lock(); defer { lock.unlock() }
        if let c = lutCache[id] { return c }
        // Trying out a recipe makes a new table for every step of a slider; only the latest are kept.
        if id.hasPrefix(FujiRecipe.prefix) { let old = lutCache.keys.filter { $0.hasPrefix(FujiRecipe.prefix) }; if old.count > 40 { for k in old { lutCache[k] = nil } } }
        guard let (l, s) = FujiRecipe(id: id).map({ ($0.makeLUT(size: 33), LUTSpace.wide) }) ?? lutProvider(id) else { return nil }
        let entry = (try buffer((0..<(l.size * l.size * l.size)).map { SIMD4(l.data[$0 * 3], l.data[$0 * 3 + 1], l.data[$0 * 3 + 2], 0) }), l.size, s)
        lutCache[id] = entry
        return entry
    }

    // MARK: Geometry

    /// Size of the photo after quarter turns, before cropping.
    public static func turnedSize(_ size: CGSize, _ g: Geometry) -> CGSize {
        g.quarterTurns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }
    public static func croppedSize(_ size: CGSize, _ g: Geometry) -> CGSize { cropRect(size, g).size }
    /// Crop on whole pixels, for a photo of this size.
    static func cropRect(_ size: CGSize, _ g: Geometry) -> CGRect {
        let s = turnedSize(size, g)
        let x0 = (g.crop.minX * s.width).rounded(), x1 = (g.crop.maxX * s.width).rounded()
        let y0 = (g.crop.minY * s.height).rounded(), y1 = (g.crop.maxY * s.height).rounded()
        return CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0)).intersection(CGRect(origin: .zero, size: s))
    }

    /// Maps a position in the turned, straightened, uncropped picture back to the original photo.
    /// Straightening enlarges the photo just enough that no empty corners show.
    static func sourceMap(_ size: CGSize, _ g: Geometry) -> PhotoMap {
        let t = turnedSize(size, g), w = t.width, h = t.height
        let lean = g.vertical == 0 && g.horizontal == 0 ? PhotoMap.identity : PhotoMap(leaning: g.horizontal / 100 * 0.32, g.vertical / 100 * 0.32, t)
        var m = CGAffineTransform.identity
        if g.straighten != 0 {
            let a = g.straighten * .pi / 180, c = cos(a), s = sin(a)
            let zoom = max((w * abs(c) + h * abs(s)) / w, (w * abs(s) + h * abs(c)) / h)
            m = CGAffineTransform(translationX: -w / 2, y: -h / 2)
                .concatenating(CGAffineTransform(a: c / zoom, b: -s / zoom, c: s / zoom, d: c / zoom, tx: w / 2, ty: h / 2))
        }
        if g.flipped { m = m.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)) }
        switch ((g.quarterTurns % 4) + 4) % 4 {
        case 1: m = m.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.height))
        case 2: m = m.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height))
        case 3: m = m.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.width, ty: 0))
        default: break
        }
        return lean.then(m)
    }
    /// Leads from a point in the shown picture (fractions, top-left origin) to the original photo (fractions).
    public static func photoPoint(_ p: CGPoint, _ size: CGSize, _ g: Geometry) -> CGPoint {
        let c = cropRect(size, g), q = sourceMap(size, g).apply(CGPoint(x: c.minX + p.x * c.width, y: c.minY + p.y * c.height))
        return CGPoint(x: q.x / size.width, y: q.y / size.height)
    }
    /// The way back, for drawing marks over the picture.
    public static func shownPoint(_ p: CGPoint, _ size: CGSize, _ g: Geometry) -> CGPoint {
        let c = cropRect(size, g), q = sourceMap(size, g).inverted().apply(CGPoint(x: p.x * size.width, y: p.y * size.height))
        return CGPoint(x: (q.x - c.minX) / c.width, y: (q.y - c.minY) / c.height)
    }
    func place(_ pass: Pass, _ t: Tex, _ g: Geometry, _ r: CGRect, format: MTLPixelFormat = .rgba16Float) throws -> Tex {
        let whole = r == CGRect(origin: .zero, size: t.size)
        let square = g.straighten == 0 && g.vertical == 0 && g.horizontal == 0
        if whole && g.quarterTurns % 4 == 0 && !g.flipped && square && format == .rgba16Float { return t }
        let p = (Engine.sourceMap(t.size, g).from(r.minX, r.minY).packed, SIMD4<Float>(square ? 1 : 0, 0, 0, 0))
        return try pass.make("place", Int(r.width), Int(r.height), [t], p, format: format)
    }

    // MARK: The pipeline

    typealias Light = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    struct DevelopParams {
        var light: Light
        var tone = SIMD4<Float>(), use = SIMD4<Float>(), curve = SIMD4<Float>(), color = SIMD4<Float>()
        var shadow = SIMD4<Float>(), mid = SIMD4<Float>(), high = SIMD4<Float>(), lut = SIMD4<Float>(), place = SIMD4<Float>()
    }
    /// Settings and maps that are the same for every size of one photo.
    private struct Recipe {
        var params: DevelopParams
        var table: MTLBuffer?, hues: MTLBuffer?, cube: MTLBuffer?
        var wide: Tex?, fine: Tex?
        var changes: Bool
    }

    private func prepare(_ pass: Pass, _ photo: Photo, _ a: Adjustments, texture: Tex, whole: (Tex) throws -> Tex) throws -> Recipe {
        let m = ColorMath.whiteBalance(temperature: a.temperature, tint: a.tint) * ColorMath.M3(diagonal: .init(repeating: pow(2, a.exposure)))
        func row(_ i: Int) -> SIMD4<Float> { SIMD4(Float(m.columns.0[i]), Float(m.columns.1[i]), Float(m.columns.2[i]), 0) }
        let light: Light = (row(0), row(1), row(2))
        var r = Recipe(params: DevelopParams(light: light), changes: a.temperature != 0 || a.tint != 0 || a.exposure != 0)

        if a.highlights != 0 || a.shadows != 0 || a.clarity != 0 || a.texture != 0 || a.dehaze != 0 {
            func map(_ src: Tex, sigma: Double, eps: SIMD4<Float>, _ f: MTLPixelFormat) throws -> Tex {
                let turned = try whole(src)
                let plane = try pass.make("guidePlane", turned.width, turned.height, [turned], light, format: f)
                let mean = try blur(pass, plane, sigma)
                let spread = try blur(pass, pass.make("squaredDifference", plane.width, plane.height, [plane, mean], SIMD4<Float>(), format: f), sigma)
                return try blur(pass, pass.make("guideFit", plane.width, plane.height, [mean, spread], eps, format: f), sigma * 0.6)
            }
            r.wide = try map(photo.mini, sigma: Double(photo.mini.longSide) * 0.02, eps: SIMD4(0.0075, 0.0016, 0, 0), .rgba32Float)
            if a.texture != 0 { r.fine = try map(texture, sigma: max(1, Double(texture.longSide) * 0.0014), eps: SIMD4(0.0012, 0.0012, 0, 0), .rgba16Float) }
            r.params.tone = SIMD4(Float(a.highlights / 100), Float(a.shadows / 100), Float(a.clarity / 100), Float(a.texture / 100))
            r.params.curve.w = Float(a.dehaze / 100)
            r.params.use.x = 1
        }
        let white = m * ColorMath.V3.one
        if let t = ToneTable(a, peak: max(1, photo.peak * max(pow(2, a.exposure), white.x, white.y, white.z))) {
            r.table = try buffer(t.packed)
            r.params.curve.x = Float(ToneTable.count); r.params.curve.y = Float(t.top); r.params.curve.z = t.hasChannels ? 1 : 0
            r.params.use.y = 1
        }
        if a.vibrance != 0 || a.saturation != 0 || a.skinTone != 0 || a.mono != nil || !a.mixer.isIdentity || !a.grading.isIdentity {
            func wheel(_ w: GradeWheel) -> SIMD4<Float> {
                let c = w.amount / 100 * 0.075, h = w.hue * .pi / 180
                return SIMD4(Float(c * cos(h)), Float(c * sin(h)), Float(w.luminance / 100 * 0.14), 0)
            }
            r.hues = try buffer((0...360).map { d in
                var v = a.mixer.values(atHue: Double(d))
                v.0 += a.skinTone / 100 * 0.42 * exp(-pow((Double(d) - 50) / 22, 2))
                v.2 += a.mono?.light(Double(d)) ?? 0
                return SIMD4(Float(v.0), Float(v.1), Float(v.2), 0)
            })
            r.params.color = SIMD4(Float(a.vibrance / 100), a.mono != nil ? -1 : Float(a.saturation / 100), Float(a.grading.balance / 100), a.mixer.isIdentity && a.skinTone == 0 && (a.mono ?? .none) == .none ? 0 : 1)
            r.params.shadow = wheel(a.grading.shadows); r.params.mid = wheel(a.grading.midtones); r.params.high = wheel(a.grading.highlights)
            r.params.use.z = 1
        }
        if let look = a.look, look.strength > 0, !look.id.hasPrefix("lr-"), let l = try lut(look.id) {
            r.cube = l.cube
            r.params.lut = SIMD4(Float(l.size), Float(look.strength / 100), l.space.code, 0)
            r.params.use.w = 1
        }
        r.changes = r.changes || r.params.use != .zero
        return r
    }
    /// Edge-aware brightness and haze maps for a Lightroom preset.
    func lightroomMap(_ pass: Pass, _ t: Tex) throws -> Tex {
        let f = MTLPixelFormat.rgba32Float, sigma = Double(t.longSide) * 0.02
        let plane = try pass.make("lrPlane", t.width, t.height, [t], SIMD4<Float>(), format: f), mean = try blur(pass, plane, sigma)
        let spread = try blur(pass, pass.make("squaredDifference", t.width, t.height, [plane, mean], SIMD4<Float>(), format: f), sigma)
        return try blur(pass, pass.make("guideFit", t.width, t.height, [mean, spread], SIMD4<Float>(0.0075, 0.0016, 0, 0), format: f), sigma * 0.6)
    }
    /// `only` leaves out colours beyond sRGB, for comparing with Lightroom's sRGB previews.
    func lightroom(_ pass: Pass, _ t: Tex, _ preset: LightroomPreset, strength: Double, map: Tex, at origin: CGPoint, of whole: CGSize, wide: Bool = false, only: Bool = false) throws -> Tex {
        var t = t
        if let table = preset.table {
            lock.lock(); let ready = lutCache[preset.id]; lock.unlock()
            let l: (cube: MTLBuffer, size: Int, space: LUTSpace)
            if let ready { l = ready } else {
                let made = table.lut()
                l = (try buffer((0..<(made.size * made.size * made.size)).map { SIMD4(made.data[$0 * 3], made.data[$0 * 3 + 1], made.data[$0 * 3 + 2], 0) }), made.size, .wide)
                lock.lock(); lutCache[preset.id] = l; lock.unlock()
            }
            let cube = l.cube
            var p = DevelopParams(light: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0)))
            p.use.w = 1; p.lut = SIMD4(Float(l.size), Float(strength), 0, 0)
            t = try pass.make("develop", t.width, t.height, [t, t, t], p, buffers: [nothing, nothing, cube])
        }
        var (p, values) = LightroomStage.prepare(preset, strength: strength, wide: wide)
        p.place = SIMD4(Float(origin.x), Float(origin.y), Float(whole.width), Float(whole.height)); p.flags.y = only ? 1 : 0
        return try pass.make("lightroomPreset", t.width, t.height, [t, map], p, buffers: [buffer(values)])
    }

    /// A Lightroom preset as a plain colour table for other apps. Leaves out what a table can't hold:
    /// anything that depends on the surroundings of a pixel, grain, vignette and sharpening.
    public func cube(from preset: LightroomPreset, size n: Int = 33) throws -> LUT3D {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: n, height: n * n, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        let e = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        e.usage = .shaderRead; e.storageMode = .shared
        guard let grid = gpu.device.makeTexture(descriptor: d), let flat = gpu.device.makeTexture(descriptor: e) else { throw LUTError("There isn't enough free memory.") }
        var v: [SIMD4<Float>] = []
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = ColorMath.srgbToWork * ColorMath.decode(SIMD3(Double(r), Double(g), Double(b)) / Double(n - 1))
            v.append(SIMD4(Float(c.x), Float(c.y), Float(c.z), 1))
        } } }
        grid.replace(region: MTLRegionMake2D(0, 0, n, n * n), mipmapLevel: 0, withBytes: v, bytesPerRow: n * 16)
        flat.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [SIMD4<Float>(1, 0, 1, 0)], bytesPerRow: 16)
        let pass = try Pass(gpu), t = try lightroom(pass, Tex(shared: grid), preset, strength: 1, map: Tex(shared: flat), at: .zero, of: CGSize(width: n, height: n * n))
        let o = try floats(pass, t)
        var data: [Float] = []
        for i in stride(from: 0, to: o.count, by: 4) {
            let c = simd_clamp(ColorMath.encode(ColorMath.workToSRGB * SIMD3(Double(o[i]), Double(o[i + 1]), Double(o[i + 2]))), .zero, .one)
            data += [Float(c.x), Float(c.y), Float(c.z)]
        }
        return LUT3D(size: n, data: data)
    }

    private func apply(_ pass: Pass, _ r: Recipe, to t: Tex, at origin: CGPoint, of whole: CGSize) throws -> Tex {
        guard r.changes else { return t }
        var p = r.params
        p.place = SIMD4(Float(origin.x), Float(origin.y), Float(whole.width), Float(whole.height))
        return try pass.make("develop", t.width, t.height, [t, r.wide ?? t, r.fine ?? t], p, buffers: [r.table ?? nothing, r.hues ?? nothing, r.cube ?? nothing])
    }

    /// Applies every adjustment except text.
    /// - base: any size of the same photo. Radii and grain follow it, so all sizes look alike.
    /// - region: the part that is needed, in pixels of the cropped picture. A small margin is added.
    /// Also returns a tiny version of the whole picture, for measuring colours.
    /// - overlay: a mask to show in red instead of applying it.
    /// - wait: whether to stop for masks that haven't been worked out yet. The screen doesn't; it draws again later.
    /// - until: stops early, for healing in the picture as it is by then.
    func render(_ pass: Pass, _ photo: Photo, _ own: Adjustments, base: Tex, region: CGRect? = nil, overlay: UUID? = nil, wait: Bool = true, until: Stage = .finished) throws -> (picture: Picture, small: Tex) {
        let preset = own.look.flatMap { $0.id.hasPrefix("lr-") && $0.strength > 0 ? presetProvider($0.id) : nil }, strength = (own.look?.strength ?? 0) / 100
        let a = preset?.merged(into: own, strength: strength, photo: photo) ?? own
        let scale = Double(base.width) / Double(photo.size.width)             // pixels here per pixel in the full photo
        let whole_ = Engine.turnedSize(base.size, a.geometry), crop = Engine.cropRect(base.size, a.geometry)
        let frame = CGRect(origin: .zero, size: crop.size)
        // On the tiny copy a face is a few pixels wide, so there is nothing to smooth.
        let skin = a.retouch.smoothsFaces && !photo.isMini(base) ? photo.faceSkin(wait: wait, engine: self).skin : nil
        let faces = !photo.isMini(base), spots = a.retouch.spots + (a.retouch.pimples && faces ? photo.pimples(wait: wait, engine: self).spots : [])
        let margin = max(32, Engine.retouchMargin(a.retouch, spots: spots, skin: skin, long: Double(base.longSide)), Engine.blurMargin(a.masks.filter(\.changesPicture), long: Double(base.longSide)), Engine.lensMargin(a.lens, long: Double(base.longSide)))
        let r = region.map { $0.insetBy(dx: -margin, dy: -margin).integral.intersection(frame) } ?? frame
        let area = r.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : r

        let job = MaskJob(masks: a.masks.filter { $0.changesPicture }, overlay: nil, wait: wait)
        let tinyWhole = Engine.turnedSize(photo.mini.size, a.geometry), copy = base
        var toneMap: Tex?
        func masked(_ t: Tex, guide: Tex, _ job: MaskJob, base: CGSize, at: CGRect, lens: Bool = false, kept: Bool = false, _ keep: (Tex) -> Void = { _ in }) throws -> Tex {
            var t = t
            if let s = a.sky, job.overlay == nil, !kept { t = try laySky(pass, t, guide: guide, s, photo: photo, map: Engine.sourceMap(base, a.geometry).from(at.minX, at.minY), base: base, wait: wait) }
            if lens, !kept, let l = a.lens {
                t = try layLens(pass, t, guide: guide, l, photo: photo, map: Engine.sourceMap(base, a.geometry).from(at.minX, at.minY), whole: copy, cleaned: a.noiseLuminance / 100, at: at.origin, wait: wait)
                keep(t)
            }
            guard !job.masks.isEmpty else { return t }
            if toneMap == nil { toneMap = try self.toneMap(pass, place(pass, photo.mini, a.geometry, CGRect(origin: .zero, size: tinyWhole))) }
            let map = Engine.sourceMap(base, a.geometry).from(at.minX, at.minY)
            return try applyMasks(pass, t, guide: guide, job, photo: photo, map: map, base: base, tone: toneMap!, at: at.origin, of: Engine.turnedSize(base, a.geometry))
        }
        /// A whole picture of any size, turned and with its masks, for the maps that other steps need.
        func whole(_ src: Tex) throws -> Tex {
            let r = CGRect(origin: .zero, size: Engine.turnedSize(src.size, a.geometry)), t = try place(pass, src, a.geometry, r)
            return try masked(t, guide: t, job, base: src.size, at: r)
        }

        let at = area.offsetBy(dx: crop.minX, dy: crop.minY)
        var t = try place(pass, base, a.geometry, at)
        let guide = t
        // The lens takes longer than everything else together. On screen its picture is kept, for as long as nothing changes that comes before it.
        let key = !wait && a.lens != nil && !photo.isMini(base) ? LensKey(a, photo, base: base, at: at, spots: spots.count, skin: skin != nil, engine: self) : nil
        let kept = key.flatMap { photo.lensPicture($0) }
        if let kept { t = kept } else {
            // Noise goes first, before anything makes it stronger. On the tiny copy there is none left.
            let strength4 = SIMD4<Float>(Float(a.noiseLuminance / 100), Float(a.noiseColor / 100), 0, 0)
            let noise = a.reducesNoise && !photo.isMini(base) ? photo.noise(for: base.size, wait: false, engine: self) : nil
            if let noise { t = try pass.make("cleanMix", t.width, t.height, [t, place(pass, noise, a.geometry, at)], strength4) }
            // The tiny copy shows what has been removed too, but nobody waits for it there.
            if !a.retouch.removals.isEmpty {
                t = try lay(pass, t, a.retouch.removals.compactMap { photo.patch(for: $0, among: a.retouch.removals, wait: wait && !photo.isMini(base), engine: self) }, map: Engine.sourceMap(base.size, a.geometry).from(at.minX, at.minY), base: base.size, photo: photo.size, clean: noise == nil ? .zero : strength4)
            }
            if wait, a.retouch.brightensFaces, faces { _ = photo.faceDetails(wait: true, engine: self); if a.retouch.circles > 0 { _ = photo.underEyes(wait: true, engine: self) } }
            if !a.retouch.isEmpty {
                t = try retouch(pass, t, a.retouch, spots: spots, skin: skin, photo: photo, map: Engine.sourceMap(base.size, a.geometry).from(at.minX, at.minY), base: base.size)
            }
            // A simpler filter for as long as the noise isn't known, and for small pictures.
            if noise == nil, a.reducesNoise {
                let soften = min(1, 0.35 + 0.65 * scale)
                let lab = try pass.make("labPlane", t.width, t.height, [t], SIMD4<Float>())
                t = try pass.make("denoise", t.width, t.height, [lab], SIMD4<Float>(Float(a.noiseLuminance / 100 * soften), Float(a.noiseColor / 100 * soften), Float(max(1, scale * 1.2)), 0))
            }
            if a.defringe > 0 { t = try pass.make("defringe", t.width, t.height, [t], SIMD4<Float>(Float(a.defringe / 100), Float(max(1, scale * 2.4)), 0, 0)) }
        }
        if until == .cleaned { return (Picture(tex: t, region: area, size: frame.size), t) }
        t = try masked(t, guide: guide, job, base: base.size, at: at, lens: !photo.isMini(base), kept: kept != nil) { if let key { photo.keep(lens: $0, key) } }
        if until == .composed { return (Picture(tex: t, region: area, size: frame.size), t) }
        // Things that were painted over are healed once more in the finished scene: a new sky or a lens may bring them back, or only show them.
        if !photo.isMini(base), a.changesScene, !a.retouch.removals.isEmpty {
            t = try lay(pass, t, a.retouch.removals.compactMap { photo.over(for: $0, a, wait: wait, engine: self) }, map: Engine.sourceMap(base.size, a.geometry).from(at.minX, at.minY), base: base.size, photo: photo.size)
        }
        let recipe = try prepare(pass, photo, a, texture: base.width < photo.screen.width ? base : photo.screen, whole: whole)
        t = try apply(pass, recipe, to: t, at: at.origin, of: whole_)

        let tinyCrop = Engine.cropRect(photo.mini.size, a.geometry), tinyPlain = try place(pass, photo.mini, a.geometry, tinyCrop)
        var small = try apply(pass, recipe, to: masked(tinyPlain, guide: tinyPlain, job, base: photo.mini.size, at: tinyCrop), at: tinyCrop.origin, of: tinyWhole)
        if let p = preset?.forPhoto(photo) {
            // The maps come from the uncropped picture, so cropping doesn't change how the preset looks.
            let map = try lightroomMap(pass, apply(pass, recipe, to: whole(photo.mini), at: .zero, of: tinyWhole))
            t = try lightroom(pass, t, p, strength: strength, map: map, at: at.origin, of: whole_)
            small = try lightroom(pass, small, p, strength: strength, map: map, at: tinyCrop.origin, of: tinyWhole)
        }
        if a.sharpenAmount > 0 {
            t = try sharpen(pass, t, radius: a.sharpenRadius * scale, amount: a.sharpenAmount / 100 * 1.5 * min(1, scale * 1.4), masking: a.sharpenMasking / 100)
        }
        if a.glow > 0 || a.vignette != 0 || a.grain > 0 {
            var tight = small, broad = small
            if a.glow > 0 {
                let bright = try pass.make("brightParts", small.width, small.height, [small], SIMD4<Float>()), long = Double(photo.mini.longSide)
                tight = try blur(pass, bright, long * 0.008); broad = try blur(pass, bright, long * 0.035)
            }
            // Grain size is tied to the picture, not to pixels, so a print looks like the screen.
            let cell = Double(max(whole_.width, whole_.height)) / 3600 * (0.7 + a.grainSize / 100 * 2.6)
            let p = (SIMD4<Float>(Float(area.minX), Float(area.minY), Float(frame.width), Float(frame.height)),
                     SIMD4<Float>(Float(a.vignette / 100), Float(a.vignetteMidpoint / 100), Float(a.vignetteFeather / 100), Float(a.glow / 100 * 0.75)),
                     SIMD4<Float>(Float(a.grain / 100), Float(cell), 0, 0))
            t = try pass.make("effects", t.width, t.height, [t, tight, broad], p)
        }
        if let overlay, let m = own.masks.first(where: { $0.id == overlay }) { t = try masked(t, guide: guide, MaskJob(masks: [m], overlay: overlay, wait: wait), base: base.size, at: at) }
        return (Picture(tex: t, region: area, size: frame.size), small)
    }

    func sharpen(_ pass: Pass, _ t: Tex, radius: Double, amount: Double, masking: Double) throws -> Tex {
        guard amount > 0.001 else { return t }
        let plane = try pass.make("lightness", t.width, t.height, [t], SIMD4<Float>(), format: .r16Float)
        let soft = try blur(pass, plane, max(0.3, radius))
        let activity = try blur(pass, pass.make("absoluteDifference", t.width, t.height, [plane, soft], SIMD4<Float>(), format: .r16Float), max(1, radius * 2))
        return try pass.make("sharpen", t.width, t.height, [t, soft, activity], SIMD4<Float>(Float(amount), Float(masking), 0, 0))
    }

    /// Measures how far the picture's strongest colours lie outside `space`; a few stray pixels don't count. The result is used by later steps on the GPU.
    func reach(_ pass: Pass, _ small: Tex, _ space: OutputSpace) throws -> MTLBuffer {
        let b = try buffer([SIMD4<Float>](repeating: .zero, count: 17))
        try pass.run("gamutReach", [small.texture], SIMD4<Float>(space.code, 0, 0, 0), buffers: [b], over: (small.width, small.height))
        try pass.run("gamutLimit", [], SIMD4<Float>(Float(small.width * small.height), 0, 0, 0), buffers: [b], over: (1, 1))
        return b
    }
    func output(_ pass: Pass, _ t: Tex, reach: MTLBuffer, space: OutputSpace, format: MTLPixelFormat, dither: Bool, flatten: Bool) throws -> Tex {
        try pass.make("output", t.width, t.height, [t], SIMD4<Float>(space.code, dither ? 1 : 0, flatten ? 1 : 0, 0), buffers: [reach], format: format)
    }

    // MARK: Screen

    /// Colours the skin that is smoothed.
    private func showSkin(_ pass: Pass, _ picture: Picture, _ photo: Photo, _ a: Adjustments, base: Tex) throws -> Picture {
        guard a.retouch.hasSkin else { return picture }
        let crop = Engine.cropRect(base.size, a.geometry), at = picture.region.offsetBy(dx: crop.minX, dy: crop.minY)
        let map = Engine.sourceMap(base.size, a.geometry).from(at.minX, at.minY)
        // The area follows the colours of the untouched photo.
        let plain = try place(pass, base, a.geometry, at), skin = a.retouch.faces ? photo.faceSkin(wait: false, engine: self).skin : nil
        let (areas, p, list) = try skinArea(a.retouch, skin, .everything, photo: photo, map: map, base: base.size)
        var out = picture
        out.tex = try pass.make("showMask", plain.width, plain.height, [picture.tex, areas.paint ?? plain, areas.faces ?? plain, plain], p, buffers: [list])
        return out
    }

    /// Draws the photo on the canvas. `rect` is the picture's place in device pixels.
    /// - before: shows this version left of a line, in device pixels, for comparing.
    public func present(_ photo: Photo, _ a: Adjustments, base: Tex, rect: CGRect, on canvas: MTLTexture, space: OutputSpace, clipping: Bool, grey: Float, showMask: Bool = false, overlay: UUID? = nil, before: (Adjustments, CGFloat)? = nil) throws -> Pass {
        let pass = try Pass(gpu)
        let level = Engine.croppedSize(base.size, a.geometry)
        let kx = level.width / rect.width, ky = level.height / rect.height
        let seen = rect.intersection(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        let part = seen.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1)
            : CGRect(x: (seen.minX - rect.minX) * kx, y: (seen.minY - rect.minY) * ky, width: seen.width * kx, height: seen.height * ky)
        var (picture, small) = try render(pass, photo, a, base: base, region: part, overlay: overlay, wait: false)
        if showMask { picture = try showSkin(pass, picture, photo, a, base: base) }
        picture = try TextRenderer.shared.draw(pass, a.texts, over: picture)
        let r = try reach(pass, small, space)
        let p = (SIMD4<Float>(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
                 SIMD4<Float>(Float(kx), Float(ky), Float(-rect.minX * kx - picture.region.minX), Float(-rect.minY * ky - picture.region.minY)),
                 SIMD4<Float>(space.code, clipping ? 1 : 0, grey, 0))
        try pass.run("present", [picture.tex.texture, canvas], p, buffers: [r], over: (canvas.width, canvas.height))
        // Left of the line: the photo without the edits, in exactly the same place.
        if let (plain, x) = before, x > rect.minX, x >= 1 {
            let (old, tiny) = try render(pass, photo, plain, base: base, region: part, wait: false)
            let q = (p.0, SIMD4<Float>(Float(kx), Float(ky), Float(-rect.minX * kx - old.region.minX), Float(-rect.minY * ky - old.region.minY)), p.2)
            try pass.run("present", [old.tex.texture, canvas], q, buffers: [reach(pass, tiny, space)], over: (min(Int(x), canvas.width), canvas.height))
        }
        pass.endEncoding()
        return pass
    }

    // MARK: Reading back

    /// Linear working values of a texture. For checks and measuring.
    func floats(_ pass: Pass, _ t: Tex, region: CGRect? = nil) throws -> [Float] {
        let wide = try place(pass, t, Geometry(), region ?? CGRect(origin: .zero, size: t.size), format: .rgba32Float)
        let (b, _) = try pass.readable(wide.texture, bytesPerPixel: 16)
        try pass.finish()
        return Array(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: Float.self), count: wide.width * wide.height * 4))
    }

    /// A small finished version as 8-bit RGBA, for thumbnails, the histogram and the Auto button.
    public func pixels(_ photo: Photo, _ a: Adjustments, longSide: CGFloat, space: OutputSpace, text: Bool, overlay: UUID? = nil, showMask: Bool = false) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let tiny = Engine.croppedSize(photo.mini.size, a.geometry)
        let base = max(tiny.width, tiny.height) >= longSide ? photo.mini : photo.screen
        photo.prepare(a, faces: !photo.isMini(base), engine: self)
        let pass = try Pass(gpu)
        var (picture, small) = try render(pass, photo, a, base: base, overlay: overlay)
        if showMask { picture = try showSkin(pass, picture, photo, a, base: base) }
        let to = Photo.scaled(picture.size, min(1, longSide / max(picture.size.width, picture.size.height)))
        picture = Picture(tex: try resize(pass, picture.tex, to: to), region: CGRect(origin: .zero, size: to), size: to)
        if text { picture = try TextRenderer.shared.draw(pass, a.texts, over: picture) }
        let out = try output(pass, picture.tex, reach: reach(pass, small, space), space: space, format: .rgba8Unorm, dither: false, flatten: true)
        let (b, _) = try pass.readable(out.texture, bytesPerPixel: 4)
        try pass.finish()
        return (Array(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: UInt8.self), count: out.width * out.height * 4)), out.width, out.height)
    }
    public func thumbnail(_ photo: Photo, _ a: Adjustments, longSide: CGFloat, text: Bool, overlay: UUID? = nil, showMask: Bool = false) -> CGImage? {
        guard let (p, w, h) = try? pixels(photo, a, longSide: longSide, space: .displayP3, text: text, overlay: overlay, showMask: showMask), let d = CGDataProvider(data: Data(p) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: OutputSpace.displayP3.cgColorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Average linear colour around a point (fractions of the cropped photo, top-left origin) before white balance.
    public func sampleForWhiteBalance(_ photo: Photo, _ a: Adjustments, x: Double, y: Double) -> SIMD3<Double> {
        let crop = Engine.cropRect(photo.screen.size, a.geometry), side = max(3, (crop.width / 200).rounded())
        let spot = CGRect(x: (crop.minX + x * crop.width - side / 2).rounded(), y: (crop.minY + y * crop.height - side / 2).rounded(), width: side, height: side).intersection(crop)
        guard !spot.isEmpty, let pass = try? Pass(gpu), let t = try? place(pass, photo.screen, a.geometry, spot), let v = try? floats(pass, t) else { return .one }
        var sum = SIMD3<Double>()
        for i in stride(from: 0, to: v.count, by: 4) { sum += SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) }
        return sum / Double(v.count / 4)
    }

    /// Sensible starting values for exposure, contrast, whites, blacks, highlights and shadows.
    public func auto(_ photo: Photo, _ a: Adjustments) -> Adjustments {
        var plain = Adjustments(); plain.geometry = a.geometry
        guard let (px, w, h) = try? pixels(photo, plain, longSide: 320, space: .srgb, text: false) else { return a }
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<(w * h) {
            let y = 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
            hist[min(255, Int(y))] += 1
        }
        func percentile(_ p: Double) -> Double {
            var left = p * Double(w * h)
            for (i, n) in hist.enumerated() { left -= Double(n); if left <= 0 { return Double(i) / 255 } }
            return 1
        }
        let lo = percentile(0.005), mid = percentile(0.5), hi = percentile(0.995), upper = percentile(0.9), lower = percentile(0.1)
        var r = a
        // Move only part of the way to a middle grey: dark scenes should stay dark.
        let want = 0.46
        r.exposure = (min(max(log2(ColorMath.decode(want) / max(ColorMath.decode(mid), 0.004)) * 0.38, -1), 1.2) * 20).rounded() / 20
        r.highlights = -(min(max((upper - 0.72) * 170, 0), 55)).rounded()
        r.shadows = min(max((0.20 - lower) * 190, 0), 40).rounded()
        r.whites = min(max((0.97 - hi) * 90, -10), 35).rounded()
        r.blacks = -min(max(lo * 230, 0), 35).rounded()
        r.contrast = min(max((0.62 - (upper - lower)) * 45, 0), 18).rounded()
        r.vibrance = 12
        return r
    }
}

/// The global tone curve, worked out on the CPU at 4096 steps.
struct ToneTable {
    static let count = 4096
    let top: Double             // display value of the last entry
    let master: [Double]
    let channels: [(Double, Double, Double)]
    let hasChannels: Bool

    init?(_ a: Adjustments, peak: Double) {
        let c = a.curve
        hasChannels = c.red != ToneCurves.straight || c.green != ToneCurves.straight || c.blue != ToneCurves.straight
        guard peak > 1.0001 || a.contrast != 0 || a.whites != 0 || a.blacks != 0 || a.fade != 0 || !c.isIdentity else { return nil }
        let encodedPeak = ColorMath.encode(peak)
        let top = encodedPeak
        self.top = top
        let user = MonotoneCurve(c.master), r = MonotoneCurve(c.red), g = MonotoneCurve(c.green), b = MonotoneCurve(c.blue)
        let k = a.contrast / 100, w = a.whites / 100, bl = a.blacks / 100
        let n = Double(ToneTable.count - 1)
        func smooth(_ x: Double) -> Double { let t = min(max((x - 0.25) / 0.75, 0), 1); return t * t * (3 - 2 * t) }
        let lifted = encodedPeak * (1 + 0.16 * w)
        // Part of a Whites boost is allowed to clip, as photographers expect; the rest rolls off.
        let p = Swift.max(1, w > 0 ? encodedPeak + (lifted - encodedPeak) * 0.55 : encodedPeak)
        master = (0...(ToneTable.count - 1)).map { i in
            var x = Double(i) / n * top
            x *= 1 + 0.16 * w * smooth(x)
            // Highlight roll-off: leaves everything below the knee alone, eases the rest into white.
            let knee = 0.62
            if p > 1.0001 && x > knee {
                let t = min((x - knee) / (p - knee), 1)
                x = knee + (1 - knee) * (1 - pow(1 - t, (p - knee) / (1 - knee)))
            }
            x += bl * 0.10 * exp(-pow(x / 0.16, 2)) * (bl > 0 ? x / (x + 0.015) : 1)
            x = min(max(x, 0), 1)
            x += k * 1.75 * x * (1 - x) * (x - 0.46)
            let y = user(min(max(x, 0), 1)), f = a.fade / 100
            return y + f * (0.17 * pow(1 - y, 3) - 0.035 * y * y * y)
        }
        channels = (0...(ToneTable.count - 1)).map { i in
            let x = Double(i) / n
            return (r(x), g(x), b(x))
        }
    }

    /// x = overall curve, yzw = red, green, blue curves.
    var packed: [SIMD4<Float>] {
        (0..<ToneTable.count).map { SIMD4(Float(master[$0]), Float(channels[$0].0), Float(channels[$0].1), Float(channels[$0].2)) }
    }
}
