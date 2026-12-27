import Foundation
import Metal
import simd

/// Where the old sky ends, its colour, and how far it shines into what stands in front of it.
struct SkyShape: @unchecked Sendable {
    let low: Float, colour: SIMD3<Float>
    /// The colour of the old sky all over the photo, as it is close by.
    var old: Tex?
    /// What is behind its edge. Alpha: up to 1 for a sharp edge that is close, and up to 2 where the background is out of focus.
    var edge: Tex?
}

// Light mixes in proportion. A pixel at the edge of a roof is part sky and part roof, and exactly the part that is sky has to
// be exchanged. For that, the colours of both must be known. With a sharp edge they are a few pixels away. Behind a portrait
// taken with a wide lens, a roof fades into the sky over a tenth of the photo, so the way from the sky is followed at every spot.
extension SceneAnalysis {
    /// One value for every pixel, worked out on all cores.
    func each<T>(_ f: (Int) -> T) -> [T] {
        [T](unsafeUninitializedCapacity: width * height) { b, n in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: height) { y in for i in (y * width)..<((y + 1) * width) { b.initializeElement(at: i, to: f(i)) } }
            n = width * height
        }
    }
    /// The photo at this size as linear light, with what a RAW file holds above white.
    func light() -> [SIMD3<Float>] {
        if let pass = try? Pass(gpu), let t = try? engine.resize(pass, screen, to: CGSize(width: width, height: height)), let v = try? engine.floats(pass, t), v.count == width * height * 4 {
            return each { simd_max(SIMD3(v[$0 * 4], v[$0 * 4 + 1], v[$0 * 4 + 2]), .zero) }
        }
        return each { SIMD3<Float>(ColorMath.srgbToWork * ColorMath.decode(SIMD3<Double>(rgb[$0]))) }
    }

    /// From the mask of the sky, before it is made to follow the edges.
    func skyShape(_ m: [Float]) -> SkyShape {
        let C = light()
        var rows = [Int](repeating: 0, count: height), sum = SIMD3<Double>.zero, n = 0.0, total = 0
        for y in 0..<height { for x in 0..<width where m[y * width + x] > 0.9 {
            rows[y] += 1; total += 1
            if (x + y) % 7 == 0 { sum += SIMD3<Double>(C[y * width + x]); n += 1 }
        } }
        var left = Int(Double(total) * 0.985), low = height - 1
        for y in 0..<height { left -= rows[y]; if left <= 0 { low = y; break } }
        var s = SkyShape(low: Float(low + 1) / Float(height), colour: SIMD3<Float>(n > 0 ? sum / n : SIMD3(repeating: 1)))
        guard n > 0 else { return s }
        let long = Float(max(width, height)), on: [Float] = each { m[$0] > 0.5 ? 1 : 0 }, inner = blur(on, Int(long * 0.03)), deep = each { inner[$0] > 0.985 }
        let old = oldSky(C, on, deep, s.colour)
        s.old = small(old, 4); s.edge = edges(C, m, on, deep, old)
        return s
    }

    /// The old sky as it is around every spot, taken from inside it, where nothing on the ground shines in.
    private func oldSky(_ C: [SIMD3<Float>], _ on: [Float], _ deep: [Bool], _ mean: SIMD3<Float>) -> [SIMD3<Float>] {
        let long = Float(max(width, height)), inner = blur(on, max(Int(long * 0.008), 1))
        func around(_ r: Float, _ pick: (Int) -> Bool) -> [SIMD4<Float>] {
            blur4(blur4(each { pick($0) ? SIMD4(C[$0], 1) : .zero }, Int(long * r)), Int(long * r))
        }
        let a = around(0.05) { deep[$0] }, b = around(0.03) { inner[$0] > 0.985 }
        return each { i in let v = a[i] + b[i] * 0.03 + SIMD4(mean, 1) * 1e-4; return SIMD3(v.x, v.y, v.z) / v.w }
    }

    private func edges(_ C: [SIMD3<Float>], _ m: [Float], _ on: [Float], _ deep: [Bool], _ S: [SIMD3<Float>]) -> Tex? {
        let n = width * height, w = width, h = height, long = Float(max(w, h)), close = max(Int(long * 0.009), 2), far = max(Int(long * 0.020), 3)
        // Sharp edges: the ground close by, but not the edge itself, whose colour is already mixed.
        let mixed = blur(each { m[$0] > 0.3 ? 1 : 0 }, max(close / 2, 1)), beside = blur(on, close)
        let ground = blur4(blur4(each { m[$0] < 0.04 && mixed[$0] <= 0.02 ? SIMD4(C[$0], 1) : .zero }, far), far)

        // Edges out of focus. How far each pixel is from the old sky's colour, 0 is the sky itself.
        // A sky is often lighter in one place than in another; only what is much lighter, like a lit wall in the evening, is something else.
        let D = blur(blur(each { i in min(simd_length(simd_max(S[i] - C[i], .zero) + simd_max(C[i] - S[i] * 1.3, .zero)) / max(simd_length(S[i]), 1e-3), 1.5) }, 1), 1)
        let leaves = leafy(), body = person()
        // Nothing but sky. Some of it may be outside the mask, which often ends a little early.
        let start = each { on[$0] > 0 && (deep[$0] || D[$0] < 0.05) }, more = spread(from: start, Int(long * 0.05)) { D[$1] < 0.05 && body[$1] < 0.3 }, pure = each { more[$0] >= 0 }
        let from = nearest(pure, within: Int(long * 0.09)), smooth = blur4(blur4(each { SIMD4(C[$0], 1) }, 1), 1)
        let dark = blur4(blur4(each { i in
            guard !pure[i], body[i] < 0.3 else { return .zero }
            let a = D[i] * D[i], w = a * a * a * a
            return SIMD4(SIMD3(smooth[i].x, smooth[i].y, smooth[i].z) * w, w)
        }, far), far)
        var share = [Float](repeating: -1, count: n), way = [Float](repeating: 0, count: n)
        share.withUnsafeMutableBufferPointer { share in way.withUnsafeMutableBufferPointer { way in
            nonisolated(unsafe) let share = share, way = way
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let i = y * w + x, o = from[i]
                    if pure[i] || o.x == .max || body[i] > 0.5 { continue }
                    let v = SIMD2(Float(-o.x), Float(-o.y)), t = simd_length(v), u = v / t, start = SIMD2(Float(x), Float(y)) - v, d = D[i]
                    func at(_ s: Float) -> Int? { let p = start + u * s, a = Int(p.x.rounded()), b = Int(p.y.rounded()); return a >= 0 && b >= 0 && a < w && b < h ? b * w + a : nil }
                    // On the way here from the sky the colour must change slowly. One step that is much steeper than the way as a whole is a sharp edge.
                    var steep: Float = 0.003, last = D[at(0) ?? i], ok = true, s: Float = 0
                    while s < t { s = min(s + 1, t); if let k = at(s) { steep = max(steep, abs(D[k] - last)); last = D[k]; if steep * t > 2 * d { ok = false; break } } }
                    // Far from the sky a pixel must also look clearly different from it. Otherwise it is a white wall, or a gap that nobody can tell from one.
                    guard ok, d > 0.05 + 0.15 * (t / long - 0.015) / 0.030 else { continue }
                    // Further in the same direction, to where the sky no longer reaches.
                    var end = i, top = d, since: Float = 0
                    s = t
                    while s < t + long * 0.09, let k = at(s + 1), abs(D[k] - last) < steep * 2 + 0.02 {
                        s += 1; last = D[k]
                        if last > top + steep * 0.12 * (since + 1) { top = last; end = k; since = 0 } else { since += 1; if since > 4 + s * 0.12 { break } }
                    }
                    guard m[end] < 0.3 else { continue }                    // only a cloud
                    var G = SIMD3(smooth[end].x, smooth[end].y, smooth[end].z)
                    let c = SIMD3(smooth[i].x, smooth[i].y, smooth[i].z), f = dark[i]
                    if f.w > 1e-9 {
                        let k = SIMD3(f.x, f.y, f.z) / f.w, a = S[i] - k, b = S[i] - G, same = simd_dot(a, b) / max(simd_length(a) * simd_length(b), 1e-6)
                        if simd_length_squared(a) > simd_length_squared(b) { let t = min(max((same - 0.965) / 0.025, 0), 1); G += (k - G) * t }
                    }
                    let q = S[i] - G
                    var a = min(max(simd_dot(c - G, q) / max(simd_length_squared(q), 1e-4), 0), 1)
                    // Nothing is darker than black, so no more sky can be in a pixel than its darkest colour allows. Leaves are almost black in it.
                    let most = (c / simd_max(S[i], SIMD3(repeating: 1e-3))).min()
                    a = min(a, most); a += (min(max((most - 0.05) / 0.93, 0), 1) - a) * leaves[i]
                    share[i] = a; way[i] = t
                }
            }
        } }
        throughBlurredLeaves(&share, &way, C: smooth, S: S, D: D, leaves: leaves, pure: pure)

        // How wide the edges are around here. Sharp ones stay as they are.
        let wide = blur4(blur4(each { [share, way] in share[$0] >= 0 ? SIMD4(way[$0], 1, 0, 0) : .zero }, close), close)
        let soft = each { i -> Float in let v = wide[i], f = min(max(((v.y > 1e-4 ? v.x / v.y / long : 0) - 0.0040) / 0.0045, 0), 1); return f * f * (3 - 2 * f) }
        var px = [SIMD4<Float16>](repeating: .zero, count: n)
        if soft.contains(where: { $0 > 0 }) {
            // The shares were found one pixel at a time. Close together they must follow the colours, as light does. What was left out in between is filled in, but not across a sharp edge.
            let gap = max(Int(long * 0.012), 3), even = follow(share, pure, smooth, S, close), reach = spread(from: (0..<n).map { share[$0] >= 0 || pure[$0] }, gap) { abs(D[$1] - D[$0]) < 0.03 && body[$1] < 0.3 }
            // Where it ends without an edge, it fades out.
            let open = spread(from: reach.map { $0 < 0 }, gap * 3) { abs(D[$1] - D[$0]) < 0.03 && body[$0] < 0.3 }
            let behind = each { i in reach[i] >= 0 && !pure[i] ? SIMD4(simd_max(SIMD3(smooth[i].x, smooth[i].y, smooth[i].z) - S[i] * even[i], .zero), 1 - even[i]) : SIMD4<Float>.zero }
            let b1 = blur4(behind, 2), b2 = blur4(blur4(behind, close), close)
            for i in 0..<n where reach[i] >= 0 && soft[i] > 0 && !(on[i] > 0 && deep[i]) {
                var v = b1[i] + b2[i] * 0.02
                let f = open[i] < 0 ? 1 : min(max(Float(Int(open[i]) - gap) / Float(gap * 2), 0), 1)
                if v.w <= 1e-6 { v = SIMD4(.zero, 1) }                    // nothing but sky around
                do { px[i] = SIMD4(Float16(v.x / v.w), Float16(v.y / v.w), Float16(v.z / v.w), Float16(f * f * (3 - 2 * f) * soft[i])) }
            }
        }
        let found = px
        return texture(each { i in
            let p = found[i]
            guard beside[i] > 0.002, ground[i].w > 1e-4 else { return SIMD4(p.x, p.y, p.z, p.w * 2) }
            let g = ground[i] / ground[i].w, s = Float(p.w), a = min(beside[i] * 3.2, 1), c = SIMD3(g.x, g.y, g.z) * (1 - s) + SIMD3<Float>(SIMD3(p.x, p.y, p.z)) * s
            return SIMD4(Float16(c.x), Float16(c.y), Float16(c.z), Float16(a * (1 - s) + 2 * s))
        }, w, h)
    }

    /// Blurred leaves let the sky through far into a tree. It is followed there from gap to gap.
    private func throughBlurredLeaves(_ share: inout [Float], _ way: inout [Float], C: [SIMD4<Float>], S: [SIMD3<Float>], D: [Float], leaves: [Float], pure: [Bool]) {
        let far = Int(Float(max(width, height)) * 0.22)
        func seen(_ i: Int) -> Float { min(max(((SIMD3(C[i].x, C[i].y, C[i].z) / simd_max(S[i], SIMD3(repeating: 1e-3))).min() - 0.05) / 0.93, 0), 1) }
        let gate = share, length = way
        let steps = spread(from: (0..<(width * height)).map { leaves[$0] > 0.5 && (pure[$0] || gate[$0] > 0.15 && length[$0] > 10) }, far) { leaves[$1] > 0.5 && abs(D[$1] - D[$0]) < 0.035 && seen($1) > 0.10 }
        for i in 0..<(width * height) where steps[i] > 0 && share[i] < 0 && !pure[i] { share[i] = seen(i) * min(1, 4 * (1 - Float(steps[i]) / Float(far))); way[i] = Float(steps[i]) + 12 }
    }

    /// Makes the shares follow the colours around them: in every small area they become a straight function of the colour.
    private func follow(_ share: [Float], _ pure: [Bool], _ C: [SIMD4<Float>], _ S: [SIMD3<Float>], _ r: Int) -> [Float] {
        func seen(_ i: Int) -> SIMD3<Float> { simd_min(SIMD3(C[i].x, C[i].y, C[i].z) / simd_max(S[i], SIMD3(repeating: 1e-3)), SIMD3(repeating: 2)) }
        func known(_ i: Int) -> Float { pure[i] ? 1 : share[i] }
        let a = blur4(each { i in known(i) >= 0 ? SIMD4(seen(i), 1) : .zero }, r)
        let b = blur4(each { i in let p = known(i); return p >= 0 ? SIMD4(seen(i) * p, p) : .zero }, r)
        let c = blur4(each { i in guard known(i) >= 0 else { return .zero }; let v = seen(i); return SIMD4(v.x * v.x, v.x * v.y, v.x * v.z, 0) }, r)
        let d = blur4(each { i in guard known(i) >= 0 else { return .zero }; let v = seen(i); return SIMD4(v.y * v.y, v.y * v.z, v.z * v.z, 0) }, r)
        let fit = blur4(each { i -> SIMD4<Float> in
            guard a[i].w > 1e-4 else { return .zero }
            let k = 1 / a[i].w, u = SIMD3(a[i].x, a[i].y, a[i].z) * k, p = b[i].w * k, q = SIMD3(b[i].x, b[i].y, b[i].z) * k - u * p, e: Float = 6e-4
            let xx = c[i].x * k - u.x * u.x + e, xy = c[i].y * k - u.x * u.y, xz = c[i].z * k - u.x * u.z, yy = d[i].x * k - u.y * u.y + e, yz = d[i].y * k - u.y * u.z, zz = d[i].z * k - u.z * u.z + e
            let g = simd_float3x3(columns: (SIMD3(xx, xy, xz), SIMD3(xy, yy, yz), SIMD3(xz, yz, zz))).inverse * q
            return SIMD4(g, p - simd_dot(g, u)) * a[i].w
        }, r), sure = blur(each { a[$0].w > 1e-4 ? a[$0].w : 0 }, r)
        return each { i in
            guard sure[i] > 1e-5 else { return max(share[i], 0) }
            let k = fit[i] / sure[i], v = seen(i)
            return min(max(simd_dot(SIMD3(k.x, k.y, k.z), v) + k.w, 0), 1, v.min())
        }
    }

    /// How many steps each pixel is away from the marked ones, going only where `may` allows the step from one pixel to the next. -1: not reached.
    func spread(from on: [Bool], _ far: Int, _ may: (Int, Int) -> Bool) -> [Int32] {
        let w = width, h = height
        var out = on.map { $0 ? Int32(0) : -1 }, now: [Int] = []
        for y in 0..<h { for x in 0..<w { let i = y * w + x; if on[i], x > 0 && !on[i - 1] || x < w - 1 && !on[i + 1] || y > 0 && !on[i - w] || y < h - 1 && !on[i + w] { now.append(i) } } }
        for d in 1...max(far, 1) {
            var next: [Int] = []
            for i in now { let x = i % w, y = i / w
                if x > 0, out[i - 1] < 0, may(i, i - 1) { out[i - 1] = Int32(d); next.append(i - 1) }
                if x < w - 1, out[i + 1] < 0, may(i, i + 1) { out[i + 1] = Int32(d); next.append(i + 1) }
                if y > 0, out[i - w] < 0, may(i, i - w) { out[i - w] = Int32(d); next.append(i - w) }
                if y < h - 1, out[i + w] < 0, may(i, i + w) { out[i + w] = Int32(d); next.append(i + w) }
            }
            if next.isEmpty { break }
            now = next
        }
        return out
    }

    /// The way to the nearest marked pixel, for every pixel that has one within reach.
    private func nearest(_ on: [Bool], within r: Int) -> [SIMD2<Int32>] {
        let w = width, h = height, none = SIMD2<Int32>(.max, .max)
        var o = on.map { $0 ? SIMD2<Int32>.zero : none }
        o.withUnsafeMutableBufferPointer { o in
            func look(_ i: Int, _ k: Int, _ dx: Int32, _ dy: Int32) {
                let a = o[k]; guard a.x != .max else { return }
                let c = SIMD2(a.x + dx, a.y + dy), b = o[i]
                if b.x == .max || c.x * c.x + c.y * c.y < b.x * b.x + b.y * b.y { o[i] = c }
            }
            for y in 0..<h {
                for x in 0..<w { let i = y * w + x; if x > 0 { look(i, i - 1, -1, 0) }; if y > 0 { look(i, i - w, 0, -1); if x > 0 { look(i, i - w - 1, -1, -1) }; if x < w - 1 { look(i, i - w + 1, 1, -1) } } }
                for x in stride(from: w - 2, through: 0, by: -1) { look(y * w + x, y * w + x + 1, 1, 0) }
            }
            for y in stride(from: h - 1, through: 0, by: -1) {
                for x in stride(from: w - 1, through: 0, by: -1) { let i = y * w + x; if x < w - 1 { look(i, i + 1, 1, 0) }; if y < h - 1 { look(i, i + w, 0, 1); if x > 0 { look(i, i + w - 1, -1, 1) }; if x < w - 1 { look(i, i + w + 1, 1, 1) } } }
                for x in 1..<max(w, 2) where x < w { look(y * w + x, y * w + x - 1, -1, 0) }
            }
            let far = Int32(r * r)
            for i in 0..<(w * h) where o[i].x != .max && o[i].x * o[i].x + o[i].y * o[i].y > far { o[i] = none }
        }
        return o
    }

    func texture(_ px: [SIMD4<Float16>], _ w: Int, _ h: Int) -> Tex? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 8)
        return Tex(shared: t)
    }
    /// Every so many pixels are enough for something that changes slowly.
    private func small(_ v: [SIMD3<Float>], _ k: Int) -> Tex? {
        let w = max(width / k, 1), h = max(height / k, 1)
        var px = [SIMD4<Float16>](repeating: .zero, count: w * h)
        for y in 0..<h { for x in 0..<w { let c = v[min((2 * y + 1) * height / (2 * h), height - 1) * width + min((2 * x + 1) * width / (2 * w), width - 1)]; px[y * w + x] = SIMD4(Float16(c.x), Float16(c.y), Float16(c.z), 1) } }
        return texture(px, w, h)
    }
}
