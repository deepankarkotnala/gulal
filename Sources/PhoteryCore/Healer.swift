import Foundation
import simd

/// Works out what exactly has to go when somebody paints over a flaw, and repairs small places.
///
/// People paint roughly. A dab on a pimple also covers healthy skin, the rim of a pair of glasses or a lip, and those must stay. A stroke
/// over a bright spot often misses its faint glow, which then would stay behind as a ring. Large gaps are left to `Remover`.
struct Healer {
    let w: Int, h: Int
    /// Display values, and the same as lightness, red against green, and yellow against blue: differences there are about as large as they look.
    var c: [SIMD3<Float>]
    let o: [SIMD3<Float>]
    /// Never copied from, and never changed.
    var barred: [Bool]

    init(_ w: Int, _ h: Int, _ c: [SIMD3<Float>], barred: [Bool]) {
        self.w = w; self.h = h; self.c = c; self.barred = barred
        o = c.map { SIMD3(($0.x + $0.y + $0.z) * 0.577, ($0.x - $0.y) * 0.9, (($0.x + $0.y) * 0.5 - $0.z) * 0.65) }
    }

    /// The smallest rectangle around the marked pixels, and some room.
    func box(_ m: [Bool], _ room: Int) -> (x: Range<Int>, y: Range<Int>)? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        m.withUnsafeBufferPointer { m in for y in 0..<h { for x in 0..<w where m[y * w + x] { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = y } } }
        return x1 < 0 ? nil : (max(x0 - room, 0)..<min(x1 + room + 1, w), max(y0 - room, 0)..<min(y1 + room + 1, h))
    }
    /// An even average over `r` pixels each way, twice, over the marked pixels only. Zero weight where there are none.
    private func soft(_ v: [SIMD3<Float>], _ r: Int, _ b: (x: Range<Int>, y: Range<Int>), where on: (Int) -> Bool = { _ in true }) -> [SIMD4<Float>] {
        let W = b.x.count, H = b.y.count
        var a = [SIMD4<Float>](repeating: .zero, count: W * H)
        for y in 0..<H { for x in 0..<W { let k = (y + b.y.lowerBound) * w + x + b.x.lowerBound; if on(k) { a[y * W + x] = SIMD4(v[k], 1) } } }
        guard r > 0 else { return a }
        var t = a
        func pass(_ s: UnsafeMutablePointer<SIMD4<Float>>, _ d: UnsafeMutablePointer<SIMD4<Float>>, _ n: Int, _ step: Int, _ lines: Int, _ jump: Int) {
            for l in 0..<lines {
                let q = l * jump
                var sum = SIMD4<Float>.zero
                for i in 0..<min(r, n) { sum += s[q + i * step] }
                for i in 0..<n { if i + r < n { sum += s[q + (i + r) * step] }; if i > r { sum -= s[q + (i - r - 1) * step] }; d[q + i * step] = sum }
            }
        }
        a.withUnsafeMutableBufferPointer { a in t.withUnsafeMutableBufferPointer { t in
            for _ in 0..<2 { pass(a.baseAddress!, t.baseAddress!, W, 1, H, W); pass(t.baseAddress!, a.baseAddress!, H, W, W, 1) }
        } }
        let k = 1 / Float((2 * r + 1) * (2 * r + 1)); let f = k * k
        for i in a.indices { a[i] *= f }
        return a
    }

    // MARK: What is the flaw

    /// The part of a dab that is the flaw itself. Whatever reaches in from outside, in colours that are all around, belongs there and stays: skin, a lip, the rim of a
    /// pair of glasses. Nil if nothing stands out: then everything that was painted has to go.
    func flaw(reaching spot: [Bool], radius R: Float) -> [Bool]? {
        guard let b = box(spot, max(Int(R * 0.8), 6)) else { return nil }
        let W = b.x.count, H = b.y.count, s = soft(o, max(Int((R * 0.06).rounded()), 1), b), wide = soft(o, max(Int(R * 0.3), 3), b) { !spot[$0] && !barred[$0] }
        func at(_ i: Int) -> Int { (i / W + b.y.lowerBound) * w + i % W + b.x.lowerBound }
        func value(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) / max(v.w, 1e-6) }
        var vary: [Float] = [], around: [(Int, Int, SIMD3<Float>)] = [], inside: [Int] = []
        for i in 0..<(W * H) { if spot[at(i)] { inside.append(i) } else if !barred[at(i)], wide[i].w > 0.1 { around.append((i % W, i / W, value(s[i]))); if i % 3 == 0 { vary.append(simd_distance(value(s[i]), value(wide[i]))) } } }
        guard vary.count > 12, !inside.isEmpty else { return nil }
        vary.sort()
        let limit = min(max(0.016 + 1.3 * vary[vary.count / 3], 0.026), 0.050), step = max(around.count / 700, 1), colours = stride(from: 0, to: around.count, by: step).map { around[$0] }, reach = Int(R * 1.5) * Int(R * 1.5)
        // Pixels whose colour also exists outside, not far away.
        var like = [Bool](repeating: false, count: W * H)
        for i in inside {
            let v = value(s[i]), x = i % W, y = i / W
            var n = 0
            for (u, t, q) in colours where (u - x) * (u - x) + (t - y) * (t - y) < reach && simd_distance_squared(q, v) < limit * limit { n += 1; if n > 2 { break } }
            like[i] = n > 2
        }
        // Only what is connected to the outside through such pixels. A freckle of the right colour in the middle of a pimple isn't.
        var known = [Bool](repeating: false, count: W * H), list: [Int] = []
        for i in inside where like[i] { let x = i % W, y = i / W; if x == 0 || y == 0 || x == W - 1 || y == H - 1 || !spot[at(i - 1)] || !spot[at(i + 1)] || !spot[at(i - W)] || !spot[at(i + W)] { known[i] = true; list.append(i) } }
        var n = 0
        while n < list.count {
            let i = list[n], x = i % W, y = i / W
            n += 1
            func visit(_ k: Int) { if !known[k], like[k], spot[at(k)] { known[k] = true; list.append(k) } }
            if x > 0 { visit(i - 1) }; if x < W - 1 { visit(i + 1) }; if y > 0 { visit(i - W) }; if y < H - 1 { visit(i + W) }
        }
        let left = inside.filter { !known[$0] }
        guard left.count * 100 > inside.count * 4, left.count > 5 else { return nil }
        return grown(left, W, H, at)
    }
    /// The edge of a flaw is soft, so a little more has to go.
    private func grown(_ left: [Int], _ W: Int, _ H: Int, _ at: (Int) -> Int) -> [Bool] {
        let size = Float(left.count / 3).squareRoot(), grow = max(size * 0.28, 1.6), g = Int(grow.rounded(.up))
        var out = [Bool](repeating: false, count: w * h)
        for i in left { let x = i % W, y = i / W
            for v in max(y - g, 0)...min(y + g, H - 1) { for u in max(x - g, 0)...min(x + g, W - 1) where Float((u - x) * (u - x) + (v - y) * (v - y)) <= grow * grow { let k = at(v * W + u); if !barred[k] { out[k] = true } } }
        }
        return out
    }
    /// Along the edge of somebody's hair or shoulder, a pixel is part them and part background. Only the background's share is exchanged there, as light mixes, so the edge stays as it was.
    /// - before: the colours as they were. `other`: what isn't to be changed. `reach`: how far off its outline may be, in pixels; the hole keeps this far away from it.
    /// Returns the pixels it changed.
    mutating func keepEdge(before old: [SIMD3<Float>], hole: [Bool], other: [Bool], reach: Float) -> [Int] {
        let around = Int(reach * 2.5) + 4
        guard let b = box(hole, around) else { return [] }
        let (W, H, out) = away(from: other, b), inn = away(from: other.map { !$0 }, b).2, near = away(from: hole, b).2
        func at(_ i: Int) -> Int { (i / W + b.y.lowerBound) * w + i % W + b.x.lowerBound }
        func light(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(ColorMath.decode(SIMD3<Double>(v))) }
        let zone = (0..<(W * H)).filter { !hole[at($0)] && out[$0] <= reach && inn[$0] <= reach && near[$0] <= Float(around) }
        guard !zone.isEmpty else { return [] }
        // The three colours close by: the person, the background as it was, and as it is now. Each from where there is nothing of the others.
        var person = [Bool](repeating: false, count: w * h), behind = person, was = old, now = c
        for i in 0..<(W * H) { let k = at(i); if inn[i] > reach { person[k] = true } else if out[i] > reach { behind[k] = true }; if person[k] || behind[k] { was[k] = light(old[k]); now[k] = light(c[k]) } }
        let r = max(Int(reach * 0.8), 2), f1 = soft(was, r, b) { person[$0] }, f2 = soft(was, r * 3, b) { person[$0] }, a1 = soft(was, r, b) { behind[$0] }, a2 = soft(was, r * 3, b) { behind[$0] }, n1 = soft(now, r, b) { behind[$0] }, n2 = soft(now, r * 3, b) { behind[$0] }
        func value(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD3<Float>? { let v = a + b * 0.01; return v.w > 1e-7 ? SIMD3(v.x, v.y, v.z) / v.w : nil }
        var changed: [Int] = []
        for i in zone {
            guard let F = value(f1[i], f2[i]), let A = value(a1[i], a2[i]), let N = value(n1[i], n2[i]), simd_distance_squared(N, A) > 1e-7 else { continue }
            let k = at(i), d = A - F, l = simd_length_squared(d), I = light(old[k])
            // Without a difference between the two, the outline itself has to do.
            let share = l > 0.004 ? min(max(simd_dot(I - F, d) / l, 0), 1) : other[k] ? 0 : 1
            c[k] = SIMD3<Float>(ColorMath.encode(SIMD3<Double>(simd_max(I + (N - A) * share, .zero))))
            changed.append(k)
        }
        return changed
    }
    /// The marked pixels and everything up to `r` pixels around them.
    func wider(_ m: [Bool], _ r: Float) -> [Bool] {
        guard m.contains(true) else { return m }
        let far = away(from: m, (0..<w, 0..<h)).2
        return far.map { $0 <= r }
    }
    /// How much fine detail there is in the hole, compared with what is around it.
    func detail(_ v: [SIMD3<Float>], in hole: [Bool]) -> Float {
        guard let b = box(hole, 12) else { return 1 }
        var a: Float = 0, na: Float = 0, q: Float = 0, nq: Float = 0
        for y in max(b.y.lowerBound, 1)..<min(b.y.upperBound, h - 1) { for x in max(b.x.lowerBound, 1)..<min(b.x.upperBound, w - 1) {
            let k = y * w + x, l = simd_length(v[k] * 4 - v[k - 1] - v[k + 1] - v[k - w] - v[k + w])
            // Edges would count for too much.
            if hole[k] { a += min(l, 0.15); na += 1 } else if !barred[k] { q += min(l, 0.15); nq += 1 }
        } }
        return (a / max(na, 1)) / max(q / max(nq, 1), 1e-4)
    }

    /// Adds the faint glow or shadow around what was painted, as far as it stands out from an even background. Changes nothing in front of leaves or patterns.
    /// - single: a single flaw whose border is known already; around a pimple, only a clearly red ring counts.
    func withGlow(_ spot: [Bool], single: Bool, allowed: (Int) -> Bool) -> [Bool] {
        guard let tight = box(spot, 1) else { return spot }
        // How far a glow may reach depends on how thick the painted area is, not on how long: a wire has none.
        let size = Int(away(from: spot.map { !$0 }, tight).2.max() ?? 0) * 2 + 1, long = max(tight.x.count, tight.y.count), b = box(spot, max(size * 65 / 100, 12))!
        // A small copy is enough, and noise averages out in it.
        let f = max(size / 60, Int((Float(b.x.count * b.y.count) / 40_000).squareRoot()), 1), W = b.x.count / f, H = b.y.count / f
        guard W > 8, H > 8 else { return spot }
        var v = [SIMD3<Float>](repeating: .zero, count: W * H), on = [Bool](repeating: false, count: W * H), ok = [Bool](repeating: true, count: W * H)
        for y in 0..<H { for x in 0..<W {
            var sum = SIMD3<Float>.zero, n: Float = 0
            for j in 0..<f { for i in 0..<f { let k = (y * f + j + b.y.lowerBound) * w + x * f + i + b.x.lowerBound; if spot[k] { on[y * W + x] = true }; if allowed(k) { sum += o[k]; n += 1 } } }
            if n * 2 >= Float(f * f) { v[y * W + x] = sum / n } else { ok[y * W + x] = false }
        } }
        // How far everything is from what was painted, in pixels of the small copy.
        var far = [Float](repeating: 1e6, count: W * H)
        for i in 0..<(W * H) where on[i] { far[i] = 0 }
        for y in 0..<H { for x in 0..<W { let i = y * W + x; if x > 0 { far[i] = min(far[i], far[i - 1] + 1) }; if y > 0 { far[i] = min(far[i], far[i - W] + 1); if x > 0 { far[i] = min(far[i], far[i - W - 1] + 1.414) }; if x < W - 1 { far[i] = min(far[i], far[i - W + 1] + 1.414) } } } }
        for y in stride(from: H - 1, through: 0, by: -1) { for x in stride(from: W - 1, through: 0, by: -1) { let i = y * W + x; if x < W - 1 { far[i] = min(far[i], far[i + 1] + 1) }; if y < H - 1 { far[i] = min(far[i], far[i + W] + 1); if x < W - 1 { far[i] = min(far[i], far[i + W + 1] + 1.414) }; if x > 0 { far[i] = min(far[i], far[i + W - 1] + 1.414) } } } }
        let S = Float(size) / Float(f)
        var out = spot
        /// Marks pixels of the small copy, with a little room because the last trace lies below every limit.
        func add(_ glow: [Bool]) {
            let extra = max(S * 0.05, 1.5), e = Int(extra.rounded(.up))
            for i in 0..<(W * H) where glow[i] && !on[i] { let x = i % W, y = i / W
                for q in max(y - e, 0)...min(y + e, H - 1) { for p in max(x - e, 0)...min(x + e, W - 1) where Float((p - x) * (p - x) + (q - y) * (q - y)) <= extra * extra {
                    for j in 0..<f { for l in 0..<f { let k = (q * f + j + b.y.lowerBound) * w + p * f + l + b.x.lowerBound; if allowed(k) { out[k] = true } } }
                } }
            }
        }
        if let g = evenGlow(v, on, ok, far, S, W, H) { add(g) } else if long < size * 3, let g = glowAllRound(v, on, ok, far, S, W, H, least: single ? 0.12 : 0.05, most: single ? 0.25 : 0.62) { add(g) }
        return out
    }
    /// In front of an even background: everything connected that stands out from it the same way. Nil if the background isn't even.
    private func evenGlow(_ v: [SIMD3<Float>], _ on: [Bool], _ ok: [Bool], _ far: [Float], _ S: Float, _ W: Int, _ H: Int) -> [Bool]? {
        let reach = max(S * 0.55, 3), ring = (0..<(W * H)).filter { ok[$0] && far[$0] > reach * 0.8 }
        guard ring.count > 60 else { return nil }
        // The background as a gently curved surface, from what lies further out.
        func terms(_ i: Int) -> [Float] { let x = Float(i % W) / Float(W) - 0.5, y = Float(i / W) / Float(H) - 0.5; return [1, x, y, x * x, x * y, y * y] }
        let T = ring.map(terms)
        var weight = [Float](repeating: 1, count: ring.count), fit = [SIMD3<Float>](repeating: .zero, count: 6), sigma: Float = 1
        for _ in 0..<5 {
            var A = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 6), B = [SIMD3<Double>](repeating: .zero, count: 6)
            for (n, i) in ring.enumerated() { let t = T[n], q = weight[n]; for r in 0..<6 { let a = Double(t[r] * q); B[r] += SIMD3<Double>(v[i]) * a; for s in r..<6 { A[r][s] += a * Double(t[s]) } } }
            for r in 0..<6 { for s in 0..<r { A[r][s] = A[s][r] }; A[r][r] += 1e-6 * Double(ring.count) }
            guard let x = Self.solve(A, B) else { return nil }
            fit = x.map { SIMD3<Float>($0) }
            let e = ring.indices.map { n in simd_length(v[ring[n]] - zip(T[n], fit).reduce(SIMD3<Float>.zero) { $0 + $1.1 * $1.0 }) }
            sigma = max(e.sorted()[e.count * 6 / 10], 0.0012)
            weight = e.map { let q = $0 / (sigma * 3); return q < 1 ? (1 - q * q) * (1 - q * q) : 0 }
        }
        guard sigma < 0.012 else { return nil }
        func off(_ i: Int) -> SIMD3<Float> { v[i] - zip(terms(i), fit).reduce(SIMD3<Float>.zero) { $0 + $1.1 * $1.0 } }
        // Which way it stands out, right at the border of what was painted.
        var way = SIMD3<Float>.zero
        for i in 0..<(W * H) where ok[i] && far[i] <= 1.5 { way += off(i) }
        guard simd_length(way) > 1e-4 else { return on }
        way = simd_normalize(way)
        let least = max(sigma * 3, 0.0065), much = (0..<(W * H)).map { ok[$0] ? simd_dot(off($0), way) : 0 }, inner = on.indices.filter { on[$0] && ok[$0] }.map { much[$0] }.sorted(), strong = max((inner.isEmpty ? 0 : inner[inner.count * 9 / 10]) * 0.6, least * 1.5)
        var glow = on
        /// Everything connected to what is marked, as long as `may` allows it. Returns what was added.
        func grow(_ may: (Int) -> Bool) -> [Int] {
            var list = (0..<(W * H)).filter { glow[$0] }, n = 0
            let old = list.count
            while n < list.count {
                let i = list[n], x = i % W, y = i / W
                n += 1
                func visit(_ k: Int) { if !glow[k], ok[k], far[k] < reach, may(k) { glow[k] = true; list.append(k) } }
                if x > 0 { visit(i - 1) }; if x < W - 1 { visit(i + 1) }; if y > 0 { visit(i - W) }; if y < H - 1 { visit(i + W) }
            }
            return Array(list[old...])
        }
        // What stands out as much as the flaw itself is a part of it that was missed, like the tip of a wing, if it ends close by.
        // The rim of a pair of glasses or a wire goes on, and isn't meant.
        let missed = grow { much[$0] >= strong }
        for i in missed { glow[i] = false }
        var left = Set(missed)
        while let first = left.first {
            var piece = [first], n = 0
            left.remove(first)
            while n < piece.count { let i = piece[n], x = i % W; n += 1; for k in [x > 0 ? i - 1 : -1, x < W - 1 ? i + 1 : -1, i - W, i + W] where left.contains(k) { left.remove(k); piece.append(k) } }
            if !piece.contains(where: { far[$0] >= reach - 1.5 }) { for i in piece { glow[i] = true } }
        }
        // A glow gets weaker on its way out.
        _ = grow { much[$0] > least && much[$0] < strong }
        // If it goes on and on, it isn't a glow but something larger.
        let rim = (0..<(W * H)).filter { ok[$0] && far[$0] >= reach - 1.5 && far[$0] < reach }
        return rim.lazy.filter({ glow[$0] }).count * 100 < max(rim.count, 1) * 30 ? glow : nil
    }
    /// In front of leaves, clouds or a pattern: how the colour of the flaw fades outwards, in every direction on its own. What most of them agree on is the glow;
    /// a branch or a cloud only disturbs some.
    private func glowAllRound(_ v: [SIMD3<Float>], _ on: [Bool], _ ok: [Bool], _ far: [Float], _ S: Float, _ W: Int, _ H: Int, least: Float, most: Float) -> [Bool]? {
        let outer = Int(S * 0.62) + 2, from = Float(outer) * 0.70, parts = 20
        var c = SIMD2<Float>.zero, n: Float = 0, inn = SIMD3<Float>.zero, ni: Float = 0, away = inn, na: Float = 0
        for i in 0..<(W * H) { if on[i] { c += SIMD2(Float(i % W), Float(i / W)); n += 1; if ok[i] { inn += v[i]; ni += 1 } } else if ok[i], far[i] >= from, far[i] <= Float(outer) { away += v[i]; na += 1 } }
        guard ni > 8, na > 20 else { return nil }
        c /= n
        let d = inn / ni - away / na, strong = simd_length(d)
        guard strong > 0.02 else { return nil }
        let way = d / strong
        var sum = [SIMD2<Float>](repeating: .zero, count: parts * (outer + 1)), base = [SIMD2<Float>](repeating: .zero, count: parts)
        for i in 0..<(W * H) where ok[i] && !on[i] && far[i] <= Float(outer) {
            let a = atan2(Float(i / W) - c.y, Float(i % W) - c.x), s = min(Int((a / (2 * .pi) + 0.5) * Float(parts)), parts - 1), q = simd_dot(v[i], way)
            sum[s * (outer + 1) + Int(far[i])] += SIMD2(q, 1)
            if far[i] >= from { base[s] += SIMD2(q, 1) }
        }
        /// How much of the flaw's colour is left at this distance, in the middle of all directions.
        func left(_ at: Int) -> Float? {
            var e: [Float] = []
            for s in 0..<parts { let q = sum[s * (outer + 1) + at]; if q.y >= 1, base[s].y >= 2 { e.append((q.x / q.y - base[s].x / base[s].y) / strong) } }
            guard e.count >= 6 else { return nil }
            e.sort()
            // In the darker half of the directions there must be something of it too.
            return (e[e.count / 2] + e[e.count * 3 / 10]) / 2
        }
        guard let first = left(1), first > least else { return nil }
        for r in 2..<Int(from) { if Float(r) > S * most { return nil }; guard let a = left(r), let b = left(min(r + 1, outer)) else { return nil }; if a < 0.025, b < 0.03 { return (0..<(W * H)).map { on[$0] || ok[$0] && far[$0] <= Float(r) } } }
        return nil
    }
    static func solve(_ A: [[Double]], _ B: [SIMD3<Double>]) -> [SIMD3<Double>]? {
        var a = A, b = B
        let n = b.count
        for i in 0..<n {
            let p = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            guard abs(a[p][i]) > 1e-12 else { return nil }
            a.swapAt(i, p); b.swapAt(i, p)
            for r in (i + 1)..<max(n, i + 1) { let f = a[r][i] / a[i][i]; if f != 0 { for c in i..<n { a[r][c] -= f * a[i][c] }; b[r] -= b[i] * f } }
        }
        for i in stride(from: n - 1, through: 0, by: -1) { for c in (i + 1)..<max(n, i + 1) { b[i] -= b[c] * a[i][c] }; b[i] /= a[i][i] }
        return b
    }

    // MARK: Repairing small places

    /// A piece from close by that can take the place of a hole: where it lies, and how well what is around both goes together. 1 is as good as chance allows.
    struct Piece { let dx: Int, dy: Int, misfit: Float }
    /// Looks for the piece in which everything around the hole goes on: a fold, the rim of a pair of glasses, the light on a cheek.
    func piece(for hole: [Bool]) -> Piece? {
        guard let inner = box(hole, 0) else { return nil }
        let size = max(inner.x.count, inner.y.count), band = min(max(Int(Float(size) * 0.28), 4), 14), b = box(hole, band)!
        let (W, H, far) = away(from: hole, b)
        // Pixels around the hole that can be compared, nearer ones count more.
        var ring: [(Int, Int, Float)] = [], core: [(Int, Int)] = []
        for y in 0..<H { for x in 0..<W { let i = y * W + x, u = x + b.x.lowerBound, v = y + b.y.lowerBound; if hole[v * w + u] { core.append((u, v)) } else if far[i] <= Float(band), !barred[v * w + u] { ring.append((u, v, 1 / (0.6 + far[i] / Float(band) * 1.8))) } } }
        guard ring.count > 24, core.count > 0 else { return nil }
        func thin<T>(_ v: [T], _ n: Int) -> [T] { v.count <= n ? v : stride(from: 0, to: v.count, by: max(v.count / n, 1)).map { v[$0] } }
        let R = thin(ring, 260), C = thin(core, 60), total = R.reduce(0) { $0 + $1.2 }
        let small = soft(o, 1, (0..<w, 0..<h)), low = max(size / 5, 3), broad = soft(o, low, (0..<w, 0..<h)) { !hole[$0] }
        func fine(_ k: Int) -> SIMD3<Float> { SIMD3(small[k].x, small[k].y, small[k].z) / small[k].w }
        func own(_ k: Int) -> Float { simd_length_squared(fine(k) - SIMD3(broad[k].x, broad[k].y, broad[k].z) / max(broad[k].w, 1e-6)) }
        let mine = R.map { fine($0.1 * w + $0.0) }
        var mean = SIMD3<Float>.zero; for (n, r) in R.enumerated() { mean += mine[n] * r.2 }; mean /= total
        // How strongly colours vary here without any edges. No piece can fit better than that.
        let vary = R.map { own($0.1 * w + $0.0) }.sorted(), chance = vary[vary.count / 2] * 2 + 2e-5
        // Tables that answer for any rectangle at once: which pixels can't be used, and where something small stands out, like a mole or a tower far away.
        var taken = [Int32](repeating: 0, count: (w + 1) * (h + 1)), odd = taken
        let stands = max(chance * 5, 1.5e-4)
        for y in 0..<h { var t: Int32 = 0, q: Int32 = 0; for x in 0..<w { let k = y * w + x, bad = hole[k] || barred[k]; t += bad ? 1 : 0; q += !bad && own(k) > stands ? 1 : 0; let i = (y + 1) * (w + 1) + x + 1; taken[i] = taken[i - w - 1] + t; odd[i] = odd[i - w - 1] + q } }
        func count(_ t: [Int32], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int { let s = w + 1; return Int(t[y1 * s + x1] - t[y0 * s + x1] - t[y1 * s + x0] + t[y0 * s + x0]) }
        let few = ring.count / 12, room = Float(max(inner.x.count * inner.y.count, 1)), usual = Float(ring.lazy.filter { own($0.1 * w + $0.0) > stands }.count) / Float(ring.count) * 1.4 + 0.004
        func free(_ dx: Int, _ dy: Int) -> Bool {
            let x0 = b.x.lowerBound + dx, x1 = b.x.upperBound + dx, y0 = b.y.lowerBound + dy, y1 = b.y.upperBound + dy
            guard x0 >= 0, y0 >= 0, x1 <= w, y1 <= h else { return false }
            if count(taken, x0, y0, x1, y1) == 0 { return true }
            // A little of the border may be missing, but nothing of the piece itself.
            for (x, y) in core { let k = (y + dy) * w + x + dx; if hole[k] || barred[k] { return false } }
            var bad = 0
            for (x, y, _) in ring { let k = (y + dy) * w + x + dx; if hole[k] || barred[k] { bad += 1 } }
            return bad < few
        }
        func cost(_ dx: Int, _ dy: Int, _ best: Float) -> Float {
            var m = SIMD3<Float>.zero
            for r in R { m += fine((r.1 + dy) * w + r.0 + dx) * r.2 }
            m /= total
            let d = mean - m
            // Another brightness can be made to fit, up to a point; another colour less so.
            var sum = simd_length_squared(d * SIMD3(0.35, 0.8, 0.8)) * total
            for (n, r) in R.enumerated() { sum += simd_length_squared(mine[n] - fine((r.1 + dy) * w + r.0 + dx) - d) * r.2; if sum > best * total { return .infinity } }
            // The piece mustn't have a flaw of its own.
            var flaw: Float = 0
            for (x, y) in C { flaw += max(simd_length_squared(fine((y + dy) * w + x + dx) - m) - chance * 2, 0) }
            let more = max(Float(count(odd, inner.x.lowerBound + dx, inner.y.lowerBound + dy, inner.x.upperBound + dx, inner.y.upperBound + dy)) / room - usual, 0)
            return sum / total + flaw / Float(C.count) * 0.3 + more * chance * 60 + Float(dx * dx + dy * dy).squareRoot() / Float(size) * chance * 0.03
        }
        var found: [(Float, Int, Int)] = []
        let start = Float(size) * 0.75 + 2, end = min(Float(size) * 8 + 40, Float(max(w, h)))
        var d = start, turn: Float = 0
        while d < end {
            let n = min(max(Int(2 * .pi * d / max(Float(size) * 0.20, 2)), 18), 90)
            for i in 0..<n { let a = turn + Float(i) / Float(n) * 2 * .pi, dx = Int((cos(a) * d).rounded()), dy = Int((sin(a) * d).rounded()); if free(dx, dy) { let q = cost(dx, dy, found.count < 8 ? .infinity : found[7].0 * 1.8); if q < .infinity { found.append((q, dx, dy)) } } }
            found.sort { $0.0 < $1.0 }; if found.count > 30 { found.removeLast(found.count - 30) }
            turn += 0.37; d *= 1.14
        }
        guard var best = found.first else { return nil }
        for f in found.prefix(8) {
            var here = f, step = max(size / 10, 2)
            while step >= 1 { var moved = false
                for (x, y) in [(step, 0), (-step, 0), (0, step), (0, -step), (step, step), (-step, -step), (step, -step), (-step, step)] where free(here.1 + x, here.2 + y) { let q = cost(here.1 + x, here.2 + y, here.0); if q < here.0 { here = (q, here.1 + x, here.2 + y); moved = true } }
                if !moved { step /= 2 }
            }
            if here.0 < best.0 { best = here }
        }
        return Piece(dx: best.1, dy: best.2, misfit: best.0 / (chance + 1.5e-5))
    }
    /// How many steps each pixel of a rectangle is away from the hole.
    private func away(from hole: [Bool], _ b: (x: Range<Int>, y: Range<Int>)) -> (Int, Int, [Float]) {
        let W = b.x.count, H = b.y.count
        var far = [Float](repeating: 1e6, count: W * H)
        for y in 0..<H { for x in 0..<W { let i = y * W + x; if hole[(y + b.y.lowerBound) * w + x + b.x.lowerBound] { far[i] = 0 } else { if x > 0 { far[i] = min(far[i], far[i - 1] + 1) }; if y > 0 { far[i] = min(far[i], far[i - W] + 1) } } } }
        for y in stride(from: H - 1, through: 0, by: -1) { for x in stride(from: W - 1, through: 0, by: -1) { let i = y * W + x; if x < W - 1 { far[i] = min(far[i], far[i + 1] + 1) }; if y < H - 1 { far[i] = min(far[i], far[i + W] + 1) } } }
        return (W, H, far)
    }
    /// The picture with a piece laid into the hole, fitted in tone: the difference along the border is spread over it like a skin. Pores and grain stay as they are, because they are copied in one piece.
    func with(_ p: Piece, in hole: [Bool]) -> [SIMD3<Float>] {
        guard let inner = box(hole, 0) else { return c }
        let b = box(hole, 7)!, (W, H, far) = away(from: hole, b), reach = min(max(max(inner.x.count, inner.y.count) / 8, 2), 5)
        var inside = [Bool](repeating: false, count: W * H), fixed = inside, v = [SIMD3<Float>](repeating: .zero, count: W * H), out = c
        func at(_ x: Int, _ y: Int) -> Int { (y + b.y.lowerBound) * w + x + b.x.lowerBound }
        func usable(_ x: Int, _ y: Int) -> Bool { let u = x + b.x.lowerBound + p.dx, t = y + b.y.lowerBound + p.dy, k = at(x, y); guard u >= 0, t >= 0, u < w, t < h, !hole[k], !barred[k] else { return false }; return !hole[t * w + u] && !barred[t * w + u] }
        for i in 0..<(W * H) where far[i] <= 1.01 { inside[i] = true; fixed[i] = far[i] > 0 }
        for y in 0..<H { for x in 0..<W where fixed[y * W + x] {
            var sum = SIMD3<Float>.zero, n: Float = 0
            for j in max(y - reach, 0)...min(y + reach, H - 1) { for i in max(x - reach, 0)...min(x + reach, W - 1) where usable(i, j) {
                let k = at(i, j), e = exp(-Float((i - x) * (i - x) + (j - y) * (j - y)) / Float(reach * reach) * 1.4)
                sum += (c[k] - c[k + p.dy * w + p.dx]) * e; n += e
            } }
            if n > 0.1 { v[y * W + x] = sum / n } else { fixed[y * W + x] = false; inside[y * W + x] = false }
        } }
        guard fixed.contains(true) else { return c }
        Remover.stretch(&v, inside, fixed, W, H)
        for y in 0..<H { for x in 0..<W where hole[at(x, y)] { let k = at(x, y); out[k] = simd_clamp(c[k + p.dy * w + p.dx] + v[y * W + x], .zero, .one) } }
        return out
    }
    /// The part of a dab that is the flaw, found by comparing it with what the place would look like without one. Nil if that can't be told.
    func flaw(comparing spot: [Bool], radius R: Float) -> [Bool]? {
        guard let p = piece(for: spot), p.misfit < 5, let b = box(spot, 4) else { return nil }
        let e = with(p, in: spot), W = b.x.count, H = b.y.count, r = max(Int((R * 0.08).rounded()), 1)
        let expected = Healer(w, h, e, barred: barred), a = soft(o, r, b), q = expected.soft(expected.o, r, b)
        func value(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) / max(v.w, 1e-6) }
        func at(_ i: Int) -> Int { (i / W + b.y.lowerBound) * w + i % W + b.x.lowerBound }
        let off = (0..<(W * H)).map { spot[at($0)] ? simd_distance(value(a[$0]), value(q[$0])) : 0 }, top = off.max() ?? 0
        // Pores never fit exactly. A flaw is stronger than that, and stronger than most of what was painted.
        let sorted = off.enumerated().filter { spot[at($0.offset)] }.map(\.element).sorted(), usual = sorted[sorted.count / 4]
        let limit = max(0.022, usual * 2.2, top * 0.22)
        guard top > 0.035, top > usual * 3 else { return nil }
        let left = (0..<(W * H)).filter { off[$0] > limit }
        guard left.count > 5 else { return nil }
        return grown(left, W, H, at)
    }
}
