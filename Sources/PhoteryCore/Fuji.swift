import Foundation
import simd

/// Colour in the manner of Fujifilm's film simulations, and "recipes": a simulation plus the picture settings of the camera.
/// Written from the published descriptions of each simulation; no camera data or LUT files are used.
public enum FilmSimulation: String, Codable, CaseIterable, Sendable {
    case provia, velvia, astia, classicChrome, realaAce, proNegHi, proNegStd, classicNeg, nostalgicNeg, eterna, bleachBypass
    case acros, acrosYellow, acrosRed, acrosGreen, monochrome, sepia

    /// Photery's own names: initials and a plain word. The names on the camera are only used for reading recipes: see `named`.
    public var name: String {
        switch self {
        case .provia: "PV Standard"
        case .velvia: "VV Vivid"
        case .astia: "AS Soft"
        case .classicChrome: "CC Chrome"
        case .realaAce: "RA Natural"
        case .proNegHi: "NH Portrait Hi"
        case .proNegStd: "NS Portrait Std"
        case .classicNeg: "CN Classic"
        case .nostalgicNeg: "NN Nostalgic"
        case .eterna: "ET Cinema"
        case .bleachBypass: "EB Bleach Bypass"
        case .acros: "AC Mono"
        case .acrosYellow: "AC Mono + Yellow"
        case .acrosRed: "AC Mono + Red"
        case .acrosGreen: "AC Mono + Green"
        case .monochrome: "Monochrome"
        case .sepia: "Sepia"
        }
    }
    var note: String {
        switch self {
        case .provia: "The standard: natural colour for everything"
        case .velvia: "Vivid slide film for nature and festivals"
        case .astia: "Lively colour with soft, kind skin"
        case .classicChrome: "Calm colour and firm shadows, like magazine pages"
        case .realaAce: "Faithful colour with a crisp tone"
        case .proNegHi: "Natural skin with a little more contrast"
        case .proNegStd: "Soft studio portraits"
        case .classicNeg: "Snapshots from the one-hour lab"
        case .nostalgicNeg: "Amber highlights, rich shadows"
        case .eterna: "Quiet cinema colour, long soft tones"
        case .bleachBypass: "Hard contrast, almost no colour"
        case .acros: "Fine black and white with deep blacks"
        case .acrosYellow: "A little more contrast, darker skies"
        case .acrosRed: "Dramatic skies, luminous skin"
        case .acrosGreen: "Rich skin tones, bright leaves"
        case .monochrome: "Plain black and white"
        case .sepia: "Warm brown, like an old print"
        }
    }
    public var isMono: Bool { [.acros, .acrosYellow, .acrosRed, .acrosGreen, .monochrome, .sepia].contains(self) }

    var recipe: LookRecipe {
        let x = [0, 0.12, 0.35, 0.62, 0.85, 1]
        func colour(_ c: [Double], sat: Double, dense: Double, limit: Double, _ bands: [MixerBand: (Double, Double, Double)], s: SIMD2<Double> = .zero, m: SIMD2<Double> = .zero, h: SIMD2<Double> = .zero, skin: Double, tint: Double = 0) -> LookRecipe {
            LookRecipe(curve: Array(zip(x, c)), tint: tint, saturation: sat, density: dense, chromaLimit: limit, bands: bands, shadow: s, mid: m, high: h, skin: skin)
        }
        func grey(_ c: [Double], _ mix: SIMD3<Double>, s: SIMD2<Double> = .zero, m: SIMD2<Double> = .zero, h: SIMD2<Double> = .zero) -> LookRecipe {
            LookRecipe(curve: Array(zip(x, c)), shadow: s, mid: m, high: h, mono: true, monoMix: mix)
        }
        let acros = [0.000, 0.088, 0.336, 0.668, 0.892, 0.990]
        switch self {
        case .provia:
            return colour([0, 0.112, 0.348, 0.635, 0.866, 1], sat: 1.04, dense: 0.18, limit: 0.31, [.green: (-1, 1.0, 0.98), .aqua: (-2, 1.02, 0.98), .blue: (-1, 1.04, 0.96)], skin: 0.15)
        case .velvia:
            return colour([0, 0.082, 0.332, 0.678, 0.910, 1], sat: 1.16, dense: 0.46, limit: 0.305,
                          [.red: (-3, 1.05, 0.98), .orange: (-2, 0.92, 1.06), .yellow: (1, 1.05, 1.0), .green: (4, 1.12, 0.93), .aqua: (4, 1.08, 0.95), .blue: (3, 1.14, 0.90), .purple: (0, 1.05, 0.94), .magenta: (-2, 1.06, 0.98)], skin: 0.10)
        case .astia:
            return colour([0.002, 0.120, 0.374, 0.664, 0.868, 0.986], sat: 1.10, dense: 0.20, limit: 0.30,
                          [.red: (-3, 1.04, 1.0), .orange: (-4, 0.95, 1.04), .yellow: (0, 1.0, 1.01), .green: (3, 1.06, 0.98), .blue: (1, 1.12, 0.95), .magenta: (-2, 1.06, 1.0)], m: [0.0015, 0], skin: 0.20)
        case .classicChrome:
            return colour([0, 0.084, 0.318, 0.626, 0.866, 0.986], sat: 0.80, dense: 0.46, limit: 0.215,
                          [.red: (7, 0.92, 0.93), .orange: (2, 0.90, 0.98), .yellow: (-6, 0.80, 0.97), .green: (-12, 0.62, 0.91), .aqua: (8, 0.74, 0.94), .blue: (-15, 0.80, 0.92), .purple: (-10, 0.72, 0.93), .magenta: (8, 0.78, 0.96)],
                          s: [-0.0008, -0.002], h: [0, 0.0015], skin: 0.22)
        case .realaAce:
            return colour([0, 0.098, 0.342, 0.652, 0.886, 0.996], sat: 0.96, dense: 0.26, limit: 0.28,
                          [.red: (2, 0.99, 0.98), .orange: (0, 0.96, 1.02), .yellow: (-2, 0.94, 1.0), .green: (4, 0.90, 0.95), .aqua: (2, 0.94, 0.96), .blue: (-4, 0.96, 0.94)], s: [-0.0008, -0.0005], skin: 0.32)
        case .proNegHi:
            return colour([0.004, 0.106, 0.352, 0.650, 0.878, 0.990], sat: 0.91, dense: 0.22, limit: 0.27,
                          [.red: (1, 0.96, 1.0), .orange: (0, 0.94, 1.03), .yellow: (-3, 0.86, 1.0), .green: (0, 0.80, 0.96), .blue: (-3, 0.86, 0.97)], skin: 0.42)
        case .proNegStd:
            return colour([0.012, 0.130, 0.366, 0.636, 0.846, 0.974], sat: 0.86, dense: 0.18, limit: 0.25,
                          [.red: (1, 0.95, 1.01), .orange: (0, 0.92, 1.03), .yellow: (-3, 0.82, 1.0), .green: (0, 0.74, 0.97), .blue: (-3, 0.82, 0.98)], skin: 0.45)
        case .classicNeg:
            return colour([0.004, 0.082, 0.318, 0.652, 0.896, 0.986], sat: 0.88, dense: 0.42, limit: 0.235,
                          [.red: (9, 1.03, 0.94), .orange: (-1, 0.95, 1.0), .yellow: (-4, 0.80, 1.0), .green: (20, 0.70, 0.86), .aqua: (8, 0.82, 0.88), .blue: (-15, 0.82, 0.88), .purple: (-8, 0.80, 0.92), .magenta: (13, 0.90, 0.97)],
                          s: [-0.0065, -0.0010], m: [0.0005, 0.001], h: [0.0040, 0.0060], skin: 0.20)
        case .nostalgicNeg:
            return colour([0.010, 0.102, 0.350, 0.656, 0.868, 0.974], sat: 1.0, dense: 0.38, limit: 0.25,
                          [.red: (5, 1.05, 0.96), .orange: (1, 1.05, 1.0), .yellow: (-10, 1.0, 0.99), .green: (-14, 0.74, 0.92), .aqua: (-4, 0.78, 0.94), .blue: (-8, 0.80, 0.92), .magenta: (6, 0.92, 0.97)],
                          s: [0.0020, 0.0015], m: [0.0025, 0.0060], h: [0.0040, 0.0170], skin: 0.20)
        case .eterna:
            return colour([0.018, 0.134, 0.352, 0.604, 0.802, 0.944], sat: 0.72, dense: 0.26, limit: 0.205,
                          [.red: (4, 0.90, 0.97), .orange: (1, 0.92, 1.0), .yellow: (-5, 0.80, 0.99), .green: (8, 0.70, 0.93), .aqua: (4, 0.82, 0.96), .blue: (-8, 0.80, 0.96), .magenta: (5, 0.82, 0.98)],
                          s: [-0.0020, -0.0022], h: [0.0005, 0.0015], skin: 0.25)
        case .bleachBypass:
            return colour([0, 0.060, 0.296, 0.672, 0.908, 0.990], sat: 0.42, dense: 0.40, limit: 0.15,
                          [.red: (4, 1.05, 0.95), .green: (4, 0.80, 0.92), .blue: (-8, 0.90, 0.92)], s: [-0.001, -0.002], h: [0, 0.001], skin: 0.15)
        case .acros: return grey(acros, [0.30, 0.59, 0.11])
        case .acrosYellow: return grey([0, 0.084, 0.332, 0.672, 0.896, 0.991], [0.42, 0.55, 0.03])
        case .acrosRed: return grey([0, 0.078, 0.326, 0.680, 0.905, 0.994], [0.74, 0.30, -0.04])
        case .acrosGreen: return grey([0, 0.090, 0.332, 0.660, 0.888, 0.990], [0.16, 0.76, 0.08])
        case .monochrome: return grey([0, 0.112, 0.348, 0.635, 0.866, 1], [0.30, 0.59, 0.11])
        case .sepia: return grey([0.012, 0.118, 0.350, 0.632, 0.858, 0.984], [0.32, 0.58, 0.10], s: [0.010, 0.022], m: [0.012, 0.036], h: [0.004, 0.022])
        }
    }

    static func named(_ s: String) -> FilmSimulation? {
        let own = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let f = allCases.first(where: { $0.name.lowercased() == own }) { return f }
        let t = s.lowercased().replacingOccurrences(of: "negative", with: "neg").filter { $0.isLetter || $0 == "+" }
        // The longer names first: "Eterna Bleach Bypass" also contains "Eterna".
        if t.contains("bleach") { return .bleachBypass }
        if t.contains("nostalgic") { return .nostalgicNeg }
        if t.contains("classicneg") || t == "cn" { return .classicNeg }
        if t.contains("chrome") { return .classicChrome }
        if t.contains("reala") { return .realaAce }
        if t.contains("proneg") { return t.contains("hi") ? .proNegHi : .proNegStd }
        if t.contains("acros") {
            let f = t.components(separatedBy: "acros").last ?? ""
            return f.contains("r") && !f.contains("gr") ? .acrosRed : f.contains("y") ? .acrosYellow : f.contains("g") ? .acrosGreen : .acros
        }
        if t.contains("eterna") || t.contains("cinema") { return .eterna }
        if t.contains("velvia") || t.contains("vivid") { return .velvia }
        if t.contains("astia") || t == "soft" { return .astia }
        if t.contains("provia") || t.contains("standard") { return .provia }
        if t.contains("sepia") { return .sepia }
        if t.contains("mono") || t.contains("bw") || t.contains("blackandwhite") { return .monochrome }
        return nil
    }
}

/// A film simulation with the picture settings of the camera, as shared on the web.
public struct FujiRecipe: Codable, Equatable, Sendable, Identifiable {
    public enum Strength: Int, Codable, CaseIterable, Sendable { case off, weak, strong; public var name: String { ["Off", "Weak", "Strong"][rawValue] } }

    public var name = "My recipe"
    public var film = FilmSimulation.classicChrome
    public var dynamicRange = 100          // 100, 200, 400
    public var highlight = 0.0, shadow = 0.0        // -2...4
    public var color = 0.0                 // -4...4
    public var chrome = Strength.off, chromeBlue = Strength.off
    /// Nil keeps the white balance of the photo, like Auto on the camera.
    public var kelvin: Double?
    public var red = 0.0, blue = 0.0       // -9...9
    public var grain = Strength.off
    public var largeGrain = false
    public var clarity = 0.0               // -5...5
    public var sharpness = 0.0             // -4...4
    public var noise = 0.0                 // -4...4
    public init() {}
    public init(name: String, film: FilmSimulation) { self.name = name; self.film = film }

    // MARK: As a look

    public static let prefix = "fuji:"
    /// Everything that changes colour and tone, written into the id. The look can be made from it anywhere, without a file.
    public var id: String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        return Self.prefix + [film.rawValue, "d\(dynamicRange)", "h" + n(highlight), "s" + n(shadow), "c" + n(color), "e\(chrome.rawValue)", "f\(chromeBlue.rawValue)", "k" + n(kelvin ?? 0), "r" + n(red), "b" + n(blue)].joined(separator: "|")
    }
    public init?(id: String) {
        guard id.hasPrefix(Self.prefix) else { return nil }
        let p = id.dropFirst(Self.prefix.count).split(separator: "|").map(String.init)
        guard let f = p.first.flatMap(FilmSimulation.init) else { return nil }
        film = f; name = f.name
        for s in p.dropFirst() {
            let v = Double(s.dropFirst()) ?? 0
            switch s.first {
            case "d": dynamicRange = Int(v)
            case "h": highlight = v
            case "s": shadow = v
            case "c": color = v
            case "e": chrome = Strength(rawValue: Int(v)) ?? .off
            case "f": chromeBlue = Strength(rawValue: Int(v)) ?? .off
            case "k": kelvin = v > 0 ? v : nil
            case "r": red = v
            case "b": blue = v
            default: break
            }
        }
    }

    var look: LookRecipe {
        var l = film.recipe
        // Tone, in the camera's steps: plus is harder, minus softer. Wide dynamic range eases highlights only.
        let ease = dynamicRange >= 400 ? 1.7 : dynamicRange >= 200 ? 0.8 : 0
        l.curve = l.curve.map { x, y in
            func bump(_ centre: Double, _ width: Double) -> Double { exp(-pow((x - centre) / width, 2)) }
            var v = y + highlight * 0.0135 * bump(0.76, 0.20) - shadow * 0.0135 * bump(0.20, 0.17) * min(x / 0.08, 1)
            v -= ease * 0.022 * bump(0.90, 0.17)
            if x >= 1 { v = min(y, y + min(highlight, 0) * 0.006 - ease * 0.012) }
            return (x, min(max(v, 0), 1))
        }
        if !film.isMono { l.saturation *= 1 + color * 0.062 }
        l.chrome = Double(chrome.rawValue) / 2; l.chromeBlue = Double(chromeBlue.rawValue) / 2
        // The camera's own white balance is in the photo already, so a recipe in kelvin counts as a change from daylight.
        if let k = kelvin { l.warmth += min(max((1e6 / 5500 - 1e6 / min(max(k, 2500), 10_000)) / 85 * 80, -100), 100) }
        l.gain = SIMD3(pow(2, red * 0.045), 1, pow(2, blue * 0.055))
        return l
    }
    public func makeLUT(size: Int = 40) -> LUT3D { LUT3D(size: size, look.compile()) }
    /// For other apps: takes and gives normal sRGB values.
    public func makeSRGBLUT(size: Int = 33) -> LUT3D { BuiltInLook(id: id, name: name, group: "", note: "", recipe: look).makeSRGBLUT(size: size) }

    /// Puts the recipe on a photo: colour as a look, the rest with the sliders, so that everything can still be changed.
    public func apply(to a: Adjustments) -> Adjustments { var r = a; r.take(selection); return r }
    public var selection: LookSelection {
        LookSelection(id: id, extras: LookExtras(grain: [0, 24, 46][grain.rawValue], grainSize: grain == .off ? Adjustments().grainSize : largeGrain ? 62 : 26, clarity: clarity * 7, sharpen: max(0, 24 + sharpness * 7)))
    }

    // MARK: Reading a recipe from the web

    /// Reads settings in any order and in most spellings, one per line or separated by commas and bullets.
    /// Returns nil if no film simulation is mentioned.
    public static func read(_ text: String) -> FujiRecipe? {
        let clean = text.replacingOccurrences(of: "[−–—]", with: "-", options: .regularExpression).replacingOccurrences(of: "＋", with: "+").replacingOccurrences(of: "½", with: ".5").replacingOccurrences(of: "&amp;", with: "&")
        func value(_ names: String) -> String? {
            // The setting's name, a colon, dash or space, then everything up to the end of the line.
            guard let r = clean.range(of: "(?im)(^|[\\n•·|;>]|\\s{2,})\\s*(\(names))\\s*(?:mode|effect|tone|curve)?\\s*(?:[:=]|-(?!\\s*[0-9.]))?\\s*(?=[-+0-9A-Za-z.])", options: .regularExpression) else { return nil }
            return String(clean[r.upperBound...].prefix { !"\n•·|;".contains($0) }).trimmingCharacters(in: .whitespaces)
        }
        func number(_ s: String?) -> Double? {
            guard let s, let r = s.range(of: "[-+]?\\s*[0-9]*\\.?[0-9]+", options: .regularExpression) else { return nil }
            return Double(s[r].replacingOccurrences(of: " ", with: ""))
        }
        func strength(_ s: String?) -> Strength? {
            guard let s = s?.lowercased() else { return nil }
            return s.contains("strong") ? .strong : s.contains("weak") ? .weak : s.contains("off") || s.contains("none") ? .off : nil
        }
        var r = FujiRecipe()
        guard let film = (value("film\\s*simulations?|film\\s*sim|simulation|film")).flatMap(FilmSimulation.named) ?? clean.split(separator: "\n").lazy.compactMap({ FilmSimulation.named(String($0)) }).first else { return nil }
        r.film = film
        if let s = value("dynamic\\s*range|d-?range|dr"), let n = number(s.replacingOccurrences(of: "(?i)dr", with: "", options: .regularExpression)) { r.dynamicRange = n >= 400 ? 400 : n >= 200 ? 200 : 100 }
        else if clean.range(of: "(?i)\\bdr\\s*400", options: .regularExpression) != nil { r.dynamicRange = 400 } else if clean.range(of: "(?i)\\bdr\\s*200", options: .regularExpression) != nil { r.dynamicRange = 200 }
        r.highlight = min(max(number(value("highlights?|h(?:igh)?\\s*tone")) ?? 0, -2), 4)
        r.shadow = min(max(number(value("shadows?|s(?:hadow)?\\s*tone")) ?? 0, -2), 4)
        r.color = min(max(number(value("colou?r(?!\\s*chrome)|saturation")) ?? 0, -4), 4)
        r.sharpness = min(max(number(value("sharp(?:ness|ening|en)?")) ?? 0, -4), 4)
        r.noise = min(max(number(value("high\\s*iso\\s*nr|noise\\s*reduction|nr")) ?? 0, -4), 4)
        r.clarity = min(max(number(value("clarity")) ?? 0, -5), 5)
        r.chromeBlue = strength(value("colou?r\\s*chrome\\s*(?:effect\\s*|fx\\s*)?blue|fx\\s*blue")) ?? .off
        r.chrome = strength(value("colou?r\\s*chrome(?!\\s*(?:effect\\s*|fx\\s*)?blue)\\s*(?:effect|fx)?")) ?? .off
        if let g = value("grain(?:\\s*effect)?") {
            r.grain = strength(g) ?? .off
            r.largeGrain = g.lowercased().contains("large")
        }
        if let w = value("white\\s*balance|wb") {
            let s = w.lowercased()
            if let k = s.range(of: "[0-9]{4,5}\\s*k?", options: .regularExpression) { r.kelvin = number(String(s[k])) }
            else if s.contains("incandescent") || s.contains("tungsten") { r.kelvin = 3200 } else if s.contains("fluorescent 3") { r.kelvin = 4200 } else if s.contains("fluorescent 2") { r.kelvin = 4800 }
            else if s.contains("fluorescent") { r.kelvin = 6200 } else if s.contains("shade") { r.kelvin = 7500 } else if s.contains("cloud") || s.contains("overcast") { r.kelvin = 6500 } else if s.contains("daylight") || s.contains("sunny") { r.kelvin = 5500 }
            // "+2 Red & -5 Blue" as well as "R:+2 B:-5", here or on a line of its own.
            let shift = (s + " " + (value("wb\\s*shift|white\\s*balance\\s*shift|shift")?.lowercased() ?? "")).replacingOccurrences(of: "[0-9]{4,5}\\s*k?", with: "", options: .regularExpression)
            // Which of the two it is shows in what comes first.
            let number = shift.range(of: "[-+]?\\s*[0-9]", options: .regularExpression)?.lowerBound, word = shift.range(of: "\\b(r|red|b|blue)\\b", options: .regularExpression)?.lowerBound
            let after = if let number, let word { word < number } else { false }
            func colour(_ n: String) -> Double? {
                for p in [after ? "\\b\(n)\\s*[:=]?\\s*([-+]?\\s*[0-9]+)" : "([-+]?\\s*[0-9]+)\\s*\(n)"] {
                    if let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: shift, range: NSRange(shift.startIndex..., in: shift)), let q = Range(m.range(at: 1), in: shift) { return Double(shift[q].replacingOccurrences(of: " ", with: "")) }
                }
                return nil
            }
            r.red = min(max(colour("r(?:ed)?\\b") ?? 0, -9), 9); r.blue = min(max(colour("b(?:lue)?\\b") ?? 0, -9), 9)
        }
        r.name = r.film.name + " recipe"
        return r
    }

    // MARK: Ready-made

    public static let readyMade: [FujiRecipe] = {
        func make(_ name: String, _ film: FilmSimulation, _ f: (inout FujiRecipe) -> Void) -> FujiRecipe { var r = FujiRecipe(name: name, film: film); f(&r); return r }
        return [
            make("Golden Portrait", .classicChrome) { $0.dynamicRange = 400; $0.shadow = -2; $0.color = 2; $0.chrome = .strong; $0.red = 2; $0.blue = -5; $0.grain = .strong; $0.clarity = -2; $0.sharpness = -2 },
            make("Slide 64", .classicChrome) { $0.dynamicRange = 200; $0.color = 2; $0.chrome = .strong; $0.chromeBlue = .weak; $0.red = 2; $0.blue = -4; $0.grain = .weak; $0.clarity = 3; $0.sharpness = 1 },
            make("Corner Shop 200", .classicChrome) { $0.dynamicRange = 400; $0.highlight = -1; $0.shadow = 1; $0.color = 3; $0.chrome = .weak; $0.red = 4; $0.blue = -5; $0.grain = .strong; $0.sharpness = -1 },
            make("Holiday Snaps", .classicNeg) { $0.dynamicRange = 400; $0.shadow = -1; $0.color = 2; $0.chrome = .strong; $0.red = 1; $0.blue = -3; $0.grain = .strong; $0.clarity = -2 },
            make("Monsoon Green", .classicNeg) { $0.dynamicRange = 200; $0.highlight = -1; $0.color = 1; $0.chrome = .weak; $0.chromeBlue = .weak; $0.red = -2; $0.blue = 1; $0.grain = .weak },
            make("Haldi Morning", .nostalgicNeg) { $0.dynamicRange = 400; $0.shadow = -1; $0.color = 1; $0.chrome = .weak; $0.red = 1; $0.blue = -2; $0.grain = .weak; $0.clarity = -1 },
            make("Bridal Soft", .astia) { $0.dynamicRange = 400; $0.highlight = -2; $0.shadow = -2; $0.color = -1; $0.red = 1; $0.blue = -1; $0.clarity = -3; $0.sharpness = -2 },
            make("Festival of Colour", .velvia) { $0.dynamicRange = 400; $0.shadow = -1; $0.color = -1; $0.chrome = .strong; $0.chromeBlue = .weak; $0.sharpness = 1 },
            make("Clean Album", .realaAce) { $0.dynamicRange = 400; $0.highlight = -1; $0.shadow = -1; $0.chrome = .weak; $0.red = 1; $0.blue = -2 },
            make("Night Cinema", .eterna) { $0.dynamicRange = 400; $0.highlight = 2; $0.shadow = 1; $0.color = 3; $0.chrome = .strong; $0.chromeBlue = .weak; $0.kelvin = 4200; $0.red = -2; $0.blue = -1; $0.grain = .strong; $0.largeGrain = true; $0.clarity = -2 },
            make("Old Hindi Film", .bleachBypass) { $0.dynamicRange = 200; $0.highlight = -1; $0.color = 3; $0.red = 3; $0.blue = -5; $0.grain = .strong; $0.largeGrain = true },
            make("Press Photo 400", .acrosRed) { $0.dynamicRange = 200; $0.highlight = 1; $0.shadow = 3; $0.grain = .strong; $0.largeGrain = true; $0.clarity = 4; $0.sharpness = 1 },
            make("Silver Portrait", .acrosGreen) { $0.dynamicRange = 400; $0.highlight = -1; $0.shadow = 0; $0.grain = .weak; $0.clarity = -1 },
        ]
    }()
}

extension BuiltInLook {
    /// The simulations as they come out of the camera, without further settings.
    static let fuji: [BuiltInLook] = FilmSimulation.allCases.map { f in BuiltInLook(id: "fx-\(f.rawValue)", name: f.name, group: "Camera film", note: f.note, recipe: f.recipe) }
}
