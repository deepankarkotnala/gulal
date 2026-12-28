import Foundation
import Metal
import simd

extension Photo {
    /// The edge map for an automatic area. With `wait` off it only answers if the work is already done.
    func maskTexture(_ kind: Mask.Kind, faces: Set<Int>?, wait: Bool, engine: Engine) -> (texture: Tex?, ready: Bool) {
        guard kind != .brush, !kind.isGradient else { return (nil, true) }
        let key = "\(kind.rawValue)-\(kind == .face ? faces.map { $0.sorted().map(String.init).joined(separator: ",") } ?? "all" : "")"
        maskLock.lock()
        if let t = masksReady[key] { maskLock.unlock(); return (t, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        let s = scene(engine: engine), t = s?.texture(kind, faces: faces), ratio = s?.ratio(kind)
        maskLock.lock(); masksReady[key] = .some(t); maskRatios[kind] = ratio; maskLock.unlock()
        return (t, true)
    }
    /// What is needed for laying in another sky. With `wait` off it only answers if the work is already done.
    func skyShape(wait: Bool, engine: Engine) -> (shape: SkyShape?, ready: Bool) {
        maskLock.lock()
        if let s = _skyInfo { maskLock.unlock(); return (s, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        let s = scene(engine: engine)?.sky
        maskLock.lock(); _skyInfo = .some(s); maskLock.unlock()
        return (s, true)
    }
    /// Whether there is a sky that can be exchanged.
    public func hasSky(engine: Engine = .shared) -> Bool { maskTexture(.sky, faces: nil, wait: true, engine: engine).texture != nil }
    func ratio(of k: Mask.Kind) -> Float { maskLock.lock(); defer { maskLock.unlock() }; return maskRatios[k] ?? 1 }
    /// What the photo shows. The first call takes a moment.
    public func scene(engine: Engine = .shared) -> SceneAnalysis? {
        sceneLock.lock(); defer { sceneLock.unlock() }
        if let s = _scene { return s }
        _scene = try? SceneAnalysis(self, engine: engine)
        return _scene
    }
    /// Auto: starting values for a mask that suit this photo.
    public func suggestion(for m: Mask) -> Mask { scene()?.suggestion(for: m, in: self) ?? m }
    /// Does the slow work for these masks, so that drawing them is instant afterwards.
    /// - noise: also finds the noise of the whole photo, which takes a second or two.
    public func prepare(_ a: Adjustments, faces: Bool = true, noise: Bool = false, engine: Engine = .shared) {
        for m in a.masks { _ = maskTexture(m.kind, faces: m.faces, wait: true, engine: engine) }
        if let s = a.sky { _ = maskTexture(.sky, faces: nil, wait: true, engine: engine); _ = skyShape(wait: true, engine: engine); _ = engine.sky(s.id, wait: true) }
        if faces, let l = a.lens { _ = lensMap(l, wait: true, engine: engine) }
        if faces, a.retouch.faces { _ = faceSkin(wait: true, engine: engine) }
        if faces, a.retouch.brightensFaces { _ = faceDetails(wait: true, engine: engine) }
        if faces, a.retouch.circles > 0 { _ = underEyes(wait: true, engine: engine) }
        if faces, a.retouch.pimples { _ = pimples(wait: true, engine: engine) }
        if faces { for r in a.retouch.removals { let p = patch(for: r, among: a.retouch.removals, wait: true, engine: engine); if noise, a.reducesNoise { p?.findNoise(engine) } } }
        if faces { settle(a, engine: engine) }
        if noise, a.reducesNoise { _ = self.noise(for: size, wait: true, engine: engine) }
    }
    /// Eyes and mouths, for making them clearer.
    func faceDetails(wait: Bool, engine: Engine) -> (area: Tex?, ready: Bool) {
        maskLock.lock()
        if let d = _faceDetails { maskLock.unlock(); return (d, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        let d = scene(engine: engine)?.faceDetails()
        maskLock.lock(); _faceDetails = .some(d); maskLock.unlock()
        return (d, true)
    }
    private func patchesReady(_ r: Retouch) -> Bool {
        r.removals.allSatisfy { q in maskLock.lock(); defer { maskLock.unlock() }; return patches[q.id]?.strokes == q.strokes || patchFailed.contains(q.id) }
    }
    /// Whether everything that was painted over is gone already.
    public func hasRemoved(_ r: Retouch) -> Bool { patchesReady(r) }
    public func hasRemoved(_ q: Retouch.Removal) -> Bool { maskLock.lock(); defer { maskLock.unlock() }; return patches[q.id]?.strokes == q.strokes }
    /// Whether this place is healed in everything that is shown.
    public func isHealed(_ q: Retouch.Removal, _ a: Adjustments) -> Bool {
        guard hasRemoved(q) else { return false }
        guard a.changesScene else { return true }
        let key = SceneKey(a)
        maskLock.lock(); defer { maskLock.unlock() }
        return overs[q.id].map { $0.key == key && $0.strokes == q.strokes } ?? false
    }
    /// Does what every healing needs once: the photo at full size, and where people are.
    public func readyToHeal(engine: Engine = .shared) { _ = try? full(engine: engine); scene(engine: engine)?.readyForPeople() }
    /// Painted areas that couldn't be filled, because too little is left around them.
    public func failed(_ r: Retouch) -> [UUID] { maskLock.lock(); defer { maskLock.unlock() }; return r.removals.map(\.id).filter(patchFailed.contains) }
    public func isPrepared(_ a: Adjustments, engine: Engine = .shared) -> Bool {
        a.masks.allSatisfy { maskTexture($0.kind, faces: $0.faces, wait: false, engine: engine).ready } && (a.sky.map { s in maskTexture(.sky, faces: nil, wait: false, engine: engine).ready && skyShape(wait: false, engine: engine).ready && (engine.sky(s.id, wait: false) != nil || engine.skyMissing(s.id)) } ?? true) && (a.lens.map { lensMap($0, wait: false, engine: engine).ready } ?? true) && (!a.retouch.faces || faceSkin(wait: false, engine: engine).ready) && (!a.retouch.brightensFaces || faceDetails(wait: false, engine: engine).ready) && (a.retouch.circles == 0 || underEyes(wait: false, engine: engine).ready) && (!a.retouch.pimples || pimples(wait: false, engine: engine).ready) && patchesReady(a.retouch) && (!a.reducesNoise || knowsNoise)
    }
    /// The skin of every face, for smoothing. With `wait` off it only answers if the work is already done.
    func faceSkin(wait: Bool, engine: Engine) -> (skin: FaceSkin?, ready: Bool) {
        maskLock.lock()
        if let s = _faceSkin { maskLock.unlock(); return (s, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        let s = scene(engine: engine)?.faceSkin()
        maskLock.lock(); _faceSkin = .some(s); maskLock.unlock()
        return (s, true)
    }
    /// How many faces have skin to smooth.
    public func facesToSmooth(engine: Engine = .shared) -> Int { faceSkin(wait: true, engine: engine).skin?.faces.count ?? 0 }
    /// False when the photo has nothing of this kind, for example no sky.
    public func finds(_ m: Mask, engine: Engine = .shared) -> Bool { m.kind == .brush || m.kind.isGradient || maskTexture(m.kind, faces: m.faces, wait: true, engine: engine).texture != nil }
}

extension Engine {
    struct MaskJob { var masks: [Mask]; var overlay: UUID?; var wait: Bool }

    private struct MaskParams {
        var map = PhotoMap.identity.packed, size = SIMD4<Float>()        // 1 / width, 1 / height of the photo; its shape
        var r = SIMD4<Float>(), g = SIMD4<Float>(), b = SIMD4<Float>()
        var tone = SIMD4<Float>()        // highlights, shadows, clarity, dehaze
        var more = SIMD4<Float>()        // contrast, saturation, amount, gain
        var flags = SIMD4<Float>()       // automatic, inverted, painted, overlay
        var place = SIMD4<Float>()
        var peak = SIMD4<Float>()
        var shape = SIMD4<Float>(), spread = SIMD4<Float>()              // of a gradient, see `Mask.shape`
    }

    /// Edge-aware brightness and haze map of a whole, turned picture.
    func toneMap(_ pass: Pass, _ turned: Tex) throws -> Tex {
        let f = MTLPixelFormat.rgba32Float, sigma = Double(turned.longSide) * 0.02, plain = (SIMD4<Float>(1, 0, 0, 0), SIMD4<Float>(0, 1, 0, 0), SIMD4<Float>(0, 0, 1, 0))
        let plane = try pass.make("guidePlane", turned.width, turned.height, [turned], plain, format: f), mean = try retouchBlur(pass, plane, sigma)
        let spread = try retouchBlur(pass, pass.make("squaredDifference", turned.width, turned.height, [plane, mean], SIMD4<Float>(), format: f), sigma)
        return try retouchBlur(pass, pass.make("guideFit", turned.width, turned.height, [mean, spread], SIMD4<Float>(0.0075, 0.0016, 0, 0), format: f), sigma * 0.6)
    }

    /// Applies the masks to a placed piece of the photo.
    /// - guide: the same piece before any edit; the mask edges follow it.
    /// - map: leads from its pixels to the original photo, `base` pixels large.
    func applyMasks(_ pass: Pass, _ t: Tex, guide: Tex, _ job: MaskJob, photo: Photo, map: PhotoMap, base: CGSize, tone: Tex, at origin: CGPoint, of whole: CGSize) throws -> Tex {
        var out = t
        for m in job.masks where (m.changesPicture || m.id == job.overlay) {
            let (found, ready) = photo.maskTexture(m.kind, faces: m.faces, wait: job.wait, engine: self)
            guard ready, found != nil || !m.strokes.isEmpty || m.kind.isGradient else { continue }
            var p = MaskParams()
            let long = max(base.width, base.height)
            p.map = map.packed; p.size = SIMD4(Float(1 / base.width), Float(1 / base.height), Float(base.width / long), Float(base.height / long))
            let light = ColorMath.whiteBalance(temperature: m.temperature, tint: m.tint) * ColorMath.M3(diagonal: .init(repeating: pow(2, m.exposure))), rows = light.transpose
            func row(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
            p.r = row(rows.columns.0); p.g = row(rows.columns.1); p.b = row(rows.columns.2)
            let white = light * ColorMath.V3.one
            p.tone = SIMD4(Float(m.highlights / 100), Float(m.shadows / 100), Float(m.clarity / 100), Float(m.dehaze / 100))
            p.more = SIMD4(Float(m.contrast / 100), Float(m.saturation / 100), Float(m.amount / 100), Float(pow(2, m.exposure)))
            if m.kind.isGradient, m.shape.count >= 4 {
                let s = m.shape.map(Float.init), turn = s.count > 4 ? s[4] : 0
                p.shape = SIMD4(s[0], s[1], s[2], s[3]); p.spread = SIMD4(max(s.count > 5 ? s[5] : 0.5, 0.02), cos(turn), sin(turn), 0)
            }
            p.flags = SIMD4(m.kind == .linear ? 2 : m.kind == .radial ? 3 : found == nil ? 0 : 1, m.inverted != (m.kind == .background) ? 1 : 0, m.strokes.isEmpty ? 0 : 1, m.id == job.overlay ? 1 : 0)
            p.place = SIMD4(Float(origin.x), Float(origin.y), Float(whole.width), Float(whole.height))
            p.peak = SIMD4(Float(photo.peak), Float(photo.peak * max(1, white.x, white.y, white.z)), found == nil ? 1 : photo.ratio(of: m.kind), 0)
            let paint = try m.strokes.isEmpty ? nil : paintMask(m.id).texture(for: m.strokes, photo: photo.url.path, size: photo.size, gpu: gpu)
            if m.blur > 0, m.id != job.overlay { out = try lensBlur(pass, out, [guide, found ?? guide, paint ?? guide], p, strength: m.amount / 100, radius: Engine.blurRadius(m, long), at: origin,
                                                                         rough: long <= Photo.miniLongSide && long < max(photo.size.width, photo.size.height)) }
            guard m.id == job.overlay || m.changesColour else { continue }
            out = try pass.make("maskedAdjust", t.width, t.height, [out, guide, found ?? guide, paint ?? guide, tone], p)
        }
        return out
    }

    static func blurRadius(_ m: Mask, _ long: Double) -> Double { m.blur / 100 * 0.016 * long }
    /// Room to leave around the visible part, so that a blurred background doesn't change at the edges of the view.
    static func blurMargin(_ masks: [Mask], long: Double) -> Double { masks.map { $0.blur > 0 ? blurRadius($0, long) * 1.6 + 12 : 0 }.max() ?? 0 }

    /// Out of focus, as through a wide lens: every point becomes a disc and lights become bright circles. Only the masked area
    /// takes part, so people in front don't leave a glow around themselves.
    private func lensBlur(_ pass: Pass, _ t: Tex, _ mask: [Tex], _ p: MaskParams, strength: Double, radius: Double, at origin: CGPoint, rough: Bool) throws -> Tex {
        guard radius > 0.4 else { return t }
        // Big discs are made on a smaller copy. Its blocks lie at fixed places in the photo, whatever part is on screen.
        let f = max(1, Int(radius / (radius < 30 ? 4.5 : 8))), px = Int(origin.x) % f, py = Int(origin.y) % f, w = (t.width + px + f - 1) / f, h = (t.height + py + f - 1) / f
        // Hair and soft edges need every shade in between, so here the area counts as it is, not by its light.
        var p = p
        p.peak.z = 1
        let cover = try pass.make("maskCoverage", t.width, t.height, mask, p, format: .r16Float), q = SIMD4<Float>(Float(f), Float(px), Float(py), Float(strength))
        let small = try pass.make("lensShrink", w, h, [t, cover], q), r = Float(radius) / Float(f)
        // The tiny copy is only measured, never looked at.
        let many: (Float, Float) = rough ? (26, 9) : (84, 22)
        func disc(_ r: Float) throws -> Tex { try pass.make("lensDisc", w, h, [pass.make("lensDisc", w, h, [small], SIMD4<Float>(r, many.0, 0, 0))], SIMD4<Float>(r * 0.28, many.1, 0, 0)) }
        return try pass.make("lensMix", t.width, t.height, [t, cover, disc(r * 0.45), disc(r)], q)
    }
}

enum MaskKernels {
    static let source = """

    // ==== Masks ===============================================================================

    struct MaskParams { Back map; float4 size, r, g, b, tone, more, flags, place, peak, shape, spread; };

    // Eases values pushed above the photo's own maximum back below it, holding hue.
    static float3 holdBack(float3 c, float limit, float top) {
        float hi = max(c.r, max(c.g, c.b)), lo = max(min(c.r, min(c.g, c.b)), 0.0);
        float P = enc(float3(top)).x, Q = enc(float3(limit)).x;
        const float knee = 0.62;
        if (P <= Q + 1e-4) return c;
        float2 e = enc(float3(hi, lo, 0.0)).xy, n = e;
        for (int i = 0; i < 2; i++) if (e[i] > knee) { float t = min((e[i] - knee) / (P - knee), 1.0); n[i] = knee + (Q - knee) * (1.0 - pow(1.0 - t, (P - knee) / (Q - knee))); }
        n = dec(float3(n, 0.0)).xy;
        return hi - lo > 1e-6 ? n.y + (max(c, 0.0) - lo) * ((n.x - n.y) / (hi - lo)) : float3(n.x);
    }

    // How much of a pixel belongs to the mask. flags.x: 1 = found in the photo, 2 = straight gradient, 3 = round gradient.
    static float covered(Read guide, Read area, Read paint, constant MaskParams &p, uint2 gid) {
        float2 uv = back(p.map, float2(gid) + 0.5) * p.size.xy;
        float m = 0.0;
        if (p.flags.x > 2.5) {
            float2 d = (uv - p.shape.xy) * p.size.zw;
            d = float2(d.x * p.spread.y + d.y * p.spread.z, d.y * p.spread.y - d.x * p.spread.z) / max(p.shape.zw, 1e-3);
            m = 1.0 - smoothstep(1.0 - p.spread.x, 1.0, length(d));
        } else if (p.flags.x > 1.5) {
            float2 a = p.shape.xy * p.size.zw, d = p.shape.zw * p.size.zw - a;
            m = 1.0 - smoothstep(0.0, 1.0, dot(uv * p.size.zw - a, d) / max(dot(d, d), 1e-6));
        } else if (p.flags.x > 0.5) {
            float4 k = mapped(area, uv);
            m = dot(enc(clamp(W2SRGB * guide.read(gid).rgb, 0.0, 1.0)), k.rgb) + k.a;
            m = clamp((m - 0.05) / 0.90, 0.0, 1.0);
            // On the border, count light instead of area: a pixel that is half leaf and half bright sky is mostly sky light.
            m = m / max(m + (1.0 - m) * mix(1.0, p.peak.z, 0.9), 1e-4);
        }
        if (p.flags.y > 0.5) m = 1.0 - m;
        if (p.flags.z > 0.5) { float2 q = mapped(paint, uv).rg; m = max(min(m, q.g), q.r); }
        return m;
    }

    kernel void maskCoverage(Read guide [[texture(0)]], Read area [[texture(1)]], Read paint [[texture(2)]], Write dst [[texture(3)]], constant MaskParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        dst.write(float4(covered(guide, area, paint, p, gid)), gid);
    }
    // p: block size, where the first block begins, strength
    kernel void lensShrink(Read src [[texture(0)]], Read cover [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int f = int(p.x);
        int2 o = int2(gid) * f - int2(p.yz), size = int2(src.get_width(), src.get_height());
        float4 sum = float4(0.0);
        float n = 0.0;
        for (int y = max(o.y, 0); y < min(o.y + f, size.y); y++) for (int x = max(o.x, 0); x < min(o.x + f, size.x); x++) {
            float3 c = src.read(uint2(x, y)).rgb;
            float top = max(c.r, max(c.g, c.b)), k = smoothstep(0.35, 0.95, cover.read(uint2(x, y)).r);
            c *= 1.0 + 1.6 * smoothstep(0.85, 1.0, top);                    // a lamp is far brighter than the photo could record
            k *= 1.0 + 3.0 * smoothstep(0.6, 1.0, top);
            sum += float4(c, 1.0) * k;
            n += 1.0;
        }
        dst.write(sum / max(n, 1.0), gid);
    }
    static float4 between(Read t, float2 p) {
        p -= 0.5;
        float2 i = floor(p), f = p - i;
        int2 q = int2(i);
        return mix(mix(fetch(t, q), fetch(t, q + int2(1, 0)), f.x), mix(fetch(t, q + int2(0, 1)), fetch(t, q + int2(1, 1)), f.x), f.y);
    }
    // p: radius, number of samples
    kernel void lensDisc(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 sum = float4(0.0);
        for (int i = 0; i < int(p.y); i++) {
            float r = sqrt((float(i) + 0.5) / p.y) * p.x, a = float(i) * 2.399963;
            sum += between(src, float2(gid) + 0.5 + float2(cos(a), sin(a)) * r);
        }
        dst.write(sum / p.y, gid);
    }
    kernel void lensMix(Read src [[texture(0)]], Read cover [[texture(1)]], Read small [[texture(2)]], Read large [[texture(3)]], Write dst [[texture(4)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float c = 0.0;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) c += fetch(cover, int2(gid) + int2(x, y)).r * (x == 0 && y == 0 ? 0.28 : 0.09);
        float k = smoothstep(0.04, 0.96, c) * p.w;
        if (k > 0.002) {
            float2 q = (float2(gid) + 0.5 + p.yz) / p.x;
            float4 a = between(small, q), b = between(large, q);
            float3 near = a.a > 1e-3 ? a.rgb / a.a : s.rgb, far = b.a > 1e-3 ? b.rgb / b.a : near;
            s.rgb = k < 0.5 ? mix(s.rgb, near, k * 2.0) : mix(near, far, k * 2.0 - 1.0);
        }
        dst.write(s, gid);
    }

    kernel void maskedAdjust(Read src [[texture(0)]], Read guide [[texture(1)]], Read area [[texture(2)]], Read paint [[texture(3)]], Read wide [[texture(4)]], Write dst [[texture(5)]],
                             constant MaskParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float2 o = float2(gid) + 0.5;
        float m = covered(guide, area, paint, p, gid);
        if (p.flags.w > 0.5) { dst.write(float4(mix(s.rgb, float3(0.72, 0.03, 0.10) * (0.35 + 0.65 * cbrt1(dot(s.rgb, LUMA))), m * 0.62), s.a), gid); return; }
        m *= p.more.z;
        if (m < 0.002) { dst.write(s, gid); return; }

        float3 c = float3(dot(s.rgb, p.r.xyz), dot(s.rgb, p.g.xyz), dot(s.rgb, p.b.xyz));
        c = holdBack(c, p.peak.x, p.peak.y);
        if (any(p.tone != 0.0)) {
            // The map describes the photo before this mask; bring it to the new brightness.
            float4 w = mapped(wide, (o + p.place.xy) / p.place.zw);
            float k = cbrt1(max(dot(c, LUMA), 1e-6)) / cbrt1(max(dot(s.rgb, LUMA), 1e-6));
            c = localTone(c, float4(w.x, w.y * k, w.z, w.w * p.more.w), float2(1.0, 0.0), float4(p.tone.xyz, 0.0), p.tone.w);
        }
        if (p.more.x != 0.0) {
            c = max(c, 0.0);
            float hi = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b));
            float2 e = enc(float3(hi, lo, 0.0)).xy, x = clamp(e, 0.0, 1.0);
            e += p.more.x * 1.75 * x * (1.0 - x) * (x - 0.46);
            float2 n = dec(float3(e, 0.0)).xy;
            c = hi - lo > 1e-6 ? n.y + (c - lo) * ((n.x - n.y) / (hi - lo)) : float3(n.x);
        }
        if (p.more.y != 0.0) { float3 l = toLab(c); l.yz *= max(1.0 + p.more.y, 0.0); c = fromLab(l); }
        dst.write(float4(mix(s.rgb, c, m), s.a), gid);
    }
    """
}
