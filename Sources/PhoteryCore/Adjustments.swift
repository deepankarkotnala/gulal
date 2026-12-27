import Foundation
import CoreGraphics

/// Everything the user can change about a photo. The original file is never touched:
/// this value is saved separately and re-applied each time the photo is drawn.
/// Slider values use the ranges shown in the UI (mostly -100...100).
public struct Adjustments: Codable, Equatable, Sendable {
    // Light
    public var exposure = 0.0        // stops, -5...5
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var whites = 0.0
    public var blacks = 0.0

    // Colour
    public var temperature = 0.0
    public var tint = 0.0
    public var vibrance = 0.0
    public var saturation = 0.0
    /// -100...100: skin colours towards pink or towards gold.
    public var skinTone = 0.0
    /// Black and white, as if taken through a colour filter. Nil keeps the colours.
    public var mono: MonoFilter?

    // Presence
    public var texture = 0.0
    public var clarity = 0.0
    public var dehaze = 0.0

    public var curve = ToneCurves()
    public var mixer = ColorMixer()
    public var grading = ColorGrading()

    // Detail
    public var sharpenAmount = 0.0   // 0...150
    public var sharpenRadius = 1.0   // pixels in the full-size photo, 0.5...3
    public var sharpenMasking = 20.0 // 0...100
    public var noiseLuminance = 0.0  // 0...100
    public var noiseColor = 0.0      // 0...100
    public var defringe = 0.0        // 0...100: purple and green edges

    // Effects
    /// 0...100: lifted, matt blacks.
    public var fade = 0.0
    public var glow = 0.0            // 0...100
    public var vignette = 0.0        // -100...100
    public var vignetteMidpoint = 50.0
    public var vignetteFeather = 60.0
    public var grain = 0.0           // 0...100
    public var grainSize = 30.0      // 0...100

    public var look: LookSelection? = nil
    public var geometry = Geometry()
    public var texts: [TextLayer] = []
    public var retouch = Retouch()
    public var masks: [Mask] = []
    /// Another sky in place of the one in the photo.
    public var sky: Sky? = nil
    /// A wider aperture than the photo was taken with.
    public var lens: Lens? = nil

    public init() {}

    /// The parts that make sense to copy from one photo to another (not the crop, the text or the brushwork).
    public func copyingStyle(from other: Adjustments) -> Adjustments {
        var result = other
        result.geometry = geometry
        result.texts = texts
        result.retouch = retouch.takingFaces(from: other.retouch)
        // Faces and skies are found afresh in the other photo; hand-painted areas stay behind.
        result.masks = other.masks.compactMap(\.portable)
        // So is what the lens makes sharp.
        result.lens?.focus = lens?.focus
        return result
    }

    public var isUntouched: Bool { self == Adjustments() }
    public var reducesNoise: Bool { noiseLuminance > 0 || noiseColor > 0 }

    // Every key is optional when reading, so edits saved by an older version still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ v: Double) -> Double { (try? c.decode(Double.self, forKey: k)) ?? v }
        exposure = d(.exposure, 0); contrast = d(.contrast, 0); highlights = d(.highlights, 0)
        shadows = d(.shadows, 0); whites = d(.whites, 0); blacks = d(.blacks, 0)
        temperature = d(.temperature, 0); tint = d(.tint, 0)
        vibrance = d(.vibrance, 0); saturation = d(.saturation, 0)
        skinTone = d(.skinTone, 0); defringe = d(.defringe, 0); fade = d(.fade, 0)
        mono = try? c.decodeIfPresent(MonoFilter.self, forKey: .mono)
        texture = d(.texture, 0); clarity = d(.clarity, 0); dehaze = d(.dehaze, 0)
        sharpenAmount = d(.sharpenAmount, 0); sharpenRadius = d(.sharpenRadius, 1)
        sharpenMasking = d(.sharpenMasking, 20)
        noiseLuminance = d(.noiseLuminance, 0); noiseColor = d(.noiseColor, 0)
        glow = d(.glow, 0); vignette = d(.vignette, 0)
        vignetteMidpoint = d(.vignetteMidpoint, 50); vignetteFeather = d(.vignetteFeather, 60)
        grain = d(.grain, 0); grainSize = d(.grainSize, 30)
        curve = (try? c.decode(ToneCurves.self, forKey: .curve)) ?? ToneCurves()
        mixer = (try? c.decode(ColorMixer.self, forKey: .mixer)) ?? ColorMixer()
        grading = (try? c.decode(ColorGrading.self, forKey: .grading)) ?? ColorGrading()
        look = try? c.decodeIfPresent(LookSelection.self, forKey: .look)
        geometry = (try? c.decode(Geometry.self, forKey: .geometry)) ?? Geometry()
        texts = (try? c.decode([TextLayer].self, forKey: .texts)) ?? []
        retouch = (try? c.decode(Retouch.self, forKey: .retouch)) ?? Retouch()
        masks = (try? c.decode([Mask].self, forKey: .masks)) ?? []
        sky = try? c.decodeIfPresent(Sky.self, forKey: .sky)
        lens = try? c.decodeIfPresent(Lens.self, forKey: .lens)
    }
}

/// Grain and other slider values that come with a look and leave with it.
public struct LookExtras: Codable, Equatable, Sendable {
    public var grain: Double, grainSize: Double
    /// Nil leaves the slider alone.
    public var clarity: Double?, sharpen: Double?
}

extension Adjustments {
    /// Changes the look. What the last one brought along goes with it, unless it was changed by hand since then,
    /// and what was there before comes back. So one can go through all looks without losing anything.
    public mutating func take(_ new: LookSelection?) {
        if let old = look, let e = old.extras {
            let b = old.before ?? LookExtras(grain: 0, grainSize: Adjustments().grainSize, clarity: 0, sharpen: 0)
            if grain == e.grain, grainSize == e.grainSize { grain = b.grain; grainSize = b.grainSize }
            if clarity == e.clarity { clarity = b.clarity ?? 0 }
            if sharpenAmount == e.sharpen { sharpenAmount = b.sharpen ?? 0 }
        }
        look = new
        look?.before = nil
        guard let e = new?.extras else { return }
        look?.before = LookExtras(grain: grain, grainSize: grainSize, clarity: clarity, sharpen: sharpenAmount)
        grain = e.grain; grainSize = e.grainSize
        if let c = e.clarity { clarity = c }
        if let s = e.sharpen { sharpenAmount = s }
    }
}

/// Coloured glass in front of black-and-white film: it brightens its own colour and darkens the opposite one.
public enum MonoFilter: String, Codable, CaseIterable, Sendable {
    case none, yellow, orange, red, green, blue
    public var name: String { self == .none ? "No filter" : rawValue.capitalized }
    /// How much brighter or darker a colour of this hue (degrees) turns out, -1...1.
    func light(_ hue: Double) -> Double {
        let (centre, strength): (Double, Double) = switch self { case .none: (0, 0); case .yellow: (95, 0.42); case .orange: (62, 0.66); case .red: (32, 0.95); case .green: (140, 0.62); case .blue: (258, 0.80) }
        return strength * cos((hue - centre) * .pi / 180)
    }
}

public struct LookSelection: Codable, Equatable, Sendable {
    public var id: String
    public var strength: Double      // 0...100
    /// What came with the look, and what was there before.
    public var extras: LookExtras?, before: LookExtras?
    public init(id: String, strength: Double = 100, extras: LookExtras? = nil) { self.id = id; self.strength = strength; self.extras = extras }
    /// A look from the list. Films come with grain.
    public init(listed id: String) { self.init(id: id, extras: id.hasPrefix("sn-") && FilmCodes.films.contains(String(id.dropFirst(3))) ? LookExtras(grain: 25, grainSize: 45) : nil) }

    /// The same look, whatever its strength. Recipes with the same colours can differ in grain.
    public func isSame(as o: LookSelection) -> Bool { id == o.id && (!id.hasPrefix(FujiRecipe.prefix) || extras == o.extras) }
}

// MARK: - Curves

public struct CurvePoint: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct ToneCurves: Codable, Equatable, Sendable {
    public static let straight = [CurvePoint(0, 0), CurvePoint(1, 1)]
    public var master = straight
    public var red = straight
    public var green = straight
    public var blue = straight
    public init() {}
    public var isIdentity: Bool { self == ToneCurves() }
}

/// Smooth curve through the points that never overshoots them (monotone cubic, Fritsch–Carlson).
public struct MonotoneCurve: Sendable {
    let xs: [Double], ys: [Double], ms: [Double]

    public init(_ points: [CurvePoint]) {
        var pts = points.sorted { $0.x < $1.x }
        pts = pts.enumerated().filter { $0.offset == 0 || $0.element.x - pts[$0.offset - 1].x > 1e-5 }.map(\.element)
        if pts.isEmpty { pts = ToneCurves.straight }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        self.xs = xs; self.ys = ys
        let n = xs.count
        guard n > 1 else { ms = [0]; return }
        let slopes = (0..<(n - 1)).map { (ys[$0 + 1] - ys[$0]) / (xs[$0 + 1] - xs[$0]) }
        var m = [Double](repeating: 0, count: n)
        m[0] = slopes[0]; m[n - 1] = slopes[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                m[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
            }
        }
        for i in 0..<(n - 1) {
            if abs(slopes[i]) < 1e-12 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / slopes[i], b = m[i + 1] / slopes[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                m[i] = t * a * slopes[i]; m[i + 1] = t * b * slopes[i]
            }
        }
        ms = m
    }

    public func callAsFunction(_ x: Double) -> Double {
        let n = xs.count
        if n == 1 || x <= xs[0] { return ys[0] }
        if x >= xs[n - 1] { return ys[n - 1] }
        var i = 0
        while i < n - 2 && x > xs[i + 1] { i += 1 }
        let h = xs[i + 1] - xs[i], t = (x - xs[i]) / h
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * ms[i]
            + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * ms[i + 1]
    }
}

// MARK: - Colour mixer and grading

public enum MixerBand: Int, CaseIterable, Codable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    public var name: String {
        ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"][rawValue]
    }
    /// Centre of the band as an OKLab hue angle, in degrees.
    public var hue: Double { [27, 58, 100, 142, 195, 256, 302, 345][rawValue] }
}

public struct ColorMixer: Codable, Equatable, Sendable {
    public var hue = [Double](repeating: 0, count: 8)
    public var saturation = [Double](repeating: 0, count: 8)
    public var luminance = [Double](repeating: 0, count: 8)
    public init() {}
    public var isIdentity: Bool { self == ColorMixer() }

    /// Blended (hue shift, saturation, luminance) for any hue angle, each -1...1.
    public func values(atHue h: Double) -> (Double, Double, Double) {
        let bands = MixerBand.allCases
        for i in 0..<8 {
            let a = bands[i].hue
            var b = bands[(i + 1) % 8].hue
            if b < a { b += 360 }
            var x = h
            if x < a { x += 360 }
            guard x >= a && x < b else { continue }
            var t = (x - a) / (b - a)
            t = t * t * (3 - 2 * t)
            let j = (i + 1) % 8
            func mix(_ v: [Double]) -> Double { (v[i] * (1 - t) + v[j] * t) / 100 }
            return (mix(hue), mix(saturation), mix(luminance))
        }
        return (0, 0, 0)
    }
}

public struct GradeWheel: Codable, Equatable, Sendable {
    public var hue = 0.0        // degrees
    public var amount = 0.0     // 0...100
    public var luminance = 0.0  // -100...100
    public init(hue: Double = 0, amount: Double = 0, luminance: Double = 0) {
        self.hue = hue; self.amount = amount; self.luminance = luminance
    }
    var isIdentity: Bool { amount == 0 && luminance == 0 }
}

public struct ColorGrading: Codable, Equatable, Sendable {
    public var shadows = GradeWheel()
    public var midtones = GradeWheel()
    public var highlights = GradeWheel()
    public var balance = 0.0     // -100 (more shadows) ... 100 (more highlights)
    public init() {}
    public var isIdentity: Bool { shadows.isIdentity && midtones.isIdentity && highlights.isIdentity }
}

// MARK: - Crop

public struct Geometry: Codable, Equatable, Sendable {
    /// Quarter turns clockwise, 0...3.
    public var quarterTurns = 0
    public var flipped = false
    /// Degrees, -45...45. Positive turns the photo clockwise.
    public var straighten = 0.0
    /// -100...100. Below zero widens the top, for buildings that lean back; above zero the bottom.
    public var vertical = 0.0
    /// -100...100. Below zero widens the left side, above zero the right.
    public var horizontal = 0.0
    /// Crop inside the turned photo, as fractions with a top-left origin.
    public var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    public init() {}
    // Every key is optional when reading, so crops saved by an older version stay.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quarterTurns = (try? c.decode(Int.self, forKey: .quarterTurns)) ?? 0; flipped = (try? c.decode(Bool.self, forKey: .flipped)) ?? false
        straighten = (try? c.decode(Double.self, forKey: .straighten)) ?? 0; vertical = (try? c.decode(Double.self, forKey: .vertical)) ?? 0; horizontal = (try? c.decode(Double.self, forKey: .horizontal)) ?? 0
        crop = (try? c.decode(CGRect.self, forKey: .crop)) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    public var isIdentity: Bool { self == Geometry() }
    public var isFullFrame: Bool { crop == CGRect(x: 0, y: 0, width: 1, height: 1) }
}

// MARK: - Text

public struct TextLayer: Codable, Equatable, Identifiable, Sendable {
    public enum Alignment: String, Codable, CaseIterable, Sendable { case left, center, right }

    public var id = UUID()
    public var text: String
    public var font: String            // PostScript name
    /// Letter size as a fraction of the photo's shorter side, so it matches at any resolution.
    public var size = 0.09
    public var tracking = 0.0         // -100...400, thousandths of the letter size
    public var lineSpacing = 90.0     // percent of the letter size
    public var alignment = Alignment.center
    public var color = RGBAColor(1, 1, 1)
    public var opacity = 100.0
    public var shadow = 25.0          // 0...100
    public var rotation = 0.0
    /// Centre of the text as fractions of the cropped photo, top-left origin.
    public var x = 0.5
    public var y = 0.8
    /// A line holding only "&", "and", "weds" or "x" is tucked between its neighbours, as on wedding titles.
    public var tuckJoiner = true
    public var joinerScale = 70.0     // percent of the letter size

    public init(text: String, font: String) { self.text = text; self.font = font }
}

public struct RGBAColor: Codable, Equatable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
}
