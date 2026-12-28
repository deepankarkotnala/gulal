import Foundation
import CoreGraphics
import CoreImage
import Metal
import simd

/// Another sky in place of the one in the photo, for days when it was only white.
public struct Sky: Codable, Equatable, Sendable {
    /// One of the plain skies, or a picture from the user's own collection.
    public var id: String
    /// 0...100
    public var strength = 100.0
    /// -100...100: moves it up or down.
    public var height = 0.0
    /// 100...300 percent.
    public var size = 100.0
    /// -100...100
    public var brightness = 0.0
    /// 0...100: how much of its light falls on the ground.
    public var light = 35.0
    public var mirrored = false
    public init(id: String) { self.id = id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ v: Double) -> Double { (try? c.decode(Double.self, forKey: k)) ?? v }
        id = try c.decode(String.self, forKey: .id); strength = d(.strength, 100); height = d(.height, 0); size = d(.size, 100); brightness = d(.brightness, 0); light = d(.light, 35)
        mirrored = (try? c.decode(Bool.self, forKey: .mirrored)) ?? false
    }

    /// Skies without clouds, for when no photo of one is at hand. From the top down to the horizon, as display values.
    public static let plain: [(id: String, name: String, colours: [SIMD3<Double>])] = [
        ("plain-blue", "Clear blue", [SIMD3(0.27, 0.47, 0.76), SIMD3(0.42, 0.61, 0.84), SIMD3(0.62, 0.77, 0.91), SIMD3(0.80, 0.89, 0.95)]),
        ("plain-gold", "Golden evening", [SIMD3(0.47, 0.57, 0.71), SIMD3(0.72, 0.70, 0.71), SIMD3(0.93, 0.77, 0.61), SIMD3(1.00, 0.85, 0.60)]),
        ("plain-dusk", "Pink dusk", [SIMD3(0.40, 0.44, 0.64), SIMD3(0.60, 0.53, 0.68), SIMD3(0.84, 0.65, 0.70), SIMD3(0.98, 0.82, 0.74)]),
    ]
}

/// A sky that is ready to be laid in: its picture, and how light and which colour it is as a whole.
final class SkyPicture: @unchecked Sendable {
    let tex: Tex, mean: SIMD3<Double>
    init(_ t: Tex, _ m: SIMD3<Double>) { tex = t; mean = m }
}

/// The skies used last. One takes about 40 MB.
final class SkyShelf: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(id: String, sky: SkyPicture)] = [], missing: Set<String> = []
    /// Whether its picture couldn't be read, for example because it was deleted.
    func isMissing(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return missing.contains(id) }
    func miss(_ id: String) { lock.lock(); missing.insert(id); lock.unlock() }
    func get(_ id: String) -> SkyPicture? { lock.lock(); defer { lock.unlock() }; return kept.first { $0.id == id }?.sky }
    func put(_ id: String, _ s: SkyPicture) { lock.lock(); kept.removeAll { $0.id == id }; kept.append((id, s)); if kept.count > 2 { kept.removeFirst() }; lock.unlock() }
    func forget(_ id: String) { lock.lock(); kept.removeAll { $0.id == id }; missing.remove(id); lock.unlock() }
}

extension Engine {
    /// Reads a sky, or takes it from the shelf. With `wait` off it only answers if it is there already.
    func sky(_ id: String, wait: Bool) -> SkyPicture? {
        if let s = skyShelf.get(id) { return s }
        guard wait else { return nil }
        let picture: Tex?
        if let p = Sky.plain.first(where: { $0.id == id }) {
            let w = 64, h = 512
            var v = [Float16](repeating: 1, count: w * h * 4)
            for y in 0..<h {
                let f = Double(y) / Double(h - 1) * Double(p.colours.count - 1), i = min(Int(f), p.colours.count - 2), t = f - Double(i), s = t * t * (3 - 2 * t)
                let c = ColorMath.srgbToWork * ColorMath.decode(p.colours[i] * (1 - s) + p.colours[i + 1] * s)
                for x in 0..<w { let k = (y * w + x) * 4; v[k] = Float16(c.x); v[k + 1] = Float16(c.y); v[k + 2] = Float16(c.z) }
            }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = .shaderRead; d.storageMode = .shared
            picture = gpu.device.makeTexture(descriptor: d).map { t in t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: v, bytesPerRow: w * 8); return Tex(shared: t) }
        } else {
            picture = skyProvider(id).flatMap { CIImage(contentsOf: $0) }.flatMap { try? load($0) }
        }
        guard let t = picture, let pass = try? Pass(gpu), let small = try? resize(pass, t, to: CGSize(width: 32, height: 32)), let v = try? floats(pass, small) else { skyShelf.miss(id); return nil }
        var sum = SIMD3<Double>.zero
        for i in stride(from: 0, to: v.count, by: 4) { sum += SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) }
        let s = SkyPicture(t, sum / Double(v.count / 4))
        skyShelf.put(id, s)
        return s
    }

    func skyMissing(_ id: String) -> Bool { skyShelf.isMissing(id) }
    /// After its picture was changed or deleted.
    public func forgetSky(_ id: String) { skyShelf.forget(id) }

    private struct SkyParams { var map: PhotoMap.Packed; var size, place, old, tint, look: SIMD4<Float> }

    /// Lays the sky into a placed piece of the photo. `guide` is the photo as it was taken: the edges are found in it.
    func laySky(_ pass: Pass, _ t: Tex, guide: Tex, _ s: Sky, photo: Photo, map: PhotoMap, base: CGSize, wait: Bool) throws -> Tex {
        guard s.strength > 0, let area = photo.maskTexture(.sky, faces: nil, wait: wait, engine: self).texture, let where_ = photo.skyShape(wait: wait, engine: self).shape, let new = sky(s.id, wait: wait) else { return t }
        let W = Double(photo.size.width), H = Double(photo.size.height), sw = Double(new.tex.width), sh = Double(new.tex.height), low = min(Double(where_.low) * 1.02 + 0.01, 1)
        // It covers the photo from side to side and from the top to where the old sky ends, with some room to move it.
        let plain = s.id.hasPrefix("plain-"), k = (plain ? low * H / sh : max(W / sw, low * H / sh)) * 1.12 * max(s.size, 100) / 100
        let w = plain ? 1.0 : sw * k / W, h = sh * k / H, spare = max(h - low, 0)
        let x = 0.5 - w / 2, y = low - h + spare * (0.35 + s.height / 100 * (s.height > 0 ? 0.65 : 0.35))
        let light = pow(2, s.brightness / 100 * 1.2), old = SIMD3<Double>(where_.colour)
        // The ground takes on some of the colour, and gets a little darker under a dark sky.
        func bright(_ c: SIMD3<Double>) -> Double { max(simd_dot(c, SIMD3(0.2627, 0.6780, 0.0593)), 1e-4) }
        let cast = simd_clamp(new.mean / bright(new.mean) / (old / bright(old)), SIMD3(repeating: 0.4), SIMD3(repeating: 2.4)), a = s.light / 100 * s.strength / 100
        let dim = min(max(pow(bright(new.mean) * light / bright(old), 0.30), 0.62), 1.04)
        let tint = SIMD3(pow(cast.x, 0.30 * a), pow(cast.y, 0.30 * a), pow(cast.z, 0.30 * a)) * (1 + (dim - 1) * a)
        let p = SkyParams(map: map.packed, size: SIMD4(Float(1 / base.width), Float(1 / base.height), s.mirrored ? 1 : 0, Float(s.strength / 100)), place: SIMD4(Float(x), Float(y), Float(1 / w), Float(1 / h)),
                          old: SIMD4(Float(old.x), Float(old.y), Float(old.z), where_.edge == nil || where_.old == nil ? 0 : 1), tint: SIMD4(Float(tint.x), Float(tint.y), Float(tint.z), 0), look: SIMD4(Float(light), 0, 0, 0))
        return try pass.make("newSky", t.width, t.height, [t, area, guide, new.tex, where_.edge ?? guide, where_.old ?? guide], p)
    }

    /// The open sky of a photo, for the user's collection: without roofs, trees, wires and people.
    public func cutSky(from url: URL) throws -> CGImage {
        let photo = try Photo(url: url, quick: true, engine: self)
        guard let r = photo.scene(engine: self)?.openSky() else { throw LUTError("Photery finds no sky in “\(url.lastPathComponent)”.") }
        var a = Adjustments(); a.geometry.crop = r
        guard r.width > 0.25, r.width * r.height > 0.04, let cg = thumbnail(photo, a, longSide: 3000, text: false) else { throw LUTError("There is too little open sky in “\(url.lastPathComponent)”. Choose a photo with a larger piece of sky.") }
        return cg
    }
}

extension SceneAnalysis {
    /// The largest rectangle with nothing but sky in it, as shares of the photo. Nil without any sky.
    func openSky() -> CGRect? {
        lock.lock(); defer { lock.unlock() }
        guard let m = skyMask() else { return nil }
        let g = max(width, height) / 90 + 1, w = width / g, h = height / g
        var tall = [Int](repeating: 0, count: w + 1), best = (area: 0, x: 0, y: 0, w: 0, h: 0)
        for y in 0..<h {
            for x in 0..<w {
                var n = 0
                for j in (y * g)..<((y + 1) * g) { for i in (x * g)..<((x + 1) * g) where m[j * width + i] > 0.6 { n += 1 } }
                tall[x] = Double(n) > Double(g * g) * 0.90 ? tall[x] + 1 : 0
            }
            // The largest rectangle that stands on this row.
            var stack: [(x: Int, h: Int)] = []
            for x in 0...w {
                var from = x
                while let s = stack.last, s.h >= tall[x] { stack.removeLast(); from = s.x; let a = s.h * (x - s.x); if a > best.area { best = (a, s.x, y - s.h + 1, x - s.x, s.h) } }
                stack.append((from, tall[x]))
            }
        }
        guard best.area > 0 else { return nil }
        let G = Double(g)
        return CGRect(x: Double(best.x) * G / Double(width), y: Double(best.y) * G / Double(height), width: Double(best.w) * G / Double(width), height: Double(best.h) * G / Double(height))
    }
}

enum SkyKernels {
    static let source = """
    // size: 1 / width, 1 / height of the photo, mirrored, strength. place: where the new sky starts, and one over how large it is, as shares of the photo.
    struct SkyParams { Back map; float4 size, place, old, tint, look; };
    kernel void newSky(Read src [[texture(0)]], Read area [[texture(1)]], Read guide [[texture(2)]], texture2d<float, access::sample> sky [[texture(3)]], Read edges [[texture(4)]], Read before [[texture(5)]], Write dst [[texture(6)]], constant SkyParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        constexpr sampler smp(coord::normalized, filter::linear, address::clamp_to_edge);
        float4 s = src.read(gid);
        float2 uv = back(p.map, float2(gid) + 0.5) * p.size.xy, q = (uv - p.place.xy) * p.place.zw;
        if (p.size.z > 0.5) q.x = 1.0 - q.x;
        float4 k = mapped(area, uv);
        float3 C = guide.read(gid).rgb, old = p.old.rgb;
        float m = clamp((dot(enc(clamp(W2SRGB * C, 0.0, 1.0)), k.rgb) + k.a - 0.07) / 0.86, 0.0, 1.0);
        float inside = smoothstep(0.90, 1.0, m);
        float3 most = float3(1e4);
        if (p.old.a > 0.5) {
            float4 e = mapped(edges, uv);
            // Where the background is out of focus, the mask alone would end somewhere in the middle of the blur.
            float soft = clamp(e.a - 1.0, 0.0, 1.0), sure = m, full = inside;
            old = mapped(before, uv).rgb;
            inside *= 1.0 - soft;
            if (inside < 1.0) {
                // How far this pixel is on the way from what is behind the edge to the old sky. Light mixes in proportion, so this share can be exchanged exactly.
                float3 d = old - e.rgb;
                float share = clamp((dot(C - e.rgb, d) / max(dot(d, d), 1e-4) - 0.04) / mix(0.95, 0.84, soft * sure), 0.0, 1.0);
                m = mix(m, share, smoothstep(0.08, 0.30, length(d)) * min(e.a, 1.0) * (1.0 - inside));
            }
            // Nothing of the old sky's own light and shade may stay behind.
            inside = mix(full, smoothstep(0.86, 1.0, m), soft);
            // Where the old sky was lighter than around, as at a white cloud, the difference would stay behind as a bright rim. No more may be left than the edge itself has.
            // A white wall in front of a white sky says nothing about how much of each is in a pixel, so there it doesn't apply.
            most = mix(most, (1.0 - m) * (e.rgb * 1.8 + 0.04), smoothstep(0.45, 0.85, m) * smoothstep(0.3, 0.9, e.a) * smoothstep(0.50, 0.75, length(old - e.rgb) / max(length(old), 0.05)));
        }
        m *= p.size.w; inside *= p.size.w;
        float3 S = sky.sample(smp, q).rgb * p.look.x;
        // At a soft edge, only the share of the old sky in the pixel is exchanged. That keeps hair and leaves as they are.
        float3 edge = clamp((s.rgb - old * m) * p.tint.rgb, 0.0, most) + S * m;
        s.rgb = mix(edge, S, inside);
        dst.write(s, gid);
    }
    """
}
