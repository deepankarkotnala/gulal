import CoreGraphics
import Foundation
import Vision
import simd

/// Evens out a set of photos: the others get the light and the skin colour of one that is already right.
///
/// Where both show the same place, the background tells exactly how the light changed. It doesn't matter then who is
/// in the picture. Otherwise the skin of the faces decides, and without faces the brightness of the whole picture.
public enum SetMatcher {
    public enum How: Sendable { case place, skin, light, nothing }

    /// The photo that the others should match, measured once.
    public final class Reference: @unchecked Sendable {
        fileprivate let photo: Photo, edits: Adjustments
        fileprivate let skin: SIMD3<Double>?, tones: Double
        fileprivate let plain: Plain?
        public init?(_ photo: Photo, _ a: Adjustments, engine: Engine = .shared) {
            guard let p = SetMatcher.render(photo, a, engine) else { return nil }
            self.photo = photo; edits = a
            skin = SetMatcher.skin(photo, p, engine); tones = SetMatcher.tones(p); plain = Plain(photo, engine)
        }
    }

    /// The same edits with exposure and white balance changed so that the photo matches.
    public static func match(_ photo: Photo, _ a: Adjustments, to r: Reference, engine: Engine = .shared) -> (Adjustments, How) {
        if let g = change(from: r, to: photo, engine) {
            // Light that fell on the reference × its edits = light that fell here × the edits we look for.
            let want = ColorMath.whiteBalance(temperature: r.edits.temperature, tint: r.edits.tint) * (g.here * g.gain) * pow(2, r.edits.exposure)
            var v = SIMD3(a.exposure, a.temperature, a.tint)
            func miss(_ v: SIMD3<Double>) -> SIMD3<Double> { let c = ColorMath.whiteBalance(temperature: v.y, tint: v.z) * g.here * pow(2, v.x); return SIMD3(log2(c.x / want.x), log2(c.y / want.y), log2(c.z / want.z)) }
            if let s = solve(&v, SIMD3(0.05, 2, 2), miss), s < 0.05 { return (with(a, v, near: a, 2.5, 70, 50), .place) }
        }
        func shown(_ v: SIMD3<Double>) -> [UInt8]? { var b = a; b.exposure = v.x; b.temperature = v.y; b.tint = v.z; return render(photo, b, engine)?.pixels }
        let start = SIMD3(a.exposure, a.temperature, a.tint)
        if let want = r.skin, let spots = spots(photo, engine), let first = render(photo, a, engine), let now = skin(first, spots) {
            // Skin isn't the same in sun and shade or from person to person, while the camera and the light mostly stay the
            // same through a shoot. So this looks for the most likely answer: close to the same edits, with skin close to the reference.
            let loose = SIMD3(0.045, 0.014, 0.014), room = SIMD3(0.8, 13.0, 9.0)
            func cost(_ s: SIMD3<Double>, _ v: SIMD3<Double>) -> Double { let a = (s - want) / loose, b = (v - start) / room; return simd_length_squared(a) + simd_length_squared(b) }
            var v = start, s = now, best = cost(now, start)
            let step = SIMD3(0.15, 7.0, 7.0)
            for _ in 0..<4 {
                var J = simd_double3x3()
                for k in 0..<3 { var q = v; q[k] += step[k]; guard let px = shown(q), let t = skin((px, first.width, first.height), spots) else { return (a, .nothing) }; J[k] = (t - s) / step[k] / loose }
                let H = J.transpose * J + simd_double3x3(diagonal: 1 / (room * room)), g = J.transpose * ((s - want) / loose) + (v - start) / (room * room)
                guard abs(H.determinant) > 1e-14 else { break }
                var d = H.inverse * g, better = false
                for _ in 0..<4 {
                    let n = simd_clamp(v - d, SIMD3(-5, -100, -100), SIMD3(5, 100, 100))
                    if let px = shown(n), let t = skin((px, first.width, first.height), spots), cost(t, n) < best - 1e-3 { let gain = best - cost(t, n); v = n; s = t; best -= gain; better = gain > 0.02; break }
                    d *= 0.5
                }
                if !better { break }
            }
            return (with(a, v, near: a, 1.2, 45, 30), .skin)
        }
        // Only pictures without any faces are compared as a whole: a dark background says nothing about how bright a face should be.
        guard r.skin == nil, spots(photo, engine) == nil, let first = render(photo, a, engine) else { return (a, .nothing) }
        let goal = tones(first) + (r.tones - tones(first)) * 0.6
        var lo = -0.8, hi = 0.8
        for _ in 0..<7 { let m = (lo + hi) / 2; guard let px = shown(start + SIMD3(m, 0, 0)) else { break }; if tones((px, first.width, first.height)) < goal { lo = m } else { hi = m } }
        return (with(a, start + SIMD3((lo + hi) / 2, 0, 0), near: a, 1, 0, 0), .light)
    }

    private static func with(_ a: Adjustments, _ v: SIMD3<Double>, near o: Adjustments, _ ev: Double, _ temperature: Double, _ tint: Double) -> Adjustments {
        var b = a
        b.exposure = min(max((min(max(v.x, o.exposure - ev), o.exposure + ev) * 100).rounded() / 100, -5), 5)
        b.temperature = min(max(min(max(v.y, o.temperature - temperature), o.temperature + temperature).rounded(), -100), 100)
        b.tint = min(max(min(max(v.z, o.tint - tint), o.tint + tint).rounded(), -100), 100)
        return b
    }
    /// Newton's method for three unknowns. Returns what is left of the error.
    private static func solve(_ v: inout SIMD3<Double>, _ step: SIMD3<Double>, rounds: Int = 8, _ f: (SIMD3<Double>) -> SIMD3<Double>) -> Double? {
        var e = f(v)
        for _ in 0..<rounds where simd_length(e) > 1e-3 {
            var J = simd_double3x3()
            for k in 0..<3 { var q = v; q[k] += step[k]; J[k] = (f(q) - e) / step[k] }
            guard abs(J.determinant) > 1e-12 else { return nil }
            var d = J.inverse * e
            // Not too far at once: the response isn't straight.
            d = simd_clamp(d, SIMD3(-0.8, -35, -35), SIMD3(0.8, 35, 35))
            let n = simd_clamp(v - d, SIMD3(-5, -100, -100), SIMD3(5, 100, 100)), m = f(n)
            guard simd_length(m) < simd_length(e) * 1.02 else { break }
            v = n; e = m
        }
        return simd_length(e)
    }

    // MARK: Measuring

    typealias Pixels = (pixels: [UInt8], width: Int, height: Int)
    /// The finished photo, small and uncropped, so that every place in it is where it is in the original.
    private static func render(_ photo: Photo, _ a: Adjustments, _ engine: Engine) -> Pixels? {
        var b = a
        b.geometry = Geometry(); b.texts = []; b.grain = 0; b.retouch = Retouch(); b.sharpenAmount = 0; b.noiseLuminance = 0; b.noiseColor = 0; b.vignette = 0
        return try? engine.pixels(photo, b, longSide: 640, space: .srgb, text: false)
    }
    private static func tones(_ p: Pixels) -> Double {
        var bins = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: p.pixels.count, by: 4) { bins[(Int(p.pixels[i]) * 54 + Int(p.pixels[i + 1]) * 183 + Int(p.pixels[i + 2]) * 19) >> 8] += 1 }
        let n = p.width * p.height
        func at(_ q: Double) -> Double { var left = Int(Double(n) * q); for (v, c) in bins.enumerated() { left -= c; if left <= 0 { return Double(v) / 255 } }; return 1 }
        return (at(0.25) + at(0.5) + at(0.75)) / 3
    }
    private static func spots(_ photo: Photo, _ engine: Engine) -> [[SIMD2<Float>]]? { let s = photo.scene(engine: engine)?.cheeks() ?? []; return s.isEmpty ? nil : s }
    private static func skin(_ photo: Photo, _ p: Pixels, _ engine: Engine) -> SIMD3<Double>? { spots(photo, engine).flatMap { skin(p, $0) } }
    /// The middle skin colour of all faces in OKLab.
    private static func skin(_ p: Pixels, _ faces: [[SIMD2<Float>]]) -> SIMD3<Double>? {
        var sum = SIMD3<Double>.zero, n = 0.0
        for f in faces {
            let c = f.map { q -> SIMD3<Double> in
                let x = min(max(Int(q.x * Float(p.width)), 0), p.width - 1), y = min(max(Int(q.y * Float(p.height)), 0), p.height - 1), i = (y * p.width + x) * 4
                return ColorMath.srgbToOKLab(ColorMath.decode(SIMD3(Double(p.pixels[i]), Double(p.pixels[i + 1]), Double(p.pixels[i + 2])) / 255))
            }
            func middle(_ k: KeyPath<SIMD3<Double>, Double>) -> Double { let v = c.map { $0[keyPath: k] }.sorted(); return v[v.count / 2] }
            sum += SIMD3(middle(\.x), middle(\.y), middle(\.z)); n += 1
        }
        return n > 0 ? sum / n : nil
    }

    // MARK: The same place

    /// A photo without edits: its picture, its light and where people are.
    fileprivate final class Plain: @unchecked Sendable {
        let picture: CGImage, light: [Float], w: Int, h: Int, people: [Bool]
        init?(_ photo: Photo, _ engine: Engine) {
            guard let cg = engine.thumbnail(photo, Adjustments(), longSide: 640, text: false), let pass = try? Pass(engine.gpu), let v = try? engine.floats(pass, photo.mini) else { return nil }
            picture = cg; light = v; w = photo.mini.width; h = photo.mini.height
            let s = CGSize(width: w, height: h)
            people = photo.scene(engine: engine)?.people(in: CGRect(origin: .zero, size: s), of: s, w, h) ?? [Bool](repeating: false, count: w * h)
        }
    }
    /// How much brighter the reference is, per colour, measured on the same objects in both photos. Nil when they show different places.
    private static func change(from r: Reference, to photo: Photo, _ engine: Engine) -> (gain: SIMD3<Double>, here: SIMD3<Double>)? {
        guard let a = r.plain, let b = Plain(photo, engine), a.picture.width == b.picture.width, a.picture.height == b.picture.height else { return nil }
        let q = VNHomographicImageRegistrationRequest(targetedCGImage: b.picture)
        guard (try? VNImageRequestHandler(cgImage: a.picture, orientation: .up).perform([q])) != nil, let m = q.results?.first?.warpTransform else { return nil }
        // Vision counts from the bottom. The transform leads from the other photo to the reference.
        let W = Float(a.picture.width), H = Float(a.picture.height), kx = Float(a.w) / W, ky = Float(a.h) / H
        var logs: [SIMD3<Double>] = [], here: [SIMD3<Double>] = [], tried = 0, x1: [Double] = [], x2: [Double] = []
        func mean(_ p: Plain, _ x: Int, _ y: Int) -> SIMD3<Double> {
            var s = SIMD3<Double>.zero
            for j in -2...2 { for i in -2...2 { let k = ((y + j) * p.w + x + i) * 4; s += SIMD3(Double(p.light[k]), Double(p.light[k + 1]), Double(p.light[k + 2])) } }
            return s / 25
        }
        for y in stride(from: 6, to: b.h - 6, by: 7) { for x in stride(from: 6, to: b.w - 6, by: 7) {
            guard !b.people[y * b.w + x] else { continue }
            tried += 1
            let v = m * SIMD3((Float(x) + 0.5) / kx, H - (Float(y) + 0.5) / ky, 1)
            guard abs(v.z) > 1e-4 else { continue }
            let u = Int(v.x / v.z * kx), t = Int((H - v.y / v.z) * ky)
            guard u > 5, t > 5, u < a.w - 6, t < a.h - 6, !a.people[t * a.w + u] else { continue }
            let p = mean(a, u, t), o = mean(b, x, y)
            guard p.min() > 0.004, o.min() > 0.004, p.max() < 0.85, o.max() < 0.85 else { continue }
            logs.append(SIMD3(log2(p.x / o.x), log2(p.y / o.y), log2(p.z / o.z))); here.append(o); x1.append(log2(p.y)); x2.append(log2(o.y))
        } }
        guard tried > 200, logs.count > tried / 4 else { return nil }
        func middle(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        let g = SIMD3(middle(logs.map(\.x)), middle(logs.map(\.y)), middle(logs.map(\.z)))
        // Light and dark have to follow each other from place to place, or it isn't the same scene.
        let m1 = x1.reduce(0, +) / Double(x1.count), m2 = x2.reduce(0, +) / Double(x2.count)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in x1.indices { ab += (x1[i] - m1) * (x2[i] - m2); aa += (x1[i] - m1) * (x1[i] - m1); bb += (x2[i] - m2) * (x2[i] - m2) }
        let alike = ab / max((aa * bb).squareRoot(), 1e-9), off = middle(logs.map { abs($0.y - g.y) })
        guard alike > 0.86, off < 0.35 else { return nil }
        let c = SIMD3(middle(here.map(\.x)), middle(here.map(\.y)), middle(here.map(\.z)))
        return (SIMD3(pow(2, g.x), pow(2, g.y), pow(2, g.z)), c)
    }
}
