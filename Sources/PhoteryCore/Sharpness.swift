import CoreGraphics
import Foundation
import simd

/// How sharp a photo is as a whole: whether anything in it is in focus and wasn't blurred by a shaken camera.
///
/// An edge is as sharp as it is narrow. A photo that is out of focus has wide edges everywhere, so there the narrowest ones count, wherever
/// they are: large, soft areas don't matter. A shaken photo has wide edges only along the movement and crisp ones across it, so there the
/// direction with the widest edges counts. The places with the finest detail tell which of the two it is: only if the photo was shaken do their
/// edges differ from one direction to the other. A petal that is in focus may have its only wide edges in one direction, too, but not those.
public enum Sharpness {
    /// Raise this when the measurement changes, so that older results aren't used any more.
    static let version = 1
    /// From this width on, a photo is blurred, unless somebody wants it stricter or less strict.
    static let blurred: Float = 1

    /// How wide the sharpest edges are. In pixels of the photo, or of a copy 3096 pixels long if it is larger than that.
    /// About 0.3 is crisp, 1 can be seen at full size, 2 on a small screen. Nil if there is no edge at all, as in a photo of the lens cap.
    static func width(_ large: CGImage, of side: Int? = nil) -> Float? { look(large, of: side).width }

    /// The same, and where the finest detail is: the place to look at when somebody wants to judge it themselves. As fractions of the photo, from the top left.
    /// `side`: the longer side of the photo itself, if `large` is a smaller copy of it. A small photo is judged by the pixels it has.
    static func look(_ large: CGImage, of side: Int? = nil) -> (width: Float?, spot: CGPoint) {
        let l = directions(large, of: side), all = l.widths.compactMap { $0 }
        guard let most = all.max(), let least = all.min() else { return (nil, l.spot) }
        // Edges as wide as in no direction of a photo that was held still are proof enough by themselves.
        let shaken = min(max((l.sway - 1.2) / 0.4, (most - 1.6) / 0.6, 0), 1)
        return (least + (most - least) * shaken, l.spot)
    }
    /// The width of the sharpest edges across, down to the right, down, and down to the left, and how much the direction matters where the detail is finest:
    /// 1 not at all, 2 and more in a shaken photo.
    static func directions(_ large: CGImage, of side: Int? = nil) -> (widths: [Float?], sway: Float, spot: CGPoint) {
        let long = max(large.width, large.height)
        var spot = CGPoint(x: 0.5, y: 0.5), sway: Float?
        guard min(large.width, large.height) >= 64 else { return ([nil, nil, nil, nil], 1, spot) }
        // Three sizes: wide edges are measured better in a small copy.
        let k = min(3096 / Float(long), 1), w = Int(Float(large.width) * k), h = Int(Float(large.height) * k)
        guard var v = grey(large, w, h) else { return ([nil, nil, nil, nil], 1, spot) }
        var size = (w, h), known: [Float?] = [nil, nil, nil, nil]
        let unit = max(Float(min(side ?? long, 3096)) / Float(min(long, 3096)), 1)
        for level in 0..<4 {
            let (found, best, differ) = edges(v, size.0, size.1, sways: sway == nil)
            sway = sway ?? differ
            if let best, level == 0 || spot == CGPoint(x: 0.5, y: 0.5) { spot = CGPoint(x: CGFloat(best.x) / CGFloat(size.0), y: CGFloat(best.y) / CGFloat(size.1)) }
            for d in 0..<4 {
                guard let e = found[d] else { continue }
                // The finest size that can tell. An edge wider than that is asked for again, one size smaller.
                if known[d] == nil || known[d]! > 2.2 * Float(1 << max(level - 1, 0)) { known[d] = e * Float(1 << level) }
            }
            if level == 3 || min(size.0, size.1) < 200 { break }
            if known.allSatisfy({ $0 != nil && $0! < 2.2 * Float(1 << level) }) { break }
            (v, size) = half(v, size.0, size.1)
        }
        return (known.map { $0.map { $0 * unit } }, sway ?? 1, spot)
    }

    private static func grey(_ c: CGImage, _ w: Int, _ h: Int) -> [Float]? {
        var px = [UInt8](repeating: 0, count: w * h)
        guard let g = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        g.interpolationQuality = w < c.width ? .high : .none
        g.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px.map(Float.init)
    }
    private static func half(_ v: [Float], _ w: Int, _ h: Int) -> ([Float], (Int, Int)) {
        let W = w / 2, H = h / 2
        var o = [Float](repeating: 0, count: W * H)
        v.withUnsafeBufferPointer { v in o.withUnsafeMutableBufferPointer { o in for y in 0..<H { for x in 0..<W { let i = y * 2 * w + x * 2; o[y * W + x] = (v[i] + v[i + 1] + v[i + w] + v[i + w + 1]) / 4 } } } }
        return (o, (W, H))
    }

    /// For edges in four directions: how wide the sharpest ones are, in pixels. And how much they differ at the places with the finest detail.
    private static func edges(_ v: [Float], _ w: Int, _ h: Int, sways: Bool) -> (width: [Float?], finest: (x: Int, y: Int)?, sway: Float?) {
        let t = 96, nx = w / t, ny = h / t
        guard nx > 1, ny > 1 else { return ([nil, nil, nil, nil], nil, nil) }
        // The places with the finest detail in each direction, beyond the noise. Fur and grass have most of their edges in one direction: a single
        // crisp edge in the other one, anywhere, tells that the camera was held still. Where nothing is fine, the places with the most contrast.
        var places = [[(Float, Float, Int)]](repeating: [], count: 4)
        v.withUnsafeBufferPointer { v in
            let turns = [1, w + 1, w, w - 1]
            var some: [Float] = []; some.reserveCapacity(w * h / 400 + 1)
            for i in stride(from: 2 * w + 2, to: w * h - 2 * w - 2, by: 401) { some.append(abs(v[i - 1] + v[i + 1] - 2 * v[i])) }
            some.sort(); let noise = SIMD4<Float>(repeating: some[some.count / 2] * 3 + 1.5)
            for j in 0..<ny { for i in 0..<nx {
                var fine = SIMD4<Float>.zero, rough = fine
                for y in stride(from: j * t + 2, to: (j + 1) * t - 2, by: 2) { for x in stride(from: i * t + 2 + (y / 2 & 1), to: (i + 1) * t - 2, by: 2) {
                    let o = y * w + x, m = 2 * v[o]
                    let e = simd_max(simd_abs(SIMD4(v[o - turns[0]] + v[o + turns[0]] - m, v[o - turns[1]] + v[o + turns[1]] - m, v[o - turns[2]] + v[o + turns[2]] - m, v[o - turns[3]] + v[o + turns[3]] - m)) - noise, .zero)
                    fine += e * e
                    let a = v[o + 2] - v[o - 2], b = v[o + 2 * w] - v[o - 2 * w], c = (a + b) * 0.7071, d = (a - b) * 0.7071, g = SIMD4(a * a, c * c, b * b, d * d)
                    rough += g * g
                } }
                for d in 0..<4 { places[d].append((fine[d], rough[d], j * nx + i)) }
            } }
        }
        var chosen = Set<Int>()
        let detail = (0..<(nx * ny)).map { p in places[0][p].0 + places[1][p].0 + places[2][p].0 + places[3][p].0 }
        let best = Array(detail.indices.sorted { detail[$0] > detail[$1] }.prefix(8).filter { detail[$0] > 0 })
        for d in 0..<4 {
            places[d].sort { $0.0 > $1.0 }; chosen.formUnion(places[d].prefix(14).filter { $0.0 > 0 }.map(\.2))
            places[d].sort { $0.1 > $1.1 }; chosen.formUnion(places[d].prefix(6).map(\.2))
        }
        if sways { chosen.formUnion(best) }
        var widths = [[Float]](repeating: [], count: 4), sum = [SIMD2<Float>](repeating: .zero, count: 4)
        for p in chosen {
            let all = sways && best.contains(p), r = tile(v, w, h, (p % nx) * t, (p / nx) * t, t, all: all)
            for d in 0..<4 { if let e = r.width[d] { widths[d].append(e) }; if all { sum[d] += r.all[d] } }
        }
        // A direction that loses nothing at all is a very wide one.
        let share = sum.filter { $0.x + $0.y > 0 }.map { e -> Float in let l = max(e.x / max(e.y, 1e-6), 1.0005); return max(1.5 / (l * l - 1).squareRoot(), 0.05) }
        // Not the very best one: that can be a speck of dust or a printed date.
        return (widths.map { l in l.count < 3 ? nil : l.sorted()[2] }, best.first.map { (($0 % nx) * t + t / 2, ($0 / nx) * t + t / 2) }, share.count > 1 ? share.max()! / share.min()! : nil)
    }

    /// One place: blurs it a little more and sees how much its edges lose in each direction. A crisp edge loses a lot, a wide one hardly anything.
    /// `all`: the same for everything that is there, not only the strongest edges, before and after.
    private static func tile(_ v: [Float], _ w: Int, _ h: Int, _ x0: Int, _ y0: Int, _ t: Int, all: Bool) -> (width: [Float?], all: [SIMD2<Float>]) {
        let s: Float = 1.5, r = 4, m = t - 2
        var k = (-r...r).map { exp(-Float($0 * $0) / (2 * s * s)) }
        let sum = k.reduce(0, +); k = k.map { $0 / sum }
        var a = [Float](repeating: 0, count: t * (t + 2 * r)), b = [Float](repeating: 0, count: t * t)
        v.withUnsafeBufferPointer { v in a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in k.withUnsafeBufferPointer { k in
            for y in 0..<(t + 2 * r) { let l = min(max(y0 + y - r, 0), h - 1) * w; for x in 0..<t { var q: Float = 0; for i in -r...r { q += v[l + min(max(x0 + x + i, 0), w - 1)] * k[i + r] }; a[y * t + x] = q } }
            for y in 0..<t { for x in 0..<t { var q: Float = 0; for i in 0...(2 * r) { q += a[(y + i) * t + x] * k[i] }; b[y * t + x] = q } }
        } } } }
        // Slopes before and after.
        var before = [SIMD2<Float>](repeating: .zero, count: m * m), after = before, strength = [Float](repeating: 0, count: m * m)
        for y in 0..<m { for x in 0..<m {
            let o = (y0 + y + 1) * w + x0 + x + 1, q = (y + 1) * t + x + 1, i = y * m + x
            before[i] = SIMD2(v[o + 1] - v[o - 1], v[o + w] - v[o - w]) / 2
            after[i] = SIMD2(b[q + 1] - b[q - 1], b[q + t] - b[q - t]) / 2
            strength[i] = after[i].x * after[i].x + after[i].y * after[i].y
        } }
        // The strongest hundredth, and how strong the quietest third is. Counted in steps, which is much faster than sorting.
        var out: [Float?] = [nil, nil, nil, nil], sums = [SIMD2<Float>](repeating: .zero, count: 4)
        let most = strength.max() ?? 0, few = m * m / 100
        guard most > 6 else { return (out, sums) }
        var steps = [Int32](repeating: 0, count: 1024); let scale = 1023 / most.squareRoot()
        for v in strength { steps[Int(v.squareRoot() * scale)] += 1 }
        func height(_ n: Int) -> Float { let q = (Float(n) + 0.5) / scale; return q * q }
        var n = 0, low = 0; while low < 1023, n + Int(steps[low]) <= m * m * 3 / 10 { n += Int(steps[low]); low += 1 }
        var high = 1023, count = 0, strongest: Float = 0; while high > 0, count < few { let c = min(Int(steps[high]), few - count); strongest += height(high) * Float(c); count += c; high -= 1 }
        let quiet = height(low), top = strongest / Float(max(count, 1))
        guard top > 6 else { return (out, sums) }
        // What the noise of the camera adds.
        var n0: Float = 0, n1: Float = 0, calm: Float = 0
        for i in 0..<(m * m) where strength[i] <= quiet { n0 += before[i].x * before[i].x + before[i].y * before[i].y; n1 += strength[i]; calm += 1 }
        n0 /= max(calm, 1) * 2; n1 /= max(calm, 1) * 2
        let c: Float = 0.70711, turns = [SIMD2<Float>(1, 0), SIMD2(c, c), SIMD2(0, 1), SIMD2(c, -c)]
        if all {
            for i in 0..<(m * m) where strength[i] > top * 0.05 {
                for d in 0..<4 { let u = turns[d], p = before[i].x * u.x + before[i].y * u.y, q = after[i].x * u.x + after[i].y * u.y; sums[d] += SIMD2(max(p * p - n0, 0), max(q * q - n1, 0)) }
            }
            // Every place counts the same, however strong its contrast.
            let total = sums[0].y + sums[2].y; if total > 0 { for d in 0..<4 { sums[d] /= total } }
        }
        for (d, u) in turns.enumerated() {
            // Strong edges that run across this direction, with everything within reach along it, so that each is seen from side to side.
            var near = [Bool](repeating: false, count: m * m), many = 0
            for y in 0..<m { for x in 0..<m {
                let i = y * m + x
                guard strength[i] >= top * 0.2 else { continue }
                let p = after[i].x * u.x + after[i].y * u.y
                guard p * p > strength[i] * 0.85 else { continue }
                many += 1
                for q in -5...5 { let a = x + Int((Float(q) * u.x).rounded()), b = y + Int((Float(q) * u.y).rounded()); if a >= 0, b >= 0, a < m, b < m { near[b * m + a] = true } }
            } }
            guard many > 14 else { continue }
            var e0: Float = 0, e1: Float = 0, n: Float = 0
            for i in 0..<(m * m) where near[i] { let p = before[i].x * u.x + before[i].y * u.y, q = after[i].x * u.x + after[i].y * u.y; e0 += p * p; e1 += q * q; n += 1 }
            e0 -= min(n0 * n, e0 * 0.6); e1 -= min(n1 * n, e1 * 0.6)
            let loss = max(e0 / max(e1, 1e-3), 1.0005)
            out[d] = s / (loss * loss - 1).squareRoot()
        }
        return (out, sums)
    }
}
