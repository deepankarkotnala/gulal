import CoreGraphics
import Metal
import simd

extension Engine {
    private struct LensParams { var map: PhotoMap.Packed; var size, lens, look, place, noise: SIMD4<Float> }

    /// Takes a placed piece of the photo as if through a wider aperture. `guide` is the photo as it was taken: edges and distances are found in it.
    func layLens(_ pass: Pass, _ t: Tex, guide: Tex, _ lens: Lens, photo: Photo, map: PhotoMap, whole: Tex, cleaned: Double, at: CGPoint, wait: Bool) throws -> Tex {
        let base = whole.size
        guard let m = photo.lensMap(lens, wait: wait, engine: self).map else { return t }
        let long = Double(max(base.width, base.height)), radius = photo.lensRadius(lens, m) * long
        guard radius > 0.35 else { return t }
        // How much burnt-out light there is within the reach of a disc. A lamp must shine the stronger, the further its light is spread.
        let k = 4, small = try pass.make("lensLights", m.behind.width / k + 1, m.behind.height / k + 1, [m.behind], SIMD4<Float>(Float(k), 0, 0, 0), format: .r16Float)
        let lights = try soften(pass, small, max(radius / long * Double(small.longSide) * 0.55, 0.6)), parts = [m.sharp, m.depth, m.front, m.back, m.behind, lights, m.plain]
        let out = try gpu.make(t.width, t.height), noise = photo.lensNoise(whole, engine: self) * Float(1 - 0.8 * cleaned)
        // Large pictures are done in pieces, so that the memory stays small.
        let reach = Int((radius * 1.65).rounded(.up)) + 24, side = t.width * t.height <= 9_000_000 ? max(t.width, t.height) : 2048
        for y in stride(from: 0, to: t.height, by: side) { for x in stride(from: 0, to: t.width, by: side) {
            let w = min(side, t.width - x), h = min(side, t.height - y)
            // Its blocks lie at fixed places in the photo, whatever part is on screen. Otherwise lights would flicker while it is moved.
            func start(_ p: Int, _ o: CGFloat) -> Int { let o = Int(o); return Int((Double(max(p - reach, -reach) + o) / 64).rounded(.down)) * 64 - o }
            let x0 = start(x, at.x), y0 = start(y, at.y), W = min(x + w + reach, t.width + reach) - x0, H = min(y + h + reach, t.height + reach) - y0
            func params(_ scale: Int) -> LensParams {
                LensParams(map: map.packed, size: SIMD4(Float(1 / base.width), Float(1 / base.height), Float(long), Float(scale)), lens: SIMD4(m.focus, Float(radius), Float(lens.lights / 50), Float(min(max(2.4 - lens.aperture, 0), 1) * 0.42)),
                           look: SIMD4(Float(photo.peak), Float(photo.lampGain), Float(at.x), Float(at.y)), place: SIMD4(Float(x0), Float(y0), Float(x), Float(y)), noise: SIMD4(noise, photo.lensNoise(whole, engine: self), 0, 0))
            }
            // What is behind, without the subject; and how large a disc every point becomes.
            let near = try gpu.make(W, H), discs = try gpu.make(W, H, .r16Float)
            try pass.run("lensSplit", ([t, guide] + parts + [near, discs]).map(\.texture), params(1), over: (W, H))
            var own = [near], disc = [discs]
            while min(own.last!.width, own.last!.height) > 2, own.count < 11 {
                let a = own.last!, b = disc.last!, w = (a.width + 1) / 2, h = (a.height + 1) / 2
                own.append(try pass.make("lensHalf", w, h, [a], SIMD4<Float>())); disc.append(try pass.make("lensHalf", w, h, [b], SIMD4<Float>(), format: .r16Float))
            }
            // The gap behind the subject's edge is filled from what is around it.
            var full = try pass.make("lensFill", own.last!.width, own.last!.height, [own.last!, own.last!, disc.last!], SIMD4<Float>(0, 0, 0, 0)), filled = [full]
            for i in stride(from: own.count - 2, through: 0, by: -1) { full = try pass.make("lensFill", own[i].width, own[i].height, [own[i], full, disc[i]], SIMD4<Float>(1, 0, 0, 0)); filled.insert(full, at: 0) }
            own = []; disc = []
            // Discs of up to ten pixels are drawn at every size; larger ones on smaller copies.
            var blurred: [Tex] = []
            for i in 0..<min(max(Int((log2(radius * 1.6 / 10)).rounded(.up)), 0) + 1, min(filled.count, 7)) { blurred.append(try pass.make("lensDiscs", filled[i].width, filled[i].height, [filled[i]], params(1 << i))) }
            // What stands in front of the focus becomes a soft veil that also covers what is sharp behind it.
            let step = min(max(Int((log2(radius * 1.6 / 10)).rounded(.up)), 0), filled.count - 1)
            let veil = m.nearer ? try pass.make("lensVeil", filled[step].width, filled[step].height, [filled[step]], params(1 << step)) : filled.last!
            let last = blurred.last!, levels = blurred + [Tex](repeating: last, count: 7 - blurred.count)
            var p = params(blurred.count); p.noise.z = m.nearer ? Float(1 << step) : 0
            try pass.run("lensJoin", ([t, guide] + parts + [filled[0]] + levels + [out, veil]).map(\.texture), p, over: (w, h))
        } }
        return out
    }
    private func soften(_ pass: Pass, _ t: Tex, _ sigma: Double) throws -> Tex {
        let a = try pass.make("blur", t.width, t.height, [t], SIMD4<Float>(Float(sigma), 1, 0, 0), format: .r16Float)
        return try pass.make("blur", t.width, t.height, [a], SIMD4<Float>(Float(sigma), 0, 1, 0), format: .r16Float)
    }
    /// Room to leave around the visible part.
    static func lensMargin(_ lens: Lens?, long: Double) -> Double { lens == nil ? 0 : 0.075 * 1.65 * long + 90 }
}

enum LensKernels {
    static let source = """

    // ==== Lens ================================================================================

    // size: one over width and height of the photo, its longer side in pixels, how many of its pixels one is here.
    // lens: one over the distance that is sharp, the radius of a disc at infinity, how strongly lights shine, how narrow discs get in the corners.
    // place: where this piece starts in the picture it is read from, and where the finished part goes.
    // look: white, how bright a lamp may get, where the piece lies in the photo. noise.x: how strong its noise is.
    struct LensParams { Back map; float4 size, lens, look, place, noise; };

    // x: how much of a pixel is the sharp subject. y: the radius of the disc that what is behind or beside it becomes; negative in front of the focus. z: burnt-out light around here. w: whether the background is far behind.
    static float4 lensLook(Read guide, Read sharp, Read depth, Read front, Read behindIt, Read behind, Read lights, Read plain, constant LensParams &p, int2 at) {
        float2 uv = back(p.map, float2(at) + 0.5) * p.size.xy;
        // In a noisy photo a pixel alone says little about where it belongs.
        float3 C = fetch(guide, at).rgb;
        float rough = smoothstep(0.004, 0.012, p.noise.y);
        if (rough > 0.0) { float3 m = float3(0.0); for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) m += fetch(guide, at + int2(x, y)).rgb; C = mix(C, m / 9.0, rough); }
        float3 e = enc(clamp(W2SRGB * C, 0.0, 1.0));
        float4 ks = mapped(sharp, uv), kd = mapped(depth, uv), f = mapped(front, uv), b = mapped(behindIt, uv), o = mapped(behind, uv);
        float a = clamp((dot(e, ks.rgb) + ks.a - 0.05) / 0.90, 0.0, 1.0);
        // The distance follows the edges in the photo, but only near the focus, where being sharp or not depends on it. On leaves far away that would only draw thin lines.
        float own = clamp(dot(e, kd.rgb) + kd.a, 0.0, 1.1);
        float even = mapped(plain, uv).r;
        own = mix(own, even, smoothstep(0.22, 0.42, abs(even / p.lens.x - 1.0)));
        float far = smoothstep(0.80, 0.50, own / p.lens.x);
        // Along the edge the colours decide, as far as they can tell the two sides apart. Between loose hairs, where the background shows, they take away.
        float3 d = f.rgb - b.rgb;
        float dd = max(dot(d, d), 1e-5), t = dot(C - b.rgb, d) / dd, c = clamp((t - 0.06) / 0.86, 0.0, 1.0), sure = smoothstep(0.35, 0.80, f.a);
        a = mix(a, min(a, c), b.a * sure * (0.30 + 0.60 * far));
        // Single hairs are too fine for any mask. They are found as thin lines: different from both sides, towards the colour of the hair.
        if (far > 0.02 && a < 0.97 && max(o.a, b.a) > 0.02) {
            float px = p.size.z / 6000.0, line = 0.0, floor_ = 0.004 + 40.0 * p.noise.y * p.noise.y;
            for (int k = 0; k < 2; k++) for (int i = 0; i < 8; i++) {
                float reach = max(px * (k == 0 ? 3.6 : 6.5), 1.5 + float(k)), turn = float(i) * 0.3926991;
                int2 to = int2(round(float2(cos(turn), sin(turn)) * reach));
                float3 u = fetch(guide, at + to).rgb, v = fetch(guide, at - to).rgb, m = (u + v) * 0.5, h = f.rgb - m;
                float q = max(dot(h, h), floor_ + 0.02 * dot(m, m));
                // What the noise alone could make of it doesn't count.
                float chance = 6.0 * p.noise.y * sqrt(max(dot(m, LUMA), 0.0) + 1e-4) * length(h) / q;
                line = max(line, (dot(C - m, h) / q - chance) * exp(-dot(u - v, u - v) / (0.5 * q)));
            }
            line = smoothstep(0.07, 0.65, line) * (1.0 - 0.75 * rough);
            // Where loose hair and wall are equally light, only the lines count.
            a = mix(a, max(min(a, c * sure), line), far * (1.0 - smoothstep(0.90, 0.985, a)) * smoothstep(0.0, 0.1, b.a) * o.a);
            // In a small copy they are thinner than a pixel, and what looks like one is the edge of a leaf.
            a = max(a, line * o.a * far * smoothstep(0.28, 0.60, px));
        }
        // Well inside, nothing shines through.
        a = mix(a, 1.0, smoothstep(0.80, 0.95, a) * (1.0 - smoothstep(0.0, 0.25, o.g)));
        float near = mix(own, o.r, max(o.g, smoothstep(0.93, 0.99, a)));
        return float4(a, clamp(1.0 - near / p.lens.x, -1.6, 1.0) * p.lens.y, mapped(lights, uv).r, max(far, smoothstep(0.0, 0.2, o.g)));
    }

    // Squares from all over the photo at full size. x: how much each pixel differs from its neighbours, squared. y: how light it is.
    kernel void lensCalm(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int side = int(p.y);
        int2 at = int2((float2(int2(gid) / side) + 0.5) / p.x * float2(src.get_width(), src.get_height())) - side / 2 + int2(gid) % side;
        float v[5];
        const int2 o[5] = { int2(0), int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
        for (int i = 0; i < 5; i++) v[i] = sqrt(max(dot(fetch(src, at + o[i]).rgb, LUMA), 0.0));
        float h = 4.0 * v[0] - v[1] - v[2] - v[3] - v[4];
        dst.write(float4(h * h / 20.0, v[0], 0.0, 1.0), gid);
    }
    kernel void lensLights(Read behind [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float s = 0.0;
        int k = int(p.x);
        for (int y = 0; y < k; y++) for (int x = 0; x < k; x++) s += fetch(behind, int2(gid) * k + int2(x, y)).b;
        dst.write(float4(s / float(k * k)), gid);
    }

    kernel void lensSplit(Read src [[texture(0)]], Read guide [[texture(1)]], Read sharp [[texture(2)]], Read depth [[texture(3)]], Read front [[texture(4)]], Read behindIt [[texture(5)]], Read behind [[texture(6)]], Read lights [[texture(7)]], Read plain [[texture(8)]],
                          Write own [[texture(9)]], Write disc [[texture(10)]], constant LensParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 at = clamp(int2(gid) + int2(p.place.xy), int2(0), int2(src.get_width(), src.get_height()) - 1);
        float4 v = lensLook(guide, sharp, depth, front, behindIt, behind, lights, plain, p, at);
        float3 C = fetch(src, at).rgb;
        float2 uv = back(p.map, float2(at) + 0.5) * p.size.xy;
        float r = abs(v.y), edge = mapped(behind, uv).g, px = p.size.z / 6000.0;
        // The subject itself, single hairs, and what is right beside them hold its light, so they aren't used for large discs. What is missing is filled in.
        float w = 1.0 - max(edge, max(smoothstep(0.93, 0.99, v.x), smoothstep(0.03, 0.15, v.x) * v.w)) * smoothstep(1.0 * px + 0.3, 4.0 * px + 0.7, r);
        // A lamp is far brighter than the photo could record. Only that lets it become a bright disc.
        float top = max(C.r, max(C.g, C.b)), lamp = smoothstep(0.80, 1.0, top) * smoothstep(1.5, 5.0, r);
        if (lamp > 0.0) {
            // It stands in something much darker. A white cloud or a wall in the sun doesn't, and must not begin to glow. At night, much may be lit around it.
            float sum = 0.0, n = 0.0, night = smoothstep(4.0, 16.0, p.look.y);
            for (int i = 0; i < 16; i++) {
                float t = float(i) * 2.399963, q = r * (0.7 + 0.12 * float(i));
                int2 to = at + int2(round(float2(cos(t), sin(t)) * q));
                float3 k = max(fetch(src, to).rgb, 0.0);
                // The sharp subject in front says nothing about it: the sky beside dark hair isn't a lamp.
                float4 own = mapped(sharp, back(p.map, float2(to) + 0.5) * p.size.xy);
                float m = max(k.r, max(k.g, k.b)), dim = (1.0 - smoothstep(0.65, 0.90, m)) * (1.0 - clamp(dot(enc(clamp(W2SRGB * fetch(guide, to).rgb, 0.0, 1.0)), own.rgb) + own.a, 0.0, 1.0));
                sum += m * dim; n += dim;
            }
            // By day it is small, too: nearly everything around it is darker. The sky beside a tree isn't.
            lamp *= mix(smoothstep(7.0, 11.0, n), 1.0, night) * (1.0 - smoothstep(mix(0.22, 0.60, night), mix(0.50, 1.10, night), n > 0.05 ? sum / n : 1.0 - 0.6 * night));
        }
        float gain = clamp(0.42 * p.lens.z / max(v.z, 0.004), 1.0, p.look.y);
        C *= 1.0 + (gain - 1.0) * lamp;
        own.write(float4(C * w, w), gid);
        // What is filled in lies behind the subject, so it can never cover it.
        disc.write(float4(v.x > 0.3 ? max(v.y, 0.0) : v.y), gid);
    }
    kernel void lensHalf(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 o = int2(gid) * 2;
        dst.write((fetch(src, o) + fetch(src, o + int2(1, 0)) + fetch(src, o + int2(0, 1)) + fetch(src, o + int2(1, 1))) * 0.25, gid);
    }
    // p.x: whether there is a smaller copy to take missing parts from
    kernel void lensFill(Read own [[texture(0)]], Read parent [[texture(1)]], Read disc [[texture(2)]], Write dst [[texture(3)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = own.read(gid);
        float3 c = s.a > 1e-4 ? s.rgb / s.a : float3(0.0);
        if (p.x > 0.5) c = mix(between(parent, (float2(gid) + 0.5) * 0.5).rgb, c, smoothstep(0.0, 0.5, s.a));
        dst.write(float4(c, disc.read(gid).r), gid);
    }
    // Every pixel gathers the discs that reach it. What is further away can't shine over what stands in front of it.
    kernel void lensDiscs(Read src [[texture(0)]], Write dst [[texture(1)]], constant LensParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = src.read(gid);
        float s = p.size.w, r = abs(c.a) / s;
        float least = s > 1.5 ? 3.6 : 0.3;
        if (r < least || r > 10.6) {
            // Discs of this size belong to another copy. But where the distance jumps, the enlarging reads across the border, so what lies right beside it is needed too.
            bool needed = false;
            for (int y = -2; y <= 2 && !needed; y++) for (int x = -2; x <= 2; x++) { float n = abs(fetch(src, int2(gid) + int2(x, y)).a) / s; if (n >= least && n <= 10.6) { needed = true; break; } }
            if (!needed || r < 0.3) { dst.write(c, gid); return; }
            r = min(r, 10.6);
        }
        // Towards the corners the barrel of a lens cuts the discs into lens shapes.
        float2 uv = back(p.map, (float2(gid) + 0.5) * s + p.place.xy) * p.size.xy, off = (uv - 0.5) * 2.0 * p.lens.w;
        float cut = smoothstep(2.0, 5.0, r);
        int R = int(ceil(r + 0.5));
        // What stands in front of this place covers a part of it, as large as the share of its discs that reach here. Behind that shows what is at this distance or further.
        float4 before = float4(0.0), rest = float4(0.0);
        float whole = 0.0, open = 0.0;
        for (int y = -R; y <= R; y++) for (int x = -R; x <= R; x++) {
            float2 v = float2(x, y);
            float d = length(v);
            if (d > r + 0.5) continue;
            float4 q = fetch(src, int2(gid) + int2(x, y));
            float through = cut > 0.0 ? mix(1.0, clamp((1.0 - length(v / r - off)) * r + 0.8, 0.0, 1.0), cut) : 1.0, all = clamp(r - d + 0.5, 0.0, 1.0);
            whole += all; open += all * through;
            float nearer = smoothstep(0.03, 0.12, (c.a - q.a) / max(abs(c.a), 0.5)), l = max(min(abs(q.a) / s, r), 0.56);
            before += float4(q.rgb, 1.0) * (nearer * through * clamp(l - d + 0.5, 0.0, 1.0) / (3.14159 * l * l));
            rest += float4(q.rgb, 1.0) * ((1.0 - nearer) * through * all);
        }
        float covered = min(before.a * whole / max(open, 1e-3), 1.0);
        if (rest.a < 1e-3) covered = 1.0;
        float3 one = before.a > 1e-5 ? before.rgb / before.a : c.rgb, two = rest.a > 1e-3 ? rest.rgb / rest.a : c.rgb;
        dst.write(float4(mix(two, one, before.a > 1e-5 ? covered : 0.0), c.a), gid);
    }
    // The discs of everything in front of the focus, over whatever is behind. Alpha: how much they cover.
    kernel void lensVeil(Read src [[texture(0)]], Write dst [[texture(1)]], constant LensParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float s = p.size.w;
        float4 sum = float4(0.0);
        for (int y = -10; y <= 10; y++) for (int x = -10; x <= 10; x++) {
            float4 q = fetch(src, int2(gid) + int2(x, y));
            float r = -q.a / s;
            if (r < 0.4) continue;
            r = max(r, 0.7);
            sum += float4(q.rgb, 1.0) * (clamp(r - length(float2(x, y)) + 0.5, 0.0, 1.0) / (3.14159 * r * r) * smoothstep(0.4, 1.0, r));
        }
        // Premultiplied, so that it can be enlarged.
        float a = min(sum.a, 1.0);
        dst.write(sum.a > 1e-4 ? float4(sum.rgb / sum.a * a, a) : float4(0.0), gid);
    }
    // Enlarges smoothly, without the diamond shapes of a simple enlargement.
    static float4 smoothly4(Read t, float2 p) {
        p -= 0.5;
        float2 i = floor(p), f = p - i;
        float4 sum = float4(0.0);
        float2 w[4] = { (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0, (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0, (1.0 + 3.0 * f + 3.0 * f * f - 3.0 * f * f * f) / 6.0, f * f * f / 6.0 };
        for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += fetch(t, int2(i) + int2(x - 1, y - 1)) * w[x].x * w[y].y;
        return sum;
    }
    static float3 smoothly(Read t, float2 p) { return smoothly4(t, p).rgb; }
    kernel void lensJoin(Read src [[texture(0)]], Read guide [[texture(1)]], Read sharp [[texture(2)]], Read depth [[texture(3)]], Read front [[texture(4)]], Read behindIt [[texture(5)]], Read behind [[texture(6)]], Read lights [[texture(7)]], Read plain [[texture(8)]],
                         Read filled [[texture(9)]], array<texture2d<float, access::read>, 7> level [[texture(10)]], Write dst [[texture(17)]], Read veil [[texture(18)]], constant LensParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 at = int2(gid) + int2(p.place.zw), q = at - int2(p.place.xy);
        float4 s = fetch(src, at);
        float4 v = lensLook(guide, sharp, depth, front, behindIt, behind, lights, plain, p, at);
        float r = abs(v.y), a = v.x;
        float x = clamp(log2(max(r, 1e-3) / 10.0) + 1.0, 0.0, p.size.w - 1.0), f = smoothstep(0.62, 0.98, fract(x));
        int k = int(x);
        float2 c = float2(q) + 0.5;
        float3 B = float3(0.0);
        for (int i = 0; i < 7; i++) {
            float w = i == k ? 1.0 - f : i == k + 1 ? f : 0.0;
            if (w > 0.0) B += w * (i == 0 ? fetch(level[i], q).rgb : smoothly(level[i], c / float(1 << i)));
        }
        // The subject's own share of the light, without what shines through from behind.
        float2 uv = back(p.map, float2(at) + 0.5) * p.size.xy;
        float3 most = mix(a * (mapped(front, uv).rgb * 1.8 + 0.03), float3(1e4), smoothstep(0.86, 0.985, a));
        float3 own = clamp(s.rgb - (1.0 - a) * fetch(filled, q).rgb, 0.0, most);
        // Discs average the noise away. A background without any next to a person with some looks cut out, so it gets as much back as the photo had.
        float2 g = float2(at) + p.look.zw;
        float white = fract(sin(dot(g, float2(12.9898, 78.233))) * 43758.5453) + fract(sin(dot(g, float2(39.3468, 11.135))) * 24634.6345) - 1.0;
        float3 L = sqrt(max(B, 0.0));
        B = max(L + white * 2.45 * p.noise.x * (0.35 + 0.65 * smoothstep(0.02, 0.35, L)) * smoothstep(0.5, 2.5, r), 0.0); B *= B;
        float3 all = mix(s.rgb, own + (1.0 - a) * B, smoothstep(0.35, 1.1, r));
        if (p.noise.z > 0.5) { float4 w = smoothly4(veil, c / p.noise.z); all = all * (1.0 - w.a) + w.rgb; }
        dst.write(float4(all, s.a), uint2(at));
    }
    """
}
