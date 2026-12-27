import Foundation
import Metal
import simd

/// Applies a Lightroom preset the way Lightroom does, as closely as could be measured.
///
/// The order of steps, the curve spline and the colour space (ProPhoto) follow what Adobe has published in
/// its DNG tools. The strength and shape of each slider were fitted to pictures rendered by Lightroom
/// (see scripts/lightroom-fit). A preset file that contains Lightroom's own rendering also carries a
/// `correction`, worked out when it was imported, which removes most of what is left.
enum LightroomStage {
    typealias C = LightroomConstants
    static let bands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    /// Entries in the table buffer: where each block starts.
    static let curveCount = 1025, toneAt = 1025, blackAt = 1039, sixAt = 1053, sixMoreAt = 1059, splitAt = 1065, bandAt = 1073, levelAt = 1081, zoneAt = 1097, total = 1121

    struct Params {
        var m0 = SIMD4<Float>(), m1 = SIMD4<Float>(), m2 = SIMD4<Float>()
        var shadowTint = SIMD4<Float>()
        var dehaze = SIMD4<Float>()       // amount, a, b, c
        var tone = SIMD4<Float>()         // gain (cube root), chroma change, clarity, black and white
        var mix = SIMD4<Float>(), mix2 = SIMD4<Float>()     // mix2: blacks, curve mix, vibrance, saturation factor
        var split = SIMD4<Float>()        // balance, shadow amount, highlight amount, strength
        var tint1 = SIMD4<Float>(), tint2 = SIMD4<Float>(), tint3 = SIMD4<Float>(), tint4 = SIMD4<Float>()
        var gradeLum = SIMD4<Float>()
        var place = SIMD4<Float>()
        var flags = SIMD4<Float>()        // has correction
    }

    /// Adobe's curve through control points, as published in the DNG SDK (dng_spline_solver).
    static func spline(_ points: [CurvePoint]) -> (Double) -> Double {
        var p: [CurvePoint] = []
        for q in points.sorted(by: { $0.x < $1.x }) where p.isEmpty || q.x - p[p.count - 1].x > 1e-6 { p.append(q) }
        let n = p.count
        guard n > 1 else { return { $0 } }
        let X = p.map(\.x), Y = p.map(\.y)
        var s = [Double](repeating: 0, count: n), A = X[1] - X[0], B = (Y[1] - Y[0]) / A
        s[0] = B
        for j in 2..<max(n, 2) where n > 2 {
            let c = X[j] - X[j - 1], d = (Y[j] - Y[j - 1]) / c
            s[j - 1] = (B * c + d * A) / (A + c); A = c; B = d
        }
        s[n - 1] = 2 * B - s[max(n - 2, 0)]
        s[0] = 2 * s[0] - s[1]
        if n > 2 {
            var E = [Double](repeating: 0, count: n), F = E, G = E
            F[0] = 0.5; E[n - 1] = 0.5; G[0] = 0.75 * (s[0] + s[1]); G[n - 1] = 0.75 * (s[n - 2] + s[n - 1])
            for j in 1..<(n - 1) {
                let a = (X[j + 1] - X[j - 1]) * 2
                E[j] = (X[j + 1] - X[j]) / a; F[j] = (X[j] - X[j - 1]) / a; G[j] = 1.5 * s[j]
            }
            for j in 1..<n {
                let a = 1 - F[j - 1] * E[j]
                if j != n - 1 { F[j] /= a }
                G[j] = (G[j] - G[j - 1] * E[j]) / a
            }
            for j in stride(from: n - 2, through: 0, by: -1) { G[j] -= F[j] * G[j + 1] }
            s = G
        }
        let slopes = s
        return { x in
            if x <= X[0] { return Y[0] }
            if x >= X[n - 1] { return Y[n - 1] }
            var j = 1
            while X[j] <= x { j += 1 }
            let a = X[j] - X[j - 1], b = (x - X[j - 1]) / a, c = (X[j] - x) / a
            let v = (Y[j - 1] * (2 - c + b) + slopes[j - 1] * a * b) * c * c + (Y[j] * (2 - b + c) - slopes[j] * a * c) * b * b
            return min(max(v, 0), 1)
        }
    }

    private static func lookup(_ t: [Double], _ x: Double) -> Double {
        let f = min(max(x, 0), 1) * Double(t.count - 1), i = min(Int(f), t.count - 2)
        return t[i] + (t[i + 1] - t[i]) * (f - Double(i))
    }

    // sRGB and ProPhoto relative to D50, as Lightroom uses them.
    static let srgbD50 = ColorMath.M3(rows: [[0.4360747, 0.3850649, 0.1430804], [0.2225045, 0.7168786, 0.0606169], [0.0139322, 0.0971045, 0.7141733]])
    static let proPhoto = ColorMath.M3(rows: [[0.7976749, 0.1351917, 0.0313534], [0.2880402, 0.7118741, 0.0000857], [0, 0, 0.8252100]])
    static let srgbToPro: ColorMath.M3 = {
        let m = proPhoto.inverse * srgbD50, s = m * ColorMath.V3.one
        return ColorMath.M3(diagonal: ColorMath.V3.one / s) * m
    }()

    /// Camera calibration: moves the red, green and blue primaries of the photo's own colour space, keeping white fixed.
    private static func primaries(_ v: (String) -> Double, wide: Bool) -> ColorMath.M3 {
        let names = ["Red", "Green", "Blue"], base = wide ? proPhoto : srgbD50, white = base * ColorMath.V3.one
        guard names.contains(where: { v($0 + "Hue") != 0 || v($0 + "Saturation") != 0 }) else { return matrix_identity_double3x3 }
        func uv(_ c: ColorMath.V3) -> SIMD2<Double> { SIMD2(4 * c.x, 9 * c.y) / (c.x + 15 * c.y + 3 * c.z) }
        let w = uv(white), cols = [base.columns.0, base.columns.1, base.columns.2]
        var moved: [ColorMath.V3] = []
        for i in 0..<3 {
            let h = v(names[i] + "Hue") / 100, s = v(names[i] + "Saturation") / 100, d = uv(cols[i]) - w
            let a = h * C.primaryHue[i][h >= 0 ? 0 : 1], g = exp(s * C.primarySaturation[i][s >= 0 ? 0 : 1])
            let x = (d.x * cos(a) - d.y * sin(a)) * g + w.x, y = (d.x * sin(a) + d.y * cos(a)) * g + w.y
            moved.append(ColorMath.V3(9 * x / (4 * y), 1, (12 - 3 * x - 20 * y) / (4 * y)))
        }
        let m = ColorMath.M3(columns: (moved[0], moved[1], moved[2])), k = m.inverse * white
        let full = base.inverse * (m * ColorMath.M3(diagonal: k))
        return wide ? srgbToPro.inverse * full * srgbToPro : full
    }

    /// Everything the kernel needs for one preset. `wide` is only for calibrating against files stored in ProPhoto.
    static func prepare(_ preset: LightroomPreset, strength: Double, wide: Bool = false) -> (Params, [SIMD4<Float>]) {
        let v = { (k: String) -> Double in preset.values[k] ?? 0 }, z = { (k: String) -> Double in (preset.values[k] ?? 0) / 100 }
        func f3(_ a: SIMD3<Double>, _ w: Double = 0) -> SIMD4<Float> { SIMD4(Float(a.x), Float(a.y), Float(a.z), Float(w)) }
        func pick(_ x: Double, _ t: [Double]) -> Double { x * t[x >= 0 ? 0 : 1] }
        var p = Params()

        // White balance (for photos that aren't RAW) and calibration.
        let t = z("IncrementalTemperature"), n = z("IncrementalTint")
        let gain = ColorMath.V3(exp(t * C.temperature[0] + n * C.tint[0]), exp(t * C.temperature[1] + n * C.tint[1]), exp(t * C.temperature[2] + n * C.tint[2]))
        let m = primaries(v, wide: wide) * ColorMath.M3(diagonal: gain), r = m.transpose
        p.m0 = f3(r.columns.0); p.m1 = f3(r.columns.1); p.m2 = f3(r.columns.2)
        p.shadowTint = f3(ColorMath.V3(C.shadowTint[0], C.shadowTint[1], C.shadowTint[2]) * z("ShadowTint"))
        p.dehaze = f3([z("Dehaze"), C.dehaze[0], C.dehaze[1]], C.dehaze[2])

        // The five tone sliders, already multiplied by their amounts.
        var table = [SIMD4<Float>](repeating: .zero, count: total)
        var chroma = 0.0
        for (i, k) in ["Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012"].enumerated() {
            let x = z(k), side = x >= 0 ? 0 : 1
            guard x != 0 else { continue }
            let amount = pow(abs(x), C.tonePower[i][side])
            chroma += amount * C.toneChroma[i][side]
            for j in 0..<14 {
                let d = Float(amount * C.tone[i][side][j] * 0.5)
                if i < 4 { table[toneAt + j][i] = d } else { table[blackAt + j].x = d }
            }
        }
        let bw = preset.isBlackAndWhite, clarity = z("Clarity2012"), vib = z("Vibrance"), sat = z("Saturation")
        p.tone = SIMD4(Float(pow(2, v("Exposure2012") * C.exposure / 3)), Float(chroma), Float(clarity), bw ? 1 : 0)
        p.mix = SIMD4(Float(C.toneMix[0]), Float(C.toneMix[1]), Float(C.toneMix[2]), Float(C.toneMix[3]))
        p.mix2 = SIMD4(Float(C.toneMix[4]), Float(C.curveMix), Float(vib), Float(max(1 + pick(sat, C.saturation), 0)))
        for j in 0..<6 {
            table[sixAt + j] = SIMD4(Float(clarity * C.clarity[clarity >= 0 ? 0 : 1][j]), Float(vib * C.vibrance[vib >= 0 ? 0 : 1][j]), Float(C.bandByChroma[0][j]), Float(C.bandByChroma[1][j]))
            table[sixMoreAt + j].x = Float(C.bandByChroma[2][j])
        }
        for (i, b) in bands.enumerated() {
            let l = z((bw ? "GrayMixer" : "LuminanceAdjustment") + b)
            table[bandAt + i] = SIMD4(Float(C.bandCenter[i]), bw ? 0 : Float(pick(z("HueAdjustment" + b), C.bandHue[i])), bw ? 0 : Float(pick(z("SaturationAdjustment" + b), C.bandSaturation[i])), Float(pick(l, C.bandLuminance[i])))
        }

        // Parametric curve first, then the point curve, then the red, green and blue curves.
        let s1 = min(max(preset.values["ParametricShadowSplit"].map { $0 / 100 } ?? 0.25, 0.05), 0.9), s2 = max(preset.values["ParametricMidtoneSplit"].map { $0 / 100 } ?? 0.5, s1 + 0.02)
        let s3 = min(max(preset.values["ParametricHighlightSplit"].map { $0 / 100 } ?? 0.75, s2 + 0.02), 0.97)
        let curves = (0..<4).map { spline(preset.curves.indices.contains($0) ? preset.curves[$0] : ToneCurves.straight) }
        let regions = ["ParametricShadows", "ParametricDarks", "ParametricLights", "ParametricHighlights"].map(z)
        for i in 0..<curveCount {
            let x = Double(i) / Double(curveCount - 1)
            let u = x < s1 ? x / s1 * 0.25 : x < s2 ? 0.25 + (x - s1) / (s2 - s1) * 0.25 : x < s3 ? 0.5 + (x - s2) / (s3 - s2) * 0.25 : 0.75 + (x - s3) / (1 - s3) * 0.25
            var y = x
            for (k, a) in regions.enumerated() where a != 0 { y += a * lookup(C.regions[k][a >= 0 ? 0 : 1], u) * 4 * x * (1 - x) * 0.25 }
            table[i] = SIMD4(Float(curves[0](min(max(y, 0), 1))), Float(curves[1](x)), Float(curves[2](x)), Float(curves[3](x)))
        }

        // Split toning, which Lightroom now calls colour grading.
        func tint(_ hue: Double, _ amount: Double) -> SIMD3<Double> {
            let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
            var c = SIMD3(min(max(abs(h - 3) - 1, 0), 1), min(max(2 - abs(h - 2), 0), 1), min(max(2 - abs(h - 4), 0), 1))
            c -= simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
            return c * amount
        }
        let a1 = z("SplitToningShadowSaturation"), a2 = z("SplitToningHighlightSaturation")
        p.split = SIMD4(Float(z("SplitToningBalance") * C.splitBalance), Float(a1), Float(a2), Float(strength))
        p.tint1 = f3(tint(v("SplitToningShadowHue"), a1), a1 * C.splitPull[0])
        p.tint2 = f3(tint(v("SplitToningHighlightHue"), a2), a2 * C.splitPull[1])
        p.tint3 = f3(tint(v("ColorGradeMidtoneHue"), z("ColorGradeMidtoneSat")) * C.splitMid)
        p.tint4 = f3(tint(v("ColorGradeGlobalHue"), z("ColorGradeGlobalSat")) * 0.5)
        p.gradeLum = SIMD4(Float(z("ColorGradeShadowLum")), Float(z("ColorGradeMidtoneLum")), Float(z("ColorGradeHighlightLum")), Float(z("ColorGradeGlobalLum"))) * 0.12
        for j in 0..<8 { table[splitAt + j] = SIMD4(Float(C.splitWeight[0][j]), Float(C.splitWeight[1][j]), 0, 0) }

        if let c = preset.correction, c.levels.count == 48, c.zones.count == 72 {
            p.flags.x = 1
            for i in 0..<16 { table[levelAt + i] = SIMD4(c.levels[i * 3], c.levels[i * 3 + 1], c.levels[i * 3 + 2], 0) }
            for i in 0..<24 { table[zoneAt + i] = SIMD4(c.zones[i * 3], c.zones[i * 3 + 1], c.zones[i * 3 + 2], 0) }
        }
        return (p, table)
    }

    static let kernels = """

    // ==== Lightroom presets ===================================================================

    constant float3x3 S2PRO = \(Kernels.metal(srgbToPro));
    constant float3x3 PRO2S = \(Kernels.metal(srgbToPro.inverse));
    constant float3 LUMA_S = float3(0.2225045, 0.7168786, 0.0606169);
    constant float3 LUMA_P = float3(0.2880402, 0.7118741, 0.0000857);
    constant float3x3 OK1 = float3x3(float3(0.4122214708, 0.2119034982, 0.0883024619), float3(0.5363325363, 0.6806995451, 0.2817188376), float3(0.0514459929, 0.1073969566, 0.6299787005));
    constant float3x3 OK2 = float3x3(float3(0.2104542553, 1.9779984951, 0.0259040371), float3(0.7936177850, -2.4285922050, 0.7827717662), float3(-0.0040720468, 0.4505937099, -0.8086757660));
    constant float3x3 OK1I = \(Kernels.metal(ColorMath.M3(rows: [[0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566], [0.0883024619, 0.2817188376, 0.6299787005]]).inverse));
    constant float3x3 OK2I = \(Kernels.metal(ColorMath.M3(rows: [[0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099], [0.0259040371, 0.7827717662, -0.8086757660]]).inverse));
    static float3 sLab(float3 c) { return OK2 * cbrt3(OK1 * c); }
    static float3 sUnlab(float3 l) { float3 q = OK2I * l; return OK1I * (q * q * q); }

    struct LRParams {
        float4 m0, m1, m2, shadowTint, dehaze, tone, mix, mix2, split, tint1, tint2, tint3, tint4, gradeLum, place, flags;
    };
    typedef device const float4 *Table;
    static float4 at(Table t, int start, int n, float x) {
        float f = clamp(x, 0.0, 1.0) * float(n - 1);
        int i = min(int(f), n - 2);
        return mix(t[start + i], t[start + i + 1], f - float(i));
    }
    static float curveAt(Table t, float x, int c) { return at(t, 0, \(curveCount), x)[c]; }
    static float ones(float x) { return enc(float3(x)).x; }
    static float back(float x) { return dec(float3(x)).x; }

    // Lightness and darkest channel in the terms Lightroom's sliders were measured in.
    kernel void lrPlane(Read src [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float3 c = clamp(W2SRGB * src.read(gid).rgb, 0.0, 1.0);
        dst.write(float4(cbrt1(dot(c, LUMA_S)), min(c.r, min(c.g, c.b)), 0.0, 1.0), gid);
    }

    // Colour mixer. Hue, saturation and value in linear ProPhoto; brightness is kept when hue or saturation change.
    static float3 mixer(float3 c, Table t) {
        c = max(c, 0.0);
        float V = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b)), d = max(V - lo, 1e-6);
        float h = V == c.r ? (c.g - c.b) / d : (V == c.g ? (c.b - c.r) / d + 2.0 : (c.r - c.g) / d + 4.0);
        h = fract(h / 6.0 + 1.0);
        float s = V - lo < 1e-6 ? 0.0 : clamp(d / max(V, 1e-6), 0.0, 1.0);
        float3 k = float3(0.0);
        for (int i = 0; i < 8; i++) {
            float a = t[\(bandAt) + i].x, span = fract(t[\(bandAt) + (i + 1) % 8].x - a + 1.0), x = fract(h - a + 1.0);
            if (x < span) {
                float w = x / span, r = 1.0 - w;
                k += t[\(bandAt) + i].yzw * (r * r * (3.0 - 2.0 * r)) + t[\(bandAt) + (i + 1) % 8].yzw * (w * w * (3.0 - 2.0 * w));
            }
        }
        float4 q = at(t, \(sixAt), 6, s);
        k *= float3(1.0 + q.z, 1.0 + q.w, (1.0 + at(t, \(sixMoreAt), 6, s).x) * (1.0 - exp(-s / 0.15)));
        float Y = dot(c, LUMA_P), h2 = fract(h + k.x + 2.0) * 6.0, s2 = clamp(s * max(1.0 + k.y, 0.0), 0.0, 1.0);
        float3 n = fmod(float3(5.0, 3.0, 1.0) + h2, 6.0);
        float3 o = V - V * s2 * clamp(min(min(n, 4.0 - n), 1.0), 0.0, 1.0);
        return o * min(Y / max(dot(o, LUMA_P), 1e-6), 4.0) * exp(k.z);
    }

    static float3 lightroom(float3 x, float4 wide, constant LRParams &p, Table t) {
        float Lx = cbrt1(max(dot(x, LUMA_S), 1e-6)), B = wide.x * cbrt1(dot(x, LUMA_S)) + wide.y;
        float haze = wide.z * max(min(x.r, min(x.g, x.b)), 0.0) + wide.w;
        float3 c = float3(dot(x, p.m0.xyz), dot(x, p.m1.xyz), dot(x, p.m2.xyz));
        c *= exp(p.shadowTint.xyz * exp(-max(dot(c, LUMA_S), 1e-6) / 0.15));
        c = S2PRO * c;

        // Dehaze, then the tone sliders. Some follow the pixel, some the area around it.
        float Y0 = max(dot(c, LUMA_P), 1e-6), L = cbrt1(Y0), base = min(B * L / Lx, 3.0 * L);
        float veil = clamp(haze, 0.0, 0.95) * min(Y0 / (Lx * Lx * Lx), 2.0);
        if (p.dehaze.x > 0.0) { float k = 0.7 * tanh(p.dehaze.x * p.dehaze.y * veil / 0.7); c = (c - k) / max(1.0 - k, 0.05); }
        else if (p.dehaze.x < 0.0) { float w = 0.75 * tanh(-p.dehaze.x * p.dehaze.z * (1.0 - p.dehaze.w + p.dehaze.w * veil) / 0.75); c = c * (1.0 - w) + w * 0.8; }
        c = max(c, 0.0);
        float L1 = cbrt1(max(dot(c, LUMA_P), 1e-6));
        base *= L1 / L;
        float g = p.tone.x;
        L1 *= g; base *= g;
        float dl = 0.0;
        for (int i = 0; i < 4; i++) dl += at(t, \(toneAt), 14, mix(L1, base, p.mix[i]) / 1.6)[i];
        dl += at(t, \(blackAt), 14, mix(L1, base, p.mix2.x) / 1.6).x;
        dl += (L1 - base) * at(t, \(sixAt), 6, base / 1.6).x;
        // Darkening fades towards black instead of cutting off, so shadows never turn into flat patches.
        float r = (dl < 0.0 ? exp(max(dl / L1, -6.0)) : (L1 + dl) / L1) * g;
        c = PRO2S * mixer(c * r * r * r, t);

        // Vibrance and saturation.
        float3 l = sLab(c);
        float C = length(l.yz) + 1e-9;
        float k = max(1.0 + at(t, \(sixAt), 6, C / 0.3).y, 0.0) * p.mix2.w * clamp(1.0 + p.tone.y, 0.2, 3.0);
        l.yz *= p.tone.w > 0.5 ? 0.0 : k;
        l.x = max(l.x, 0.0);
        c = clamp(S2PRO * sUnlab(l), 0.0, 1.0);

        // Curves, on the lightest and darkest channel so hues hold, then per channel.
        float hi = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b));
        float a = back(curveAt(t, ones(hi), 0)), b = back(curveAt(t, ones(lo), 0));
        float3 hp = b + (c - lo) * ((a - b) / max(hi - lo, 1e-5));
        float3 e = enc(c), pc = dec(float3(curveAt(t, e.r, 0), curveAt(t, e.g, 0), curveAt(t, e.b, 0)));
        e = enc(clamp(mix(pc, hp, p.mix2.y), 0.0, 1.0));
        c = PRO2S * dec(float3(curveAt(t, e.r, 1), curveAt(t, e.g, 2), curveAt(t, e.b, 3)));

        // Split toning.
        e = enc(clamp(c, 0.0, 1.0));
        float E = dot(e, float3(0.2126, 0.7152, 0.0722));
        float2 w = at(t, \(splitAt), 8, clamp(E + p.split.x, 0.0, 1.0)).xy;
        float middle = 4.0 * E * (1.0 - E);
        float3 o = e + p.tint1.xyz * w.x + p.tint2.xyz * w.y + p.tint3.xyz * middle + p.tint4.xyz * 0.5 * (w.x + w.y);
        o -= (e - E) * (p.tint1.w * w.x + p.tint2.w * w.y);
        o += p.gradeLum.x * (1.0 - E) * (1.0 - E) + p.gradeLum.y * middle + p.gradeLum.z * E * E + p.gradeLum.w;
        c = dec(clamp(o, 0.0, 1.0));

        // What was still different from Lightroom's own rendering of this preset.
        if (p.flags.x > 0.5) {
            float3 q = sLab(c);
            float ch = length(q.yz), hue = ch > 1e-6 ? fract(atan2(q.z, q.y) / 6.2831853 + 1.0) : 0.0;
            float4 lv = at(t, \(levelAt), 16, q.x);
            const float mid[9] = { 27.0/360, 58.0/360, 100.0/360, 142.0/360, 195.0/360, 256.0/360, 302.0/360, 345.0/360, 387.0/360 };
            float3 z = float3(0.0);
            float zf = clamp(q.x, 0.0, 1.0) * 2.0;
            int zi = min(int(zf), 1);
            zf -= float(zi);
            for (int i = 0; i < 8; i++) {
                float d = fract(hue - mid[i] + 1.0), span = mid[i + 1] - mid[i];
                if (d >= span) continue;
                float u = d / span;
                u = u * u * (3.0 - 2.0 * u);
                int m = \(zoneAt) + i * 3 + zi, n = \(zoneAt) + ((i + 1) % 8) * 3 + zi;
                z = mix(mix(t[m].xyz, t[m + 1].xyz, zf), mix(t[n].xyz, t[n + 1].xyz, zf), u);
            }
            float3 dq = lv.xyz + float3(z.x * (1.0 - exp(-ch / 0.05)), z.y * q.y - z.z * q.z, z.y * q.z + z.z * q.y);
            if (p.tone.w > 0.5) dq.yz = lv.yz;
            q += dq;
            q.x = clamp(q.x, 0.0, 1.0);
            c = clamp(sUnlab(q), 0.0, 1.0);
        }
        return c;
    }

    kernel void lightroomPreset(Read src [[texture(0)]], Read wide [[texture(1)]], Write dst [[texture(2)]],
                                constant LRParams &p [[buffer(0)]], Table t [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float3 c = W2SRGB * s.rgb, inside = clamp(c, 0.0, 1.0);
        float3 o = lightroom(inside, mapped(wide, (float2(gid) + 0.5 + p.place.xy) / p.place.zw), p, t);
        // Colours outside sRGB pass through in proportion to how much colour the preset keeps.
        float ci = max(inside.r, max(inside.g, inside.b)) - min(inside.r, min(inside.g, inside.b));
        float co = max(o.r, max(o.g, o.b)) - min(o.r, min(o.g, o.b));
        o += (c - inside) * clamp(co / max(ci, 1e-4), 0.0, 1.0) * (p.flags.y > 0.5 ? 0.0 : 1.0);
        dst.write(float4(SRGB2W * dec(mix(enc(c), enc(o), p.split.w)), s.a), gid);
    }
    """
}
