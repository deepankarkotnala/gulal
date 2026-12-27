import Foundation
import CoreGraphics
import simd

/// Colour conversions shared by the CPU code and (as generated constants) the GPU kernels.
///
/// The whole pipeline works in linear light with Rec. 2020 primaries in floating point. That is wide
/// enough to hold everything a camera, an iPhone (Display P3) or a photo printer can show, so nothing
/// is clipped until the final conversion to the export colour space.
public enum ColorMath {
    public typealias M3 = simd_double3x3
    public typealias V3 = SIMD3<Double>

    static func rgbToXYZ(_ r: (Double, Double), _ g: (Double, Double), _ b: (Double, Double),
                         white: (Double, Double) = (0.3127, 0.3290)) -> M3 {
        func xyz(_ c: (Double, Double)) -> V3 { V3(c.0 / c.1, 1, (1 - c.0 - c.1) / c.1) }
        let m = M3(columns: (xyz(r), xyz(g), xyz(b)))
        let s = m.inverse * xyz(white)
        return M3(columns: (m.columns.0 * s.x, m.columns.1 * s.y, m.columns.2 * s.z))
    }

    public static let rec2020ToXYZ = rgbToXYZ((0.708, 0.292), (0.170, 0.797), (0.131, 0.046))
    public static let srgbToXYZ = rgbToXYZ((0.64, 0.33), (0.30, 0.60), (0.15, 0.06))
    public static let p3ToXYZ = rgbToXYZ((0.680, 0.320), (0.265, 0.690), (0.150, 0.060))
    public static let adobeToXYZ = rgbToXYZ((0.64, 0.33), (0.21, 0.71), (0.15, 0.06))
    public static let sgamut3CineToXYZ = rgbToXYZ((0.766, 0.275), (0.225, 0.800), (0.089, -0.087))

    public static let proPhotoToXYZ = rgbToXYZ((0.734699, 0.265301), (0.159597, 0.840403), (0.036598, 0.000105))

    /// OKLab straight from linear sRGB.
    static let ok1 = M3(rows: [V3(0.4122214708, 0.5363325363, 0.0514459929), V3(0.2119034982, 0.6806995451, 0.1073969566), V3(0.0883024619, 0.2817188376, 0.6299787005)])
    static let ok2 = M3(rows: [V3(0.2104542553, 0.7936177850, -0.0040720468), V3(1.9779984951, -2.4285922050, 0.4505937099), V3(0.0259040371, 0.7827717662, -0.8086757660)])
    public static func srgbToOKLab(_ c: V3) -> V3 { ok2 * cbrtv(ok1 * c) }
    public static func okLabToSRGB(_ l: V3) -> V3 { let q = ok2.inverse * l; return ok1.inverse * (q * q * q) }

    /// How different two colours look (CIE ΔE 2000). About 1 is just visible side by side.
    public static func difference(_ a: V3, _ b: V3) -> Double {
        func cie(_ l: V3) -> V3 {
            let x = srgbToXYZ * simd_clamp(okLabToSRGB(l), .zero, .one) / V3(0.95046, 1, 1.08906)
            func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
            return V3(116 * f(x.y) - 16, 500 * (f(x.x) - f(x.y)), 200 * (f(x.y) - f(x.z)))
        }
        let p = cie(a), q = cie(b), c = (hypot(p.y, p.z) + hypot(q.y, q.z)) / 2, c7 = pow(c, 7), g = 0.5 * (1 - (c7 / (c7 + 6103515625)).squareRoot())
        let a1 = p.y * (1 + g), a2 = q.y * (1 + g), c1 = hypot(a1, p.z), c2 = hypot(a2, q.z), rad = Double.pi / 180
        func hue(_ y: Double, _ x: Double) -> Double { let h = atan2(y, x) / rad; return h < 0 ? h + 360 : h }
        let h1 = hue(p.z, a1), h2 = hue(q.z, a2), dl = q.x - p.x, dc = c2 - c1
        var dh = c1 * c2 == 0 ? 0 : h2 - h1
        if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        let dH = 2 * (c1 * c2).squareRoot() * sin(dh / 2 * rad), lm = (p.x + q.x) / 2, cm = (c1 + c2) / 2
        var hm = c1 * c2 == 0 ? h1 + h2 : (h1 + h2) / 2
        if c1 * c2 != 0, abs(h1 - h2) > 180 { hm += h1 + h2 < 360 ? 180 : -180 }
        let t = 1 - 0.17 * cos((hm - 30) * rad) + 0.24 * cos(2 * hm * rad) + 0.32 * cos((3 * hm + 6) * rad) - 0.2 * cos((4 * hm - 63) * rad)
        let sl = 1 + 0.015 * pow(lm - 50, 2) / (20 + pow(lm - 50, 2)).squareRoot(), sc = 1 + 0.045 * cm, sh = 1 + 0.015 * cm * t, cm7 = pow(cm, 7)
        let rt = -2 * (cm7 / (cm7 + 6103515625)).squareRoot() * sin(60 * exp(-pow((hm - 275) / 25, 2)) * rad)
        return max(pow(dl / sl, 2) + pow(dc / sc, 2) + pow(dH / sh, 2) + rt * dc / sc * dH / sh, 0).squareRoot()
    }

    public static let workToSRGB = srgbToXYZ.inverse * rec2020ToXYZ
    public static let srgbToWork = rec2020ToXYZ.inverse * srgbToXYZ
    public static let workToP3 = p3ToXYZ.inverse * rec2020ToXYZ
    static let p3ToSRGB = srgbToXYZ.inverse * p3ToXYZ
    public static let workToAdobe = adobeToXYZ.inverse * rec2020ToXYZ
    public static let workToSGamut3Cine = sgamut3CineToXYZ.inverse * rec2020ToXYZ
    /// Weights that turn a linear working colour into its luminance.
    public static let luma = V3(rec2020ToXYZ.columns.0.y, rec2020ToXYZ.columns.1.y, rec2020ToXYZ.columns.2.y)

    // OKLab (Björn Ottosson), re-based on the working primaries.
    static let xyzToLMS = M3(rows: [V3(0.8189330101, 0.3618667424, -0.1288597137),
                                    V3(0.0329845436, 0.9293118715, 0.0361456387),
                                    V3(0.0482003018, 0.2643662691, 0.6338517070)])
    static let workToLMS: M3 = {
        // Scale the rows so that a neutral grey stays exactly neutral.
        let m = xyzToLMS * rec2020ToXYZ
        let w = m * V3(1, 1, 1)
        return M3(diagonal: V3(1 / w.x, 1 / w.y, 1 / w.z)) * m
    }()
    static let lmsToWork = workToLMS.inverse
    static let lmsToLab: M3 = {
        let m = M3(rows: [V3(0.2104542553, 0.7936177850, -0.0040720468),
                          V3(1.9779984951, -2.4285922050, 0.4505937099),
                          V3(0.0259040371, 0.7827717662, -0.8086757660)])
        // Remove the last few 1e-8 of grey error.
        let w = m * V3(1, 1, 1)
        var c2 = m.columns.2
        c2 -= V3(w.x - 1, w.y, w.z)
        return M3(columns: (m.columns.0, m.columns.1, c2))
    }()
    static let labToLMS = lmsToLab.inverse

    static func cbrtv(_ v: V3) -> V3 { V3(cbrt(v.x), cbrt(v.y), cbrt(v.z)) }

    public static func workToOKLab(_ rgb: V3) -> V3 { lmsToLab * cbrtv(workToLMS * rgb) }
    public static func okLabToWork(_ lab: V3) -> V3 {
        let l = labToLMS * lab
        return lmsToWork * (l * l * l)
    }

    /// sRGB values for an OKLab colour, for drawing sliders and wheels. Hue in degrees.
    public static func displayColor(lightness: Double, chroma: Double, hue: Double) -> V3 {
        let h = hue * .pi / 180
        return simd_clamp(encode(workToSRGB * okLabToWork(V3(lightness, chroma * cos(h), chroma * sin(h)))), .zero, .one)
    }

    /// sRGB transfer curve, extended past 1 and mirrored below 0.
    public static func encode(_ x: Double) -> Double {
        let a = abs(x)
        let y = a <= 0.0031308 ? 12.92 * a : 1.055 * pow(a, 1 / 2.4) - 0.055
        return x < 0 ? -y : y
    }
    public static func decode(_ x: Double) -> Double {
        let a = abs(x)
        let y = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)
        return x < 0 ? -y : y
    }
    public static func encode(_ v: V3) -> V3 { V3(encode(v.x), encode(v.y), encode(v.z)) }
    public static func decode(_ v: V3) -> V3 { V3(decode(v.x), decode(v.y), decode(v.z)) }

    // MARK: White balance

    /// A 3×3 matrix in the working space that warms/cools and shifts green–magenta.
    /// Done as a real change of light source (CAT16), not by scaling red and blue,
    /// so skin and fabric keep believable colour. Neutral luminance is unchanged.
    public static func whiteBalance(temperature: Double, tint: Double) -> M3 {
        if temperature == 0 && tint == 0 { return matrix_identity_double3x3 }
        let mired = 1e6 / 6504 + temperature / 100 * 85
        let kelvin = 1e6 / mired
        var xy = daylight(kelvin)
        let ref = daylight(6504)
        // Keep temperature 0 exactly on D65, then move across the daylight line for tint.
        xy.0 += 0.3127 - ref.0; xy.1 += 0.3290 - ref.1
        var uv = xyToUV(xy)
        uv.1 -= tint / 100 * 0.022
        xy = uvToXY(uv)
        let from = V3(0.3127 / 0.3290, 1, (1 - 0.3127 - 0.3290) / 0.3290)
        let to = V3(xy.0 / xy.1, 1, (1 - xy.0 - xy.1) / xy.1)
        let cat = M3(rows: [V3(0.401288, 0.650173, -0.051461), V3(-0.250268, 1.204414, 0.045854),
                            V3(-0.002079, 0.048952, 0.953127)])
        let a = cat * from, b = cat * to
        let adapt = cat.inverse * M3(diagonal: V3(b.x / a.x, b.y / a.y, b.z / a.z)) * cat
        return rec2020ToXYZ.inverse * adapt * rec2020ToXYZ
    }

    /// CIE daylight locus, continued with the Planckian locus below 4000 K.
    static func daylight(_ k: Double) -> (Double, Double) {
        let t = min(max(k, 4000), 25000)
        let x = t <= 7000
            ? -4.6070e9 / pow(t, 3) + 2.9678e6 / pow(t, 2) + 0.09911e3 / t + 0.244063
            : -2.0064e9 / pow(t, 3) + 1.9018e6 / pow(t, 2) + 0.24748e3 / t + 0.237040
        return (x, -3 * x * x + 2.870 * x - 0.275)
    }
    static func xyToUV(_ c: (Double, Double)) -> (Double, Double) {
        let d = -2 * c.0 + 12 * c.1 + 3
        return (4 * c.0 / d, 6 * c.1 / d)
    }
    static func uvToXY(_ c: (Double, Double)) -> (Double, Double) {
        let d = 2 * c.0 - 8 * c.1 + 4
        return (3 * c.0 / d, 2 * c.1 / d)
    }

    /// The temperature and tint that turn `rgb` (linear working colour) into a neutral grey.
    public static func neutralising(_ rgb: V3) -> (temperature: Double, tint: Double) {
        func error(_ t: Double, _ n: Double) -> Double {
            let lab = workToOKLab(whiteBalance(temperature: t, tint: n) * rgb)
            return lab.y * lab.y + lab.z * lab.z
        }
        var best = (0.0, 0.0), step = 40.0
        var e = error(0, 0)
        while step > 0.2 {
            var improved = false
            for d in [(step, 0), (-step, 0), (0, step), (0, -step)] {
                let c = (min(max(best.0 + d.0, -100), 100), min(max(best.1 + d.1, -100), 100))
                let v = error(c.0, c.1)
                if v < e { e = v; best = c; improved = true }
            }
            if !improved { step /= 2 }
        }
        return (best.0.rounded(), best.1.rounded())
    }
}
