import Foundation
import simd

/// A colour look written as a recipe instead of a file. It is turned into a LUT when first used,
/// so there are no rounding steps, and it can be saved as a .cube file for other apps.
struct LookRecipe: Sendable {
    /// Tone points in display values, 0...1.
    var curve: [(Double, Double)] = [(0, 0), (1, 1)]
    var warmth = 0.0, tint = 0.0
    var saturation = 1.0
    /// Film-style density: strong colours get deeper instead of brighter.
    var density = 0.0
    /// Colours more vivid than this are eased back. Keeps petals and lehengas printable.
    var chromaLimit = 0.34
    /// Per band, in MixerBand order: hue shift in degrees, saturation factor, lightness factor.
    var bands: [MixerBand: (Double, Double, Double)] = [:]
    /// OKLab a/b offsets.
    var shadow = SIMD2<Double>(0, 0), mid = SIMD2<Double>(0, 0), high = SIMD2<Double>(0, 0)
    /// Pulls skin hues towards an even, healthy tone. 0...1.
    var skin = 0.25
    var mono = false
    /// For black and white: how bright red, green and blue turn out.
    var monoMix = SIMD3<Double>(0.35, 0.55, 0.10)
    /// Makes strong colours darker, which brings back folds and petals that would run together. 0...1, and the same for blues only.
    var chrome = 0.0, chromeBlue = 0.0
    /// Extra strength of red, green and blue light.
    var gain = SIMD3<Double>(1, 1, 1)

    func compile() -> @Sendable (SIMD3<Double>) -> SIMD3<Double> {
        let tone = MonotoneCurve(curve.map { CurvePoint($0.0, $0.1) })
        // Red and blue are shifted without making greys brighter or darker.
        let even = gain / simd_dot(SIMD3(0.2126, 0.7152, 0.0722), gain)
        let wb = gain == SIMD3(1, 1, 1) ? ColorMath.whiteBalance(temperature: warmth, tint: tint) : ColorMath.srgbToWork * ColorMath.M3(diagonal: even) * ColorMath.workToSRGB * ColorMath.whiteBalance(temperature: warmth, tint: tint)
        let r = self
        // Band values blended smoothly around the hue circle, one entry per degree.
        let table: [SIMD3<Double>] = (0...360).map { d in
            let all = MixerBand.allCases
            for i in 0..<8 {
                let a = all[i], b = all[(i + 1) % 8]
                let end = b.hue < a.hue ? b.hue + 360 : b.hue
                var x = Double(d)
                if x < a.hue { x += 360 }
                guard x >= a.hue, x <= end else { continue }
                var t = (x - a.hue) / (end - a.hue); t = t * t * (3 - 2 * t)
                let p = r.bands[a] ?? (0, 1, 1), q = r.bands[b] ?? (0, 1, 1)
                return SIMD3(p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t, p.2 + (q.2 - p.2) * t)
            }
            return SIMD3(0, 1, 1)
        }

        return { input in
            var c = ColorMath.decode(input)
            c = simd_max(wb * c, .zero)

            // Same hue-steady tone curve as the main editor.
            let hi = max(c.x, c.y, c.z), lo = min(c.x, c.y, c.z)
            let nh = ColorMath.decode(tone(ColorMath.encode(hi)))
            let nl = ColorMath.decode(tone(ColorMath.encode(lo)))
            if r.mono {
                let w = r.monoMix / (r.monoMix.x + r.monoMix.y + r.monoMix.z)
                let y = simd_dot(w, simd_max(ColorMath.workToSRGB * c, .zero))
                let g = ColorMath.decode(tone(ColorMath.encode(min(y, 1))))
                c = SIMD3(repeating: g)
            } else if hi - lo > 1e-9 {
                c = SIMD3(repeating: nl) + (c - lo) * ((nh - nl) / (hi - lo))
            } else {
                c = SIMD3(repeating: nh)
            }

            var lab = ColorMath.workToOKLab(c)
            if !r.mono {
                var C = (lab.y * lab.y + lab.z * lab.z).squareRoot()
                var h = atan2(lab.z, lab.y) * 180 / .pi
                if h < 0 { h += 360 }
                let i = min(Int(h), 359), f = h - Double(i)
                let m = table[i] * (1 - f) + table[i + 1] * f
                let w = smooth(0.006, 0.05, C)
                // Skin sits near 55 degrees with modest colourfulness.
                let near = exp(-pow((h - 55) / 24, 2)) * smooth(0.015, 0.05, C) * (1 - smooth(0.13, 0.20, C))
                h += m.x * w + (55 - h) * 0.45 * r.skin * near
                C *= r.saturation * (1 + (m.y - 1) * w)
                lab.x *= 1 + (m.z - 1) * smooth(0, 0.13, C)
                lab.x *= 1 - r.density * smooth(0.02, 0.28, C) * 0.42 * C / 0.2
                if r.chrome > 0 {
                    // Skin is left alone; reds, yellows and greens gain the most.
                    let k = r.chrome * smooth(0.085, 0.22, C) * (1 - 0.5 * exp(-pow((h - 55) / 16, 2)))
                    lab.x *= 1 - 0.17 * k; C *= 1 - 0.05 * k
                }
                if r.chromeBlue > 0 {
                    let k = r.chromeBlue * smooth(0.03, 0.14, C) * exp(-pow((h - 248) / 34, 2))
                    lab.x *= 1 - 0.18 * k; C *= 1 + 0.06 * k
                }
                let knee = r.chromaLimit * 0.62
                if C > knee {
                    let room = r.chromaLimit - knee
                    C = knee + room * (1 - exp(-(C - knee) / room))
                }
                lab.y = C * cos(h * .pi / 180); lab.z = C * sin(h * .pi / 180)
            }
            let L = min(max(lab.x, 0), 1)
            let ws = 1 - smooth(0.10, 0.60, L), wh = smooth(0.50, 0.97, L)
            let wm = (1 - ws) * (1 - wh)
            let grade = r.shadow * ws + r.mid * wm + r.high * wh
            let hold = smooth(-0.02, 0.16, L)
            lab.y += grade.x * hold; lab.z += grade.y * hold
            return simd_clamp(ColorMath.encode(simd_max(ColorMath.okLabToWork(lab), .zero)), .zero, .one)
        }
    }
}

private func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

public struct BuiltInLook: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let group: String
    public let note: String
    let recipe: LookRecipe

    /// For use inside Photery: covers every colour the pipeline can carry.
    public func makeLUT(size: Int = 40) -> LUT3D { LUT3D(size: size, recipe.compile()) }

    /// For other apps: takes and gives normal sRGB values.
    public func makeSRGBLUT(size: Int = 33) -> LUT3D {
        let f = recipe.compile()
        return LUT3D(size: size) { x in
            let y = ColorMath.decode(f(ColorMath.encode(simd_max(ColorMath.srgbToWork * ColorMath.decode(x), .zero))))
            return simd_clamp(ColorMath.encode(ColorMath.workToSRGB * y), .zero, .one)
        }
    }

    public static let all: [BuiltInLook] = PhotographerStyles.looks + fuji + FilmCodes.looks + wedding + portrait + airy + moody + cinematic + travel + street + film + vintage + mono + moreMono
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static let wedding: [BuiltInLook] = [
        .init(id: "sindoor", name: "Sindoor", group: "Wedding", note: "Deep reds, honest skin, quiet greens",
              recipe: LookRecipe(curve: [(0, 0.012), (0.12, 0.092), (0.35, 0.345), (0.62, 0.665), (0.85, 0.885), (1, 0.985)],
                                 warmth: 4, saturation: 1.02, density: 0.44, chromaLimit: 0.27,
                                 bands: [.red: (-2, 1.10, 0.98), .orange: (0, 0.95, 1.02), .yellow: (-6, 0.78, 0.98),
                                         .green: (-14, 0.52, 0.86), .aqua: (0, 0.62, 0.95), .blue: (-6, 0.68, 0.94), .magenta: (0, 1.02, 1.0)],
                                 shadow: [0.003, 0.004], mid: [0.001, 0.003], high: [0.0005, 0.006], skin: 0.45)),
        .init(id: "mandap", name: "Mandap Night", group: "Wedding", note: "Amber light, brown shadows",
              recipe: LookRecipe(curve: [(0, 0.018), (0.10, 0.070), (0.35, 0.335), (0.65, 0.690), (0.88, 0.905), (1, 0.975)],
                                 warmth: 13, tint: 1, saturation: 0.98, density: 0.50, chromaLimit: 0.25,
                                 bands: [.red: (3, 1.06, 0.97), .orange: (1, 1.03, 1.03), .yellow: (-9, 0.94, 1.0),
                                         .green: (-20, 0.50, 0.82), .aqua: (-10, 0.40, 0.88), .blue: (0, 0.42, 0.82),
                                         .purple: (14, 0.55, 0.88), .magenta: (12, 0.86, 0.96)],
                                 shadow: [0.005, 0.010], mid: [0.002, 0.007], high: [0.001, 0.014], skin: 0.4)),
        .init(id: "petal", name: "Petal", group: "Wedding", note: "Bright and airy, creamy whites",
              recipe: LookRecipe(curve: [(0, 0.030), (0.12, 0.150), (0.35, 0.420), (0.60, 0.690), (0.82, 0.885), (1, 0.992)],
                                 warmth: 3, tint: 2, saturation: 1.03, density: 0.28, chromaLimit: 0.27,
                                 bands: [.red: (-5, 1.08, 1.0), .orange: (0, 0.92, 1.04), .yellow: (-5, 0.72, 1.05),
                                         .green: (-10, 0.55, 1.06), .aqua: (0, 0.62, 1.04), .blue: (-4, 0.66, 1.04), .magenta: (0, 1.12, 1.0)],
                                 shadow: [0.001, 0.000], high: [0.0015, 0.005], skin: 0.4)),
        .init(id: "haldi", name: "Haldi", group: "Wedding", note: "Turmeric yellows and petals that pop",
              recipe: LookRecipe(curve: [(0, 0.015), (0.12, 0.115), (0.35, 0.375), (0.62, 0.690), (0.85, 0.900), (1, 0.990)],
                                 warmth: 6, saturation: 1.08, density: 0.32, chromaLimit: 0.28,
                                 bands: [.red: (0, 1.06, 1.0), .orange: (4, 1.05, 1.03), .yellow: (-7, 1.14, 1.02),
                                         .green: (-12, 0.70, 0.93), .aqua: (0, 0.75, 0.98), .blue: (0, 0.88, 0.95), .magenta: (-2, 1.16, 0.99)],
                                 shadow: [0.002, 0.003], high: [0.000, 0.007], skin: 0.25)),
        .init(id: "marigold", name: "Marigold", group: "Wedding", note: "Glowing orange, clean whites",
              recipe: LookRecipe(curve: [(0, 0.012), (0.12, 0.108), (0.35, 0.370), (0.62, 0.685), (0.85, 0.898), (1, 0.992)],
                                 warmth: 4, saturation: 1.04, density: 0.40, chromaLimit: 0.27,
                                 bands: [.red: (4, 1.08, 1.0), .orange: (-3, 1.14, 1.02), .yellow: (-15, 1.08, 1.0),
                                         .green: (-8, 0.55, 0.84), .aqua: (0, 0.55, 0.95), .blue: (0, 0.62, 0.95), .magenta: (3, 1.05, 0.98)],
                                 shadow: [0.001, 0.003], high: [0.001, 0.004], skin: 0.3)),
        .init(id: "ganga", name: "Ganga Mist", group: "Wedding", note: "Soft river haze, sage and sea-glass",
              recipe: LookRecipe(curve: [(0, 0.045), (0.12, 0.135), (0.35, 0.365), (0.62, 0.640), (0.85, 0.845), (1, 0.955)],
                                 warmth: 3, tint: -2, saturation: 0.86, density: 0.25, chromaLimit: 0.23,
                                 bands: [.red: (0, 1.05, 0.99), .orange: (0, 0.95, 1.0), .yellow: (4, 0.72, 0.97),
                                         .green: (8, 0.58, 0.92), .aqua: (-8, 0.92, 0.98), .blue: (-22, 0.66, 0.98), .magenta: (0, 0.92, 1.0)],
                                 shadow: [-0.006, 0.004], mid: [-0.003, 0.003], high: [0.0005, 0.009], skin: 0.35)),
        .init(id: "jaali", name: "Jaali Gold", group: "Wedding", note: "Honeyed window light",
              recipe: LookRecipe(curve: [(0, 0.028), (0.12, 0.110), (0.35, 0.355), (0.62, 0.675), (0.85, 0.892), (1, 0.980)],
                                 warmth: 19, tint: 1, saturation: 0.93, density: 0.38, chromaLimit: 0.23,
                                 bands: [.red: (5, 0.98, 0.99), .orange: (2, 1.02, 1.02), .yellow: (-10, 0.95, 1.01),
                                         .green: (-24, 0.48, 0.90), .aqua: (0, 0.30, 0.95), .blue: (0, 0.28, 0.92), .purple: (0, 0.45, 0.95), .magenta: (12, 0.80, 0.98)],
                                 shadow: [0.004, 0.009], mid: [0.002, 0.007], high: [0.002, 0.016], skin: 0.35)),
        .init(id: "ivory", name: "Ivory", group: "Wedding", note: "Champagne and pastel, gentle contrast",
              recipe: LookRecipe(curve: [(0, 0.035), (0.12, 0.138), (0.35, 0.385), (0.62, 0.665), (0.85, 0.880), (1, 0.980)],
                                 warmth: 3, saturation: 0.74, density: 0.18, chromaLimit: 0.20,
                                 bands: [.red: (0, 1.0, 1.0), .orange: (0, 0.96, 1.03), .yellow: (-8, 0.72, 1.02),
                                         .green: (-14, 0.58, 0.96), .blue: (0, 0.65, 1.0), .magenta: (0, 0.95, 1.02)],
                                 shadow: [0.001, 0.003], mid: [0.001, 0.003], high: [0.001, 0.007], skin: 0.45)),
        .init(id: "velvet", name: "Velvet", group: "Wedding", note: "Low, moody and rich",
              recipe: LookRecipe(curve: [(0, 0.022), (0.12, 0.062), (0.35, 0.265), (0.62, 0.585), (0.85, 0.835), (1, 0.945)],
                                 warmth: 5, saturation: 0.86, density: 0.60, chromaLimit: 0.22,
                                 bands: [.red: (2, 1.03, 0.94), .orange: (0, 0.98, 1.03), .yellow: (-8, 0.74, 0.96),
                                         .green: (4, 0.58, 0.80), .aqua: (0, 0.58, 0.85), .blue: (0, 0.55, 0.82), .purple: (0, 0.72, 0.88), .magenta: (0, 0.85, 0.92)],
                                 shadow: [0.004, 0.006], mid: [0.001, 0.003], high: [0.001, 0.009], skin: 0.4)),
    ]

    static let film: [BuiltInLook] = [
        .init(id: "monsoon", name: "Monsoon", group: "Film", note: "Muted greens under a soft sky",
              recipe: LookRecipe(curve: [(0, 0.034), (0.12, 0.118), (0.35, 0.340), (0.62, 0.630), (0.85, 0.855), (1, 0.965)],
                                 warmth: -2, tint: -1, saturation: 0.84, density: 0.35, chromaLimit: 0.22,
                                 bands: [.red: (0, 0.98, 0.98), .orange: (0, 1.0, 1.03), .yellow: (10, 0.66, 0.92),
                                         .green: (6, 0.60, 0.82), .aqua: (0, 0.66, 0.95), .blue: (-12, 0.62, 0.98), .magenta: (0, 0.85, 0.98)],
                                 shadow: [-0.005, 0.000], mid: [-0.002, 0.002], high: [0.000, 0.004], skin: 0.4)),
        .init(id: "meadow", name: "Meadow", group: "Film", note: "Hazy sun and yellow-green light",
              recipe: LookRecipe(curve: [(0, 0.050), (0.12, 0.155), (0.35, 0.395), (0.62, 0.680), (0.85, 0.885), (1, 0.985)],
                                 warmth: 8, tint: -3, saturation: 0.88, density: 0.25, chromaLimit: 0.23,
                                 bands: [.orange: (0, 0.95, 1.03), .yellow: (5, 0.82, 1.02), .green: (-16, 0.68, 0.98),
                                         .aqua: (-10, 0.55, 1.0), .blue: (-15, 0.55, 1.03), .magenta: (0, 0.92, 1.0)],
                                 shadow: [-0.004, 0.008], mid: [-0.002, 0.005], high: [0.000, 0.011], skin: 0.35)),
        .init(id: "lake", name: "Lake Blue", group: "Film", note: "Deep teal water, warm skin",
              recipe: LookRecipe(curve: [(0, 0.016), (0.12, 0.095), (0.35, 0.340), (0.62, 0.660), (0.85, 0.882), (1, 0.982)],
                                 warmth: 1, saturation: 0.97, density: 0.42, chromaLimit: 0.24,
                                 bands: [.red: (2, 1.0, 0.98), .orange: (0, 1.05, 1.03), .yellow: (-10, 0.86, 1.0), .green: (12, 0.60, 0.86),
                                         .aqua: (2, 1.05, 0.90), .blue: (-20, 0.95, 0.92), .purple: (-14, 0.75, 0.94)],
                                 shadow: [-0.005, -0.005], mid: [-0.001, 0.000], high: [0.002, 0.008], skin: 0.35)),
        .init(id: "softfilm", name: "Soft Film", group: "Film", note: "Portrait negative: open shade, peach skin",
              recipe: LookRecipe(curve: [(0, 0.032), (0.12, 0.140), (0.35, 0.385), (0.62, 0.668), (0.85, 0.872), (1, 0.975)],
                                 warmth: 4, tint: 1, saturation: 0.93, density: 0.40, chromaLimit: 0.24,
                                 bands: [.red: (3, 0.98, 1.0), .orange: (2, 0.97, 1.04), .yellow: (-4, 0.88, 1.01),
                                         .green: (8, 0.72, 0.94), .aqua: (-6, 0.80, 0.98), .blue: (-8, 0.82, 0.98), .magenta: (2, 0.95, 1.0)],
                                 shadow: [-0.002, 0.003], mid: [0.002, 0.003], high: [0.002, 0.007], skin: 0.5)),
        .init(id: "matte", name: "Faded Matte", group: "Film", note: "Lifted blacks, low contrast",
              recipe: LookRecipe(curve: [(0, 0.095), (0.12, 0.165), (0.35, 0.350), (0.62, 0.625), (0.85, 0.830), (1, 0.935)],
                                 warmth: 3, saturation: 0.78, density: 0.30, chromaLimit: 0.20,
                                 bands: [.yellow: (-5, 0.85, 1.0), .green: (6, 0.66, 0.94), .blue: (-10, 0.72, 0.97)],
                                 shadow: [0.001, -0.004], mid: [0.001, 0.003], high: [0.001, 0.010], skin: 0.35)),
        .init(id: "slide", name: "Slide", group: "Film", note: "Crisp contrast, dense colour",
              recipe: LookRecipe(curve: [(0, 0.000), (0.12, 0.078), (0.35, 0.335), (0.62, 0.690), (0.85, 0.915), (1, 1.000)],
                                 saturation: 1.10, density: 0.55, chromaLimit: 0.30,
                                 bands: [.orange: (0, 0.92, 1.02), .green: (4, 0.92, 0.92), .blue: (-4, 1.03, 0.94)], skin: 0.3)),
        .init(id: "clean", name: "Clean", group: "Film", note: "A light polish that suits any photo",
              recipe: LookRecipe(curve: [(0, 0.004), (0.12, 0.112), (0.35, 0.362), (0.62, 0.662), (0.85, 0.880), (1, 0.996)],
                                 warmth: 1, saturation: 1.02, density: 0.22, chromaLimit: 0.29,
                                 bands: [.yellow: (0, 0.94, 1.0), .green: (-4, 0.86, 0.96)], skin: 0.35)),
    ]

    static let mono: [BuiltInLook] = [
        .init(id: "silver", name: "Silver", group: "Black & white", note: "Soft greys, luminous skin",
              recipe: LookRecipe(curve: [(0, 0.035), (0.12, 0.120), (0.35, 0.365), (0.62, 0.670), (0.85, 0.885), (1, 0.980)],
                                 mono: true, monoMix: [0.46, 0.44, 0.10])),
        .init(id: "ink", name: "Ink", group: "Black & white", note: "Deep blacks, strong shape",
              recipe: LookRecipe(curve: [(0, 0.000), (0.12, 0.058), (0.35, 0.300), (0.62, 0.690), (0.85, 0.925), (1, 1.000)],
                                 mono: true, monoMix: [0.40, 0.50, 0.10])),
        .init(id: "selenium", name: "Warm Print", group: "Black & white", note: "Darkroom paper with a brown tone",
              recipe: LookRecipe(curve: [(0, 0.030), (0.12, 0.105), (0.35, 0.345), (0.62, 0.660), (0.85, 0.880), (1, 0.972)],
                                 shadow: [0.005, 0.008], mid: [0.004, 0.012], high: [0.001, 0.010], mono: true, monoMix: [0.42, 0.48, 0.10])),
    ]
}
