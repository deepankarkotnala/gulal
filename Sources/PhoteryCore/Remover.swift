import Foundation
import CoreGraphics
import Metal
import simd

/// Fills a hole in a picture with what lies around it.
///
/// For every small piece of the hole it looks for the most similar piece elsewhere (PatchMatch), from a rough, small copy
/// up to the full size, and blends the pieces that overlap. Because real pixels are copied, sharpness and grain stay as they are.
enum Remover {
    /// A place to copy from, and the difference in tone that makes it fit.
    /// 16 bytes, because a large hole needs millions of them.
    private struct Match {
        var x: UInt16 = 0, y: UInt16 = 0, cost: Float = .infinity
        private var tone = SIMD4<Float16>.zero
        var bias: SIMD3<Float> { get { SIMD3(Float(tone.x), Float(tone.y), Float(tone.z)) } set { tone = SIMD4(Float16(newValue.x), Float16(newValue.y), Float16(newValue.z), 0) } }
        init() {}
        init(_ x: Int, _ y: Int, _ cost: Float, _ bias: SIMD3<Float>) { self.x = UInt16(x); self.y = UInt16(y); self.cost = cost; self.bias = bias }
    }
    /// Shares rows (or columns) out to all processor cores.
    static func shared(_ n: Int, _ body: (Range<Int>) -> Void) {
        let parts = min(max(n / 24, 1), 24), step = (n + parts - 1) / parts
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            DispatchQueue.concurrentPerform(iterations: parts) { let a = $0 * step, b = min(a + step, n); if a < b { body(a..<b) } }
        }
    }

    final class Picture {
        let w: Int, h: Int
        var c: [SIMD3<Float>]
        /// To be filled; and not to be copied from.
        var hole: [Bool], barred: [Bool]
        /// Whoever stands beside the gap: neither filled nor looked at, or their hair would be continued into the background.
        let aside: [Bool], anyAside: Bool
        /// The smallest rectangle around the hole, one pixel larger. Everything that only concerns the hole stays inside it.
        private(set) lazy var part: (x: Range<Int>, y: Range<Int>) = {
            var x0 = w, x1 = -1, y0 = h, y1 = -1
            hole.withUnsafeBufferPointer { hole in for y in 0..<h { for x in 0..<w where hole[y * w + x] { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = y } } }
            return x1 < 0 ? (0..<0, 0..<0) : (max(x0 - 1, 0)..<min(x1 + 2, w), max(y0 - 1, 0)..<min(y1 + 2, h))
        }()
        /// How far the guess for a pixel can be trusted: 1 outside the hole, less and less towards its middle. So the hole
        /// is built from its border inwards, and lines that run into it are continued.
        private(set) lazy var trust: [Float] = {
            var out = [Float](repeating: 1.3, count: w * h)
            let (px, py) = part, W = px.count, H = py.count
            guard W > 0 else { return out }
            var d = [Float](repeating: 0, count: W * H)
            for y in 0..<H { for x in 0..<W where hole[(y + py.lowerBound) * w + x + px.lowerBound] { d[y * W + x] = 1e6 } }
            for y in 0..<H { for x in 0..<W { let k = y * W + x; if x > 0 { d[k] = min(d[k], d[k - 1] + 1) }; if y > 0 { d[k] = min(d[k], d[k - W] + 1) } } }
            for y in stride(from: H - 1, through: 0, by: -1) { for x in stride(from: W - 1, through: 0, by: -1) { let k = y * W + x; if x < W - 1 { d[k] = min(d[k], d[k + 1] + 1) }; if y < H - 1 { d[k] = min(d[k], d[k + W] + 1) } } }
            let table = (0...20).map { max(pow(Float(1.12), -Float($0)), 0.15) }
            for y in 0..<H { for x in 0..<W where d[y * W + x] > 0 { out[(y + py.lowerBound) * w + x + px.lowerBound] = table[min(Int(d[y * W + x]), 20)] } }
            if anyAside { for k in out.indices where aside[k] { out[k] = 0 } }
            return out
        }()
        private lazy var count: [Int32] = {
            var t = [Int32](repeating: 0, count: (w + 1) * (h + 1))
            for y in 0..<h { var row: Int32 = 0; for x in 0..<w { row += hole[y * w + x] ? 1 : 0; t[(y + 1) * (w + 1) + x + 1] = t[y * (w + 1) + x + 1] + row } }
            return t
        }()
        /// Every pixel of the hole.
        private(set) lazy var list: [Int] = part.y.flatMap { y in part.x.lazy.map { y * self.w + $0 }.filter { self.hole[$0] } }
        /// Whether there is any of the hole in this rectangle, corners included.
        func holes(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool { let s = w + 1; return count[(y1 + 1) * s + x1 + 1] - count[y0 * s + x1 + 1] - count[(y1 + 1) * s + x0] + count[y0 * s + x0] > 0 }
        /// How many pixels up to here can't be copied from: tells for any rectangle at once whether it is free.
        private(set) lazy var taken: [Int32] = {
            var t = [Int32](repeating: 0, count: (w + 1) * (h + 1))
            t.withUnsafeMutableBufferPointer { t in hole.withUnsafeBufferPointer { hole in barred.withUnsafeBufferPointer { barred in
                for y in 0..<h { var row: Int32 = 0; for x in 0..<w { row += hole[y * w + x] || barred[y * w + x] ? 1 : 0; t[(y + 1) * (w + 1) + x + 1] = t[y * (w + 1) + x + 1] + row } }
            } } }
            return t
        }()
        /// How busy the surroundings of each pixel are. Keeps leaves from being filled with smooth wall and the other way round.
        /// Inside the hole it is taken over from the places that were copied: measured on the half-finished result, everything would slowly turn smooth.
        /// It is measured at full size and handed down: leaves that melt into one tone in a small copy still count as busy there.
        private(set) var busy: [Float]
        init(_ w: Int, _ h: Int, _ c: [SIMD3<Float>], hole: [Bool], barred: [Bool], aside: [Bool]? = nil, busy: [Float]? = nil) {
            self.w = w; self.h = h; self.c = c; self.hole = hole; self.barred = barred
            self.aside = aside ?? []; anyAside = aside?.contains(true) ?? false
            self.busy = busy ?? Self.measure(w, h, c, anyAside ? zip(hole, aside!).map { $0 || $1 } : hole)
        }
        private static func measure(_ w: Int, _ h: Int, _ c: [SIMD3<Float>], _ hole: [Bool]) -> [Float] {
            var g = [Float](repeating: 0, count: w * h), n = g
            guard w > 2, h > 2 else { return g }
            c.withUnsafeBufferPointer { c in hole.withUnsafeBufferPointer { hole in g.withUnsafeMutableBufferPointer { g in n.withUnsafeMutableBufferPointer { n in
                Remover.shared(h) { rows in for y in rows where y > 0 && y < h - 1 { for x in 1..<(w - 1) {
                    let k = y * w + x
                    if !hole[k], !hole[k + 1], !hole[k - 1], !hole[k + w], !hole[k - w] { g[k] = (simd_length(c[k + 1] - c[k - 1]) + simd_length(c[k + w] - c[k - w])) * 0.5; n[k] = 1 }
                } } }
            } } } }
            /// The sum over 9 × 9 pixels.
            func box(_ v: inout [Float]) {
                var o = [Float](repeating: 0, count: w * h)
                v.withUnsafeMutableBufferPointer { v in o.withUnsafeMutableBufferPointer { o in
                    Remover.shared(h) { rows in for y in rows {
                        let l = y * w
                        var sum: Float = 0
                        for x in 0..<min(4, w) { sum += v[l + x] }
                        for x in 0..<w { if x + 4 < w { sum += v[l + x + 4] }; if x >= 5 { sum -= v[l + x - 5] }; o[l + x] = sum }
                    } }
                    Remover.shared(w) { columns in
                        var sum = [Float](repeating: 0, count: columns.count)
                        for y in 0..<min(4, h) { for (i, x) in columns.enumerated() { sum[i] += o[y * w + x] } }
                        for y in 0..<h {
                            if y + 4 < h { for (i, x) in columns.enumerated() { sum[i] += o[(y + 4) * w + x] } }
                            if y >= 5 { for (i, x) in columns.enumerated() { sum[i] -= o[(y - 5) * w + x] } }
                            for (i, x) in columns.enumerated() { v[y * w + x] = sum[i] }
                        }
                    }
                } }
            }
            box(&g); box(&n)
            g.withUnsafeMutableBufferPointer { g in n.withUnsafeBufferPointer { n in Remover.shared(h) { rows in for k in (rows.lowerBound * w)..<(rows.upperBound * w) { g[k] = n[k] > 0.5 ? max(g[k], 0) / n[k] : 0 } } } }
            return g
        }
        /// Takes over what a new round of copying gave.
        func set(_ holes: [Int], _ v: [SIMD4<Float>]) { for (n, k) in holes.enumerated() { c[k] = SIMD3(v[n].x, v[n].y, v[n].z); busy[k] = v[n].w } }

        func halved() -> Picture {
            let W = (w + 1) / 2, H = (h + 1) / 2
            var c2 = [SIMD3<Float>](repeating: .zero, count: W * H), o = [Bool](repeating: false, count: W * H), b = o, t = [Float](repeating: 0, count: W * H)
            let w = w, h = h
            if anyAside {
                var a = o
                for y in 0..<H { for x in 0..<W {
                    var sum = SIMD3<Float>.zero, rough: Float = 0, n: Float = 0, holes = 0, bars = false
                    for j in 0..<2 { for i in 0..<2 {
                        let k = min(y * 2 + j, h - 1) * w + min(x * 2 + i, w - 1)
                        if hole[k] { holes += 1 } else if !aside[k] { sum += c[k]; rough += busy[k]; n += 1 }
                        if barred[k] { bars = true }
                    } }
                    let k = y * W + x
                    if n > 0 { c2[k] = sum / n; t[k] = rough / n }
                    o[k] = holes > 1 || holes > 0 && n == 0; b[k] = bars || holes > 0; a[k] = !o[k] && n < 2
                } }
                return Picture(W, H, c2, hole: o, barred: b, aside: a, busy: t)
            }
            c.withUnsafeBufferPointer { c in busy.withUnsafeBufferPointer { busy in hole.withUnsafeBufferPointer { hole in barred.withUnsafeBufferPointer { barred in
                c2.withUnsafeMutableBufferPointer { c2 in o.withUnsafeMutableBufferPointer { o in b.withUnsafeMutableBufferPointer { b in t.withUnsafeMutableBufferPointer { t in
                    Remover.shared(H) { rows in for y in rows { for x in 0..<W {
                        var sum = SIMD3<Float>.zero, rough: Float = 0, n: Float = 0, any = false, holes = 0, bars = false
                        for j in 0..<2 { for i in 0..<2 {
                            let k = min(y * 2 + j, h - 1) * w + min(x * 2 + i, w - 1)
                            if hole[k] { holes += 1 } else { sum += c[k]; rough += busy[k]; n += 1; any = true }
                            if barred[k] { bars = true }
                        } }
                        let k = y * W + x
                        c2[k] = any ? sum / n : .zero; t[k] = any ? rough / n : 0; o[k] = holes > 1; b[k] = bars || holes > 0
                    } } }
                } } } }
            } } } }
            return Picture(W, H, c2, hole: o, barred: b, busy: t)
        }
    }

    private static let half = 3              // pieces of 7 × 7 pixels

    /// Fills the hole in place. Colours are display values.
    static func fill(_ full: Picture, seed: UInt64 = 7) {
        guard full.hole.contains(true), full.hole.contains(false) else { return }
        var levels = [full]
        while let last = levels.last, min(last.w, last.h) > 44, levels.count < 9 {
            let next = last.halved()
            // The smallest copy has to keep something to copy from, and the hole should still be visible.
            guard next.hole.lazy.filter({ $0 }).count > 12 else { break }
            levels.append(next)
        }
        var matches: [Match] = [], before: Picture?, flow: [(x: SIMD3<Float>, y: SIMD3<Float>)] = []
        for (n, p) in levels.reversed().enumerated() {
            if let b = before { start(p, from: b, &matches) } else { peel(p); matches = [Match](repeating: Match(), count: p.w * p.h) }
            let area = targets(p), size = area.count
            guard size > 0 else { before = p; continue }
            // A larger copy begins with real pixels from the places found so far, not with an enlarged picture.
            if before != nil { _ = blend(p, area, matches) }
            // Many rounds while the picture is small and cheap, few at the end.
            let rounds = n == 0 ? 24 : size < 6_000 ? 12 : size < 40_000 ? 6 : size < 200_000 ? 3 : size < 1_500_000 ? 2 : 1
            for r in 0..<rounds {
                search(p, area, &matches, passes: size < 60_000 ? 4 : 2, seed: seed &+ UInt64(n * 100 + r), local: before != nil && size > 200_000)
                let f = blend(p, area, matches, last: p === full && r == rounds - 1)
                if !f.isEmpty { flow = f }
            }
            before = p
        }
        settle(full, flow)
    }

    /// Every piece brings along how its colours change from one pixel to the next. Where two pieces meet, or a piece meets the photo, the tone is shifted so that
    /// these changes hold everywhere, and nothing is left of a seam. Only large steps are real edges, and stay.
    private static func settle(_ p: Picture, _ flow: [(x: SIMD3<Float>, y: SIMD3<Float>)]) {
        let w = p.w, (px, py) = p.part, W = px.count, H = py.count
        guard W > 0, flow.count == p.list.count else { return }
        // 0: the photo, which is fixed. 1: the hole. 2: whoever stands beside it, or nothing.
        var kind = [UInt8](repeating: 0, count: W * H), gx = [SIMD3<Float>](repeating: .zero, count: W * H), gy = gx, pull = gx
        if p.anyAside { for i in 0..<(W * H) where p.aside[(i / W + py.lowerBound) * w + i % W + px.lowerBound] { kind[i] = 2 } }
        for (n, k) in p.list.enumerated() { let i = (k / w - py.lowerBound) * W + k % w - px.lowerBound; kind[i] = 1; gx[i] = flow[n].x; gy[i] = flow[n].y }
        p.c.withUnsafeBufferPointer { c in
            func at(_ i: Int) -> SIMD3<Float> { c[(i / W + py.lowerBound) * w + i % W + px.lowerBound] }
            func pair(_ i: Int, _ k: Int, _ g: [SIMD3<Float>]) {
                guard kind[i] == 1 || kind[k] == 1, kind[i] != 2, kind[k] != 2 else { return }
                let e = (kind[i] == 1 ? g[i] : g[k]) - (at(k) - at(i)), q = simd_length_squared(e) / (0.13 * 0.13), f = e / (1 + q * q)
                pull[i] -= f; pull[k] += f
            }
            for y in 0..<H { for x in 0..<W { let i = y * W + x; if x < W - 1 { pair(i, i + 1, gx) }; if y < H - 1 { pair(i, i + W, gy) } } }
        }
        let v = relaxed(kind, pull, W, H, rounds: p.list.count > 200_000 ? 3 : 5)
        for k in p.list { let i = (k / w - py.lowerBound) * W + k % w - px.lowerBound; p.c[k] = simd_clamp(p.c[k] + v[i], .zero, .one) }
    }
    /// Solves for a smooth shift that gives way to the pull at every pixel, first roughly on smaller copies, then more and more exactly.
    private static func relaxed(_ kind: [UInt8], _ b: [SIMD3<Float>], _ w: Int, _ h: Int, rounds: Int) -> [SIMD3<Float>] {
        // One empty pixel all around, so that no neighbour has to be checked for being there.
        let ww = w + 2, n = ww * (h + 2)
        var v = [SIMD3<Float>](repeating: .zero, count: n), pull = v, list: [Int32] = [], part: [Float] = [], ties: [Float] = []
        func at(_ x: Int, _ y: Int) -> UInt8 { x < 0 || y < 0 || x >= w || y >= h ? 2 : kind[y * w + x] }
        for y in 0..<h { for x in 0..<w where kind[y * w + x] == 1 {
            let t: Float = (at(x - 1, y) != 2 ? 1 : 0) + (at(x + 1, y) != 2 ? 1 : 0) + (at(x, y - 1) != 2 ? 1 : 0) + (at(x, y + 1) != 2 ? 1 : 0)
            guard t > 0 else { continue }
            let i = (y + 1) * ww + x + 1
            list.append(Int32(i)); ties.append(t); part.append(1 / t); pull[i] = b[y * w + x]
        } }
        func result() -> [SIMD3<Float>] { var out = [SIMD3<Float>](repeating: .zero, count: w * h); for i in list { let i = Int(i); out[(i / ww - 1) * w + i % ww - 1] = v[i] }; return out }
        guard !list.isEmpty else { return result() }
        func smooth(_ times: Int) {
            // Pixels that aren't part of the hole stay zero, so they can simply be added.
            v.withUnsafeMutableBufferPointer { v in pull.withUnsafeBufferPointer { p in list.withUnsafeBufferPointer { list in part.withUnsafeBufferPointer { part in
                for t in 0..<times {
                    if t % 2 == 0 { for k in 0..<list.count { let i = Int(list[k]); v[i] = (p[i] + v[i - 1] + v[i + 1] + v[i - ww] + v[i + ww]) * part[k] } }
                    else { for k in stride(from: list.count - 1, through: 0, by: -1) { let i = Int(list[k]); v[i] = (p[i] + v[i - 1] + v[i + 1] + v[i - ww] + v[i + ww]) * part[k] } }
                }
            } } } }
        }
        guard min(w, h) > 5, list.count > 24 else { smooth(40); return result() }
        let W = (w + 1) / 2, H = (h + 1) / 2
        var small = [UInt8](repeating: 0, count: W * H)
        for y in 0..<H { for x in 0..<W {
            var fixed = false, any = false
            for j in 0..<2 { for i in 0..<2 where y * 2 + j < h && x * 2 + i < w { let k = kind[(y * 2 + j) * w + x * 2 + i]; if k == 0 { fixed = true } else if k == 1 { any = true } } }
            small[y * W + x] = fixed ? 0 : any ? 1 : 2
        } }
        for _ in 0..<rounds {
            smooth(2)
            var rest = [SIMD3<Float>](repeating: .zero, count: W * H)
            for k in list.indices { let i = Int(list[k]), x = i % ww - 1, y = i / ww - 1, q = y / 2 * W + x / 2; if small[q] == 1 { rest[q] += pull[i] + v[i - 1] + v[i + 1] + v[i - ww] + v[i + ww] - v[i] * ties[k] } }
            let u = relaxed(small, rest, W, H, rounds: W * H > 40_000 ? 1 : 2)
            v.withUnsafeMutableBufferPointer { v in u.withUnsafeBufferPointer { u in
                for i in list {
                    // Between the four nearest pixels of the smaller copy.
                    let i = Int(i), x = i % ww - 1, y = i / ww - 1, x0 = x / 2, y0 = y / 2, x1 = x % 2 == 0 ? max(x0 - 1, 0) : min(x0 + 1, W - 1), y1 = y % 2 == 0 ? max(y0 - 1, 0) : min(y0 + 1, H - 1)
                    v[i] += (u[y0 * W + x0] * 3 + u[y0 * W + x1]) * 0.1875 + (u[y1 * W + x0] * 3 + u[y1 * W + x1]) * 0.0625
                }
            } }
            smooth(2)
        }
        return result()
    }
    /// Stretches the values at the border over the whole area like a skin, first on small copies.
    static func stretch(_ v: inout [SIMD3<Float>], _ inside: [Bool], _ fixed: [Bool], _ w: Int, _ h: Int) {
        let free = inside.indices.filter { inside[$0] && !fixed[$0] }
        guard !free.isEmpty else { return }
        if min(w, h) > 6 {
            let W = (w + 1) / 2, H = (h + 1) / 2
            var small = [SIMD3<Float>](repeating: .zero, count: W * H), inn = [Bool](repeating: false, count: W * H), fix = inn
            for y in 0..<H { for x in 0..<W {
                var sum = SIMD3<Float>.zero, n: Float = 0
                for j in 0..<2 { for i in 0..<2 where y * 2 + j < h && x * 2 + i < w { let k = (y * 2 + j) * w + x * 2 + i; if inside[k] { inn[y * W + x] = true }; if fixed[k] { sum += v[k]; n += 1 } } }
                if n > 0 { fix[y * W + x] = true; small[y * W + x] = sum / n }
            } }
            stretch(&small, inn, fix, W, H)
            for k in free { v[k] = small[k / w / 2 * W + k % w / 2] }
        }
        v.withUnsafeMutableBufferPointer { v in inside.withUnsafeBufferPointer { inside in
            // The small copies have done most of the work already.
            for _ in 0..<(min(w, h) <= 6 ? 60 : free.count > 300_000 ? 3 : 10) { for k in free {
                let x = k % w, y = k / w
                var sum = SIMD3<Float>.zero, n: Float = 0
                if x > 0, inside[k - 1] { sum += v[k - 1]; n += 1 }
                if x < w - 1, inside[k + 1] { sum += v[k + 1]; n += 1 }
                if y > 0, inside[k - w] { sum += v[k - w]; n += 1 }
                if y < h - 1, inside[k + w] { sum += v[k + w]; n += 1 }
                if n > 0 { v[k] = sum / n }
            } }
        } }
    }

    /// Every piece that touches the hole, row by row.
    private static func targets(_ p: Picture) -> [Int32] {
        let w = p.w, (px, py) = p.part
        guard !px.isEmpty else { return [] }
        let x0 = max(px.lowerBound - half, half), x1 = min(px.upperBound + half, w - half), y0 = max(py.lowerBound - half, half), y1 = min(py.upperBound + half, p.h - half)
        guard x0 < x1, y0 < y1 else { return [] }
        // A piece touches the hole if there is any of it in the square around its centre.
        var out: [Int32] = []
        for y in y0..<y1 { for x in x0..<x1 { if p.holes(x - half, y - half, x + half, y + half) { out.append(Int32(y * w + x)) } } }
        return out
    }

    /// The first guess, on the smallest copy: layer by layer from the border inwards, every pixel is taken from the place
    /// that looks most like what is already there. A soft guess would only lead to a soft result.
    private static func peel(_ p: Picture) {
        let w = p.w, h = p.h
        var known = p.anyAside ? zip(p.hole, p.aside).map { !$0 && !$1 } : p.hole.map { !$0 }, left = p.hole.lazy.filter { $0 }.count
        let sources = (0..<(w * h)).filter { k in
            let x = k % w, y = k / w
            guard x >= half, y >= half, x < w - half, y < h - half else { return false }
            for j in -half...half { for i in -half...half where p.hole[k + j * w + i] || p.barred[k + j * w + i] { return false } }
            return true
        }
        guard !sources.isEmpty else { return }
        while left > 0 {
            let edge = (0..<(w * h)).filter { k in
                guard !known[k] else { return false }
                let x = k % w, y = k / w
                return x > 0 && known[k - 1] || x < w - 1 && known[k + 1] || y > 0 && known[k - w] || y < h - 1 && known[k + w]
            }
            if edge.isEmpty {
                // Nothing but people around it: then they have to do.
                guard p.anyAside, zip(known, p.aside).contains(where: { !$0 && $1 }) else { break }
                for k in known.indices where p.aside[k] { known[k] = true }
                continue
            }
            var new = [SIMD4<Float>](repeating: .zero, count: edge.count)
            p.c.withUnsafeBufferPointer { c in known.withUnsafeBufferPointer { known in new.withUnsafeMutableBufferPointer { new in p.busy.withUnsafeBufferPointer { busy in
                nonisolated(unsafe) let c = c, known = known, new = new, busy = busy
                DispatchQueue.concurrentPerform(iterations: edge.count) { n in
                    let k = edge[n], x = k % w, y = k / w
                    var near: [(Int, SIMD3<Float>, Float)] = []
                    for j in -half...half { for i in -half...half where x + i >= 0 && y + j >= 0 && x + i < w && y + j < h { let q = k + j * w + i; if known[q] { near.append((j * w + i, c[q], p.hole[q] ? 0.6 : 1)) } } }
                    var best = Float.infinity, from = sources[0]
                    for s in sources {
                        var sum: Float = 0
                        for (o, v, f) in near { sum += simd_length_squared(c[s + o] - v) * f; if sum >= best { break } }
                        if sum < best { best = sum; from = s }
                    }
                    new[n] = SIMD4(c[from], busy[from])
                }
            } } } }
            p.set(edge, new)
            for k in edge { known[k] = true }
            left -= edge.count
        }
    }
    /// Takes the result of the smaller copy as the starting point: the same places to copy from, twice as far away.
    private static func start(_ p: Picture, from b: Picture, _ m: inout [Match]) {
        var out = [Match](repeating: Match(), count: p.w * p.h)
        let (px, py) = p.part, x0 = max(px.lowerBound - half, 0), x1 = min(px.upperBound + half, p.w), w = p.w, h = p.h
        for y in max(py.lowerBound - half, 0)..<min(py.upperBound + half, p.h) { for x in x0..<x1 {
            let i = min(x / 2, b.w - 1), j = min(y / 2, b.h - 1), k = m[j * b.w + i], o = y * w + x
            if k.cost < .infinity { out[o] = Match(min(max(Int(k.x) * 2 + x % 2, half), w - 1 - half), min(max(Int(k.y) * 2 + y % 2, half), h - 1 - half), k.cost, k.bias) }
            if p.hole[o] { p.c[o] = b.c[j * b.w + i] }
        } }
        m = out
    }

    /// Finds a better match for every piece: from its neighbours, and by looking around at random.
    private static func search(_ p: Picture, _ area: [Int32], _ m: inout [Match], passes: Int, seed: UInt64, local: Bool) {
        let w = p.w, h = p.h
        // Where a whole piece may be copied from.
        let bad = p.taken
        func free(_ x: Int, _ y: Int) -> Bool {
            guard x >= half, y >= half, x < w - half, y < h - half else { return false }
            let a = (y - half) * (w + 1) + x - half, b = (y - half) * (w + 1) + x + half + 1, c = (y + half + 1) * (w + 1) + x - half, d = (y + half + 1) * (w + 1) + x + half + 1
            return bad[d] - bad[b] - bad[c] + bad[a] == 0
        }
        let strips = min(max(area.count / 600, 1), 32), step = (area.count + strips - 1) / strips
        let sure = p.trust, busy = p.busy, all = !p.anyAside
        p.c.withUnsafeBufferPointer { c in m.withUnsafeMutableBufferPointer { m in sure.withUnsafeBufferPointer { sure in busy.withUnsafeBufferPointer { busy in
            nonisolated(unsafe) let c = c, m = m, sure = sure, busy = busy
            func cost(_ x: Int, _ y: Int, _ u: Int, _ v: Int, _ limit: Float) -> (Float, SIMD3<Float>) {
                // The mean difference in tone is forgiven up to a point: a wall or a sky gets brighter from one side to the other.
                var bias = SIMD3<Float>.zero, share: Float = 1
                if all {
                    for j in stride(from: -half, through: half, by: 2) { for i in stride(from: -half, through: half, by: 2) { bias += c[(y + j) * w + x + i] - c[(v + j) * w + u + i] } }
                    bias /= 16
                } else {
                    var n: Float = 0
                    for j in -half...half { for i in -half...half where sure[(y + j) * w + x + i] > 0 { bias += c[(y + j) * w + x + i] - c[(v + j) * w + u + i]; n += 1 } }
                    guard n > 3 else { return (.infinity, bias) }
                    bias /= n; share = 49 / n
                }
                bias = simd_clamp(bias, SIMD3(repeating: -0.07), SIMD3(repeating: 0.07))
                let rough = busy[y * w + x] - busy[v * w + u]
                var sum: Float = simd_length_squared(bias) * 14 + rough * rough * 160
                for j in -half...half {
                    for i in -half...half {
                        let k = (y + j) * w + x + i
                        sum += simd_length_squared(c[k] - c[(v + j) * w + u + i] - bias) * sure[k] * share
                    }
                    if sum >= limit { return (.infinity, bias) }
                }
                return (sum, bias)
            }
            for pass in 0..<passes {
                DispatchQueue.concurrentPerform(iterations: strips) { s in
                    var r = seed &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(s * 7919 + pass * 104_729 + 1)
                    func random(_ n: Int) -> Int { r ^= r << 13; r ^= r >> 7; r ^= r << 17; return Int(r % UInt64(max(n, 1))) }
                    let from = s * step, to = min(from + step, area.count), forward = pass % 2 == 0
                    guard from < to else { return }
                    for n in 0..<(to - from) {
                        let k = Int(area[forward ? from + n : to - 1 - n]), x = k % w, y = k / w
                        var best = m[k]
                        if best.cost == .infinity || pass == 0 {
                            if best.cost == .infinity, !free(Int(best.x), Int(best.y)) { for _ in 0..<60 { let u = random(w), v = random(h); if free(u, v) { best.x = UInt16(u); best.y = UInt16(v); break } } }
                            if free(Int(best.x), Int(best.y)) { let q = cost(x, y, Int(best.x), Int(best.y), .infinity); best.cost = q.0; best.bias = q.1 } else { best.cost = .infinity }
                        }
                        func test(_ u: Int, _ v: Int) {
                            guard free(u, v), !(u == Int(best.x) && v == Int(best.y)) else { return }
                            let q = cost(x, y, u, v, best.cost)
                            if q.0 < best.cost { best = Match(u, v, q.0, q.1) }
                        }
                        let d = forward ? -1 : 1
                        if x + d >= 0, x + d < w { let q = m[k + d]; if q.cost < .infinity { test(Int(q.x) - d, Int(q.y)) } }
                        if y + d >= 0, y + d < h { let q = m[k + d * w]; if q.cost < .infinity { test(Int(q.x), Int(q.y) - d) } }
                        var reach = local ? 6 : max(w, h)
                        while reach >= 1 { test(Int(best.x) + random(reach * 2 + 1) - reach, Int(best.y) + random(reach * 2 + 1) - reach); reach /= local ? 3 : 2 }
                        m[k] = best
                    }
                }
            }
        } } } }
    }

    /// Puts the hole together from all pieces that cover a pixel. The best matches decide; an even average would only blur.
    /// The last time it also returns how the colours change from each pixel to the next one, as the pieces have it.
    private static func blend(_ p: Picture, _ area: [Int32], _ m: [Match], last: Bool = false) -> [(x: SIMD3<Float>, y: SIMD3<Float>)] {
        let w = p.w, sample = area.enumerated().lazy.filter { $0.offset % 7 == 0 }.map { m[Int($0.element)].cost }.filter { $0 < .infinity }.sorted()
        guard !sample.isEmpty else { return [] }
        let scale = max(sample[sample.count * 35 / 100], 1e-4), holes = p.list, strips = min(max(holes.count / 400, 1), 32), step = (holes.count + strips - 1) / strips
        var out = [SIMD4<Float>](repeating: .zero, count: holes.count), flow = [(x: SIMD3<Float>, y: SIMD3<Float>)](repeating: (.zero, .zero), count: last ? holes.count : 0)
        // At the end nearly every pixel comes from one place, so that grain stays grain.
        let trust = p.trust, busy = p.busy, tight: Float = last ? 1.2 : 0.4
        flow.withUnsafeMutableBufferPointer { flow in p.c.withUnsafeBufferPointer { c in m.withUnsafeBufferPointer { m in out.withUnsafeMutableBufferPointer { out in holes.withUnsafeBufferPointer { holes in trust.withUnsafeBufferPointer { trust in busy.withUnsafeBufferPointer { busy in
            nonisolated(unsafe) let c = c, m = m, out = out, holes = holes, trust = trust, busy = busy, flow = flow
            DispatchQueue.concurrentPerform(iterations: strips) { s in
                for n in (s * step)..<max(min((s + 1) * step, holes.count), s * step) {
                    let k = holes[n], x = k % w, y = k / w
                    var sum = SIMD4<Float>.zero, total: Float = 0, gx = SIMD3<Float>.zero, gy = gx
                    for j in -half...half { for i in -half...half {
                        let u = x + i, v = y + j
                        guard u >= half, v >= half, u < w - half, v < p.h - half else { continue }
                        let q = m[v * w + u]
                        guard q.cost < .infinity else { continue }
                        // Pieces centred nearby know the pixel best.
                        let e = exp(-q.cost / scale * 3 - Float(i * i + j * j) * tight) * trust[v * w + u] + 1e-9
                        let from = (Int(q.y) - j) * w + Int(q.x) - i
                        sum += SIMD4(c[from] + q.bias, busy[from]) * e; total += e
                        // Both pixels have to lie in the same piece.
                        if last { gx += (i > -half ? c[from + 1] - c[from] : c[from] - c[from - 1]) * e; gy += (j > -half ? c[from + w] - c[from] : c[from] - c[from - w]) * e }
                    } }
                    out[n] = total > 0 ? simd_clamp(sum / total, .zero, .one) : SIMD4(c[k], busy[k])
                    if last, total > 0 { flow[n] = (gx / total, gy / total) }
                }
            }
        } } } } } } }
        p.set(holes, out)
        return flow
    }
}

/// A finished repair: a piece of picture that is laid over the photo.
final class FillPatch: @unchecked Sendable {
    let strokes: [Retouch.Stroke]
    /// Where it belongs, in pixels of the original photo.
    let rect: CGRect
    /// Linear working colours; alpha says how much of the patch shows.
    let full: Tex
    /// Which of its pixels were replaced.
    let hole: [Bool]
    private let lock = NSLock()
    private var smaller: [Int: Tex] = [:]
    /// The noise in it, for when noise is taken out of the photo around it.
    private(set) var noise: Tex?
    private var asked = false
    func findNoise(_ engine: Engine) { lock.lock(); defer { lock.unlock() }; if !asked { asked = true; noise = (try? Cleaner.noise(in: full, engine: engine)) ?? nil } }
    /// Whether a whole person was taken away.
    let gone: Bool
    /// Whether only a single flaw inside the painted area was replaced.
    let single: Bool
    init(strokes: [Retouch.Stroke], rect: CGRect, full: Tex, hole: [Bool], gone: Bool, single: Bool) { self.single = single; self.strokes = strokes; self.rect = rect; self.full = full; self.hole = hole; self.gone = gone }
    /// Whether something was replaced within a few pixels of this one.
    func near(_ x: Int, _ y: Int) -> Bool { let w = Int(rect.width), h = Int(rect.height); for (i, j) in [(0, 0), (12, 0), (-12, 0), (0, 12), (0, -12), (8, 8), (-8, 8), (8, -8), (-8, -8)] { let u = x + i, v = y + j; if u >= 0, v >= 0, u < w, v < h, hole[v * w + u] { return true } }; return false }
    /// The patch for a copy of the photo at this scale.
    func at(_ scale: Double, _ pass: Pass, _ engine: Engine) throws -> Tex {
        guard scale < 0.9 else { return full }
        let w = max(Int((rect.width * scale).rounded()), 1), h = max(Int((rect.height * scale).rounded()), 1)
        lock.lock(); let have = smaller[w]; lock.unlock()
        if let have { return have }
        let t = try engine.resize(pass, full, to: CGSize(width: w, height: h))
        lock.lock(); if smaller.count > 4 { smaller = [:] }; smaller[w] = t; lock.unlock()
        return t
    }
}

extension Photo {
    /// The repair for something that was painted over. With `wait` off it only answers if the work is already done.
    func patch(for r: Retouch.Removal, among all: [Retouch.Removal] = [], wait: Bool, engine: Engine) -> FillPatch? {
        maskLock.lock(); let have = patches[r.id]; maskLock.unlock()
        if let have, have.strokes == r.strokes { return have }
        // While a larger area is worked out, the earlier result stays.
        guard wait else { return have }
        let made = (try? engine.fill(self, r, among: all)) ?? nil
        maskLock.lock(); patches[r.id] = made; if made == nil { patchFailed.insert(r.id) } else { patchFailed.remove(r.id) }; maskLock.unlock()
        return made
    }
    /// The second repair, in the picture with its new sky, lens and masks. Nil where the first one was enough. With `wait` off, an earlier one is shown until the new one is there.
    func over(for r: Retouch.Removal, _ a: Adjustments, wait: Bool, engine: Engine) -> FillPatch? {
        let key = SceneKey(a)
        maskLock.lock(); let have = overs[r.id]; maskLock.unlock()
        if let have, have.key == key, have.strokes == r.strokes || !wait { return have.patch }
        guard wait else { return have?.patch }
        let made = (try? engine.fillAgain(self, r, a)) ?? nil
        maskLock.lock(); overs[r.id] = (key, r.strokes, made); maskLock.unlock()
        return made
    }
    /// Whether everything that was painted over is also gone from the finished scene.
    public func isSettled(_ a: Adjustments) -> Bool {
        guard a.changesScene, !a.retouch.removals.isEmpty else { return true }
        let key = SceneKey(a)
        maskLock.lock(); defer { maskLock.unlock() }
        return a.retouch.removals.allSatisfy { r in overs[r.id].map { $0.key == key && $0.strokes == r.strokes } ?? patchFailed.contains(r.id) }
    }
    /// Works that out. Takes a few tenths of a second.
    public func settle(_ a: Adjustments, engine: Engine = .shared) { if a.changesScene { for r in a.retouch.removals { _ = over(for: r, a, wait: true, engine: engine) } } }
}

extension Adjustments {
    /// A new sky, a lens or a mask comes after the retouching, and works from what is in the original photo.
    var changesScene: Bool { sky != nil || lens != nil || masks.contains { $0.changesPicture } }
}
/// Everything that the picture before its colours depends on.
struct SceneKey: Equatable {
    private let sky: Sky?, lens: Lens?, masks: [Mask], retouch: Retouch, numbers: [Double]
    init(_ a: Adjustments) { sky = a.sky; lens = a.lens; masks = a.masks.filter { $0.changesPicture }; var r = a.retouch; r.removals = []; retouch = r; numbers = [a.noiseLuminance, a.noiseColor, a.defringe] }
}

extension Engine {
    /// What was painted over, and as much around it as a repair may need, in pixels of the photo.
    struct Damage {
        let strokes: [Retouch.Stroke], hole: CGRect, area: CGRect, whole: CGRect
        /// A person who goes as a whole, because most of them was painted over.
        let someone: [Bool]?
        /// More that has to go: what an earlier step has already replaced.
        var also: FillPatch?
        /// Other flaws. They may still be there in this picture, and nothing is copied from them.
        var others: [Retouch.Stroke] = []
    }
    func damage(_ photo: Photo, _ strokes: [Retouch.Stroke], also: FillPatch? = nil, others: [Retouch.Stroke] = []) -> Damage? {
        let W = photo.size.width, H = photo.size.height, long = max(W, H), whole = CGRect(x: 0, y: 0, width: W, height: H)
        var hole = CGRect.null
        for s in strokes where !s.erases { let q = CGFloat(s.radius) * long; for i in stride(from: 0, to: s.points.count - 1, by: 2) { hole = hole.union(CGRect(x: CGFloat(s.points[i]) * W - q, y: CGFloat(s.points[i + 1]) * H - q, width: q * 2, height: q * 2)) } }
        // Painted over a person? Then all of that person goes, not only what was covered.
        let scene = photo.scene(engine: self), someone = also == nil ? scene?.person(under: strokes) : nil
        if let someone, let scene {
            var a = SIMD2(Int.max, Int.max), b = SIMD2(-1, -1)
            for i in someone.indices where someone[i] { let p = SIMD2(i % scene.width, i / scene.width); a = SIMD2(min(a.x, p.x), min(a.y, p.y)); b = SIMD2(max(b.x, p.x), max(b.y, p.y)) }
            let kx = W / CGFloat(scene.width), ky = H / CGFloat(scene.height)
            hole = hole.union(CGRect(x: CGFloat(a.x) * kx, y: CGFloat(a.y) * ky, width: CGFloat(b.x - a.x + 1) * kx, height: CGFloat(b.y - a.y + 1) * ky))
        }
        if let also { hole = hole.union(also.rect) }
        hole = hole.insetBy(dx: -4, dy: -4).integral.intersection(whole)
        guard hole.width > 2, hole.height > 2 else { return nil }
        let room = min(max(max(hole.width, hole.height) * 1.1, 160), 1100)
        return Damage(strokes: strokes, hole: hole, area: hole.insetBy(dx: -room, dy: -room).integral.intersection(whole), whole: whole, someone: someone, also: also, others: others)
    }
    fileprivate func fill(_ photo: Photo, _ r: Retouch.Removal, among all: [Retouch.Removal]) throws -> FillPatch? {
        guard let d = damage(photo, r.strokes, others: all.filter { $0.id != r.id }.flatMap(\.strokes)) else { return nil }
        return try repair(photo, d, in: photo.full(engine: self), at: .zero)
    }
    /// Heals the place once more, now in the picture with its new sky, lens and masks. Nil if they left it as it was.
    fileprivate func fillAgain(_ photo: Photo, _ r: Retouch.Removal, _ own: Adjustments) throws -> FillPatch? {
        guard let first = photo.patch(for: r, among: own.retouch.removals, wait: true, engine: self),
              let d = damage(photo, r.strokes, also: first, others: own.retouch.removals.filter { $0.id != r.id }.flatMap(\.strokes)) else { return nil }
        var a = own
        a.geometry = Geometry(); a.look = nil
        let full = try photo.full(engine: self), pass = try Pass(gpu)
        let before = try render(pass, photo, a, base: full, region: d.hole.insetBy(dx: -12, dy: -12).intersection(d.whole), until: .cleaned).picture
        let after = try render(pass, photo, a, base: full, region: d.area, until: .composed).picture
        try pass.finish()
        // Did the sky, the lens or the masks do more here than change the tone? On a sharp face in front they don't.
        let part = d.hole.insetBy(dx: -12, dy: -12).integral.intersection(d.whole), k = max(Int(max(part.width, part.height)) / 90, 1), size = CGSize(width: max(Int(part.width) / k, 4), height: max(Int(part.height) / k, 4))
        func sample(_ p: Picture) throws -> [SIMD3<Float>] {
            let q = try Pass(gpu), v = try floats(q, resize(q, place(q, p.tex, Geometry(), part.offsetBy(dx: -p.region.minX, dy: -p.region.minY)), to: size))
            return stride(from: 0, to: v.count, by: 4).map { i in SIMD3<Float>(ColorMath.encode(simd_max(ColorMath.workToSRGB * SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])), .zero))) }
        }
        // Everything that only shifts the tone can be told from the colour before, and from the place.
        let x = try sample(before), y = try sample(after), W = Int(size.width)
        var off = [Float](repeating: 0, count: x.count)
        for ch in 0..<3 {
            func terms(_ i: Int) -> [Double] { let t = Double(x[i][ch]); return [1, t, t * t, Double(i % W) / Double(W) - 0.5, Double(i / W) / Double(size.height) - 0.5] }
            var A = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 5), B = [SIMD3<Double>](repeating: .zero, count: 5)
            for i in x.indices { let t = terms(i); for r in 0..<5 { B[r].x += t[r] * Double(y[i][ch]); for q in 0..<5 { A[r][q] += t[r] * t[q] } } }
            for r in 0..<5 { A[r][r] += 1e-5 * Double(x.count) }
            guard let k = Healer.solve(A, B) else { continue }
            for i in x.indices { let t = terms(i), e = Float(zip(k, t).reduce(0) { $0 + $1.0.x * $1.1 }) - y[i][ch]; off[i] += e * e }
        }
        off = off.map { $0.squareRoot() }.sorted()
        guard off[off.count * 97 / 100] > 0.016 else { return nil }
        return try repair(photo, d, in: after.tex, at: after.region.origin)
    }

    /// Repairs a place in any picture of the photo: as it was taken, or with a new sky and a lens. `origin` is where the picture begins in the photo.
    func repair(_ photo: Photo, _ d: Damage, in source: Tex, at origin: CGPoint) throws -> FillPatch? {
        let W = photo.size.width, H = photo.size.height, long = max(W, H), hole = d.hole, area = d.area, w = Int(area.width), h = Int(area.height)
        /// The display values of a part of a texture, read straight from it: any further copy would cost hundreds of megabytes.
        func read(_ t: Tex, _ o: CGPoint) throws -> [SIMD3<Float>] {
            var c = [SIMD3<Float>](repeating: .zero, count: w * h)
            try autoreleasepool {
                let pass = try Pass(gpu), (b, row) = try pass.readable(t.texture, region: MTLRegionMake2D(Int(area.minX - o.x), Int(area.minY - o.y), w, h), bytesPerPixel: 8), m = ColorMath.workToSRGB
                try pass.finish()
                c.withUnsafeMutableBufferPointer { c in
                    nonisolated(unsafe) let v = UnsafePointer(b.contents().assumingMemoryBound(to: Float16.self)), c = c
                    Remover.shared(h) { rows in for y in rows { for x in 0..<w {
                        let i = y * (row / 2) + x * 4
                        c[y * w + x] = simd_clamp(SIMD3<Float>(ColorMath.encode(m * SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])))), .zero, .one)
                    } } }
                }
            }
            return c
        }
        var c = try read(source, origin)
        // Exactly what was painted. Only the rectangle around it is looked at; nothing is painted outside.
        let grow = max(2, Int(long / 2500)), room = area.width * area.height < 800_000 ? 100_000 : max(grow + 16, Int(max(hole.width, hole.height) * 0.62)), near = hole.insetBy(dx: -CGFloat(room), dy: -CGFloat(room)).integral.intersection(area)
        let nw = Int(near.width), nh = Int(near.height), ox = Int(near.minX - area.minX), oy = Int(near.minY - area.minY), scene = photo.scene(engine: self)
        // If a single flaw was found in what was painted the first time, only that has to go the second time.
        var spot = d.also?.single == true ? [Bool](repeating: false, count: nw * nh) : RetouchMask.area(d.strokes, photo: photo.size, rect: near).map { $0 > 0.3 }
        if let someone = d.someone, let scene {
            for y in 0..<nh { let j = min(Int((near.minY + CGFloat(y)) / H * CGFloat(scene.height)), scene.height - 1) * scene.width; for x in 0..<nw where someone[j + min(Int((near.minX + CGFloat(x)) / W * CGFloat(scene.width)), scene.width - 1)] { spot[y * nw + x] = true } }
        }
        if let p = d.also { let pw = Int(p.rect.width), dx = Int(p.rect.minX - near.minX), dy = Int(p.rect.minY - near.minY); for i in p.hole.indices where p.hole[i] { let x = i % pw + dx, y = i / pw + dy; if x >= 0, y >= 0, x < nw, y < nh { spot[y * nw + x] = true } } }

        // Is it on someone, or behind them? What belongs to the other one stays untouched, and nothing is copied from it.
        // Where people end is known for the colours of the photo as it was taken.
        let people = try scene?.people(in: area, of: photo.size, w, h, colours: d.also == nil ? c : read(photo.full(engine: self), .zero))
        var other: [Bool]?
        if var people, d.someone == nil {
            if let p = d.also, p.gone { let pw = Int(p.rect.width), dx = Int(p.rect.minX - area.minX), dy = Int(p.rect.minY - area.minY); for i in 0..<(w * h) { let x = i % w - dx, y = i / w - dy; if x >= -12, y >= -12, x < pw + 12, y < Int(p.rect.height) + 12, x < 0 || y < 0 || x >= pw || y >= Int(p.rect.height) || p.near(x, y) { people[i] = false } } }
            var on = 0, all = 0
            for y in 0..<nh { for x in 0..<nw where spot[y * nw + x] { all += 1; if people[(y + oy) * w + x + ox] { on += 1 } } }
            if on * 2 < all { if on > 0 || people.contains(true) { other = people } } else if all < w * h / 9 { other = people.map { !$0 } }
        }
        var piece = Healer(nw, nh, (0..<(nw * nh)).map { c[($0 / nw + oy) * w + $0 % nw + ox] }, barred: [Bool](repeating: false, count: nw * nh))
        // Other places that were painted over.
        let flawed: [Bool]? = d.others.isEmpty ? nil : RetouchMask.area(d.others, photo: photo.size, rect: area).map { $0 > 0 }
        // The outline is only known to within a few pixels. In that zone hair and background are mixed, so it is kept out of everything.
        let reach = Float(long / SceneAnalysis.longSide) * 3 + 1, beside = other.map { o in (0..<(nw * nh)).map { o[($0 / nw + oy) * w + $0 % nw + ox] } }
        if let beside { piece.barred = piece.wider(beside, reach) }
        let person = piece.barred
        if let flawed { for i in 0..<(nw * nh) where flawed[(i / nw + oy) * w + i % nw + ox] && !spot[i] { piece.barred[i] = true } }
        let painted = spot
        var single = false
        if other != nil { for i in spot.indices where person[i] { spot[i] = false } }
        if d.someone == nil, d.also == nil {
            // One click, or a stroke hardly longer than the brush is wide: that is meant for a single flaw. Painted once more, everything goes.
            let R = CGFloat(d.strokes.map(\.radius).max() ?? 0) * long
            if d.strokes.count == 1, max(hole.width, hole.height) < R * 3.6 + 8, R < long * 0.03, let flaw = piece.flaw(comparing: spot, radius: Float(R)) ?? piece.flaw(reaching: spot, radius: Float(R)) { spot = flaw; single = true }
        }
        if d.someone == nil { spot = piece.withGlow(spot, single: single) { !person[$0] } }
        if spot == painted || other == nil && spot.lazy.filter({ $0 }).count >= painted.lazy.filter({ $0 }).count {
            // A little more around it, because edges and shadows always stick out.
            for _ in 0..<grow { var next = spot; for y in 1..<(nh - 1) { for x in 1..<(nw - 1) where !spot[y * nw + x] && (spot[y * nw + x - 1] || spot[y * nw + x + 1] || spot[(y - 1) * nw + x] || spot[(y + 1) * nw + x]) { next[y * nw + x] = true } }; spot = next }
        }
        guard var shape = piece.box(spot, 0) else { return nil }
        let old = piece.c

        // Small places are repaired in one piece, if there is one that fits.
        let one = max(shape.x.count, shape.y.count) < 260 ? piece.piece(for: spot) : nil
        let fixed = one.map { $0.misfit < 2.6 } ?? false
        if fixed, let one { piece.c = piece.with(one, in: spot) }
        if !fixed {
            let size = spot.lazy.filter { $0 }.count
            // There has to be something to fill, and something left to copy.
            guard size > 0, w * h - size > max(400, w * h / 100) else { return nil }
            var gap = [Bool](repeating: false, count: w * h), barred = gap
            for y in 0..<nh { for x in 0..<nw where spot[y * nw + x] { gap[(y + oy) * w + x + ox] = true } }
            // Someone else's face or arm is never copied into the background, unless there is hardly anything else.
            if let b = other ?? (d.someone != nil ? people : nil) { var free = 0; for i in stride(from: 0, to: w * h, by: 5) where !b[i] && !gap[i] { free += 1 }; if free * 5 >= w * h / 12 { barred = b; if beside != nil { for i in piece.barred.indices where piece.barred[i] { barred[(i / nw + oy) * w + i % nw + ox] = true } } } }
            if let flawed { for i in 0..<(w * h) where flawed[i] && !gap[i] { barred[i] = true } }
            var aside: [Bool]?
            if beside != nil, barred.contains(true) { var a = [Bool](repeating: false, count: w * h); for i in person.indices where person[i] && !spot[i] { a[(i / nw + oy) * w + i % nw + ox] = true }; aside = a }
            let picture = Remover.Picture(w, h, c, hole: gap, barred: barred, aside: aside)
            Remover.fill(picture)
            var many = piece.c
            for y in 0..<nh { for x in 0..<nw where spot[y * nw + x] { many[y * nw + x] = picture.c[(y + oy) * w + x + ox] } }
            // Put together from many pieces, skin can become too smooth. Then one that nearly fits looks better.
            if let one, one.misfit < 6, piece.detail(many, in: spot) < 0.62 { many = piece.with(one, in: spot) }
            piece.c = many
        }
        c = []
        if let beside, d.someone == nil {
            for k in piece.keepEdge(before: old, hole: spot, other: beside, reach: reach) { spot[k] = true }
            shape = piece.box(spot, 0) ?? shape
        }
        // Only the filled piece is kept, with room for a soft seam, where the repair and the photo agree.
        let x0 = max(shape.x.lowerBound - 4, 0), x1 = min(shape.x.upperBound + 4, nw), y0 = max(shape.y.lowerBound - 4, 0), y1 = min(shape.y.upperBound + 4, nh), pw = x1 - x0, ph = y1 - y0
        var out = [SIMD4<Float>](repeating: .zero, count: pw * ph), kept = [Bool](repeating: false, count: pw * ph)
        let back = ColorMath.srgbToWork
        for y in 0..<ph { for x in 0..<pw { let k = (y + y0) * nw + x + x0; if spot[k] { let l = back * ColorMath.decode(SIMD3<Double>(piece.c[k])); out[y * pw + x] = SIMD4(Float(l.x), Float(l.y), Float(l.z), 1); kept[y * pw + x] = true } } }
        let t2 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: pw, height: ph, mipmapped: false)
        t2.usage = .shaderRead; t2.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: t2) else { throw LUTError("There isn't enough free memory to remove this.") }
        t.replace(region: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0, withBytes: out, bytesPerRow: pw * 16)
        let rect = CGRect(x: near.minX + CGFloat(x0), y: near.minY + CGFloat(y0), width: CGFloat(pw), height: CGFloat(ph))
        let p2 = try Pass(gpu), soft = try p2.make("softPatch", pw, ph, [Tex(shared: t), place(p2, source, Geometry(), rect.offsetBy(dx: -origin.x, dy: -origin.y))], SIMD4<Float>())
        try p2.finish()
        return FillPatch(strokes: d.strokes, rect: rect, full: soft, hole: kept, gone: d.someone != nil, single: single)
    }

    /// Lays finished repairs over a placed piece of the photo.
    func lay(_ pass: Pass, _ t: Tex, _ patches: [FillPatch], map: PhotoMap, base: CGSize, photo: CGSize, clean: SIMD4<Float> = .zero) throws -> Tex {
        var out = t
        let k = photo.width / base.width, seen = map.bounds(CGRect(x: 0, y: 0, width: t.width, height: t.height))
        for p in patches {
            let r = CGRect(x: p.rect.minX / k, y: p.rect.minY / k, width: p.rect.width / k, height: p.rect.height / k)
            guard r.intersects(seen) else { continue }
            var piece = try p.at(1 / k, pass, self)
            if clean != .zero, let n = p.noise { piece = try pass.make("cleanMix", piece.width, piece.height, [piece, resize(pass, n, to: piece.size)], clean) }
            out = try pass.make("layPatch", t.width, t.height, [out, piece], (map.packed, SIMD4<Float>(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height))))
        }
        return out
    }
}

enum RemoverKernels {
    static let source = """

    // ==== Removing things =====================================================================

    // Widens the repair by two soft pixels, filled with the photo itself, so that no hard border shows.
    kernel void softPatch(Read src [[texture(0)]], Read photo [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        if (s.a > 0.5) { dst.write(s, gid); return; }
        float3 sum = float3(0.0);
        float n = 0.0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float4 q = fetch(src, int2(gid) + int2(x, y)); float w = q.a * exp(-0.6 * float(x * x + y * y)); sum += q.rgb * w; n += w; }
        dst.write(n > 0.0 ? float4(mix(photo.read(gid).rgb, sum / n, 0.35), min(n, 1.0) * 0.6) : float4(photo.read(gid).rgb, 0.0), gid);
    }
    struct LayParams { Back map; float4 rect; };          // the patch in pixels of this copy of the photo
    kernel void layPatch(Read src [[texture(0)]], Read patch [[texture(1)]], Write dst [[texture(2)]], constant LayParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float2 uv = (back(p.map, float2(gid) + 0.5) - p.rect.xy) / p.rect.zw;
        if (all(uv > 0.0) && all(uv < 1.0)) {
            float2 q = uv * float2(patch.get_width(), patch.get_height()) - 0.5, i = floor(q);
            float4 wx = cubicWeights(q.x - i.x), wy = cubicWeights(q.y - i.y), sum = float4(0.0);
            for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += fetch(patch, int2(i) + int2(x - 1, y - 1)) * wx[x] * wy[y];
            s.rgb = mix(s.rgb, max(sum.rgb, 0.0), saturate(sum.a));
        }
        dst.write(s, gid);
    }
    """
}
