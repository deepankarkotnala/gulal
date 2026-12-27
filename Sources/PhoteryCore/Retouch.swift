import Foundation
import CoreGraphics
import Metal
import simd

/// Skin smoothing painted with a brush, and spots removed one by one.
/// Positions are fractions of the original photo, so retouching stays in place when the photo is cropped or turned.
public struct Retouch: Codable, Equatable, Sendable {
    public struct Stroke: Codable, Equatable, Sendable {
        /// x, y, x, y… as fractions of the photo's width and height.
        public var points: [Float]
        /// Brush radius as a fraction of the photo's longer side.
        public var radius: Float
        public var softness: Float
        public var erases: Bool
        public init(points: [Float], radius: Float, softness: Float, erases: Bool) { self.points = points; self.radius = radius; self.softness = softness; self.erases = erases }
    }
    public struct Spot: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var x: Float, y: Float, radius: Float
        /// Where the clean skin is copied from, relative to the spot. Fractions of the longer side.
        public var dx: Float, dy: Float
        public init(x: Float, y: Float, radius: Float, dx: Float, dy: Float) { self.x = x; self.y = y; self.radius = radius; self.dx = dx; self.dy = dy }
    }
    /// Smooths the skin of every face Photery finds, on top of what is painted. Erasing strokes take it away again.
    public var faces = false
    public var strokes: [Stroke] = []
    public var spots: [Spot] = []
    /// Something painted over to make it disappear. The hole is filled with what lies around it.
    public struct Removal: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var strokes: [Stroke]
        public init(strokes: [Stroke]) { self.strokes = strokes }
    }
    public var removals: [Removal] = []
    /// 0...100, for every face: clearer eyes, whiter teeth, lighter skin under the eyes.
    public var eyes = 0.0, teeth = 0.0, circles = 0.0
    /// Takes pimples away from every face. Moles and freckles stay.
    public var pimples = false
    public var smoothing = 60.0        // 0...100: blotches and uneven patches
    public var texture = 80.0          // 0...100: how much of the pores to keep
    public var evenness = 50.0         // 0...100: redness and patchy colour
    public init() {}
    public var isEmpty: Bool { strokes.allSatisfy(\.erases) && spots.isEmpty && removals.isEmpty && !faces && !brightensFaces && !pimples }
    var brightensFaces: Bool { eyes > 0 || teeth > 0 || circles > 0 }
    /// Whether the three sliders have anything to act on.
    public var hasSkin: Bool { faces || strokes.contains { !$0.erases } }
    private var changesSkin: Bool { smoothing > 0 || evenness > 0 || texture < 100 }
    var paints: Bool { strokes.contains { !$0.erases } && changesSkin }
    var smoothsFaces: Bool { faces && changesSkin }

    /// For copying edits: faces are found afresh in the other photo, while its own brushwork and spots stay.
    public func takingFaces(from other: Retouch) -> Retouch {
        var r = self
        r.faces = other.faces; r.eyes = other.eyes; r.teeth = other.teeth; r.circles = other.circles; r.pimples = other.pimples
        if other.faces { r.smoothing = other.smoothing; r.texture = other.texture; r.evenness = other.evenness }
        return r
    }

    // Every key is optional when reading, so brushwork saved by an older version is never lost.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ v: Double) -> Double { (try? c.decode(Double.self, forKey: k)) ?? v }
        faces = (try? c.decode(Bool.self, forKey: .faces)) ?? false
        strokes = (try? c.decode([Stroke].self, forKey: .strokes)) ?? []; spots = (try? c.decode([Spot].self, forKey: .spots)) ?? []
        smoothing = d(.smoothing, 60); texture = d(.texture, 80); evenness = d(.evenness, 50)
        removals = (try? c.decode([Removal].self, forKey: .removals)) ?? []; eyes = d(.eyes, 0); teeth = d(.teeth, 0); circles = d(.circles, 0)
        pimples = (try? c.decode(Bool.self, forKey: .pimples)) ?? false
    }

    /// The size of blotch to work on, taken from the brush: people use a smaller brush on a smaller face.
    var featureSize: Double {
        let r = strokes.filter { !$0.erases }.map { Double($0.radius) }.sorted()
        return r.isEmpty ? 0.01 : min(max(r[r.count / 2] * 0.20, 0.0012), 0.022)
    }
}

/// Turns brush strokes into a mask with two channels: at least this much, and at most this much. Used alone, the
/// first channel is the painted area; over an automatic area, the two raise and lower it. Adding to the last stroke only draws the new part, so painting stays fluid.
final class RetouchMask: @unchecked Sendable {
    static let longSide = 2048.0
    private let lock = NSLock()
    private var photo = "", drawn: [Retouch.Stroke] = [], width = 0, height = 0
    private var mask: [UInt8] = [], texture: Tex?

    func texture(for strokes: [Retouch.Stroke], photo id: String, size: CGSize, gpu: GPU) throws -> Tex {
        lock.lock(); defer { lock.unlock() }
        let k = min(1, Self.longSide / max(size.width, size.height)), w = max(1, Int(size.width * k)), h = max(1, Int(size.height * k))
        if id != photo || w != width || h != height { photo = id; width = w; height = h; drawn = []; mask = Self.blank(w * h); texture = nil }
        if strokes == drawn, let t = texture { return t }
        // Can the new strokes be reached by only adding to what is there?
        var same = 0
        while same < min(strokes.count, drawn.count), strokes[same] == drawn[same] { same += 1 }
        var from = 0
        if same < drawn.count {
            let a = drawn[same]
            if same == drawn.count - 1, same < strokes.count, strokes[same].radius == a.radius, strokes[same].erases == a.erases, strokes[same].softness == a.softness, strokes[same].points.starts(with: a.points) {
                from = max(a.points.count / 2 - 1, 0)
            } else { mask = Self.blank(w * h); same = 0 }
        }
        for i in same..<max(strokes.count, same) { draw(strokes[i], from: i == same ? from : 0) }
        drawn = strokes
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory to retouch.") }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: mask, bytesPerRow: w * 2)
        let out = Tex(shared: t)
        texture = out
        return out
    }

    /// The painted area at full size within a part of the photo, 0...1.
    static func area(_ strokes: [Retouch.Stroke], photo: CGSize, rect: CGRect) -> [Float] {
        let w = Int(rect.width), h = Int(rect.height), long = Float(max(photo.width, photo.height)), o = SIMD2(Float(rect.minX), Float(rect.minY))
        var out = [Float](repeating: 0, count: w * h)
        for s in strokes {
            let r = s.radius * long, inner = r * (1 - min(max(s.softness, 0), 1) * 0.6), p = stride(from: 0, to: s.points.count - 1, by: 2).map { SIMD2(s.points[$0] * Float(photo.width), s.points[$0 + 1] * Float(photo.height)) - o }
            guard r > 0.2 else { continue }
            for i in p.indices {
                let a = p[i], b = p[min(i + 1, p.count - 1)], ab = b - a, l = max(simd_length_squared(ab), 1e-6)
                let x0 = max(Int(min(a.x, b.x) - r), 0), x1 = min(Int(max(a.x, b.x) + r) + 1, w - 1), y0 = max(Int(min(a.y, b.y) - r), 0), y1 = min(Int(max(a.y, b.y) + r) + 1, h - 1)
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 { for x in x0...x1 {
                    let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5), t = min(max(simd_dot(q - a, ab) / l, 0), 1), d = simd_length(q - a - ab * t)
                    guard d < r else { continue }
                    let v = d <= inner ? 1 : (r - d) / max(r - inner, 1e-3)
                    out[y * w + x] = s.erases ? min(out[y * w + x], 1 - v) : max(out[y * w + x], v)
                } }
            }
        }
        return out
    }

    private static func blank(_ n: Int) -> [UInt8] { var m = [UInt8](repeating: 0, count: n * 2); for i in 0..<n { m[i * 2 + 1] = 255 }; return m }
    private func draw(_ s: Retouch.Stroke, from start: Int) {
        let r = s.radius * Float(max(width, height)), n = s.points.count / 2
        guard r > 0.2, n > 0 else { return }
        let inner = r * (1 - min(max(s.softness, 0), 1) * 0.95), W = Float(width), H = Float(height)
        for i in start..<max(n - 1, start + 1) {
            let a = SIMD2(s.points[i * 2] * W, s.points[i * 2 + 1] * H), j = min(i + 1, n - 1), b = SIMD2(s.points[j * 2] * W, s.points[j * 2 + 1] * H), ab = b - a, l = max(simd_length_squared(ab), 1e-6)
            let x0 = max(Int(min(a.x, b.x) - r), 0), x1 = min(Int(max(a.x, b.x) + r) + 1, width - 1), y0 = max(Int(min(a.y, b.y) - r), 0), y1 = min(Int(max(a.y, b.y) + r) + 1, height - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 { for x in x0...x1 {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5), t = min(max(simd_dot(p - a, ab) / l, 0), 1), d = simd_length(p - a - ab * t)
                guard d < r else { continue }
                var v = d <= inner ? 1 : (r - d) / max(r - inner, 1e-3)
                v = v * v * (3 - 2 * v)
                let k = (y * width + x) * 2, new = UInt8(v * 255)
                if s.erases { mask[k] = min(mask[k], 255 - new); mask[k + 1] = min(mask[k + 1], 255 - new) } else { mask[k] = max(mask[k], new); mask[k + 1] = max(mask[k + 1], new) }
            } }
        }
    }
}

extension Engine {
    /// Room to leave around the visible part, in pixels at this size, so that retouching doesn't change at the edges.
    static func retouchMargin(_ r: Retouch, spots: [Retouch.Spot], skin: FaceSkin?, long: Double) -> Double {
        // Smoothing looks around each pixel; a spot copies from skin that may lie outside the visible part.
        let far = spots.map { hypot(Double($0.dx), Double($0.dy)) + Double($0.radius) * 1.4 }.max() ?? 0
        let wide = max(r.paints ? r.featureSize : 0, skin?.sizes.max() ?? 0)
        return max(wide > 0 ? wide * long * 2.2 + 8 : 0, far > 0 ? far * long * 1.2 + 4 : 0)
    }

    /// Applies spots and skin smoothing to a placed piece of the photo. `map` leads from its pixels back to the original photo.
    func retouch(_ pass: Pass, _ t: Tex, _ r: Retouch, spots: [Retouch.Spot], skin: FaceSkin?, photo: Photo, map: PhotoMap, base: CGSize) throws -> Tex {
        var out = t
        let long = Double(max(base.width, base.height))
        if !spots.isEmpty {
            let back = map.inverted(), frame = CGRect(x: 0, y: 0, width: t.width, height: t.height)
            var list: [SIMD4<Float>] = []
            // Only those that can be seen here, so that a crowd of faces costs nothing while one is looked at closely.
            for s in spots.lazy.filter({ s in let c = back.apply(CGPoint(x: Double(s.x) * base.width, y: Double(s.y) * base.height)), k = Double(s.radius) * long * 3 + 4; return frame.insetBy(dx: -k, dy: -k).contains(c) }).prefix(300) {
                let c = CGPoint(x: Double(s.x) * base.width, y: Double(s.y) * base.height), o = CGPoint(x: c.x + Double(s.dx) * long, y: c.y + Double(s.dy) * long)
                let p = back.apply(c), q = back.apply(o), k = back.scale(at: c)
                list.append(SIMD4(Float(p.x), Float(p.y), Float(max(Double(s.radius) * long * k, 0.75)), 0)); list.append(SIMD4(Float(q.x - p.x), Float(q.y - p.y), 0, 0))
            }
            if !list.isEmpty { out = try pass.make("healSpots", t.width, t.height, [out], SIMD4<Float>(Float(list.count / 2), 0, 0, 0), buffers: [retouchBuffer(list)]) }
        }
        if r.brightensFaces, let area = photo.faceDetails(wait: false, engine: self).area {
            let k = map.scale(at: CGPoint(x: CGFloat(t.width) / 2, y: CGFloat(t.height) / 2))
            out = try pass.make("brightFaces", t.width, t.height, [out, area], (map.packed, SIMD4<Float>(Float(1 / base.width), Float(1 / base.height), Float(base.width / k), 0), SIMD4<Float>(Float(r.eyes / 100), Float(r.teeth / 100), 0, 0)))
        }
        if r.circles > 0, let area = photo.underEyes(wait: false, engine: self).area, let faces = photo.faceDetails(wait: false, engine: self).area {
            let k = map.scale(at: CGPoint(x: CGFloat(t.width) / 2, y: CGFloat(t.height) / 2))
            out = try pass.make("darkCircles", t.width, t.height, [out, area, faces], (map.packed, SIMD4<Float>(Float(1 / base.width), Float(1 / base.height), Float(base.width / k), 0), SIMD4<Float>(Float(r.circles / 100), 0, 0, 0)))
        }
        guard r.paints || skin != nil else { return out }
        let zoom = map.scale(at: CGPoint(x: CGFloat(t.width) / 2, y: CGFloat(t.height) / 2))
        func smooth(_ feature: Double, _ part: SkinPart) throws {
            let size = feature * long / zoom, fine = max(size * 0.13, 0.35), step = max(size / 4, 0.5)
            let lab = try pass.make("labPlane", t.width, t.height, [out], SIMD4<Float>())
            let soft = try retouchBlur(pass, lab, fine), wide = try retouchBlur(pass, lab, max(step * 0.65, 0.35))
            let (areas, p, list) = try skinArea(r, skin, part, photo: photo, map: map, base: base, amount: SIMD4(Float(r.smoothing / 100), Float(r.texture / 100), Float(r.evenness / 100), Float(step)))
            out = try pass.make("smoothSkin", t.width, t.height, [out, lab, soft, wide, areas.paint ?? t, areas.faces ?? t, t], p, buffers: [list])
        }
        if let skin {
            // Faces of about the same size are done together, each with blotches measured against its own size.
            let seen = map.bounds(CGRect(x: 0, y: 0, width: t.width, height: t.height))
            for (i, size) in skin.sizes.enumerated() where skin.faces.contains(where: { f in
                let k = Double(f.z) * long * 1.1
                return Int(f.w) == i && seen.intersects(CGRect(x: Double(f.x) * base.width - k, y: Double(f.y) * base.height - k, width: k * 2, height: k * 2))
            }) { try smooth(size, .faces(i)) }
        }
        if r.paints { try smooth(r.featureSize, .painted) }
        return out
    }

    enum SkinPart { case faces(Int), painted, everything }
    struct SkinParams { var map: PhotoMap.Packed; var size, amount, how: SIMD4<Float> }
    /// Everything the kernels need to know which skin to work on: painted, found automatically, or both.
    func skinArea(_ r: Retouch, _ skin: FaceSkin?, _ part: SkinPart, photo: Photo, map: PhotoMap, base: CGSize, amount: SIMD4<Float> = .zero) throws -> (areas: (paint: Tex?, faces: Tex?), params: SkinParams, list: MTLBuffer) {
        let paint = try r.strokes.isEmpty ? nil : retouchMask.texture(for: r.strokes, photo: photo.url.path, size: photo.size, gpu: gpu)
        let n: Float = switch part { case .faces(let i): Float(i); case .painted: -1; case .everything: -2 }
        let p = SkinParams(map: map.packed, size: SIMD4(Float(1 / base.width), Float(1 / base.height), 0, 0), amount: amount,
                           how: SIMD4(paint == nil ? 0 : 1, skin == nil ? 0 : 1, n, Float(skin?.faces.count ?? 0)))
        return ((paint, skin?.area), p, try retouchBuffer(skin?.faces ?? [.zero]))
    }

    /// Finds clean skin near a spot: somewhere close, even in tone, and similar to the spot's own surroundings.
    public func spot(_ photo: Photo, x: Double, y: Double, radius: Double) -> Retouch.Spot {
        let t = photo.fullIfLoaded ?? photo.screen, long = Double(t.longSide), W = Double(t.width), H = Double(t.height), r = max(radius * long, 1.5)
        var spot = Retouch.Spot(x: Float(x), y: Float(y), radius: Float(radius), dx: Float(radius * 2.4), dy: 0)
        let reach = r * 5.5, cx = x * W, cy = y * H
        let area = CGRect(x: cx - reach, y: cy - reach, width: reach * 2, height: reach * 2).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard area.width > 4, area.height > 4, let pass = try? Pass(gpu), let v = try? floats(pass, t, region: area) else { return spot }
        let w = Int(area.width), h = Int(area.height)
        func lab(_ px: Double, _ py: Double) -> SIMD3<Double>? {
            let i = Int(px - area.minX), j = Int(py - area.minY)
            guard i >= 0, j >= 0, i < w, j < h else { return nil }
            let k = (j * w + i) * 4
            return ColorMath.workToOKLab(simd_max(SIMD3(Double(v[k]), Double(v[k + 1]), Double(v[k + 2])), .zero))
        }
        func ring(_ px: Double, _ py: Double, _ q: Double) -> [SIMD3<Double>]? {
            var o: [SIMD3<Double>] = []
            for i in 0..<20 { let a = Double(i) / 20 * 2 * .pi; guard let c = lab(px + cos(a) * q, py + sin(a) * q) else { return nil }; o.append(c) }
            return o
        }
        guard let own = ring(cx, cy, r * 1.15) else { return spot }
        var best = Double.infinity
        for d in stride(from: 2.2, through: 4.2, by: 0.5) { for i in 0..<20 {
            let a = Double(i) / 20 * 2 * .pi, ox = cos(a) * r * d, oy = sin(a) * r * d
            guard let edge = ring(cx + ox, cy + oy, r * 1.15), let mid = ring(cx + ox, cy + oy, r * 0.65), let core = lab(cx + ox, cy + oy) else { continue }
            // The two edges may differ in brightness (that is blended away) but not in how they vary.
            let diff = zip(own, edge).map { $0 - $1 }, mean = diff.reduce(.zero, +) / 20
            var cost = diff.reduce(0) { $0 + simd_length_squared($1 - mean) } / 20 + simd_length_squared(mean) * 0.25
            let all = mid + [core], m = all.reduce(.zero, +) / Double(all.count)
            cost += all.reduce(0) { $0 + simd_length_squared($1 - m) } / Double(all.count) * 1.6 + all.map { simd_length_squared($0 - m) }.max()! * 0.3 + d * 2e-6
            if cost < best { best = cost; spot.dx = Float(ox / long); spot.dy = Float(oy / long) }
        } }
        return spot
    }
}

enum RetouchKernels {
    static let source = """

    // ==== Retouching ==========================================================================

    // Replaces each spot with nearby skin, shifted in colour so that it meets the surroundings without a seam.
    kernel void healSpots(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], device const float4 *spots [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float2 xy = float2(gid) + 0.5;
        for (int i = 0; i < int(p.x); i++) {
            float4 q = spots[i * 2];
            float2 off = spots[i * 2 + 1].xy, d = xy - q.xy;
            float r = q.z, far = length(d);
            if (far >= r * 1.25) continue;
            // Colour difference around the rim, weighted towards the nearest part of it.
            float3 sum = float3(0.0);
            float total = 0.0;
            for (int k = 0; k < 28; k++) {
                float a = float(k) / 28.0 * 6.2831853;
                float2 e = float2(cos(a), sin(a)) * r * 1.2;
                float w = 1.0 / (length_squared(e - d) + r * r * 0.02);
                sum += (fetch(src, int2(q.xy + e)).rgb - fetch(src, int2(q.xy + e + off)).rgb) * w;
                total += w;
            }
            float3 clean = max(fetch(src, int2(floor(xy + off))).rgb + sum / total, 0.0);
            s.rgb = mix(s.rgb, clean, 1.0 - smoothstep(r * 0.85, r * 1.2, far));
        }
        dst.write(s, gid);
    }

    // amount: smoothing, texture kept, evenness, sample spacing. how: something is painted, faces are on,
    // which faces to do now (-1: only what is painted, -2: everything), number of faces.
    struct SkinParams { Back map; float4 size, amount, how; };      // size: 1 / width and 1 / height of the photo
    static float skinArea(Read paint, Read area, Read guide, device const float4 *faces, constant SkinParams &p, uint2 gid) {
        float2 uv = back(p.map, float2(gid) + 0.5) * p.size.xy;
        float2 q = p.how.x > 0.5 ? mapped(paint, uv).rg : float2(0.0, 1.0);
        float face = 0.0;
        if (p.how.y > 0.5) {
            float4 k = mapped(area, uv);
            face = min(clamp((dot(enc(clamp(W2SRGB * guide.read(gid).rgb, 0.0, 1.0)), k.rgb) + k.a - 0.05) / 0.90, 0.0, 1.0), q.g);
        }
        if (p.how.z < -1.5) return max(q.r, face);
        // Where a face is already done, painting over it doesn't smooth it twice.
        if (p.how.z < -0.5) return max(q.r - face, 0.0);
        if (face < 0.004) return 0.0;
        float2 shape = 1.0 / p.size.xy;
        shape /= max(shape.x, shape.y);
        float best = 1e9, mine = -1.0;
        for (int i = 0; i < int(p.how.w); i++) {
            float d = length((uv - faces[i].xy) * shape) / faces[i].z;
            if (d < best) { best = d; mine = faces[i].w; }
        }
        return abs(mine - p.how.z) < 0.5 ? face : 0.0;
    }
    kernel void smoothSkin(Read src [[texture(0)]], Read lab [[texture(1)]], Read soft [[texture(2)]], Read wide [[texture(3)]], Read paint [[texture(4)]], Read area [[texture(5)]], Read guide [[texture(6)]], Write dst [[texture(7)]],
                           constant SkinParams &p [[buffer(0)]], device const float4 *faces [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float k = skinArea(paint, area, guide, faces, p, gid);
        if (k < 0.004) { dst.write(s, gid); return; }

        // The shape of the face without its blotches: an average of nearby skin that is similar in colour,
        // so it stops at lips, nostrils, brows and the hairline.
        float3 c = lab.read(gid).rgb, near = soft.read(gid).rgb, here = wide.read(gid).rgb, sum = float3(0.0);
        float total = 0.0;
        for (int y = -6; y <= 6; y++) for (int x = -6; x <= 6; x++) {
            float r2 = float(x * x + y * y);
            if (r2 > 40.0) continue;
            float3 n = fetch(wide, int2(gid) + int2(round(float2(x, y) * p.amount.w))).rgb, d = n - here;
            float w = exp(-r2 / 18.0 - d.x * d.x / 0.0032 - dot(d.yz, d.yz) / 0.0011);
            sum += n * w;
            total += w;
        }
        float3 base = sum / total, blotch = near - base;
        float fine = c.x - near.x;

        // Blotches fade; anything as strong as a real edge is left alone.
        float edge = smoothstep(0.055, 0.14, abs(blotch.x)), tint = smoothstep(0.035, 0.08, length(blotch.yz));
        float L = base.x + blotch.x * (1.0 - p.amount.x * (1.0 - edge));
        float2 ab = base.yz + (c.yz - base.yz) * (1.0 - p.amount.z * (1.0 - max(tint, edge)));

        // Pores are small and even; a spot, a stray hair or a flake stands out. Keep the first, tame the second.
        const float pore = 0.011;
        float big = abs(fine), over = max(big - pore, 0.0);
        float tame = (min(big, pore) * mix(1.0, p.amount.y, p.amount.x) + over * 0.22) * sign(fine);
        float keep = smoothstep(0.075, 0.16, big);
        float f = mix(fine, mix(tame, fine, keep), p.amount.x);
        float3 r = float3(max(L + f, 0.0), ab);
        dst.write(float4(mix(s.rgb, max(fromLab(r), 0.0), k), s.a), gid);
    }
    struct FaceParams { Back map; float4 size, amount; };      // size: 1 / width, 1 / height, width of the photo in pixels here. amount: eyes, teeth
    kernel void brightFaces(Read src [[texture(0)]], Read area [[texture(1)]], Write dst [[texture(2)]], constant FaceParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid), k = mapped(area, back(p.map, float2(gid) + 0.5) * p.size.xy);
        float eye = k.r * p.amount.x, mouth = k.g * p.amount.y;
        if (eye + mouth > 0.003 && k.b > 0.05) {
            float3 lab = toLab(s.rgb);
            float light = lab.x / k.b, C = length(lab.yz);
            if (eye > 0.003) {
                // The white loses redness and gets a little lighter; the iris gets clearer against its own surroundings.
                float white = smoothstep(0.72, 1.0, light) * (1.0 - smoothstep(0.05, 0.11, C)), mean = 0.0, r = max(k.a * p.size.z * 0.022, 1.0);
                for (int i = 0; i < 14; i++) { float a = float(i) * 2.399963, q = sqrt((float(i) + 0.5) / 14.0) * r; mean += cbrt1(dot(max(fetch(src, int2(gid) + int2(round(float2(cos(a), sin(a)) * q))).rgb, 0.0), LUMA)); }
                mean /= 14.0;
                lab.yz *= 1.0 - 0.5 * eye * white;
                lab.x += eye * (white * 0.11 * max(1.0 - lab.x, 0.0) + (1.0 - white) * (0.55 * clamp(lab.x - mean, -0.12, 0.16) + 0.012));
                lab.yz *= 1.0 + 0.18 * eye * (1.0 - white);
            }
            if (mouth > 0.003) {
                // Teeth are light and hardly red; lips and gums are left alone.
                float tooth = mouth * smoothstep(0.66, 0.88, light) * (1.0 - smoothstep(0.05, 0.09, lab.y));
                lab.z -= max(lab.z, 0.0) * 0.68 * tooth;
                lab.y *= 1.0 - 0.4 * tooth;
                lab.x += tooth * 0.20 * max(0.97 - lab.x, 0.0);
            }
            s.rgb = max(fromLab(lab), 0.0);
        }
        dst.write(s, gid);
    }
    // Shows which skin is smoothed.
    kernel void showMask(Read src [[texture(0)]], Read paint [[texture(1)]], Read area [[texture(2)]], Read guide [[texture(3)]], Write dst [[texture(4)]],
                         constant SkinParams &p [[buffer(0)]], device const float4 *faces [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        s.rgb = mix(s.rgb, float3(0.55, 0.03, 0.10), skinArea(paint, area, guide, faces, p, gid) * 0.5);
        dst.write(s, gid);
    }
    """
}
