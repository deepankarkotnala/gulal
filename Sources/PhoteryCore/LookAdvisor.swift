import CoreGraphics
import Foundation
import simd

/// Finds the looks that suit a photo. Every look is tried on a very small copy, and the result is judged: whether skin stays skin, whether light and shade keep their detail,
/// and whether the mood fits what is in the photo. What was chosen for similar photos before counts as well.
public struct LookAdvisor: Sendable {
    /// What a photo is like, in a few numbers that can be compared.
    public struct Traits: Codable, Equatable, Sendable {
        /// 0...1: size of the largest face, how many people, brightness, contrast, warmth, colourfulness, and the share of dark, blue, green, and red to gold.
        public var v: [Float]
        public init(_ v: [Float]) { self.v = v }
        var faces: Float { v[0] }; var people: Float { v[1] }; var light: Float { v[2] }; var contrast: Float { v[3] }; var warmth: Float { v[4] }; var colour: Float { v[5] }; var dark: Float { v[6] }; var blue: Float { v[7] }; var green: Float { v[8] }; var festive: Float { v[9] }
        /// 1: as good as the same photo, 0: something quite different.
        func alike(_ o: Traits) -> Float {
            guard v.count == o.v.count else { return 0 }
            let w: [Float] = [1.6, 0.8, 1.6, 0.6, 1.0, 0.7, 1.2, 0.9, 0.9, 0.9]
            var d: Float = 0; for i in v.indices { let e = (v[i] - o.v[i]) * w[i]; d += e * e }
            return exp(-d / 0.16)
        }
    }
    /// A look that can be suggested: its id, and the group it belongs to.
    public struct Candidate: Sendable { public let id: String, group: String, selection: LookSelection; public init(id: String, group: String, selection: LookSelection) { self.id = id; self.group = group; self.selection = selection } }
    public struct Verdict: Sendable { public let id: String; public var score: Float; let after: [SIMD3<Float>] }

    static let side: CGFloat = 96
    /// The photo before any look, as lightness and colour (OKLab), and which pixels are skin.
    struct Sample { let lab: [SIMD3<Float>], skin: [Bool]; let w: Int, h: Int }

    static func lab(_ px: [UInt8]) -> [SIMD3<Float>] {
        let t = (0..<256).map { ColorMath.decode(Double($0) / 255) }
        return stride(from: 0, to: px.count, by: 4).map { SIMD3<Float>(ColorMath.srgbToOKLab(SIMD3(t[Int(px[$0])], t[Int(px[$0 + 1])], t[Int(px[$0 + 2])]))) }
    }
    /// `faces`: as fractions of the photo as it is shown.
    static func sample(_ px: [UInt8], _ w: Int, _ h: Int, faces: [CGRect]) -> Sample {
        let v = lab(px)
        var skin = [Bool](repeating: false, count: w * h)
        for f in faces {
            let c = SIMD2(Float(f.midX) * Float(w), Float(f.midY) * Float(h)), r = SIMD2(max(Float(f.width) * Float(w) * 0.36, 0.8), max(Float(f.height) * Float(h) * 0.38, 0.8))
            for y in max(Int(c.y - r.y), 0)...min(max(Int(c.y + r.y), 0), h - 1) { for x in max(Int(c.x - r.x), 0)...min(max(Int(c.x + r.x), 0), w - 1) {
                let d = (SIMD2(Float(x) + 0.5, Float(y) + 0.5) - c) / r, p = v[y * w + x], hue = atan2(p.z, p.y)
                // Neither eyes nor hair, beard or glasses.
                if simd_length_squared(d) < 1, p.x > 0.28, hypot(p.y, p.z) > 0.02, hue > 0.1, hue < 1.6 { skin[y * w + x] = true }
            } }
        }
        return Sample(lab: v, skin: skin, w: w, h: h)
    }
    static func traits(_ s: Sample, faces: [CGRect]) -> Traits {
        let n = Float(s.lab.count), l = s.lab.map(\.x).sorted(), at = { (q: Float) in l[min(Int(q * n), l.count - 1)] }
        var a: Float = 0, b: Float = 0, c: Float = 0, blue: Float = 0, green: Float = 0, red: Float = 0
        for p in s.lab { let k = hypot(p.y, p.z), hue = atan2(p.z, p.y) * 180 / .pi; a += p.y; b += p.z; c += k; if k > 0.045 { if hue < -50 && hue > -150 { blue += 1 } else if hue > 100 || hue < -150 { green += 1 } else if hue > 5 && hue < 95 && k > 0.09 { red += 1 } } }
        let large = Float(faces.map { ($0.width * $0.height).squareRoot() }.max() ?? 0)
        return Traits([min(large / 0.35, 1), min(Float(faces.count) / 6, 1), at(0.5), min((at(0.95) - at(0.05)) / 0.9, 1), min(max(0.5 + (b / n + a / n * 0.4) * 5, 0), 1), min(c / n / 0.14, 1), Float(l.prefix { $0 < 0.3 }.count) / n, blue / n, green / n, min(red / n * 1.5, 1)])
    }

    /// How good a photo looks with a look. Around 0; higher is better.
    static func judge(_ s: Sample, _ after: [SIMD3<Float>], _ t: Traits, group: String) -> Float {
        let n = Float(after.count)
        func over(_ x: Float, _ lo: Float, _ hi: Float, _ unit: Float) -> Float { let d = x < lo ? lo - x : x > hi ? x - hi : 0; return min(pow(d / unit, 2), 4) }
        var score: Float = 0, burnt: Float = 0, black: Float = 0, was: Float = 0, wasBlack: Float = 0, neon: Float = 0, chroma: Float = 0, change: Float = 0, sum: Float = 0
        for (p, q) in zip(s.lab, after) { let c = hypot(q.y, q.z); if q.x > 0.985 { burnt += 1 }; if q.x < 0.10 { black += 1 }; if p.x > 0.985 { was += 1 }; if p.x < 0.10 { wasBlack += 1 }; if c > 0.21 { neon += 1 }; chroma += c; change += simd_length(q - p); sum += q.x }
        let mono = chroma / n < 0.012, l = after.map(\.x).sorted(), at = { (q: Float) in l[min(Int(q * n), l.count - 1)] }
        // Light and shade keep their detail.
        score -= max(burnt - was, 0) / n * 9 + max(black - wasBlack, 0) / n * 4 + neon / n * 5
        score -= over(at(0.95) - at(0.05), 0.42, 0.90, 0.16) * 0.30 + over(sum / n, max(0.30, t.light - 0.14), 0.80, 0.08) * 0.30
        if !mono { score -= over(chroma / n, 0.022, 0.125, 0.035) * 0.25 }
        // White walls and pale skies stay nearly white. By day a little warmth is welcome, a blue or green tinge is not; at night much more goes.
        var tinge = SIMD3<Float>.zero, pale: Float = 0
        for (p, q) in zip(s.lab, after) where p.x > 0.55 && hypot(p.y, p.z) < 0.04 { tinge += q - p; pale += 1 }
        if !mono, pale > n * 0.02 { tinge /= pale; let warm = tinge.z > 0 && tinge.y > -0.012, much = hypot(tinge.y, tinge.z); score -= over(much, 0, warm ? 0.030 : 0.013, 0.014) * 0.32 * (t.light > 0.42 ? 1 : 0.3) }
        // A bright day doesn't become an evening.
        score -= max(t.light - sum / n - 0.13, 0) * (t.light > 0.5 ? 2.2 : 0.8)
        // It should do something, or nobody needs it, but not turn the photo into another one.
        score += min(change / n, 0.055) * 7 - max(change / n - 0.13, 0) * 5
        // Skin: neither orange nor grey, green or pink, and bright enough to see the person.
        var skin = SIMD3<Float>.zero, own = skin, k: Float = 0
        for i in after.indices where s.skin[i] { skin += after[i]; own += s.lab[i]; k += 1 }
        if k > 3 {
            skin /= k; own /= k
            let weight = 0.6 + t.faces * 0.6
            if !mono {
                let hue = atan2(skin.z, skin.y) * 180 / .pi, c = hypot(skin.y, skin.z), before = hypot(own.y, own.z)
                score -= (over(hue, 36, 66, 9) * 0.55 + over(c, max(before * 0.55, 0.030), max(before * 1.30, 0.105), 0.022) * 0.45) * weight
            }
            score -= (over(skin.x, max(0.50, own.x - 0.05), 0.86, 0.06) * 0.55) * weight
        }
        // The mood fits what is there.
        let near = min(t.faces * 1.6, 1), scene = 1 - near
        switch group {
        case "Portrait": score += 0.26 * near
        case "Wedding", PhotographerStyles.people: score += 0.20 * near + 0.24 * t.festive * near - 0.10 * scene
        case "Bright & airy": score += (t.light - 0.55) * 0.9 * (0.4 + near * 0.6)
        case "Travel", PhotographerStyles.places: score += 0.15 * scene + 0.20 * min(t.blue + t.green, 1) * scene - 0.12 * near
        case "Moody": score += (0.55 - t.light) * 0.5
        case "Street & night": score += (t.dark - 0.35) * 0.7
        case "Cinematic": score += 0.08 + t.dark * 0.15
        case "Black & white": score += 0.04 + (0.5 - t.colour) * 0.35
        default: score += 0.08
        }
        return score + (mono ? -0.22 : 0)
    }

    private static func plain(_ a: Adjustments) -> Adjustments { var a = a; a.look = nil; a.texts = []; a.grain = 0; a.masks = []; a.retouch = Retouch(); a.sharpenAmount = 0; a.noiseLuminance = 0; a.noiseColor = 0; a.lens = nil; return a }
    /// What a photo is like without its look.
    public static func traits(of photo: Photo, _ base: Adjustments, faces: [CGRect], engine: Engine = .shared) -> Traits? {
        guard let p = try? engine.pixels(photo, plain(base), longSide: side, space: .srgb, text: false) else { return nil }
        return traits(sample(p.pixels, p.width, p.height, faces: faces), faces: faces)
    }

    /// The photo in every look, judged, the best one first. The six at the front are also different from each other.
    public static func suggest(_ photo: Photo, _ base: Adjustments, faces: [CGRect], from list: [Candidate], taste: Taste, engine: Engine = .shared, wanted: () -> Bool = { true }) -> [String]? {
        let a = plain(base)
        guard let p = try? engine.pixels(photo, a, longSide: side, space: .srgb, text: false) else { return nil }
        let s = sample(p.pixels, p.width, p.height, faces: faces), t = traits(s, faces: faces)
        var all: [Verdict] = []
        for c in list {
            guard wanted() else { return nil }
            var b = a; b.look = c.selection; b.look?.extras = nil
            guard let q = try? engine.pixels(photo, b, longSide: side, space: .srgb, text: false), q.pixels.count == p.pixels.count else { continue }
            let after = lab(q.pixels)
            all.append(Verdict(id: c.id, score: judge(s, after, t, group: c.group), after: after))
        }
        let love = taste.liking(t)
        for i in all.indices { all[i].score += love[all[i].id] ?? 0 }
        all.sort { $0.score > $1.score }
        // One after the other, each time the one that is best and adds something new.
        var out: [Verdict] = [], rest = all.prefix(60).map { $0 }
        func like(_ x: Verdict, _ y: Verdict) -> Float { var d: Float = 0; for i in stride(from: 0, to: x.after.count, by: 5) { d += simd_length(x.after[i] - y.after[i]) }; d /= Float((x.after.count + 4) / 5); return max(1 - d / 0.055, 0) }
        var nearest = [Float](repeating: 0, count: rest.count)
        while !rest.isEmpty, out.count < 18 {
            let i = rest.indices.max { rest[$0].score - nearest[$0] * 0.75 < rest[$1].score - nearest[$1] * 0.75 }!, v = rest.remove(at: i); nearest.remove(at: i)
            for j in rest.indices { nearest[j] = max(nearest[j], like(v, rest[j])) }
            out.append(v)
        }
        return out.map(\.id)
    }
}

/// What was chosen for which photos. It stays on this Mac.
public struct Taste: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable { public var look: String, traits: LookAdvisor.Traits, at: Date }
    /// By photo, so that changing one's mind doesn't count twice.
    public private(set) var choices: [String: Choice] = [:]
    public init() {}
    static let most = 600
    public mutating func chose(_ look: String?, for photo: String, _ t: LookAdvisor.Traits, at: Date = Date()) {
        guard let look else { choices[photo] = nil; return }
        choices[photo] = Choice(look: look, traits: t, at: at)
        if choices.count > Taste.most, let old = choices.min(by: { $0.value.at < $1.value.at })?.key { choices[old] = nil }
    }
    /// How much more each look deserves to be shown for a photo like this. Grows with what is known, and never outweighs everything else.
    func liking(_ t: LookAdvisor.Traits) -> [String: Float] {
        guard !choices.isEmpty else { return [:] }
        var near: [String: Float] = [:], often: [String: Float] = [:], sum: Float = 0
        for c in choices.values { let w = t.alike(c.traits); near[c.look, default: 0] += w; often[c.look, default: 0] += 1; sum += w }
        let n = Float(choices.count)
        return often.reduce(into: [:]) { out, x in out[x.key] = 0.75 * (near[x.key] ?? 0) / (sum + 1.5) + 0.25 * x.value / (n + 6) }
    }
}
