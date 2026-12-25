import Foundation
import CoreGraphics
import ImageIO
import simd

/// Builds a look from any picture: its contrast, the tint of its shadows and highlights, and how it treats
/// each colour. It moves the open photo towards the reference without copying what the picture shows.
public enum LookMatcher {
    private struct Portrait {
        var tones: [Double]                         // brightness at 17 evenly spaced shares of the picture
        var tint: [SIMD2<Double>?]                  // average colour cast of the greys at 8 brightness levels
        var share: [Double], chroma: [Double], hue: [Double]    // for the eight colour bands
        var overall: Double
    }

    public static func match(_ photo: Photo, _ a: Adjustments, to reference: URL, engine: Engine = .shared) throws -> LUT3D {
        guard let s = CGImageSourceCreateWithURL(reference as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                                                    kCGImageSourceThumbnailMaxPixelSize: 400] as CFDictionary) else { throw LUTError("“\(reference.lastPathComponent)” can't be read as a picture.") }
        var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let c = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw LUTError("This picture can't be read.") }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        var plain = a
        plain.look = nil; plain.texts = []; plain.grain = 0; plain.vignette = 0; plain.glow = 0
        let own = try engine.pixels(photo, plain, longSide: 400, space: .srgb, text: false)
        return build(from: portrait(own.pixels), to: portrait(px))
    }

    private static func lab(_ p: [UInt8], _ i: Int) -> SIMD3<Double> {
        ColorMath.srgbToOKLab(ColorMath.decode(SIMD3(Double(p[i]), Double(p[i + 1]), Double(p[i + 2])) / 255))
    }
    private static let mid = MixerBand.allCases.map(\.hue)
    private static func bandWeights(_ h: Double) -> [(Int, Double)] {
        for i in 0..<8 {
            let end = i == 7 ? mid[0] + 360 : mid[i + 1], x = h < mid[i] && i == 7 ? h + 360 : h
            if x >= mid[i], x < end { var t = (x - mid[i]) / (end - mid[i]); t = t * t * (3 - 2 * t); return [(i, 1 - t), ((i + 1) % 8, t)] }
        }
        return [(7, 1)]
    }

    private static func portrait(_ p: [UInt8]) -> Portrait {
        var L: [Double] = [], cast = [SIMD3<Double>](repeating: .zero, count: 8), n = [Double](repeating: 0, count: 8), sum = n, dir = [SIMD2<Double>](repeating: .zero, count: 8), total = 0.0, vivid = 0.0
        for i in stride(from: 0, to: p.count, by: 4) {
            let c = lab(p, i), C = hypot(c.y, c.z)
            L.append(c.x)
            let grey = exp(-pow(C / 0.045, 2)), f = min(max(c.x, 0), 1) * 7, k = min(Int(f), 6), t = f - Double(k)
            for (j, w) in [(k, 1 - t), (k + 1, t)] { cast[j] += SIMD3(c.y, c.z, 1) * (w * grey) }
            total += C
            if C > 0.025 {
                var h = atan2(c.z, c.y) * 180 / .pi; if h < 0 { h += 360 }
                vivid += 1
                for (b, w) in bandWeights(h) { n[b] += w; sum[b] += C * w; dir[b] += SIMD2(c.y, c.z) * w }
            }
        }
        L.sort()
        let count = Double(L.count)
        return Portrait(tones: (0...16).map { L[min(Int((0.01 + 0.98 * Double($0) / 16) * count), L.count - 1)] }, tint: cast.map { $0.z > count * 0.004 ? SIMD2($0.x, $0.y) / $0.z : nil },
                        share: n.map { $0 / count }, chroma: zip(sum, n).map { $1 > 0 ? $0 / $1 : 0 }, hue: dir.map { atan2($0.y, $0.x) * 180 / .pi }, overall: total / count)
    }

    private static func build(from a: Portrait, to b: Portrait) -> LUT3D {
        // Brightness: line up the two pictures' tones, but never by so much that detail is lost.
        var tone = [CurvePoint(0, min(max((b.tones[0] - 0.02) * 0.5, 0), 0.16))], last = 0.0
        for i in 0...16 where a.tones[i] > last + 0.03 && a.tones[i] < 0.97 {
            let x = a.tones[i], y = x + min(max(b.tones[i] - x, -0.16), 0.16) * 0.8
            let p = tone[tone.count - 1], slope = min(max((y - p.y) / (x - p.x), 0.45), 1.9)
            tone.append(CurvePoint(x, min(p.y + slope * (x - p.x), 0.995))); last = x
        }
        let end = tone[tone.count - 1]
        tone.append(CurvePoint(1, min(max(1 + (b.tones[16] - a.tones[16]) * 0.5, end.y + (1 - end.x) * 0.3), 1)))
        let curve = MonotoneCurve(tone)

        var shift = (0..<8).map { i -> SIMD2<Double>? in
            guard let x = a.tint[i], let y = b.tint[i] else { return nil }
            let d = (y - x) * 0.8, l = simd_length(d)
            return l > 0.035 ? d * (0.035 / l) : d
        }
        let known = shift.compactMap { $0 }, average = known.reduce(SIMD2<Double>.zero, +) / Double(max(known.count, 1))
        for i in 0..<8 where shift[i] == nil { shift[i] = average * 0.6 }
        let cast = shift.map { $0! }

        let overall = min(max(b.overall / max(a.overall, 0.005), 0.5), 1.6)
        let bands: [(Double, Double)] = (0..<8).map { i in
            let both = min(min(a.share[i], b.share[i]) / 0.03, 1), skin = i == 1
            var gain = overall * (1 - both) + min(max(b.chroma[i] / max(a.chroma[i], 0.01), 0.4), 1.8) * both
            var turn = b.hue[i] - a.hue[i]
            turn = (turn + 540).truncatingRemainder(dividingBy: 360) - 180
            turn = min(max(turn * 0.6, skin ? -6 : -16), skin ? 6 : 16) * both
            if skin { gain = min(max(gain, 0.78), 1.22) }
            if abs(b.share[i]) < 0.004, a.share[i] > 0.02 { gain = min(gain, 0.75) }        // a colour the reference avoids
            return (gain, turn)
        }
        return LUT3D(size: 33) { e in
            var c = ColorMath.srgbToOKLab(ColorMath.decode(e))
            let C = hypot(c.y, c.z)
            var h = atan2(c.z, c.y) * 180 / .pi; if h < 0 { h += 360 }
            var gain = 0.0, turn = 0.0
            for (b, w) in bandWeights(h) { gain += bands[b].0 * w; turn += bands[b].1 * w }
            let sure = min(C / 0.03, 1)
            gain = overall * (1 - sure) + gain * sure
            let C2 = C * gain, a2 = (h + turn * sure) * .pi / 180, L = curve(min(max(c.x, 0), 1))
            let f = min(max(L, 0), 1) * 7, k = min(Int(f), 6), t = f - Double(k), d = cast[k] * (1 - t) + cast[k + 1] * t
            // Skin takes less of the cast, or a green river would give green faces.
            let skin = exp(-pow((h - 56) / 20, 2)) * min(max((C - 0.03) / 0.03, 0), 1)
            let hold = min(L / 0.2, 1) * min((1 - L) / 0.06 + 0.35, 1) * (1 - 0.65 * skin)
            c = SIMD3(L, C2 * cos(a2) + d.x * hold, C2 * sin(a2) + d.y * hold)
            // Colours that no longer fit are eased towards grey instead of being cut off.
            var out = ColorMath.okLabToSRGB(c), fade = 1.0
            while fade > 0.05, max(out.x, out.y, out.z) > 1.001 || min(out.x, out.y, out.z) < -0.001 { fade -= 0.05; out = ColorMath.okLabToSRGB(SIMD3(c.x, c.y * fade, c.z * fade)) }
            return simd_clamp(ColorMath.encode(simd_clamp(out, .zero, .one)), .zero, .one)
        }
    }
}
