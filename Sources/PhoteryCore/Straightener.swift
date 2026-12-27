import CoreGraphics
import Foundation
import simd

/// Finds out how far a photo has to be turned and leant so that walls stand upright and the horizon lies level.
///
/// It looks for straight edges and then for the turn that makes as many of them as possible exactly upright (or level).
/// Edges on people do not count. When there is too little to go by, it says so instead of guessing.
public enum Straightener {
    /// A straight edge, in pixels of the original photo.
    struct Edge { var a: CGPoint, b: CGPoint, length: Double }

    /// The same crop settings with a better turn and lean, or nil when the photo shows no clear lines.
    public static func find(_ photo: Photo, _ g: Geometry, engine: Engine = .shared) -> Geometry? {
        guard let scene = photo.scene(engine: engine) else { return nil }
        let skip = scene.withoutWalls(), w = scene.width, h = scene.height, gray = scene.gray()
        // The smaller copy shows walls that are out of focus, whose edges are too soft in the larger one.
        let n = 3, W = w / n, H = h / n
        var small = [Float](repeating: 0, count: W * H), hidden = [Bool](repeating: false, count: W * H)
        for y in 0..<H { for x in 0..<W { var sum: Float = 0, any = false; for j in 0..<n { for i in 0..<n { let k = (y * n + j) * w + x * n + i; sum += gray[k]; any = any || skip.any[k] } }; small[y * W + x] = sum / Float(n * n); hidden[y * W + x] = any } }
        func found(_ e: [Edge], _ k: Double) -> [Edge] {
            e.filter { let x = min(Int(($0.a.x + $0.b.x) / 2 * k), w - 1), y = min(Int(($0.a.y + $0.b.y) / 2 * k), h - 1); return abs($0.b.y - $0.a.y) > abs($0.b.x - $0.a.x) || !skip.ground[y * w + x] }
                .map { e in let f = k * photo.size.width / CGFloat(w); return Edge(a: CGPoint(x: e.a.x * f, y: e.a.y * f), b: CGPoint(x: e.b.x * f, y: e.b.y * f), length: e.length * k / Double(max(w, h))) }
        }
        let all = found(edges(gray, w, h, skip: skip.any), 1) + found(edges(small, W, H, skip: hidden), Double(n))
        return solve(all, photo.size, g)
    }

    /// `length` is a share of the photo's longer side.
    static func solve(_ all: [Edge], _ size: CGSize, _ g: Geometry) -> Geometry? {
        var flat = Geometry(); flat.quarterTurns = g.quarterTurns; flat.flipped = g.flipped
        /// Degrees away from upright or level, after turning and leaning.
        func off(_ e: Edge, _ m: PhotoMap, upright: Bool) -> Double {
            let p = m.apply(e.a), q = m.apply(e.b), dx = q.x - p.x, dy = q.y - p.y
            let v = (upright ? atan2(dx, dy) : atan2(dy, dx)) * 180 / .pi
            return v > 90 ? v - 180 : v < -90 ? v + 180 : v
        }
        func map(_ turn: Double, _ lean: Double) -> PhotoMap { var q = flat; q.straighten = turn; q.vertical = lean; return Engine.sourceMap(size, q).inverted() }
        let now = map(0, 0)
        let walls = all.filter { abs(off($0, now, upright: true)) < 20 }, levels = all.filter { abs(off($0, now, upright: false)) < 14 }
        // Leaves are short, walls are long: twice the length counts for more than twice as much.
        func sum(_ v: [Edge], _ m: PhotoMap, upright: Bool, _ near: Double) -> Double { v.reduce(0) { let d = off($1, m, upright: upright) / near; return $0 + (abs(d) < 4 ? pow($1.length, 2) * exp(-d * d / 2) : 0) } }
        // Hardly anyone holds a camera very crooked, so a small correction is more likely than a large one.
        func score(_ t: Double, _ l: Double, _ near: Double) -> Double { let m = map(t, l); return (sum(walls, m, upright: true, near) + 0.3 * sum(levels, m, upright: false, near)) * exp(-t * t / 50 - l * l / 5000) }
        func best(_ turns: [Double], _ leans: [Double], _ near: Double) -> (Double, Double, Double) {
            var top = (0.0, 0.0, -1.0)
            for t in turns { for l in leans { let s = score(t, l, near); if s > top.2 { top = (t, l, s) } } }
            return top
        }
        func fine(_ from: (Double, Double, Double), lean: Bool) -> (Double, Double, Double) {
            let a = best((-4...4).map { from.0 + Double($0) * 0.1 }, lean ? (-4...4).map { from.1 + Double($0) * 1.5 } : [0], 0.45)
            return best((-5...5).map { a.0 + Double($0) * 0.03 }, lean ? (-4...4).map { a.1 + Double($0) * 0.4 } : [0], 0.3)
        }
        var out = g
        let turns = (-24...24).map { Double($0) * 0.5 }
        let plain = fine(best(turns, [0], 0.8), lean: false), leaning = fine(best(turns, (-10...10).map { Double($0) * 6 }, 0.8), lean: true)
        /// Whether enough edges agree, and not only by chance.
        func sure(_ r: (Double, Double, Double)) -> (Bool, spread: Double) {
            let m = map(r.0, r.1), hits = walls.filter { abs(off($0, m, upright: true)) < 0.8 }, near = walls.filter { abs(off($0, m, upright: true)) < 7 }
            let total = hits.reduce(0) { $0 + $1.length }, x = hits.map { Double(m.apply($0.a).x / size.width) }
            return (hits.count >= 3 && total > 0.22 && total > 0.3 * near.reduce(0) { $0 + $1.length }, (x.max() ?? 0) - (x.min() ?? 0))
        }
        let a = sure(plain), b = sure(leaning)
        if b.0, b.spread > 0.25, leaning.2 > plain.2 * 1.18, abs(leaning.1) > 1.5 {
            out.straighten = leaning.0; out.vertical = leaning.1
        } else if a.0 {
            out.straighten = plain.0; out.vertical = 0
        } else {
            // No walls: the horizon, or other long level lines that agree with each other.
            var top = (0.0, -1.0)
            for t in stride(from: -10.0, through: 10.0, by: 0.1) { let s = sum(levels, map(t, 0), upright: false, 0.4) * exp(-t * t / 120); if s > top.1 { top = (t, s) } }
            let m = map(top.0, 0), hits = levels.filter { abs(off($0, m, upright: false)) < 0.8 }.reduce(0) { $0 + $1.length }, near = levels.filter { abs(off($0, m, upright: false)) < 7 }.reduce(0) { $0 + $1.length }
            guard hits > 0.3, hits > 0.5 * near else { return nil }
            out.straighten = top.0; out.vertical = 0
        }
        if abs(out.straighten) < 0.1 { out.straighten = 0 }
        out.straighten = (out.straighten * 100).rounded() / 100; out.vertical = (out.vertical * 10).rounded() / 10
        return out
    }

    /// Straight edges that run roughly upright or level: neighbouring pixels whose brightness changes in the same direction (after LSD, von Gioi et al.).
    static func edges(_ gray: [Float], _ w: Int, _ h: Int, skip: [Bool]) -> [Edge] {
        guard w > 8, h > 8 else { return [] }
        var strength = [Float](repeating: 0, count: w * h), angle = strength
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let k = y * w + x
            guard !skip[k] else { continue }
            // Sobel: a little smoothing along the edge.
            let gx = (gray[k - w + 1] - gray[k - w - 1]) + 2 * (gray[k + 1] - gray[k - 1]) + (gray[k + w + 1] - gray[k + w - 1])
            let gy = (gray[k + w - 1] - gray[k - w - 1]) + 2 * (gray[k + w] - gray[k - w]) + (gray[k + w + 1] - gray[k - w + 1])
            let s = (gx * gx + gy * gy).squareRoot() / 8
            if s > 0.012 { strength[k] = s; angle[k] = atan2(gy, gx) }
        } }
        /// Only seeds that point roughly along one of the axes.
        func straight(_ a: Float) -> Bool { let q = abs(a.truncatingRemainder(dividingBy: .pi / 2)); return min(q, .pi / 2 - q) < 0.38 }
        let seeds = strength.indices.filter { strength[$0] > 0.02 && straight(angle[$0]) }.sorted { strength[$0] > strength[$1] }
        var used = [Bool](repeating: false, count: w * h), out: [Edge] = []
        let shortest = Double(max(w, h)) * 0.025
        for seed in seeds where !used[seed] {
            var region = [seed], at = 0, dir = SIMD2(cos(angle[seed]), sin(angle[seed])), sum = dir
            used[seed] = true
            while at < region.count {
                let k = region[at], x = k % w, y = k / w
                at += 1
                for j in max(y - 1, 0)...min(y + 1, h - 1) { for i in max(x - 1, 0)...min(x + 1, w - 1) {
                    let q = j * w + i
                    guard !used[q], strength[q] > 0 else { continue }
                    let v = SIMD2(cos(angle[q]), sin(angle[q]))
                    guard simd_dot(v, dir) > 0.94 else { continue }
                    used[q] = true; region.append(q); sum += v; dir = simd_normalize(sum)
                } }
            }
            guard region.count > Int(shortest) else { continue }
            // The line through the region, weighted by how strong the edge is.
            var c = SIMD2<Double>.zero, total = 0.0
            for k in region { let s = Double(strength[k]); c += SIMD2(Double(k % w), Double(k / w)) * s; total += s }
            c /= total
            var xx = 0.0, yy = 0.0, xy = 0.0
            for k in region { let d = SIMD2(Double(k % w), Double(k / w)) - c, s = Double(strength[k]); xx += d.x * d.x * s; yy += d.y * d.y * s; xy += d.x * d.y * s }
            let t = 0.5 * atan2(2 * xy, xx - yy), along = SIMD2(cos(t), sin(t)), across = SIMD2(-along.y, along.x)
            var lo = Double.infinity, hi = -lo, side = 0.0
            for k in region { let d = SIMD2(Double(k % w), Double(k / w)) - c, p = simd_dot(d, along); lo = min(lo, p); hi = max(hi, p); side += pow(simd_dot(d, across), 2) * Double(strength[k]) }
            let length = hi - lo, spread = (side / total).squareRoot()
            // A leaf or a fold is curved or short; a wall is long and thin.
            guard length > shortest, spread < max(1.6, length * 0.012), Double(region.count) > length * 0.8 else { continue }
            let p = c + along * lo + 0.5, q = c + along * hi + 0.5
            out.append(Edge(a: CGPoint(x: p.x, y: p.y), b: CGPoint(x: q.x, y: q.y), length: length))
        }
        return out
    }
}
