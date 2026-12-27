import Foundation

/// Looks built around styles that professional photographers are known for, rather than around any one person.
extension BuiltInLook {
    private typealias B = [MixerBand: (Double, Double, Double)]
    private static func look(_ id: String, _ name: String, _ group: String, _ note: String, _ c: [Double], warm: Double = 0, tint: Double = 0, sat: Double = 1, dense: Double = 0.3, limit: Double = 0.26,
                             _ bands: [MixerBand: (Double, Double, Double)] = [:], s: SIMD2<Double> = [0, 0], m: SIMD2<Double> = [0, 0], h: SIMD2<Double> = [0, 0], skin: Double = 0.35) -> BuiltInLook {
        // Six tones: black, deep shadow, shadow, middle, light, white.
        let x = [0, 0.12, 0.35, 0.62, 0.85, 1]
        return .init(id: id, name: name, group: group, note: note, recipe: LookRecipe(curve: Array(zip(x, c)), warmth: warm, tint: tint, saturation: sat, density: dense, chromaLimit: limit, bands: bands, shadow: s, mid: m, high: h, skin: skin))
    }
    private static func grey(_ id: String, _ name: String, _ note: String, _ c: [Double], _ mix: SIMD3<Double>, s: SIMD2<Double> = [0, 0], m: SIMD2<Double> = [0, 0], h: SIMD2<Double> = [0, 0]) -> BuiltInLook {
        .init(id: id, name: name, group: "Black & white", note: note, recipe: LookRecipe(curve: Array(zip([0, 0.12, 0.35, 0.62, 0.85, 1], c)), shadow: s, mid: m, high: h, mono: true, monoMix: mix))
    }

    static let portrait: [BuiltInLook] = [
        look("peach", "Peach", "Portrait", "Soft, warm skin and creamy light", [0.022, 0.128, 0.392, 0.690, 0.892, 0.988], warm: 6, tint: 2, sat: 0.95, dense: 0.26, limit: 0.24,
             [.red: (6, 0.92, 1.03), .orange: (1, 0.96, 1.05), .yellow: (-8, 0.80, 1.02), .green: (-6, 0.60, 0.98), .blue: (-4, 0.68, 1.0), .magenta: (4, 0.88, 1.02)], m: [0.003, 0.004], h: [0.002, 0.006], skin: 0.6),
        look("porcelain", "Porcelain", "Portrait", "Pale, clean and cool", [0.030, 0.140, 0.410, 0.712, 0.906, 0.995], warm: -4, tint: 2, sat: 0.80, dense: 0.18, limit: 0.22,
             [.red: (-3, 0.92, 1.03), .orange: (-2, 0.80, 1.07), .yellow: (-6, 0.62, 1.05), .green: (6, 0.50, 1.0), .aqua: (0, 0.70, 1.02), .blue: (0, 0.72, 1.02)], s: [0.000, -0.004], h: [0.001, -0.001], skin: 0.5),
        look("bronze", "Bronze", "Portrait", "Sun-kissed skin with depth", [0.010, 0.082, 0.325, 0.658, 0.888, 0.985], warm: 10, sat: 0.98, dense: 0.55, limit: 0.24,
             [.red: (6, 1.0, 0.95), .orange: (2, 1.12, 0.96), .yellow: (-12, 0.86, 0.97), .green: (-16, 0.50, 0.84), .aqua: (0, 0.60, 0.92), .blue: (-8, 0.66, 0.90)], s: [0.003, 0.006], m: [0.002, 0.005], h: [0.001, 0.008], skin: 0.5),
        look("editorial", "Editorial", "Portrait", "Magazine contrast, quiet backgrounds", [0.006, 0.080, 0.340, 0.684, 0.910, 0.998], sat: 0.90, dense: 0.42, limit: 0.25,
             [.red: (0, 1.06, 0.98), .orange: (0, 0.90, 1.03), .yellow: (-4, 0.66, 1.0), .green: (4, 0.48, 0.88), .aqua: (0, 0.60, 0.95), .blue: (0, 0.66, 0.92), .magenta: (0, 0.92, 1.0)], s: [-0.001, -0.004], h: [0.001, 0.002], skin: 0.5),
        look("rosewater", "Rosewater", "Portrait", "Blush tones, gentle shadows", [0.036, 0.142, 0.388, 0.676, 0.884, 0.985], warm: 2, tint: 7, sat: 0.90, dense: 0.25, limit: 0.23,
             [.red: (-6, 1.02, 1.02), .orange: (-3, 0.90, 1.05), .yellow: (-10, 0.62, 1.03), .green: (0, 0.48, 0.98), .blue: (6, 0.70, 1.0), .magenta: (0, 1.04, 1.02)], s: [0.004, 0.000], m: [0.004, 0.000], h: [0.004, 0.003], skin: 0.35),
        look("honest", "True Skin", "Portrait", "Natural colour, just better light", [0.008, 0.118, 0.372, 0.672, 0.882, 0.994], warm: 2, sat: 0.98, dense: 0.24, limit: 0.28,
             [.orange: (0, 0.95, 1.03), .yellow: (-2, 0.90, 1.0), .green: (-2, 0.84, 0.96)], h: [0.000, 0.002], skin: 0.6),
    ]

    static let airy: [BuiltInLook] = [
        look("linen", "Linen", "Bright & airy", "White walls, soft beige, no harsh colour", [0.045, 0.172, 0.448, 0.742, 0.922, 0.997], warm: 3, sat: 0.78, dense: 0.12, limit: 0.20,
             [.red: (2, 0.92, 1.03), .orange: (0, 0.86, 1.05), .yellow: (-8, 0.55, 1.08), .green: (-10, 0.42, 1.10), .aqua: (0, 0.50, 1.05), .blue: (0, 0.52, 1.06)], m: [0.001, 0.003], h: [0.000, 0.004], skin: 0.5),
        look("cloud", "Cloud", "Bright & airy", "Light, cool and weightless", [0.050, 0.180, 0.452, 0.738, 0.918, 0.998], warm: -5, sat: 0.80, dense: 0.12, limit: 0.21,
             [.orange: (0, 0.90, 1.05), .yellow: (0, 0.58, 1.06), .green: (10, 0.52, 1.08), .aqua: (0, 0.85, 1.05), .blue: (-8, 0.85, 1.06)], s: [-0.002, -0.003], h: [-0.001, -0.002], skin: 0.45),
        look("coastal", "Coastal", "Bright & airy", "Turquoise water, pale sand", [0.024, 0.146, 0.420, 0.716, 0.908, 0.996], warm: 1, sat: 0.98, dense: 0.24, limit: 0.23,
             [.orange: (0, 0.90, 1.05), .yellow: (-6, 0.66, 1.06), .green: (22, 0.62, 1.02), .aqua: (-4, 1.10, 1.03), .blue: (-24, 0.98, 1.03)], h: [0.000, 0.003], skin: 0.45),
        look("nordic", "Nordic", "Bright & airy", "Clean, spare and slightly cold", [0.030, 0.138, 0.398, 0.702, 0.904, 0.994], warm: -7, sat: 0.70, dense: 0.20, limit: 0.20,
             [.red: (0, 1.05, 1.0), .orange: (0, 0.95, 1.04), .yellow: (0, 0.52, 1.02), .green: (12, 0.45, 0.96), .blue: (-6, 0.80, 1.0)], s: [-0.002, -0.005], h: [0.000, 0.001], skin: 0.5),
        look("meringue", "Meringue", "Bright & airy", "Pastel sweetness for cakes, babies and spring", [0.052, 0.176, 0.440, 0.726, 0.912, 0.994], warm: 2, tint: 4, sat: 0.94, dense: 0.08, limit: 0.18,
             [.red: (-4, 0.96, 1.05), .orange: (0, 0.92, 1.06), .yellow: (-4, 0.82, 1.06), .green: (6, 0.66, 1.08), .blue: (6, 0.82, 1.06), .magenta: (0, 1.0, 1.05)], m: [0.002, 0.001], h: [0.002, 0.003], skin: 0.4),
    ]

    static let moody: [BuiltInLook] = [
        look("forest", "Deep Forest", "Moody", "Dark, cool greens with warm skin", [0.020, 0.072, 0.275, 0.590, 0.835, 0.955], warm: 2, tint: -2, sat: 0.84, dense: 0.55, limit: 0.20,
             [.red: (4, 1.0, 0.96), .orange: (0, 1.05, 1.04), .yellow: (14, 0.55, 0.84), .green: (24, 0.52, 0.72), .aqua: (0, 0.68, 0.82), .blue: (-16, 0.62, 0.84)], s: [-0.006, 0.000], m: [-0.002, 0.001], h: [0.001, 0.008], skin: 0.5),
        look("espresso", "Espresso", "Moody", "Coffee browns and candlelight", [0.028, 0.080, 0.290, 0.600, 0.830, 0.940], warm: 9, sat: 0.72, dense: 0.50, limit: 0.19,
             [.red: (8, 0.92, 0.94), .orange: (0, 1.0, 1.0), .yellow: (-14, 0.74, 0.96), .green: (-30, 0.42, 0.80), .aqua: (0, 0.35, 0.86), .blue: (0, 0.35, 0.82), .purple: (0, 0.45, 0.88), .magenta: (10, 0.62, 0.92)], s: [0.005, 0.010], m: [0.003, 0.008], h: [0.002, 0.012], skin: 0.35),
        look("overcast", "Overcast", "Moody", "Rain-washed greys, muted colour", [0.030, 0.105, 0.315, 0.602, 0.832, 0.948], warm: -6, sat: 0.66, dense: 0.38, limit: 0.19,
             [.red: (0, 1.10, 0.96), .orange: (0, 1.05, 1.03), .yellow: (6, 0.55, 0.94), .green: (10, 0.50, 0.82), .aqua: (0, 0.75, 0.94), .blue: (-10, 0.80, 0.94)], s: [-0.003, -0.005], m: [-0.001, -0.002], h: [0.000, 0.003], skin: 0.5),
        look("ember", "Ember", "Moody", "Firelight against near-black", [0.012, 0.050, 0.262, 0.610, 0.870, 0.968], warm: 12, sat: 0.98, dense: 0.60, limit: 0.24,
             [.red: (6, 1.06, 0.95), .orange: (-2, 1.12, 1.02), .yellow: (-16, 1.02, 1.0), .green: (-26, 0.36, 0.72), .aqua: (0, 0.42, 0.80), .blue: (-6, 0.50, 0.76)], s: [0.002, 0.002], m: [0.003, 0.007], h: [0.002, 0.014], skin: 0.3),
        look("rust", "Rust", "Moody", "Autumn oranges, olive shadows", [0.024, 0.090, 0.310, 0.622, 0.852, 0.958], warm: 7, sat: 0.86, dense: 0.50, limit: 0.22,
             [.red: (12, 1.02, 0.94), .orange: (-2, 1.08, 0.98), .yellow: (-22, 0.92, 0.94), .green: (-34, 0.62, 0.82), .aqua: (-10, 0.45, 0.88), .blue: (-20, 0.45, 0.88)], s: [-0.003, 0.007], m: [0.001, 0.005], h: [0.002, 0.009], skin: 0.35),
        look("storm", "Storm", "Moody", "Heavy skies, steel and shadow", [0.010, 0.062, 0.285, 0.620, 0.862, 0.970], warm: -9, sat: 0.72, dense: 0.52, limit: 0.20,
             [.red: (0, 1.05, 0.95), .orange: (0, 1.10, 1.02), .yellow: (0, 0.58, 0.92), .green: (16, 0.48, 0.76), .aqua: (0, 0.85, 0.86), .blue: (-10, 0.92, 0.82)], s: [-0.004, -0.008], m: [-0.002, -0.003], h: [0.000, 0.002], skin: 0.5),
    ]

    static let travel: [BuiltInLook] = [
        look("rajwada", "Rajwada", "Travel", "Sandstone, saffron and blue sky", [0.014, 0.102, 0.352, 0.672, 0.888, 0.986], warm: 7, sat: 1.02, dense: 0.46, limit: 0.25,
             [.red: (4, 1.04, 0.98), .orange: (0, 1.10, 1.02), .yellow: (-12, 0.94, 1.0), .green: (-10, 0.58, 0.88), .aqua: (4, 0.95, 0.92), .blue: (-14, 0.92, 0.88)], s: [0.001, 0.002], m: [0.001, 0.004], h: [0.001, 0.006]),
        look("dunes", "Dunes", "Travel", "Desert light, sky turned to dusk", [0.026, 0.120, 0.368, 0.672, 0.882, 0.980], warm: 11, sat: 0.84, dense: 0.36, limit: 0.22,
             [.red: (6, 0.96, 0.98), .orange: (0, 1.0, 1.02), .yellow: (-18, 0.82, 1.02), .green: (-24, 0.44, 0.92), .aqua: (0, 0.70, 0.96), .blue: (-26, 0.62, 0.96)], m: [0.002, 0.005], h: [0.003, 0.008], skin: 0.4),
        look("alpine", "Alpine", "Travel", "Crisp peaks, deep lakes, cold air", [0.004, 0.084, 0.342, 0.682, 0.908, 0.998], warm: -5, sat: 1.0, dense: 0.46, limit: 0.25,
             [.orange: (0, 1.0, 1.02), .yellow: (4, 0.74, 0.98), .green: (14, 0.64, 0.80), .aqua: (-2, 1.08, 0.90), .blue: (-14, 1.02, 0.84)], s: [-0.003, -0.005], h: [0.001, 0.002], skin: 0.45),
        look("tropic", "Tropic", "Travel", "Palm greens and glowing water", [0.012, 0.112, 0.370, 0.688, 0.900, 0.994], warm: 4, sat: 1.06, dense: 0.40, limit: 0.26,
             [.red: (2, 1.0, 1.0), .orange: (0, 1.02, 1.03), .yellow: (4, 0.94, 1.02), .green: (12, 0.84, 0.90), .aqua: (-6, 1.14, 0.98), .blue: (-26, 1.04, 0.94)], h: [0.001, 0.005], skin: 0.4),
        look("aegean", "Aegean", "Travel", "White walls, one perfect blue", [0.016, 0.124, 0.392, 0.712, 0.918, 0.998], warm: 2, sat: 0.92, dense: 0.34, limit: 0.26,
             [.red: (0, 0.98, 1.0), .orange: (0, 0.94, 1.04), .yellow: (-8, 0.58, 1.05), .green: (8, 0.46, 0.96), .aqua: (10, 1.06, 0.96), .blue: (-4, 1.18, 0.90)], h: [0.001, 0.004], skin: 0.45),
        look("goldcoast", "Golden Coast", "Travel", "Last hour of sun by the sea", [0.022, 0.112, 0.362, 0.682, 0.896, 0.986], warm: 14, tint: 3, sat: 0.98, dense: 0.36, limit: 0.24,
             [.red: (4, 1.02, 1.0), .orange: (-1, 1.06, 1.03), .yellow: (-16, 0.98, 1.03), .green: (-20, 0.56, 0.92), .aqua: (-4, 0.80, 0.96), .blue: (-10, 0.72, 0.94)], s: [0.002, -0.002], m: [0.003, 0.005], h: [0.003, 0.011], skin: 0.35),
    ]

    static let cinematic: [BuiltInLook] = [
        look("tealorange", "Teal & Orange", "Cinematic", "The blockbuster split, kept natural on skin", [0.012, 0.082, 0.325, 0.655, 0.884, 0.982], warm: 2, sat: 0.96, dense: 0.46, limit: 0.23,
             [.red: (12, 1.0, 0.98), .orange: (0, 1.12, 1.04), .yellow: (-22, 0.88, 1.0), .green: (38, 0.52, 0.84), .aqua: (2, 1.06, 0.90), .blue: (-34, 0.94, 0.88), .purple: (-20, 0.55, 0.92), .magenta: (14, 0.72, 0.96)], s: [-0.012, -0.007], m: [-0.002, 0.000], h: [0.004, 0.011], skin: 0.55),
        look("bleach", "Bleach Bypass", "Cinematic", "Silver-heavy contrast, drained colour", [0.004, 0.056, 0.300, 0.690, 0.922, 0.998], warm: -2, sat: 0.46, dense: 0.55, limit: 0.17,
             [.red: (0, 1.2, 0.95), .orange: (0, 1.15, 1.0)], s: [-0.002, -0.003], h: [0.001, 0.003], skin: 0.4),
        look("emerald", "Emerald", "Cinematic", "Green shadows, amber lamps", [0.018, 0.084, 0.315, 0.638, 0.872, 0.972], warm: 4, tint: -5, sat: 0.88, dense: 0.46, limit: 0.22,
             [.red: (4, 1.0, 0.96), .orange: (0, 1.06, 1.03), .yellow: (-6, 0.82, 0.98), .green: (10, 0.72, 0.80), .aqua: (-10, 0.92, 0.86), .blue: (-40, 0.60, 0.84)], s: [-0.011, 0.004], m: [-0.004, 0.003], h: [0.001, 0.010], skin: 0.5),
        look("noirblue", "Blue Noir", "Cinematic", "Night scenes in ink and moonlight", [0.010, 0.060, 0.278, 0.606, 0.862, 0.972], warm: -8, sat: 0.80, dense: 0.50, limit: 0.22,
             [.red: (0, 1.06, 0.95), .orange: (0, 1.05, 1.02), .yellow: (-8, 0.68, 0.98), .green: (30, 0.42, 0.78), .aqua: (6, 1.0, 0.88), .blue: (-4, 1.08, 0.86)], s: [-0.004, -0.017], m: [-0.002, -0.006], h: [0.001, 0.005], skin: 0.5),
        look("arthouse", "Art House", "Cinematic", "Faded, thoughtful, a little green", [0.060, 0.132, 0.332, 0.610, 0.826, 0.930], warm: 3, tint: -3, sat: 0.74, dense: 0.38, limit: 0.19,
             [.red: (4, 1.08, 0.96), .orange: (0, 1.0, 1.02), .yellow: (-4, 0.74, 0.96), .green: (6, 0.60, 0.88), .blue: (-18, 0.62, 0.94)], s: [-0.006, 0.003], m: [-0.002, 0.004], h: [0.000, 0.012], skin: 0.4),
        look("epic", "Epic", "Cinematic", "Wide-screen drama for landscapes", [0.002, 0.066, 0.308, 0.660, 0.900, 0.992], warm: 1, sat: 0.94, dense: 0.60, limit: 0.23,
             [.red: (2, 1.05, 0.95), .orange: (0, 1.05, 1.0), .yellow: (-8, 0.80, 0.96), .green: (6, 0.58, 0.78), .aqua: (0, 0.95, 0.84), .blue: (-12, 0.90, 0.80)], s: [-0.004, -0.004], h: [0.002, 0.007]),
    ]

    static let street: [BuiltInLook] = [
        look("neon", "Neon", "Street & night", "Magenta and cyan signs after rain", [0.010, 0.066, 0.302, 0.650, 0.892, 0.988], warm: -6, tint: 7, sat: 1.10, dense: 0.46, limit: 0.29,
             [.red: (-10, 1.10, 1.0), .orange: (-4, 0.98, 1.02), .yellow: (-14, 0.80, 1.0), .green: (40, 0.62, 0.86), .aqua: (8, 1.16, 0.98), .blue: (6, 1.12, 0.94), .purple: (8, 1.16, 1.0), .magenta: (-4, 1.18, 1.0)], s: [0.004, -0.014], m: [0.003, -0.005], h: [-0.002, 0.000], skin: 0.35),
        look("tokyo", "Tokyo Rain", "Street & night", "Cool concrete, warm windows", [0.024, 0.092, 0.318, 0.632, 0.866, 0.970], warm: -5, sat: 0.86, dense: 0.42, limit: 0.22,
             [.red: (0, 1.10, 0.98), .orange: (-2, 1.06, 1.04), .yellow: (-12, 0.88, 1.02), .green: (34, 0.50, 0.84), .aqua: (4, 0.96, 0.92), .blue: (-10, 0.90, 0.90)], s: [-0.006, -0.010], m: [-0.002, -0.003], h: [0.003, 0.007], skin: 0.45),
        look("concrete", "Concrete", "Street & night", "Urban greys with one strong accent", [0.012, 0.086, 0.325, 0.652, 0.884, 0.984], warm: -2, sat: 0.62, dense: 0.46, limit: 0.23,
             [.red: (0, 1.55, 0.94), .orange: (0, 1.15, 1.02), .yellow: (0, 1.05, 1.0), .green: (0, 0.42, 0.85), .aqua: (0, 0.62, 0.94), .blue: (0, 0.68, 0.90)], s: [-0.001, -0.003], skin: 0.45),
        look("sodium", "Street Lamp", "Street & night", "Old orange lamps, dark corners", [0.018, 0.070, 0.300, 0.636, 0.880, 0.974], warm: 13, sat: 0.84, dense: 0.50, limit: 0.23,
             [.red: (6, 1.0, 0.96), .orange: (-2, 1.10, 1.03), .yellow: (-16, 1.0, 1.02), .green: (-14, 0.44, 0.80), .aqua: (0, 0.62, 0.88), .blue: (-8, 0.62, 0.84)], s: [-0.004, 0.000], m: [0.002, 0.006], h: [0.003, 0.013], skin: 0.25),
    ]

    static let vintage: [BuiltInLook] = [
        look("seventies", "Seventies", "Vintage", "Yellowed prints from a family album", [0.070, 0.158, 0.372, 0.655, 0.852, 0.940], warm: 11, tint: -1, sat: 0.84, dense: 0.30, limit: 0.20,
             [.red: (10, 1.02, 0.98), .orange: (4, 1.0, 1.0), .yellow: (-6, 0.96, 1.0), .green: (-20, 0.62, 0.96), .blue: (-24, 0.48, 1.0)], s: [0.004, 0.005], m: [0.002, 0.008], h: [0.000, 0.019], skin: 0.2),
        look("instant", "Instant Print", "Vintage", "Milky blacks and a cyan edge", [0.092, 0.168, 0.368, 0.650, 0.850, 0.942], warm: 4, sat: 0.82, dense: 0.24, limit: 0.20,
             [.red: (6, 0.98, 1.0), .orange: (2, 0.94, 1.03), .yellow: (-4, 0.80, 1.03), .green: (12, 0.60, 0.98), .blue: (-20, 0.72, 1.0)], s: [-0.008, -0.004], m: [0.000, 0.003], h: [0.002, 0.014], skin: 0.3),
        look("expired", "Expired Roll", "Vintage", "Magenta drift and soft contrast", [0.066, 0.142, 0.352, 0.640, 0.850, 0.948], warm: 5, tint: 10, sat: 0.86, dense: 0.28, limit: 0.21,
             [.red: (0, 1.0, 1.0), .orange: (0, 0.94, 1.02), .yellow: (-10, 0.80, 1.0), .green: (-14, 0.52, 0.94), .blue: (10, 0.72, 0.98)], s: [0.009, -0.005], m: [0.004, 0.001], h: [0.001, 0.013], skin: 0.2),
        look("partycam", "Party Cam", "Vintage", "Compact-camera flash, punchy and warm", [0.000, 0.060, 0.330, 0.722, 0.945, 1.000], warm: 5, tint: 1, sat: 1.05, dense: 0.40, limit: 0.28,
             [.red: (2, 1.08, 1.0), .orange: (2, 0.98, 1.05), .yellow: (-4, 0.95, 1.03), .green: (6, 0.75, 0.88), .blue: (-8, 0.95, 0.90)], s: [-0.002, 0.003], h: [0.001, 0.005], skin: 0.25),
        look("sunfaded", "Sun-faded", "Vintage", "A postcard left on the windowsill", [0.105, 0.190, 0.405, 0.678, 0.862, 0.946], warm: 7, tint: 2, sat: 0.66, dense: 0.12, limit: 0.16,
             [.orange: (0, 1.0, 1.02), .yellow: (-8, 0.88, 1.03), .green: (-12, 0.62, 1.03), .blue: (-26, 0.78, 1.05)], s: [0.003, -0.002], m: [0.003, 0.004], h: [0.002, 0.014], skin: 0.25),
    ]

    static let moreMono: [BuiltInLook] = [
        grey("platinum", "Platinum", "Long, silvery greys", [0.028, 0.138, 0.392, 0.680, 0.880, 0.976], [0.40, 0.50, 0.10], m: [0.001, 0.003], h: [0.000, 0.003]),
        grey("reportage", "Reportage", "Gritty street contrast", [0.004, 0.070, 0.322, 0.700, 0.918, 0.995], [0.30, 0.60, 0.10]),
        grey("highkey", "High Key", "Almost white, only the essentials", [0.040, 0.205, 0.505, 0.792, 0.948, 1.000], [0.52, 0.40, 0.08]),
        grey("lowkey", "Low Key", "Faces out of darkness", [0.000, 0.034, 0.215, 0.580, 0.860, 0.985], [0.50, 0.42, 0.08]),
        grey("redfilter", "Red Filter", "Black skies, glowing skin", [0.006, 0.084, 0.332, 0.682, 0.900, 0.995], [0.86, 0.20, -0.06]),
    ]

    /// Groups that are unfolded until the user folds them.
    public static let openGroups: Set<String> = [PhotographerStyles.people, "Wedding", "Portrait", "Camera film", "Film codes"]
    /// Groups in the order the app shows them.
    public static let groups = [PhotographerStyles.people, PhotographerStyles.places, "Camera film", "Film codes", "Wedding", "Portrait", "Bright & airy", "Moody", "Cinematic", "Travel", "Street & night", "Film", "Vintage", "Black & white"]
}
