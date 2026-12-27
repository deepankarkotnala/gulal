import simd

/// The GPU programs. macOS compiles them at launch, so building the app needs no extra tools.
/// Every value a kernel takes is packed in float4s, so Swift and Metal always agree on the layout.
enum Kernels {
    static func metal(_ m: ColorMath.M3) -> String {
        let c = [m.columns.0, m.columns.1, m.columns.2]
        return "float3x3(" + c.map { "float3(\($0.x), \($0.y), \($0.z))" }.joined(separator: ", ") + ")"
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    typedef texture2d<float, access::read> Read;
    typedef texture2d<float, access::write> Write;

    constant float3 LUMA = float3(\(ColorMath.luma.x), \(ColorMath.luma.y), \(ColorMath.luma.z));
    constant float3x3 W2LMS = \(metal(ColorMath.workToLMS));
    constant float3x3 LMS2W = \(metal(ColorMath.lmsToWork));
    constant float3x3 LMS2LAB = \(metal(ColorMath.lmsToLab));
    constant float3x3 LAB2LMS = \(metal(ColorMath.labToLMS));
    constant float3x3 W2SRGB = \(metal(ColorMath.workToSRGB));
    constant float3x3 SRGB2W = \(metal(ColorMath.srgbToWork));
    constant float3x3 W2P3 = \(metal(ColorMath.workToP3));
    constant float3x3 P32W = \(metal(ColorMath.workToP3.inverse));
    constant float3x3 W2ADOBE = \(metal(ColorMath.workToAdobe));
    constant float3x3 ADOBE2W = \(metal(ColorMath.workToAdobe.inverse));
    constant float3x3 W2SG3C = \(metal(ColorMath.workToSGamut3Cine));

    static float3 cbrt3(float3 v) { return sign(v) * pow(abs(v), 1.0 / 3.0); }
    static float cbrt1(float v) { return pow(max(v, 0.0), 1.0 / 3.0); }
    static float3 toLab(float3 c) { return LMS2LAB * cbrt3(W2LMS * c); }
    static float3 fromLab(float3 c) { float3 l = LAB2LMS * c; return LMS2W * (l * l * l); }
    static float3 enc(float3 x) {
        float3 a = abs(x);
        return sign(x) * select(1.055 * pow(a, 1.0 / 2.4) - 0.055, 12.92 * a, a <= 0.0031308);
    }
    static float3 dec(float3 x) {
        float3 a = abs(x);
        return sign(x) * select(pow((a + 0.055) / 1.055, 2.4), a / 12.92, a <= 0.04045);
    }
    static float4 fetch(Read t, int2 p) {
        return t.read(uint2(clamp(p, int2(0), int2(t.get_width(), t.get_height()) - 1)));
    }
    /// Smooth lookup in a small map; `uv` runs 0...1 over the whole map.
    static float4 mapped(Read t, float2 uv) {
        float2 q = uv * float2(t.get_width(), t.get_height()) - 0.5;
        float2 i = floor(q), f = q - i;
        int2 p = int2(i);
        return mix(mix(fetch(t, p), fetch(t, p + int2(1, 0)), f.x), mix(fetch(t, p + int2(0, 1)), fetch(t, p + int2(1, 1)), f.x), f.y);
    }

    // From a pixel back to the original photo, perspective included. Packed by PhotoMap.
    struct Back { float4 m, offset, w; };
    static float2 back(constant Back &b, float2 o) { return (float2(b.m.x * o.x + b.m.y * o.y, b.m.z * o.x + b.m.w * o.y) + b.offset.xy) / (b.w.x * o.x + b.w.y * o.y + b.w.z); }

    // ---- Geometry and scaling ----------------------------------------------------------------

    static float4 cubicWeights(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
    }
    struct PlaceParams { Back map; float4 exact; };      // exact.x: 1 = whole pixels, no resampling
    kernel void place(Read src [[texture(0)]], Write dst [[texture(1)]], constant PlaceParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 q = back(p.map, float2(gid) + 0.5);
        if (p.exact.x > 0.5) { dst.write(fetch(src, int2(floor(q))), gid); return; }
        // Bicubic: the usual bilinear method visibly softens a straightened photo.
        q -= 0.5;
        float2 i = floor(q);
        float4 wx = cubicWeights(q.x - i.x), wy = cubicWeights(q.y - i.y), sum = float4(0.0);
        for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += fetch(src, int2(i) + int2(x - 1, y - 1)) * wx[x] * wy[y];
        dst.write(float4(max(sum.rgb, 0.0), saturate(sum.a)), gid);
    }

    static float lanczos(float x) {
        x = abs(x);
        if (x < 1e-4) return 1.0;
        if (x >= 3.0) return 0.0;
        float a = M_PI_F * x;
        return 3.0 * sin(a) * sin(a / 3.0) / (a * a);
    }
    // One direction at a time, in linear light. p: scale, 0 = across / 1 = down
    kernel void resize(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        bool down = p.y > 0.5;
        float center = (float(down ? gid.y : gid.x) + 0.5) / p.x;
        float widen = max(1.0, 1.0 / p.x), reach = 3.0 * widen;
        int a = int(ceil(center - reach - 0.5)), b = int(floor(center + reach - 0.5));
        float4 sum = float4(0.0);
        float total = 0.0;
        for (int i = a; i <= b; i++) {
            float w = lanczos((float(i) + 0.5 - center) / widen);
            sum += fetch(src, down ? int2(gid.x, i) : int2(i, gid.y)) * w;
            total += w;
        }
        sum /= total;
        dst.write(float4(max(sum.rgb, 0.0), saturate(sum.a)), gid);
    }

    // Gaussian blur, one direction at a time. p: sigma, direction x, direction y
    kernel void blur(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int r = int(ceil(p.x * 3.0));
        int2 d = int2(p.yz);
        float k = -0.5 / (p.x * p.x);
        float4 sum = fetch(src, int2(gid));
        float total = 1.0;
        for (int i = 1; i <= r; i++) {
            float w = exp(k * float(i * i));
            sum += (fetch(src, int2(gid) + d * i) + fetch(src, int2(gid) - d * i)) * w;
            total += 2.0 * w;
        }
        dst.write(sum / total, gid);
    }

    // ---- Edge-aware maps ---------------------------------------------------------------------

    struct Light { float4 r, g, b; };
    static float3 lit(constant Light &m, float3 c) { return float3(dot(c, m.r.xyz), dot(c, m.g.xyz), dot(c, m.b.xyz)); }

    // r: perceptual lightness. g: darkest channel, used to find haze.
    kernel void guidePlane(Read src [[texture(0)]], Write dst [[texture(1)]], constant Light &m [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float3 c = max(lit(m, src.read(gid).rgb), 0.0);
        dst.write(float4(cbrt1(dot(c, LUMA)), min(c.r, min(c.g, c.b)), 0.0, 1.0), gid);
    }
    kernel void squaredDifference(Read a [[texture(0)]], Read b [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 d = a.read(gid).rg - b.read(gid).rg;
        dst.write(float4(d * d, 0.0, 1.0), gid);
    }
    // Self-guided filter: flat areas follow the average, edges follow the photo, so no halos.
    // Result: slope and offset for lightness (xy) and for haze (zw).
    kernel void guideFit(Read mean [[texture(0)]], Read var [[texture(1)]], Write dst [[texture(2)]], constant float4 &eps [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 v = var.read(gid).rg, a = v / (v + eps.xy), b = mean.read(gid).rg * (1.0 - a);
        dst.write(float4(a.x, b.x, a.y, b.y), gid);
    }

    // ---- Light, colour and look, in one pass -------------------------------------------------

    static float3 localTone(float3 s, float4 wide, float2 fine, float4 tone, float dehaze) {
        float3 c = s;
        if (dehaze != 0.0) {
            float d = max(min(c.r, min(c.g, c.b)), 0.0);
            float veil = clamp(min(wide.z * d + wide.w, d * 1.05 + 0.002), 0.0, 0.95);
            if (dehaze > 0.0) {
                float k = dehaze * 0.62 * veil;
                c = max(mix(s, (c - k) / (1.0 - k), 1.0 - 0.35 * veil), 0.0);
            } else {
                c = mix(c, float3(0.72), -dehaze * 0.42 * (0.35 + 0.65 * veil));
            }
        }
        float L = cbrt1(dot(max(c, 0.0), LUMA));
        float base = max(wide.x * L + wide.y, 0.0), detail = L - base, B = base;

        float q = saturate(B), up = 1.0 - q;
        B += tone.y * (tone.y > 0.0 ? 6.5 : 4.6) * q * q * up * up * up * up;           // shadows
        float t = max(base - 0.45, 0.0);
        if (tone.x < 0.0) { B += tone.x * 0.47 * t * t / (1.0 + 0.35 * t); }             // highlights
        else { B += tone.x * 1.1 * t * max(1.0 - base, 0.0); }

        float m = (base - 0.55) / 0.6, mid = saturate(1.0 - m * m);
        float gain = 1.0 + tone.z * (tone.z > 0.0 ? 0.95 : 0.6) * (0.25 + 0.75 * mid);   // clarity
        float N = max(B + detail * gain + (L - (fine.x * L + fine.y)) * tone.w * 1.1, 0.0);
        float ratio = L > 1e-4 ? N / L : 1.0;
        return c * min(ratio * ratio * ratio, 60.0);
    }

    // The global tone curve. Applied to the largest and smallest channel, with the middle one kept in
    // proportion, which holds hue steady (reds stay red instead of drifting to orange).
    // table: x = overall curve, yzw = red, green, blue curves.
    static float3 toneCurve(float3 s, device const float4 *table, float n, float top, bool channels) {
        float3 c = max(s, 0.0);
        float lo = min(c.r, min(c.g, c.b)), hi = max(c.r, max(c.g, c.b));
        float2 f = clamp(enc(float3(lo, hi, 0.0)).xy / top, 0.0, 1.0) * (n - 1.0);
        float2 i = min(floor(f), n - 2.0);
        f -= i;
        float nl = mix(table[int(i.x)].x, table[int(i.x) + 1].x, f.x), nh = mix(table[int(i.y)].x, table[int(i.y) + 1].x, f.y);
        float2 o = dec(float3(nl, nh, 0.0)).xy;
        float3 r = (hi - lo) > 1e-6 ? o.x + (c - lo) * ((o.y - o.x) / (hi - lo)) : float3(o.y);
        if (channels) {
            float3 g = clamp(enc(r), 0.0, 1.0) * (n - 1.0), k = min(floor(g), n - 2.0);
            g -= k;
            r = dec(float3(mix(table[int(k.r)].y, table[int(k.r) + 1].y, g.r), mix(table[int(k.g)].z, table[int(k.g) + 1].z, g.g),
                           mix(table[int(k.b)].w, table[int(k.b) + 1].w, g.b)));
        }
        return r;
    }

    // p: vibrance, saturation, balance.  Wheels: a, b, lightness.
    static float3 colorAdjust(float3 s, device const float4 *hues, float3 p, bool mixer, float3 sTint, float3 mTint, float3 hTint) {
        float3 lab = toLab(s);
        float C = length(lab.yz);
        float h = C > 1e-6 ? atan2(lab.z, lab.y) : 0.0;        // a pure grey has no hue, and atan2(0, 0) is not a number
        if (mixer) {
            float x = fract(h / (2.0 * M_PI_F) + 1.0) * 360.0, i = clamp(floor(x), 0.0, 359.0);
            float3 m = mix(hues[int(i)].xyz, hues[int(i) + 1].xyz, x - i);
            float w = smoothstep(0.008, 0.05, C);              // leave greys alone
            h += m.x * w * 0.52;
            lab.x *= 1.0 + m.z * 0.38 * smoothstep(0.0, 0.14, C);
            C *= max(1.0 + m.y * w * (m.y > 0.0 ? 0.9 : 1.0), 0.0);
        }
        if (p.x != 0.0) {
            float room = 1.0 - smoothstep(0.04, 0.26, C);      // acts on muted colours first
            float dh = atan2(sin(h - 0.98), cos(h - 0.98));    // 56 degrees: skin
            float skin = 1.0 - 0.55 * exp(-dh * dh / 0.16);
            C *= 1.0 + p.x * (p.x > 0.0 ? 0.85 * skin * (0.15 + 0.85 * room) : 0.8 * (0.3 + 0.7 * room));
        }
        C *= max(1.0 + p.y, 0.0);
        lab.y = C * cos(h);
        lab.z = C * sin(h);
        float L = saturate(lab.x), shift = p.z * 0.22;
        float ws = 1.0 - smoothstep(0.08, 0.62 - shift, L), wh = smoothstep(0.48 - shift, 0.98, L), wm = (1.0 - ws) * (1.0 - wh);
        float3 add = ws * sTint + wm * mTint + wh * hTint;
        lab.x = max(lab.x + add.z * (1.0 - 0.5 * L), 0.0);
        lab.yz += add.xy * smoothstep(-0.02, 0.18, L);         // pure black stays neutral
        return fromLab(lab);
    }

    static float3 lutCell(device const float4 *t, int3 i, int n) { return t[i.r + (i.g + i.b * n) * n].rgb; }
    // Tetrahedral interpolation: keeps greys neutral and gradients smooth between LUT entries.
    static float3 tetra(device const float4 *t, float3 x, int n) {
        float3 f = clamp(x, 0.0, 1.0) * float(n - 1), fl = min(floor(f), float(n - 2));
        int3 i = int3(fl), a, b;
        f -= fl;
        float3 w;
        if (f.r >= f.g) {
            if (f.g >= f.b)      { a = int3(1,0,0); b = int3(1,1,0); w = f.rgb; }
            else if (f.r >= f.b) { a = int3(1,0,0); b = int3(1,0,1); w = f.rbg; }
            else                 { a = int3(0,0,1); b = int3(1,0,1); w = f.brg; }
        } else {
            if (f.b >= f.g)      { a = int3(0,0,1); b = int3(0,1,1); w = f.bgr; }
            else if (f.b >= f.r) { a = int3(0,1,0); b = int3(0,1,1); w = f.gbr; }
            else                 { a = int3(0,1,0); b = int3(1,1,0); w = f.grb; }
        }
        return lutCell(t, i, n) * (1.0 - w.x) + lutCell(t, i + a, n) * (w.x - w.y) + lutCell(t, i + b, n) * (w.y - w.z) + lutCell(t, i + 1, n) * w.z;
    }
    static float3 slog3(float3 x) {
        return select((x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0, (420.0 + log10((max(x, 0.0) + 0.01) / 0.19) * 261.5) / 1023.0, x >= 0.01125);
    }
    // space: 0 Photery wide, 1 sRGB, 2 Rec.709 video, 3 S-Log3
    static float3 applyLUT(float3 s, device const float4 *table, int n, float strength, int space) {
        if (space == 0) {
            float3 e = enc(clamp(s, 0.0, 1.0));
            return dec(mix(e, tetra(table, e, n), strength));
        }
        float3 c = W2SRGB * s, inside = clamp(c, 0.0, 1.0), o;
        if (space == 1)      { o = dec(tetra(table, enc(inside), n)); }
        else if (space == 2) { o = pow(max(tetra(table, pow(inside, 1.0 / 2.4), n), 0.0), 2.4); }
        else                 { o = pow(max(tetra(table, slog3(W2SG3C * s * 0.9), n), 0.0), 2.4); }
        // An sRGB LUT cannot see colours outside sRGB. Carry them through in proportion to how much
        // colour the LUT itself keeps (so black-and-white LUTs still give pure black and white).
        if (space < 3) {
            float ci = max(inside.r, max(inside.g, inside.b)) - min(inside.r, min(inside.g, inside.b));
            float co = max(o.r, max(o.g, o.b)) - min(o.r, min(o.g, o.b));
            o += (c - inside) * clamp(co / max(ci, 1e-4), 0.0, 1.0);
        }
        return SRGB2W * dec(mix(enc(c), enc(o), strength));
    }

    struct DevelopParams {
        Light light;
        float4 tone;        // highlights, shadows, clarity, texture
        float4 use;         // local tone, tone curve, colour, look
        float4 curve;       // table size, top, channel curves, dehaze
        float4 color;       // vibrance, saturation, balance, mixer
        float4 sTint, mTint, hTint;
        float4 lut;         // size, strength, space
        float4 place;       // where this texture sits in the uncropped photo: x, y, width, height
    };
    kernel void develop(Read src [[texture(0)]], Read wide [[texture(1)]], Read fine [[texture(2)]], Write dst [[texture(3)]],
                        constant DevelopParams &p [[buffer(0)]], device const float4 *table [[buffer(1)]], device const float4 *hues [[buffer(2)]],
                        device const float4 *cube [[buffer(3)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float3 c = lit(p.light, s.rgb);
        if (p.use.x > 0.5) {
            float2 uv = (float2(gid) + 0.5 + p.place.xy) / p.place.zw;
            c = localTone(c, mapped(wide, uv), p.tone.w != 0.0 ? mapped(fine, uv).xy : float2(1.0, 0.0), p.tone, p.curve.w);
        }
        if (p.use.y > 0.5) c = toneCurve(c, table, p.curve.x, p.curve.y, p.curve.z > 0.5);
        if (p.use.z > 0.5) c = colorAdjust(c, hues, p.color.xyz, p.color.w > 0.5, p.sTint.xyz, p.mTint.xyz, p.hTint.xyz);
        if (p.use.w > 0.5) c = applyLUT(c, cube, int(p.lut.x), p.lut.y, int(p.lut.z));
        dst.write(float4(c, s.a), gid);
    }

    // ---- Detail ------------------------------------------------------------------------------

    // Purple and green seams along hard edges, which lenses add. p: strength, reach in pixels
    kernel void defringe(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float3 lab = toLab(s.rgb);
        float C = length(lab.yz);
        if (C > 0.015) {
            float lo = lab.x, hi = lab.x;
            for (int k = 0; k < 16; k++) {
                float a = float(k) * 0.7853982, r = p.y * (k < 8 ? 1.0 : 2.2);
                float L = cbrt1(dot(max(fetch(src, int2(gid) + int2(round(float2(cos(a), sin(a)) * r))).rgb, 0.0), LUMA));
                lo = min(lo, L); hi = max(hi, L);
            }
            float h = atan2(lab.z, lab.y), purple = atan2(sin(h + 0.84), cos(h + 0.84)), green = atan2(sin(h - 2.62), cos(h - 2.62));     // 312 and 150 degrees
            float band = max(exp(-purple * purple / 0.44), 0.75 * exp(-green * green / 0.27));
            lab.yz *= 1.0 - p.x * 0.95 * band * smoothstep(0.16, 0.42, hi - lo) * smoothstep(0.015, 0.05, C);
        }
        dst.write(float4(max(fromLab(lab), 0.0), s.a), gid);
    }

    // p: luminance strength, colour strength, sample spacing in pixels
    kernel void labPlane(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        dst.write(float4(toLab(s.rgb), s.a), gid);
    }
    kernel void denoise(Read lab [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 xy = int2(gid);
        float4 here = lab.read(gid);
        float3 c = here.rgb, sum = float3(0.0);
        float sl = 0.006 + 0.045 * p.x, sc = 0.012 + 0.07 * p.y;
        float gl = 1.0 / (2.0 * sl * sl), gc = 1.0 / (2.0 * sc * sc);
        float2 total = float2(0.0);
        for (int y = -3; y <= 3; y++) for (int x = -3; x <= 3; x++) {
            float2 o = float2(x, y);
            float r2 = dot(o, o);
            float3 near = fetch(lab, xy + int2(round(o * p.z))).rgb, far = fetch(lab, xy + int2(round(o * p.z * 2.0))).rgb;
            float dl = near.x - c.x, dw = far.x - c.x;
            float2 dc = far.yz - c.yz;
            float wl = exp(-r2 / 6.0 - dl * dl * gl), wc = exp(-r2 / 9.0 - dot(dc, dc) * gc - dw * dw * 90.0);
            sum += float3(near.x * wl, far.yz * wc);
            total += float2(wl, wc);
        }
        float3 r = float3(mix(c.x, sum.x / total.x, saturate(p.x * 1.6)), mix(c.yz, sum.yz / total.y, saturate(p.y * 2.0)));
        dst.write(float4(fromLab(r), here.a), gid);
    }

    kernel void lightness(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        dst.write(float4(cbrt1(dot(src.read(gid).rgb, LUMA)), 0.0, 0.0, 1.0), gid);
    }
    kernel void absoluteDifference(Read a [[texture(0)]], Read b [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        dst.write(float4(abs(a.read(gid).r - b.read(gid).r), 0.0, 0.0, 1.0), gid);
    }
    // p: amount, masking
    kernel void sharpen(Read src [[texture(0)]], Read soft [[texture(1)]], Read activity [[texture(2)]], Write dst [[texture(3)]],
                        constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float L = cbrt1(dot(s.rgb, LUMA));
        float mask = p.y > 0.0 ? smoothstep(p.y * 0.006, p.y * 0.028 + 0.0005, activity.read(gid).r) : 1.0;
        float k = 0.11 * tanh(clamp((L - soft.read(gid).r) * p.x * mask / 0.11, -8.0, 8.0));     // stops bright and dark outlines
        float r = L > 1e-4 ? max(L + k, 0.0) / L : 1.0;
        dst.write(float4(s.rgb * min(r * r * r, 8.0), s.a), gid);
    }

    // ---- Effects -----------------------------------------------------------------------------

    kernel void brightParts(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float3 c = max(src.read(gid).rgb, 0.0);
        dst.write(float4(c * smoothstep(0.45, 0.95, cbrt1(dot(c, LUMA))), 1.0), gid);
    }

    static float2 random2(int2 q) {
        uint2 v = uint2(q + 1048576);
        v = v * 1664525u + 1013904223u;
        v.x += v.y * 1664525u; v.y += v.x * 1664525u;
        v = v ^ (v >> 16u);
        v.x += v.y * 1664525u; v.y += v.x * 1664525u;
        v = v ^ (v >> 16u);
        return float2(v & 0xffffffu) / 16777216.0;
    }
    static float gaussian(int2 q) {
        float2 u = random2(q);
        return sqrt(-2.0 * log(max(u.x, 1e-6))) * cos(6.2831853 * u.y);
    }
    static float smoothNoise(float2 p) {
        float2 i = floor(p), f = p - i;
        f = f * f * (3.0 - 2.0 * f);
        int2 q = int2(i);
        return mix(mix(gaussian(q), gaussian(q + int2(1, 0)), f.x), mix(gaussian(q + int2(0, 1)), gaussian(q + int2(1, 1)), f.x), f.y) * 1.45;
    }

    struct EffectParams {
        float4 frame;       // position of this texture in the cropped picture (xy) and the picture's size (zw)
        float4 vignette;    // amount, midpoint, feather, glow
        float4 grain;       // amount, cell in pixels
    };
    kernel void effects(Read src [[texture(0)]], Read tight [[texture(1)]], Read broad [[texture(2)]], Write dst [[texture(3)]],
                        constant EffectParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float3 c = s.rgb;
        float2 xy = float2(gid) + 0.5 + p.frame.xy, uv = xy / p.frame.zw;
        if (p.vignette.w > 0.0) {
            float3 g = saturate((mapped(tight, uv).rgb * 0.55 + mapped(broad, uv).rgb * 0.75) * p.vignette.w);
            c += g * max(1.0 - c, 0.0);
        }
        if (p.vignette.x != 0.0) {
            float r = length(uv * 2.0 - 1.0) / 1.41421356;
            float start = mix(0.05, 0.85, p.vignette.y), m = smoothstep(start, start + mix(0.08, 0.95, p.vignette.z), r);
            if (p.vignette.x < 0.0) {
                float keep = 0.35 * smoothstep(0.75, 1.0, cbrt1(dot(c, LUMA)));
                c *= exp2(p.vignette.x * 2.6 * m * (1.0 - keep));
            } else { c = mix(c, float3(1.0), p.vignette.x * m * 0.85); }
        }
        if (p.grain.x > 0.0) {
            float2 q = xy / p.grain.y, rot = float2(q.x * 0.8 - q.y * 0.6, q.x * 0.6 + q.y * 0.8);
            float n = smoothNoise(q) * 0.62 + smoothNoise(rot * 2.03 + 91.7) * 0.38;
            n *= min(1.0, p.grain.y * 1.4);                    // grain finer than a pixel averages out
            float L = cbrt1(dot(c, LUMA)), e = (L - 0.55) / 0.5;
            float w = 0.22 + 0.78 * saturate(1.0 - e * e);
            float r = L > 1e-4 ? max(L + n * p.grain.x * 0.05 * w * smoothstep(0.0, 0.15, L), 0.0) / L : 1.0;
            c *= min(r * r * r, 8.0);
        }
        dst.write(float4(c, s.a), gid);
    }

    struct TextParams {
        float4 ink;         // position of the lettering in this texture, its scale
        float4 shade;       // the same for the shadow
        float4 color;       // linear colour, opacity
        float4 more;        // shadow strength
    };
    kernel void drawText(Read src [[texture(0)]], texture2d<float> ink [[texture(1)]], texture2d<float> shade [[texture(2)]], Write dst [[texture(3)]],
                         constant TextParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        constexpr sampler smp(coord::pixel, filter::linear, address::clamp_to_zero);
        float4 s = src.read(gid);
        float2 xy = float2(gid) + 0.5;
        float a = ink.sample(smp, (xy - p.ink.xy) / p.ink.z).r * p.color.w;
        float d = shade.sample(smp, (xy - p.shade.xy) / p.shade.z).r;
        float3 c = s.rgb * (1.0 - saturate(d * 1.5) * p.more.x * 0.8 * p.color.w);
        dst.write(float4(mix(c, p.color.rgb, a), max(s.a, a)), gid);
    }

    // ---- Output ------------------------------------------------------------------------------

    static float3 toSpace(float3 c, int s) { return s == 0 ? W2SRGB * c : (s == 1 ? W2P3 * c : W2ADOBE * c); }
    static float3 fromSpace(float3 c, int s) { return s == 0 ? SRGB2W * c : (s == 1 ? P32W * c : ADOBE2W * c); }
    static float3 encodeFor(float3 c, int s) { return s == 2 ? pow(max(c, 0.0), 1.0 / 2.19921875) : enc(c); }

    // Cuts off what the file itself can't hold. p: rows into its colours, rows back, brightest value
    struct KeepParams { float4 a, b, c, d, e, f, top; };
    kernel void keepInside(texture2d<float, access::read_write> t [[texture(0)]], constant KeepParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = t.read(gid);
        float3 c = float3(dot(p.a.xyz, s.rgb), dot(p.b.xyz, s.rgb), dot(p.c.xyz, s.rgb)), k = clamp(c, 0.0, p.top.x);
        if (any(k != c)) t.write(float4(dot(p.d.xyz, k), dot(p.e.xyz, k), dot(p.f.xyz, k), s.a), gid);
    }

    // Finds how far the strongest colours lie outside the output space: counts them in 64 steps, starting just above 1 because of rounding.
    kernel void gamutReach(Read src [[texture(0)]], constant float4 &p [[buffer(0)]], device atomic_uint *reach [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float3 c = toSpace(src.read(gid).rgb, int(p.x));
        float a = max(c.r, max(c.g, c.b));
        float d = a > 0.05 ? (a - min(c.r, min(c.g, c.b))) / a : 0.0;
        if (d > 1.006) atomic_fetch_add_explicit(&reach[4 + min(int((d - 1.006) * 100.0), 63)], 1u, memory_order_relaxed);
    }
    // The range that holds all but 1 in 5000 pixels.
    kernel void gamutLimit(constant float4 &p [[buffer(0)]], device uint *count [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float left = max(p.x / 5000.0, 3.0), limit = 1.0;
        for (int i = 63; i >= 0; i--) { left -= float(count[4 + i]); if (left < 0.0) { limit = 1.006 + float(i + 1) * 0.01; break; } }
        count[0] = as_type<uint>(limit);
    }
    // Fits colours that the output cannot show (deep reds, marigold, turquoise) by easing them in,
    // so fabric keeps its folds and embroidery instead of turning into one flat patch.
    // Photos whose colours already fit are left exactly as they are.
    static float3 fitGamut(float3 work, int space, float measured) {
        float3 c = toSpace(work, space);
        float a = max(c.r, max(c.g, c.b)), limit = min(measured, 1.6);
        if (measured > 1.002 && a > 1e-6) {
            // The easing starts later when there is little to ease, so that it never sets in with a jump.
            const float th = clamp(1.0 - 1.5 * (limit - 1.0), 0.82, 0.985), pw = 1.2;
            float scale = (limit - th) / pow(pow((1.0 - th) / (limit - th), -pw) - 1.0, 1.0 / pw);
            float3 dist = (a - c) / a, x = max(dist - th, 0.0) / scale;
            c = a - select(dist, th + scale * x / pow(1.0 + pow(x, pw), 1.0 / pw), dist > th) * a;
        }
        float m = max(c.r, max(c.g, c.b));
        if (m > 1.0) c /= m;
        return max(c, 0.0);
    }

    // p: space, dither, flatten onto white
    kernel void output(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], device const float *reach [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        int space = int(p.x);
        float3 c = fitGamut(s.rgb, space, reach[0]);
        if (p.z > 0.5) { c = mix(float3(1.0), c, s.a); s.a = 1.0; }
        c = encodeFor(c, space);
        if (p.y > 0.5) {
            // Noise below one 8-bit step. It hides banding in skies, veils and studio backdrops.
            float2 a = random2(int2(gid)), b = random2(int2(gid) + int2(7919, 104));
            float3 n = float3(a.x + a.y - 1.0, b.x + b.y - 1.0, a.x + b.y - 1.0);
            c += n * step(0.5 / 255.0, c) * step(c, float3(254.5 / 255.0)) * 0.5 / 255.0;
        }
        dst.write(float4(c, s.a), gid);
    }

    struct PresentParams {
        float4 rect;        // picture on the canvas in device pixels: x, y, width, height
        float4 map;         // canvas pixel -> texture: scale x, scale y, offset x, offset y
        float4 look;        // colour space, show clipping, canvas grey (display value)
    };
    // Puts the picture on the canvas, scaling it smoothly when needed. The canvas is Display P3.
    kernel void present(Read src [[texture(0)]], Write dst [[texture(1)]], constant PresentParams &p [[buffer(0)]], device const float *reach [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float2 xy = float2(gid) + 0.5;
        float3 grey = float3(p.look.z);
        if (any(xy < p.rect.xy) || any(xy > p.rect.xy + p.rect.zw)) { dst.write(float4(grey, 1.0), gid); return; }
        float2 q = xy * p.map.xy + p.map.zw;
        float4 s;
        if (all(abs(p.map.xy - 1.0) < 1e-4)) { s = fetch(src, int2(floor(q))); }
        else {
            float2 widen = max(float2(1.0), p.map.xy);
            int2 a = int2(ceil(q - 2.0 * widen - 0.5)), b = min(int2(floor(q + 2.0 * widen - 0.5)), a + 15);
            float4 sum = float4(0.0);
            float total = 0.0;
            for (int y = a.y; y <= b.y; y++) for (int x = a.x; x <= b.x; x++) {
                float2 t = abs((float2(x, y) + 0.5 - q) / widen);
                float2 w2 = select(select(float2(0.0), ((-0.5 * t + 2.5) * t - 4.0) * t + 2.0, t < 2.0), (1.5 * t - 2.5) * t * t + 1.0, t < 1.0);
                float w = w2.x * w2.y;
                sum += fetch(src, int2(x, y)) * w;
                total += w;
            }
            s = sum / total;
            s.rgb = max(s.rgb, 0.0);
        }
        int space = int(p.look.x);
        float3 fitted = fitGamut(s.rgb, space, reach[0]);
        float3 file = encodeFor(fitted, space);
        float3 c = enc(W2P3 * fromSpace(fitted, space));
        if (p.look.y > 0.5) {
            if (min(file.r, min(file.g, file.b)) >= 0.996) c = float3(0.95, 0.15, 0.12);
            else if (max(file.r, max(file.g, file.b)) <= 0.006) c = float3(0.15, 0.35, 0.95);
        }
        dst.write(float4(mix(grey, c, saturate(s.a)), 1.0), gid);
    }
    """ + LightroomStage.kernels + RetouchKernels.source + BlemishKernels.source + SkyKernels.source + MaskKernels.source + LensKernels.source + RemoverKernels.source + StampKernels.source + CleanKernels.source
}
