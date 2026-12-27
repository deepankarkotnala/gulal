import Foundation
import CoreGraphics
import Metal
import simd

// Dark circles under the eyes, and pimples, on every face.

extension SceneAnalysis {
    /// Red: the skin under the eyes. Green, blue, alpha: the colour of the cheek right below it, as OKLab.
    func underEyes() -> Tex? {
        lock.lock(); defer { lock.unlock() }
        var px = [SIMD4<Float16>](repeating: .zero, count: width * height), found = false
        for f in faces.prefix(200) {
            let size = Float(f.box.width) * Float(width), across = SIMD2(-f.up.y, f.up.x)
            guard size > 24 else { continue }
            for e in f.eyes where e.count > 2 {
                let mid = e.reduce(.zero, +) / Float(e.count), half = e.map { abs(simd_dot($0 - mid, across)) }.max()!, low = e.map { simd_dot($0 - mid, f.up) }.min()!
                guard half > 2 else { continue }
                func each(_ c: SIMD2<Float>, _ reach: Float, _ body: (Int, SIMD2<Float>) -> Void) {
                    let x0 = max(Int(c.x - reach), 0), x1 = min(Int(c.x + reach) + 1, width - 1), y0 = max(Int(c.y - reach), 0), y1 = min(Int(c.y + reach) + 1, height - 1)
                    guard x0 <= x1, y0 <= y1 else { return }
                    for y in y0...y1 { for x in x0...x1 { let d = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - c; body(y * width + x, SIMD2(simd_dot(d, across), simd_dot(d, f.up)) / half) } }
                }
                // How the skin looks where the cheek begins, on this side of the face.
                var sum = SIMD3<Float>.zero, n: Float = 0
                each(mid + f.up * (low - half * 1.55), half) { i, p in
                    guard p.x * p.x / 0.55 + p.y * p.y / 0.12 < 1 else { return }
                    let w = likeness(lab[i], f.skin, loose: 1.3); sum += lab[i] * w; n += w
                }
                guard n > 3 else { continue }
                let cheek = sum / n
                each(mid + f.up * (low - half * 0.42), half * 1.7) { i, p in
                    let r = p.x * p.x / 1.05 + p.y * p.y / 0.26, m = min(max((1 - r) / 0.55, 0), 1), soft = m * m * (3 - 2 * m)
                    // Not on the lashes and the lid itself.
                    let below = min(max((0.38 - p.y) / 0.14, 0), 1), v = soft * below
                    if v >= Float(px[i].x) { px[i] = SIMD4(Float16(v), Float16(cheek.x), Float16(cheek.y), Float16(cheek.z)) }
                }
                found = true
            }
        }
        guard found else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: px, bytesPerRow: width * 8)
        return Tex(shared: t)
    }

    /// Small reddish bumps on the skin of the faces. Brown ones are moles and freckles; those belong to a face and stay.
    func pimples(in photo: Photo, engine: Engine) -> [Retouch.Spot] {
        lock.lock(); let list = Array(faces.prefix(60)), skin = skinMap, w0 = width, h0 = height; lock.unlock()
        guard let skin else { return [] }
        let t = photo.screen, W = Double(t.width), H = Double(t.height), long = Double(t.longSide)
        var out: [Retouch.Spot] = []
        for f in list {
            let face = Double(f.box.width) * W
            // Smaller than this, a pimple is about one pixel.
            guard face > 100 else { continue }
            let area = CGRect(x: f.box.minX * W, y: f.box.minY * H, width: f.box.width * W, height: f.box.height * H).insetBy(dx: -face * 0.12, dy: -face * 0.22).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard area.width > 40, area.height > 40, let pass = try? Pass(engine.gpu), let v = try? engine.floats(pass, t, region: area) else { continue }
            let step = max(Int((face / 420).rounded(.down)), 1), aw = Int(area.width), w = aw / step, h = Int(area.height) / step, size = Float(face) / Float(step)
            var L = [Float](repeating: 0, count: w * h), a = L, on = L
            for y in 0..<h { for x in 0..<w {
                var c = SIMD3<Double>.zero
                for j in 0..<step { for i in 0..<step { let k = ((y * step + j) * aw + x * step + i) * 4; c += SIMD3(Double(v[k]), Double(v[k + 1]), Double(v[k + 2])) } }
                let o = ColorMath.workToOKLab(simd_max(c / Double(step * step), .zero)), k = y * w + x
                L[k] = Float(o.x); a[k] = Float(o.y)
                let sx = min(Int((area.minX + (Double(x) + 0.5) * Double(step)) / W * Double(w0)), w0 - 1), sy = min(Int((area.minY + (Double(y) + 0.5) * Double(step)) / H * Double(h0)), h0 - 1)
                on[k] = skin[sy * w0 + sx]
            } }
            // A small red dot in the middle of the forehead is a bindi, also when the head is turned. Nothing there is touched.
            let found = Self.bumps(L, a, on, w, h, size: size) { x, y in
                let here = SIMD2(Float((area.minX + (Double(x) + 0.5) * Double(step)) / W) * Float(w0), Float((area.minY + (Double(y) + 0.5) * Double(step)) / H) * Float(h0)) - f.centre
                let width = Float(f.box.width) * Float(w0), tall = simd_dot(here, f.up) / width, aside = abs(simd_dot(here, SIMD2(-f.up.y, f.up.x))) / width
                return tall > -0.03 && aside < 0.17
            }
            for p in found.prefix(40) {
                let x = (area.minX + (Double(p.x) + 0.5) * Double(step)) / W, y = (area.minY + (Double(p.y) + 0.5) * Double(step)) / H, r = (Double(p.r) * 1.35 + 1) * Double(step) / long
                out.append(engine.spot(photo, x: x, y: y, radius: min(max(r, face * 0.010 / long), face * 0.034 / long)))
            }
        }
        return out
    }

    /// Small round places that are redder than the even skin around them: strength, position and radius in pixels.
    /// - L, a: brightness and redness. on: where there is skin. size: how wide the face is. leave: places that are never touched.
    static func bumps(_ L: [Float], _ a: [Float], _ on: [Float], _ w: Int, _ h: Int, size: Float, leave: (Int, Int) -> Bool) -> [(s: Float, x: Int, y: Int, r: Float)] {
        func soft(_ v: [Float], _ r: Float) -> [Float] { let k = max(Int(r.rounded()), 1); return Self.box(Self.box(v, w, h, k), w, h, k) }
        // A bump against the skin around it: redder, and usually a little darker.
        let fine = max(size * 0.007, 1), wide = size * 0.032, L1 = soft(L, fine), a1 = soft(a, fine), L2 = soft(L, wide), a2 = soft(a, wide), safe = soft(on, size * 0.03)
        var score = [Float](repeating: 0, count: w * h)
        for k in 0..<(w * h) where safe[k] > 0.70 {
            let red = a1[k] - a2[k], dark = L2[k] - L1[k]
            guard red > 0.0045, dark < 0.085, dark > -0.03, dark < 0.030 + red * 3.2 else { continue }
            score[k] = red + max(dark, 0) * 0.30
        }
        var found: [(s: Float, x: Int, y: Int, r: Float)] = []
        let reach = max(Int(size * 0.022), 2)
        for y in reach..<max(h - reach, reach) { for x in reach..<max(w - reach, reach) {
            let s = score[y * w + x]
            guard s > 0.0145 else { continue }
            var top = true
            for j in -reach...reach where top { for i in -reach...reach where score[(y + j) * w + x + i] > s || (score[(y + j) * w + x + i] == s && (j < 0 || j == 0 && i < 0)) { top = false; break } }
            guard top else { continue }
            // How far it reaches in eight directions. Lines, such as creases and hairs, reach much further in one of them.
            var far: [Float] = []
            let limit = size * 0.045
            for q in 0..<8 {
                let g = Float(q) * .pi / 4; var d: Float = 1
                while d < limit { let i = Int((Float(x) + cos(g) * d).rounded()), j = Int((Float(y) + sin(g) * d).rounded()); if i < 0 || j < 0 || i >= w || j >= h || score[j * w + i] < s * 0.42 { break }; d += 1 }
                far.append(d)
            }
            let across = (0..<4).map { far[$0] + far[$0 + 4] }, small = across.min()!, large = across.max()!
            guard large < limit * 1.5, large < small * 2.4 + 2, large > size * 0.007 else { continue }
            guard !leave(x, y) else { continue }
            // Even skin all around. Beside glasses, brows, nostrils, hair and deep folds it isn't.
            let ring = max(large * 1.15, size * 0.030)
            var around: [(Float, Float)] = []
            for q in 0..<16 { let g = Float(q) * .pi / 8, i = Int(Float(x) + cos(g) * ring), j = Int(Float(y) + sin(g) * ring); if i >= 0, j >= 0, i < w, j < h, on[j * w + i] > 0.5 { around.append((L1[j * w + i], a1[j * w + i])) } }
            guard around.count >= 12 else { continue }
            let middle = around.map(\.0).sorted()[around.count / 2], red = around.map(\.1).sorted()[around.count / 2]
            let slope = (0..<around.count / 2).map { abs(around[$0].0 - around[$0 + around.count / 2].0) }.max()!
            guard around.filter({ abs($0.0 - middle) > 0.045 || $0.1 - red > max(s * 0.55, 0.010) }).count <= 4, slope < 0.09, a1[y * w + x] - red > 0.007 else { continue }
            found.append((s, x, y, large / 2))
        } }
        found.sort { $0.s > $1.s }
        // Many at once are freckles or the texture of the skin; then only what clearly stands out counts.
        if found.count > 35 { found = found.filter { $0.s > 0.026 } }
        return found
    }
}

extension Photo {
    /// The skin under the eyes, for lightening dark circles.
    func underEyes(wait: Bool, engine: Engine) -> (area: Tex?, ready: Bool) {
        maskLock.lock()
        if let d = _underEyes { maskLock.unlock(); return (d, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        let d = scene(engine: engine)?.underEyes()
        maskLock.lock(); _underEyes = .some(d); maskLock.unlock()
        return (d, true)
    }
    /// Pimples on every face, each with a place to copy clean skin from.
    public func pimples(wait: Bool, engine: Engine = .shared) -> (spots: [Retouch.Spot], ready: Bool) {
        maskLock.lock()
        if let p = _pimples { maskLock.unlock(); return (p, true) }
        maskLock.unlock()
        guard wait else { return ([], false) }
        // Finds out first which parts of the faces are skin.
        _ = faceSkin(wait: true, engine: engine)
        let p = scene(engine: engine)?.pimples(in: self, engine: engine) ?? []
        maskLock.lock(); _pimples = p; maskLock.unlock()
        return (p, true)
    }
}

enum BlemishKernels {
    static let source = """
    // Skin under the eyes moves towards the colour of the cheek below it. Only the shade changes, never the texture.
    kernel void darkCircles(Read src [[texture(0)]], Read area [[texture(1)]], Read faces [[texture(2)]], Write dst [[texture(3)]], constant FaceParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float2 uv = back(p.map, float2(gid) + 0.5) * p.size.xy;
        float4 k = mapped(area, uv);
        if (k.r > 0.004) {
            float r = max(mapped(faces, uv).a * p.size.z * 0.020, 1.0);
            float3 mean = float3(0.0), lab = toLab(s.rgb);
            for (int i = 0; i < 22; i++) { float a = float(i) * 2.399963, q = sqrt((float(i) + 0.5) / 22.0) * r; mean += toLab(max(fetch(src, int2(gid) + int2(round(float2(cos(a), sin(a)) * q))).rgb, 0.0)); }
            mean /= 22.0;
            float3 d = k.gba - mean;
            // Much darker than a cheek is no skin but a lash, a frame or make-up.
            float w = k.r * p.amount.x * (1.0 - smoothstep(0.17, 0.27, d.x));
            lab.x += clamp(d.x, 0.0, 0.15) * 0.85 * w;
            lab.yz += clamp(d.yz, -0.05, 0.05) * 0.80 * w * max(smoothstep(0.0, 0.04, d.x), smoothstep(0.012, 0.03, length(d.yz)));
            s.rgb = max(fromLab(lab), 0.0);
        }
        dst.write(s, gid);
    }
    """
}
