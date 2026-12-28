import Foundation
import simd

/// Finds out how things moved between two pictures of nearly the same scene.
enum Motion {
    /// For every pixel of `a`, how far away its content lies in `b`: b(x + flow) looks like a(x). `sure` says how much there was to go by.
    /// It starts on a tiny copy, where large movements are small, and gets more exact from size to size.
    /// `use` leaves out what moves on its own, like people in front of a wall: 1 where a pixel counts, for both pictures. Behind them, the movement around them is carried on.
    static func flow(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int, use: (a: [Float], b: [Float])? = nil) -> (flow: [SIMD2<Float>], sure: [Float]) {
        typealias Level = (a: [Float], b: [Float], w: Int, h: Int, use: (a: [Float], b: [Float])?)
        let first: Level = (use == nil ? level(a, w, h) : a, use == nil ? level(b, w, h) : b, w, h, use)
        var pyramid = [first]
        while let l = pyramid.last, min(l.w, l.h) > 40, pyramid.count < 7 {
            func whole(_ v: [Float]) -> [Float] { halved(v, l.w, l.h).map { $0 > 0.9 ? 1 : 0 } }
            let next: Level = (halved(l.a, l.w, l.h), halved(l.b, l.w, l.h), (l.w + 1) / 2, (l.h + 1) / 2, l.use.map { (whole($0.a), whole($0.b)) })
            pyramid.append(next)
        }
        var f: [SIMD2<Float>] = [], sure: [Float] = [], last = (w: 0, h: 0)
        for l in pyramid.reversed() {
            let (w, h) = (l.w, l.h)
            if f.isEmpty { f = [SIMD2<Float>](repeating: .zero, count: w * h) } else {
                let old = f, (W, H) = last
                f = (0..<(w * h)).map { i in at(old, W, H, (Float(i % w) + 0.5) / 2 - 0.5, (Float(i / w) + 0.5) / 2 - 0.5) * 2 }
            }
            for _ in 0..<(w * h > 150_000 ? 3 : 5) { sure = improve(&f, l.a, l.b, w, h, l.use) }
            last = (w, h)
        }
        return (f, sure)
    }

    /// Light and shade without their level: a cloud that passed between the shots must not look like movement.
    private static func level(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {
        let a = box(v.map { SIMD2($0, $0 * $0) }, w, h, max(max(w, h) / 40, 3))
        return v.indices.map { (v[$0] - a[$0].x) / (max(a[$0].y - a[$0].x * a[$0].x, 0).squareRoot() + 0.03) }
    }
    /// The same where only a part counts. The level of both is measured on exactly the pixels that both show.
    private static func level(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int, without out: [Bool]) -> ([Float], [Float]) {
        let q = box(a.indices.map { out[$0] ? .zero : SIMD8(a[$0], a[$0] * a[$0], b[$0], b[$0] * b[$0], 1, 0, 0, 0) }, w, h, max(max(w, h) / 24, 4))
        var x = a, y = b
        for k in a.indices {
            let n = q[k][4]
            guard !out[k], n > 0.02 else { x[k] = 0; y[k] = 0; continue }
            let m = q[k] / n
            x[k] = (a[k] - m[0]) / (max(m[1] - m[0] * m[0], 0).squareRoot() + 0.03); y[k] = (b[k] - m[2]) / (max(m[3] - m[2] * m[2], 0).squareRoot() + 0.03)
        }
        return (x, y)
    }
    private static func halved(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {
        let W = (w + 1) / 2, H = (h + 1) / 2, s = box(v.map { SIMD2($0, 0) }, w, h, 1)
        return (0..<(W * H)).map { i in s[min(i / W * 2, h - 1) * w + min(i % W * 2, w - 1)].x }
    }
    /// A value between the pixels.
    static func at(_ v: [SIMD2<Float>], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> SIMD2<Float> { mixed(v, w, h, x, y) }
    static func at(_ v: [SIMD4<Float>], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> SIMD4<Float> { mixed(v, w, h, x, y) }
    static func at(_ v: [SIMD3<Float>], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> SIMD3<Float> { mixed(v, w, h, x, y) }
    @inline(__always) private static func mixed<V: SIMD>(_ v: [V], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> V where V.Scalar == Float {
        let x = min(max(x, 0), Float(w - 1)), y = min(max(y, 0), Float(h - 1)), i = min(Int(x), max(w - 2, 0)), j = min(Int(y), max(h - 2, 0)), a = x - Float(i), b = y - Float(j), k = j * w + i, r = w > 1 ? 1 : 0, d = h > 1 ? w : 0
        return (v[k] * (1 - a) + v[k + r] * a) * (1 - b) + (v[k + d] * (1 - a) + v[k + d + r] * a) * b
    }

    /// One step closer: in a window around each pixel, the shift that explains the difference best.
    private static func improve(_ f: inout [SIMD2<Float>], _ a: [Float], _ b: [Float], _ w: Int, _ h: Int, _ use: (a: [Float], b: [Float])?) -> [Float] {
        var moved = [Float](repeating: 0, count: w * h), out = [Bool](repeating: false, count: w * h)
        f.withUnsafeBufferPointer { f in b.withUnsafeBufferPointer { b in for y in 0..<h { for x in 0..<w {
            let k = y * w + x, u = Float(x) + f[k].x, v = Float(y) + f[k].y
            if u < 0 || v < 0 || u > Float(w - 1) || v > Float(h - 1) { out[k] = true }
            let p = min(max(u, 0), Float(w - 1)), q = min(max(v, 0), Float(h - 1)), i = min(Int(p), w - 2), j = min(Int(q), h - 2), s = p - Float(i), t = q - Float(j), n = j * w + i
            moved[k] = (b[n] * (1 - s) + b[n + 1] * s) * (1 - t) + (b[n + w] * (1 - s) + b[n + w + 1] * s) * t
        } } } }
        // Neither a pixel nor its neighbours may belong to something that is left out.
        if let use { for k in 0..<(w * h) where !out[k] {
            if use.a[k] < 0.5 { out[k] = true; continue }
            let i = min(max(Int(Float(k % w) + f[k].x + 0.5), 0), w - 1), j = min(max(Int(Float(k / w) + f[k].y + 0.5), 0), h - 1)
            if use.b[j * w + i] < 0.5 { out[k] = true }
        } }
        var a = a
        if use != nil { (a, moved) = level(a, moved, w, h, without: out) }
        var m = [SIMD8<Float>](repeating: .zero, count: w * h)
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let k = y * w + x
            if out[k] || use != nil && (out[k - 1] || out[k + 1] || out[k - w] || out[k + w]) { continue }
            let gx = (a[k + 1] - a[k - 1] + moved[k + 1] - moved[k - 1]) * 0.25, gy = (a[k + w] - a[k - w] + moved[k + w] - moved[k - w]) * 0.25, d = moved[k] - a[k]
            // What doesn't fit at all, like a closed eye on an open one, has little say.
            let c = 1 / (1 + d * d * 1.5)
            m[k] = SIMD8(gx * gx, gx * gy, gy * gy, gx * d, gy * d, 1, 0, 0) * c
        } }
        m = box(box(m, w, h, 4), w, h, 4)
        var sure = [Float](repeating: 0, count: w * h), g = [SIMD4<Float>](repeating: .zero, count: w * h)
        for k in 0..<(w * h) {
            let q = m[k], half = (q[0] + q[2]) / 2, off = ((q[0] - q[2]) * (q[0] - q[2]) / 4 + q[1] * q[1]).squareRoot(), least = max(half - off, 0)
            // Along an even edge nothing is known about the movement in its direction; there the start value stays.
            let e = 0.0015 + 0.06 * (half + off), A = q[0] + e, C = q[2] + e, det = A * C - q[1] * q[1]
            var d = SIMD2((C * q[3] - q[1] * q[4]) / det, (A * q[4] - q[1] * q[3]) / det)
            let l = simd_length(d); if l > 1.5 { d *= 1.5 / l }
            sure[k] = least + 0.02 * half
            g[k] = SIMD4(f[k].x - d.x, f[k].y - d.y, 1, 0) * (sure[k] + 1e-5)
        }
        g = box(g, w, h, 3)
        for k in 0..<(w * h) { f[k] = SIMD2(g[k].x, g[k].y) / max(g[k].z, 1e-9) }
        return sure
    }

    /// The average over `r` pixels each way. (Spelled out for each kind, so that every one of them is compiled to fast code.)
    static func box(_ v: [SIMD2<Float>], _ w: Int, _ h: Int, _ r: Int) -> [SIMD2<Float>] { average(v, w, h, r) }
    static func box(_ v: [SIMD4<Float>], _ w: Int, _ h: Int, _ r: Int) -> [SIMD4<Float>] { average(v, w, h, r) }
    static func box(_ v: [SIMD8<Float>], _ w: Int, _ h: Int, _ r: Int) -> [SIMD8<Float>] { average(v, w, h, r) }
    private static func average<V: SIMD>(_ v: [V], _ w: Int, _ h: Int, _ r: Int) -> [V] where V.Scalar == Float {
        var t = v, o = v
        let k = 1 / Float(2 * r + 1)
        v.withUnsafeBufferPointer { v in t.withUnsafeMutableBufferPointer { t in
            nonisolated(unsafe) let v = v, t = t
            Remover.shared(h) { rows in for y in rows {
                let l = y * w; var s = V.zero
                for x in -r...r { s += v[l + min(max(x, 0), w - 1)] }
                for x in 0..<w { t[l + x] = s * k; s += v[l + min(x + r + 1, w - 1)]; s -= v[l + max(x - r, 0)] }
            } }
        } }
        t.withUnsafeBufferPointer { t in o.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let t = t, o = o
            Remover.shared(w) { cols in
                var s = [V](repeating: .zero, count: cols.count)
                for y in -r...r { let l = min(max(y, 0), h - 1) * w; for (n, x) in cols.enumerated() { s[n] += t[l + x] } }
                for y in 0..<h { let l = y * w, a = min(y + r + 1, h - 1) * w, b = max(y - r, 0) * w; for (n, x) in cols.enumerated() { o[l + x] = s[n] * k; s[n] += t[a + x]; s[n] -= t[b + x] } }
            }
        } }
        return o
    }
}
