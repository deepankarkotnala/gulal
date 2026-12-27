import Foundation
import CoreImage
import ImageIO
import simd

/// Preset DNGs hold two pictures: the untouched photo, and how Lightroom rendered it with the preset. This
/// applies the preset to the first, compares the result with the second, and stores a small correction.
enum LightroomCalibration {
    private static let centers = [27.0, 58, 100, 142, 195, 256, 302, 345].map { $0 / 360 }

    /// The plain pixels, without any of macOS's own RAW styling.
    private static func decoded(_ url: URL) -> CIImage? {
        guard let raw = CIRAWFilter(imageURL: url) else { return nil }
        raw.boostAmount = 0; raw.boostShadowAmount = 0; raw.baselineExposure = 0; raw.isGamutMappingEnabled = false; raw.extendedDynamicRangeAmount = 0
        raw.sharpnessAmount = 0; raw.contrastAmount = 0; raw.detailAmount = 0; raw.localToneMapAmount = 0
        raw.luminanceNoiseReductionAmount = 0; raw.colorNoiseReductionAmount = 0; raw.moireReductionAmount = 0
        raw.orientation = .up            // the preview is stored the same way round as the pixels
        return raw.outputImage
    }

    /// Returns the difference from Lightroom before and after the correction.
    @discardableResult
    static func run(_ preset: inout LightroomPreset, file: DNGFile, dng: URL, preview: Data, crop: CGRect?, engine: Engine) throws -> (before: Double, after: Double)? {
        guard let crop, let s = CGImageSourceCreateWithData(preview as CFData, nil), let shown = CGImageSourceCreateImageAtIndex(s, 0, nil),
              var plain = file.plainImage(engine.workingSpace) ?? decoded(dng) else { return nil }
        let e = plain.extent.integral
        plain = plain.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        let r = CGRect(x: (crop.minX * e.width).rounded(), y: ((1 - crop.maxY) * e.height).rounded(), width: (crop.width * e.width).rounded(), height: (crop.height * e.height).rounded())
        plain = plain.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        guard abs(r.width / r.height / (Double(shown.width) / Double(shown.height)) - 1) < 0.02 else { return nil }

        let k = min(1, 512 / Double(max(shown.width, shown.height)))
        let size = CGSize(width: (Double(shown.width) * k).rounded(), height: (Double(shown.height) * k).rounded()), w = Int(size.width), h = Int(size.height)
        let space = shown.colorSpace?.model == .rgb ? shown.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        let pass = try Pass(engine.gpu)
        let before = try engine.resize(pass, engine.load(plain), to: size)
        let after = try engine.resize(pass, engine.load(CIImage(cgImage: shown, options: [.colorSpace: space])), to: size)
        var bare = preset
        bare.correction = nil
        let made = try engine.lightroom(pass, before, bare, strength: 1, map: engine.lightroomMap(pass, before), at: .zero, of: size, wide: file.isWide, only: true)
        let x = try engine.floats(pass, made), y = try engine.floats(Pass(engine.gpu), after)

        func lab(_ v: [Float], _ i: Int) -> SIMD3<Double> {
            ColorMath.srgbToOKLab(simd_clamp(ColorMath.workToSRGB * SIMD3(Double(v[i * 4]), Double(v[i * 4 + 1]), Double(v[i * 4 + 2])), .zero, .one))
        }
        let vignette = (preset.values["PostCropVignetteAmount"] ?? 0) != 0
        let A = (0..<(w * h)).map { lab(x, $0) }, B = (0..<(w * h)).map { lab(y, $0) }
        // Skip hard edges: there a shift of half a pixel looks like a colour difference.
        var steps: [(Double, Int)] = []
        for j in 1..<(h - 1) { for i in 1..<(w - 1) {
            if vignette { let u = Double(i) / Double(w) * 2 - 1, v = Double(j) / Double(h) * 2 - 1; if (u * u + v * v) / 2 > 0.2 { continue } }
            let n = j * w + i
            steps.append((abs(B[n + 1].x - B[n - 1].x) + abs(B[n + w].x - B[n - w].x), n))
        } }
        steps.sort { $0.0 < $1.0 }
        let calm = steps.prefix(steps.count * 3 / 4).map(\.1), every = max(1, calm.count / 9000)
        let picks = stride(from: 0, to: calm.count, by: every).map { calm[$0] }
        guard picks.count > 500 else { return nil }
        let c = solve(picks.map { (A[$0], B[$0]) }, monochrome: preset.isBlackAndWhite)
        preset.correction = c

        // Score it with the correction in place, on pixels that weren't used to find it.
        let again = try Pass(engine.gpu)
        let z = try engine.floats(again, engine.lightroom(again, before, preset, strength: 1, map: engine.lightroomMap(again, before), at: .zero, of: size, wide: file.isWide, only: true))
        let used = Set(picks), test = every > 1 ? calm.filter { !used.contains($0) } : calm
        var sum = 0.0, start = 0.0, n = 0
        for i in stride(from: 0, to: test.count, by: max(1, test.count / 6000)) { sum += ColorMath.difference(lab(z, test[i]), B[test[i]]); start += ColorMath.difference(A[test[i]], B[test[i]]); n += 1 }
        let result = (before: start / Double(max(n, 1)), after: sum / Double(max(n, 1)))
        // A correction that doesn't help is worse than none.
        if result.after < result.before { preset.difference = result.after } else { preset.correction = nil; preset.difference = result.before }
        return result
    }

    /// Least squares with a little stiffness, repeated so that odd pixels (lettering, logos) lose their say.
    static func solve(_ pairs: [(SIMD3<Double>, SIMD3<Double>)], monochrome: Bool) -> LightroomCorrection {
        let n = pairs.count, levels = 16, zones = 24
        // For every pixel, the handful of unknowns it depends on.
        struct Row { var l: (Int, Double, Int, Double); var z: [(Int, Double)]; var o: SIMD3<Double>; var r: SIMD3<Double>; var soft: Double }
        let rows: [Row] = pairs.map { o, y in
            let f = min(max(o.x, 0), 1) * 15, i = min(Int(f), 14), t = f - Double(i)
            let chroma = (o.y * o.y + o.z * o.z).squareRoot()
            var hue = atan2(o.z, o.y) / (2 * .pi); if hue < 0 { hue += 1 }
            let zf = min(max(o.x, 0), 1) * 2, zi = min(Int(zf), 1), zt = zf - Double(zi)
            var z: [(Int, Double)] = []
            for b in 0..<8 {
                let next = b == 7 ? centers[0] + 1 : centers[b + 1], d = (hue - centers[b] + 1).truncatingRemainder(dividingBy: 1), span = next - centers[b]
                guard d < span else { continue }
                var u = d / span; u = u * u * (3 - 2 * u)
                for (band, weight) in [(b, 1 - u), ((b + 1) % 8, u)] { z.append((band * 3 + zi, weight * (1 - zt))); z.append((band * 3 + zi + 1, weight * zt)) }
                break
            }
            return Row(l: (i, 1 - t, i + 1, t), z: z, o: o, r: y - o, soft: 1 - exp(-chroma / 0.05))
        }
        let nl = levels + zones, na = 2 * levels + 2 * zones
        func stiff(_ m: inout [Double], _ size: Int, _ start: Int) {
            for i in 0..<(levels - 2) { for (a, p) in [(0, 1.0), (1, -2), (2, 1)] { for (b, q) in [(0, 1.0), (1, -2), (2, 1)] { m[(start + i + a) * size + start + i + b] += p * q * 6e-4 } } }
            for i in 0..<levels { m[(start + i) * size + start + i] += 1.5e-6 }
        }
        var weights = [Double](repeating: 1, count: n), cl = [Double](repeating: 0, count: nl), ca = [Double](repeating: 0, count: na)
        for _ in 0..<6 {
            var ML = [Double](repeating: 0, count: nl * nl), vl = [Double](repeating: 0, count: nl), MA = [Double](repeating: 0, count: na * na), va = [Double](repeating: 0, count: na)
            for (w, r) in zip(weights, rows) {
                let q = w / Double(n)
                let a: [(Int, Double)] = [(r.l.0, r.l.1), (r.l.2, r.l.3)] + r.z.map { ($0.0 + levels, $0.1 * r.soft) }
                for (i, p) in a { vl[i] += q * p * r.r.x; for (j, s) in a { ML[i * nl + j] += q * p * s } }
                guard !monochrome else { continue }
                let b1: [(Int, Double)] = [(r.l.0, r.l.1), (r.l.2, r.l.3)] + r.z.flatMap { [($0.0 + 2 * levels, $0.1 * r.o.y), ($0.0 + 2 * levels + zones, -$0.1 * r.o.z)] }
                let b2: [(Int, Double)] = [(r.l.0 + levels, r.l.1), (r.l.2 + levels, r.l.3)] + r.z.flatMap { [($0.0 + 2 * levels, $0.1 * r.o.z), ($0.0 + 2 * levels + zones, $0.1 * r.o.y)] }
                for (b, y) in [(b1, r.r.y), (b2, r.r.z)] { for (i, p) in b { va[i] += q * p * y; for (j, s) in b { MA[i * na + j] += q * p * s } } }
            }
            stiff(&ML, nl, 0); for i in levels..<nl { ML[i * nl + i] += 3e-4 }
            stiff(&MA, na, 0); stiff(&MA, na, levels); for i in (2 * levels)..<na { MA[i * na + i] += 1.2e-6 }
            if monochrome { for i in 0..<na { MA[i * na + i] += 1 } }
            cl = cholesky(ML, vl); ca = cholesky(MA, va)
            for (i, r) in rows.enumerated() {
                var l = cl[r.l.0] * r.l.1 + cl[r.l.2] * r.l.3, a = ca[r.l.0] * r.l.1 + ca[r.l.2] * r.l.3, b = ca[levels + r.l.0] * r.l.1 + ca[levels + r.l.2] * r.l.3
                for (z, p) in r.z { let s = ca[2 * levels + z] * p, t = ca[2 * levels + zones + z] * p; l += cl[levels + z] * p * r.soft; a += s * r.o.y - t * r.o.z; b += s * r.o.z + t * r.o.y }
                let e = ((r.r.x - l) * (r.r.x - l) + 4 * ((r.r.y - a) * (r.r.y - a) + (r.r.z - b) * (r.r.z - b)))
                weights[i] = 1 / (1 + e / 0.0009)
            }
        }
        func f(_ v: Double, _ m: Double) -> Float { Float(min(max(v.isFinite ? v : 0, -m), m)) }
        return LightroomCorrection(levels: (0..<levels).flatMap { [f(cl[$0], 0.3), f(ca[$0], 0.12), f(ca[levels + $0], 0.12)] },
                                   zones: (0..<zones).flatMap { [f(cl[levels + $0], 0.25), f(ca[2 * levels + $0], 0.9), f(ca[2 * levels + zones + $0], 0.6)] })
    }

    private static func cholesky(_ m: [Double], _ v: [Double]) -> [Double] {
        let n = v.count
        var L = m, x = v
        for j in 0..<n {
            for k in 0..<j { let q = L[j * n + k]; if q != 0 { for i in j..<n { L[i * n + j] -= L[i * n + k] * q } } }
            let d = max(L[j * n + j], 1e-14).squareRoot()
            for i in j..<n { L[i * n + j] /= d }
        }
        for i in 0..<n { for k in 0..<i { x[i] -= L[i * n + k] * x[k] }; x[i] /= L[i * n + i] }
        for i in stride(from: n - 1, through: 0, by: -1) { for k in (i + 1)..<max(n, i + 1) { x[i] -= L[k * n + i] * x[k] }; x[i] /= L[i * n + i] }
        return x
    }
}
