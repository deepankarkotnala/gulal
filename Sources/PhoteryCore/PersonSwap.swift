import CoreGraphics
import Foundation
import Vision
import simd

/// Takes one person over from another shot.
///
/// The person and the wall behind them are two layers, because they don't move together from one shot to the next. The wall is always the main shot's own; only where
/// the old head was in front of it, the other shots help out. At the edge of the hair just the share of wall in each pixel is exchanged, so every single hair stays.
/// Below the chin a seam runs through the shoulders, along the way where both shots look the same.
extension GroupShot {
    /// Who is where around one face in one shot.
    final class Cut: @unchecked Sendable {
        private let x: Float, y: Float, kx: Float, ky: Float, w: Int, h: Int, all: [UInt8], other: [UInt8]
        /// `face` as fractions of the shot.
        init?(_ s: Sheet, _ face: CGRect) {
            let F = face.width * CGFloat(s.w), c = CGPoint(x: face.midX * CGFloat(s.w), y: face.midY * CGFloat(s.h))
            let r = CGRect(x: c.x - F * 2.6, y: c.y - F * 2.6, width: F * 5.2, height: F * 6).intersection(CGRect(x: 0, y: 0, width: s.w, height: s.h)).integral
            guard r.width > 30, r.height > 30, let cg = s.picture.cropping(to: r) else { return nil }
            let people = VNGeneratePersonSegmentationRequest(), single = VNGeneratePersonInstanceMaskRequest()
            people.qualityLevel = .accurate; people.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
            try? handler.perform([people]); try? handler.perform([single])
            func read(_ b: CVPixelBuffer) -> (Int, Int, [UInt8])? {
                CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
                guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent8, let p = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return nil }
                return (W, H, (0..<(W * H)).map { p[$0 / W * row + $0 % W] })
            }
            guard let b = people.results?.first?.pixelBuffer, let (W, H, m) = read(b) else { return nil }
            // Half of that size is still finer than the shot.
            let w = W / 2, h = H / 2
            all = [UInt8](unsafeUninitializedCapacity: w * h) { o, n in for j in 0..<h { for i in 0..<w { let k = j * 2 * W + i * 2; o[j * w + i] = UInt8((Int(m[k]) + Int(m[k + 1]) + Int(m[k + W]) + Int(m[k + W + 1]) + 2) / 4) } }; n = w * h }
            var away = [UInt8](repeating: 0, count: w * h)
            if let b = single.results?.first?.instanceMask, let (U, V, l) = read(b) {
                // Whose face it is follows from the middle of the face.
                var votes = [Int](repeating: 0, count: 256)
                let f = CGRect(x: c.x - F * 0.3, y: c.y - F * 0.35, width: F * 0.6, height: F * 0.7)
                for j in max(Int((f.minY - r.minY) / r.height * CGFloat(V)), 0)..<max(min(Int((f.maxY - r.minY) / r.height * CGFloat(V)), V), 1) { for i in max(Int((f.minX - r.minX) / r.width * CGFloat(U)), 0)..<max(min(Int((f.maxX - r.minX) / r.width * CGFloat(U)), U), 1) { votes[Int(l[j * U + i])] += 1 } }
                votes[0] = 0
                if let me = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[me] > 0 {
                    var who = [UInt8](repeating: 0, count: w * h); for i in 0..<(w * h) { who[i] = l[(i / w) * V / h * U + (i % w) * U / w] }
                    // These labels are rough and end a little before the people do. The rim belongs to whoever is nearest, or a thin line of a neighbour would come along.
                    var edge = (0..<(w * h)).filter { i in who[i] != 0 && (i % w > 0 && who[i - 1] == 0 || i % w < w - 1 && who[i + 1] == 0 || i >= w && who[i - w] == 0 || i < w * (h - 1) && who[i + w] == 0) }
                    for _ in 0..<max(w / 30, 6) where !edge.isEmpty {
                        var next: [Int] = []
                        for i in edge { for o in [i % w > 0 ? i - 1 : i, i % w < w - 1 ? i + 1 : i, i >= w ? i - w : i, i < w * (h - 1) ? i + w : i] where who[o] == 0 && all[o] > 2 { who[o] = who[i]; next.append(o) } }
                        edge = next
                    }
                    // Where two people meet, their own masks are more exact than these labels.
                    if who.contains(where: { $0 != 0 && Int($0) != me }), let o = single.results?.first {
                        func soft(_ n: IndexSet) -> (Int, Int, [Float])? {
                            guard !n.isEmpty, let b = try? o.generateScaledMaskForImage(forInstances: n, from: handler), CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent32Float else { return nil }
                            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                            let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b) / 4
                            guard W > 1, H > 1, let p = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: Float.self) else { return nil }
                            return (W, H, (0..<(W * H)).map { p[$0 / W * row + $0 % W] })
                        }
                        let mine = soft(o.allInstances.intersection(IndexSet(integer: me))), rest = soft(o.allInstances.subtracting(IndexSet(integer: me)))
                        for i in 0..<(w * h) where who[i] != 0 {
                            let label: Float = Int(who[i]) != me ? 1 : 0
                            guard let mine, let rest else { away[i] = UInt8(label * 255); continue }
                            let u = (Float(i % w) + 0.5) / Float(w), v = (Float(i / w) + 0.5) / Float(h)
                            func value(_ m: (Int, Int, [Float])) -> Float { min(max(GroupShot.between(m.2, m.0, m.1, u * Float(m.0) - 0.5, v * Float(m.1) - 0.5), 0), 1) }
                            let a = value(mine), b = value(rest)
                            away[i] = UInt8(min((b + 0.05 * label) / (a + b + 0.05), 1) * 255)
                        }
                    }
                }
            }
            other = away; self.w = w; self.h = h
            x = Float(r.minX); y = Float(r.minY); kx = Float(w) / Float(r.width); ky = Float(h) / Float(r.height)
        }
        /// For tests: told for every pixel of the shot.
        init(_ w: Int, _ h: Int, _ who: (Float, Float) -> SIMD2<Float>) {
            let v = (0..<(w * h)).map { who(Float($0 % w) + 0.5, Float($0 / w) + 0.5) }
            all = v.map { UInt8(min(max($0.x, 0), 1) * 255) }; other = v.map { UInt8(min(max($0.y, 0), 1) * 255) }
            self.w = w; self.h = h; x = 0; y = 0; kx = 1; ky = 1
        }
        /// How much of a person is at this place of the shot, and how much of that is somebody else.
        func at(_ p: SIMD2<Float>) -> SIMD2<Float> {
            let u = (p.x - x) * kx - 0.5, v = (p.y - y) * ky - 0.5
            guard u > -1, v > -1, u < Float(w), v < Float(h) else { return .zero }
            let s = min(max(u, 0), Float(w) - 1.001), t = min(max(v, 0), Float(h) - 1.001), i = Int(s), j = Int(t), a = s - Float(i), b = t - Float(j), k = j * w + i
            func mix(_ m: [UInt8]) -> Float { ((Float(m[k]) * (1 - a) + Float(m[k + 1]) * a) * (1 - b) + (Float(m[k + w]) * (1 - a) + Float(m[k + w + 1]) * a) * b) / 255 }
            return SIMD2(mix(all), mix(other))
        }
    }

    /// Shows display values with that much more light, for each colour on its own.
    struct Tint: Sendable {
        private let t: [SIMD3<Float>], plain: Bool
        /// A little table instead of the exact curve: it is asked millions of times.
        init(_ gain: SIMD3<Float>) {
            plain = simd_length(gain - .one) < 1e-4
            t = (0...2600).map { SIMD3<Float>(ColorMath.encode(ColorMath.decode(SIMD3<Double>(repeating: Double($0) / 1000)) * SIMD3<Double>(gain))) }
        }
        func callAsFunction(_ v: SIMD3<Float>) -> SIMD3<Float> {
            if plain { return v }
            return t.withUnsafeBufferPointer { t in
                func one(_ v: Float, _ c: Int) -> Float { let p = min(max(v, 0), 2.599) * 1000, i = Int(p), a = t[i][c]; return a + (t[i + 1][c] - a) * (p - Float(i)) }
                return SIMD3(one(v.x, 0), one(v.y, 1), one(v.z, 2))
            }
        }
    }

    /// The wall as another shot shows it, laid exactly over the main shot.
    struct Wall: Sendable {
        let shot: Int, from: [SIMD2<Float>], share: [Float], tint: Tint, tone: [SIMD3<Float>]
        /// Where its maps lie in those of the patch, and their size.
        var x = 0, y = 0, w: Int, h: Int
        /// Only the part where it shows something: most shots help out in a narrow strip. Nothing at all: nil.
        var cropped: Wall? {
            var x0 = w, y0 = h, x1 = -1, y1 = -1
            for j in 0..<h { for i in 0..<w where share[j * w + i] > 0 { x0 = min(x0, i); x1 = max(x1, i); y0 = min(y0, j); y1 = j } }
            guard x1 >= x0 else { return nil }
            x0 = max(x0 - 2, 0); y0 = max(y0 - 2, 0); x1 = min(x1 + 2, w - 1); y1 = min(y1 + 2, h - 1)
            func part<T>(_ v: [T]) -> [T] { (y0...y1).flatMap { v[($0 * w + x0)...($0 * w + x1)] } }
            return Wall(shot: shot, from: part(from), share: part(share), tint: tint, tone: part(tone), x: x + x0, y: y + y0, w: x1 - x0 + 1, h: y1 - y0 + 1)
        }
        /// A place of the patch in these maps, if they reach there.
        func inside(_ q: SIMD2<Float>) -> SIMD2<Float>? {
            let t = SIMD2(q.x - Float(x), q.y - Float(y))
            return t.x > -1 && t.y > -1 && t.x < Float(w) && t.y < Float(h) ? t : nil
        }
    }
    /// One person, ready to be laid into the main shot. All maps have the same size and cover the rectangle around them.
    final class Patch: @unchecked Sendable {
        let main: Int, shot: Int
        /// Where the maps lie in the main shot, how many of their pixels one pixel of it is, and how wide the face is in them.
        let x: Float, y: Float, zoom: Float, w: Int, h: Int, face: Float
        // The person: where they come from in the other shot, how much of them there is, where that is certain, and the colour of the rim.
        let from: [SIMD2<Float>], matte: [Float], inner: [Float], outer: [Float], follow: [SIMD4<Float>], rim: [SIMD3<Float>], tint: Tint
        // The wall: how much of it the main shot shows, who helps out, and what nobody knows. `behind` leads from a pixel of the person to the place of the main shot
        // that shows the wall behind it, and `haze` is what the light there differs by.
        let own: [Float], walls: [Wall], gap: [Float], behind: [SIMD2<Float>], haze: [SIMD3<Float>]
        /// Where the main shot itself shows people who must not be continued into a gap.
        let people: [Float]
        /// Somebody else who stands right behind them in the other shot, and isn't taken along: the colour there, and how near they are. Empty if there is nobody.
        fileprivate(set) var next: [SIMD4<Float>] = []
        /// How much shows, and the tone that is added to the person.
        fileprivate(set) var share: [Float] = [], tone: [SIMD3<Float>] = [], hole: [Bool] = []
        /// How different both shots are along the seam: 0.02 can't be seen, 0.08 can.
        fileprivate(set) var misfit: Float = 1
        init(main: Int, shot: Int, x: Float, y: Float, zoom: Float, w: Int, h: Int, face: Float, from: [SIMD2<Float>], matte: [Float], inner: [Float], outer: [Float], follow: [SIMD4<Float>], rim: [SIMD3<Float>], tint: Tint, own: [Float], walls: [Wall], gap: [Float], behind: [SIMD2<Float>], haze: [SIMD3<Float>], people: [Float]) {
            self.main = main; self.shot = shot; self.x = x; self.y = y; self.zoom = zoom; self.w = w; self.h = h; self.face = face; self.from = from; self.matte = matte; self.inner = inner; self.outer = outer; self.follow = follow; self.rim = rim; self.tint = tint
            self.own = own; self.walls = walls; self.gap = gap; self.behind = behind; self.haze = haze; self.people = people
        }
        /// Only what is needed for drawing.
        fileprivate func trimmed(margin m: Int) -> Patch {
            var x0 = w, y0 = h, x1 = -1, y1 = -1
            for j in 0..<h { for i in 0..<w where share[j * w + i] > 0 { x0 = min(x0, i); x1 = max(x1, i); y0 = min(y0, j); y1 = j } }
            guard x1 >= x0 else { return self }
            x0 = max(x0 - m, 0); y0 = max(y0 - m, 0); x1 = min(x1 + m, w - 1); y1 = min(y1 + m, h - 1)
            let W = x1 - x0 + 1, H = y1 - y0 + 1
            func part<T>(_ v: [T]) -> [T] { v.isEmpty ? [] : (y0...y1).flatMap { v[($0 * w + x0)...($0 * w + x1)] } }
            let p = Patch(main: main, shot: shot, x: x + Float(x0) / zoom, y: y + Float(y0) / zoom, zoom: zoom, w: W, h: H, face: face, from: part(from), matte: part(matte), inner: part(inner), outer: part(outer), follow: part(follow), rim: part(rim), tint: tint,
                          own: part(own), walls: walls.compactMap { Wall(shot: $0.shot, from: part($0.from), share: part($0.share), tint: $0.tint, tone: part($0.tone), w: W, h: H).cropped }, gap: part(gap), behind: part(behind), haze: part(haze), people: part(people))
            p.share = part(share); p.tone = part(tone); p.hole = part(hole); p.misfit = misfit; p.next = part(next)
            return p
        }
        /// The shots it is made of, besides the main one.
        var shots: [Int] { [shot] + walls.map(\.shot).filter { $0 != shot } }
        /// The part of the main shot it changes, in pixels of its working size.
        var area: CGRect {
            var x0 = w, y0 = h, x1 = -1, y1 = -1
            for j in 0..<h { for i in 0..<w where share[j * w + i] > 0 { x0 = min(x0, i); x1 = max(x1, i); y0 = min(y0, j); y1 = j } }
            guard x1 >= x0 else { return .null }
            return CGRect(x: CGFloat(x + Float(x0 - 1) / zoom), y: CGFloat(y + Float(y0 - 1) / zoom), width: CGFloat(Float(x1 - x0 + 3) / zoom), height: CGFloat(Float(y1 - y0 + 3) / zoom))
        }
    }

    /// Colours of a shot at a place given in pixels of its working size, as display values.
    typealias Colours = (_ shot: Int, _ at: SIMD2<Float>) -> SIMD3<Float>

    /// Works out the finished colours, at any size.
    struct Painter {
        let p: Patch, look: Colours
        /// What was filled in, because no shot shows it. In pixels of the maps: where it begins, and how many of its pixels one of theirs is.
        var filled: (at: SIMD2<Float>, k: Float, w: Int, h: Int, c: [SIMD3<Float>])?

        private static let beside: [(Float, Float)] = [(0.4, 0), (-0.4, 0), (0, 0.4), (0, -0.4), (0.3, 0.3), (-0.3, 0.3), (0.3, -0.3), (-0.3, -0.3), (0.8, 0), (-0.8, 0), (0, 0.8), (0, -0.8),
                                                       (1.5, 0), (-1.5, 0), (0, 1.5), (0, -1.5), (1.1, 1.1), (-1.1, 1.1), (1.1, -1.1), (-1.1, -1.1)]
        /// A place in the maps, in the main shot.
        func place(_ q: SIMD2<Float>) -> SIMD2<Float> { SIMD2(p.x + (q.x + 0.5) / p.zoom, p.y + (q.y + 0.5) / p.zoom) }
        /// The wall as it looks without this person.
        func wall(_ q: SIMD2<Float>) -> SIMD3<Float> {
            let q = simd_clamp(q, .zero, SIMD2(Float(p.w - 1), Float(p.h - 1)))
            var sum = SIMD3<Float>.zero, n: Float = 0
            let own = between(p.own, p.w, p.h, q.x, q.y), gap = filled == nil ? 0 : between(p.gap, p.w, p.h, q.x, q.y)
            if own > 0.002 { sum += look(p.main, place(q)) * own; n += own }
            if own < 0.998, gap < 0.998 { for v in p.walls { guard let t = v.inside(q) else { continue }; let s = between(v.share, v.w, v.h, t.x, t.y); if s > 0.002 { sum += (v.tint(look(v.shot, Motion.at(v.from, v.w, v.h, t.x, t.y))) + between(v.tone, v.w, v.h, t.x, t.y)) * s; n += s } } }
            if n < 0.002, gap < 0.002 { return look(p.main, place(q)) }
            if n > 0.002 { sum /= n }
            guard gap > 0.002, let f = filled else { return sum }
            let t = (q - f.at) * f.k, inside = t.x > -1 && t.y > -1 && t.x < Float(f.w) && t.y < Float(f.h)
            guard inside else { return n > 0.002 ? sum : look(p.main, place(q)) }
            let c = between(f.c, f.w, f.h, t.x, t.y)
            return n > 0.002 ? sum + (c - sum) * gap : c
        }
        /// How much of that is nothing but the main shot's own pixel at this place.
        func kept(_ q: SIMD2<Float>) -> Float {
            let q = simd_clamp(q, .zero, SIMD2(Float(p.w - 1), Float(p.h - 1))), own = between(p.own, p.w, p.h, q.x, q.y), gap = filled == nil ? 0 : between(p.gap, p.w, p.h, q.x, q.y)
            var n = own > 0.002 ? own : 0
            if own < 0.998, gap < 0.998 { for v in p.walls { guard let t = v.inside(q) else { continue }; let s = between(v.share, v.w, v.h, t.x, t.y); if s > 0.002 { n += s } } }
            var here = false
            if gap > 0.002, let f = filled { let t = (q - f.at) * f.k; here = t.x > -1 && t.y > -1 && t.x < Float(f.w) && t.y < Float(f.h) }
            return n > 0.002 ? (own > 0.002 ? own / n : 0) * (here ? 1 - gap : 1) : here ? 0 : 1
        }
        /// The finished colour at a place in the maps.
        func callAsFunction(_ q: SIMD2<Float>) -> SIMD3<Float> { let v = colour(q, split(q)); return SIMD3(v.x, v.y, v.z) }
        /// How much of a pixel is the person, and how much of what isn't wall is kept.
        func split(_ q: SIMD2<Float>) -> SIMD2<Float> {
            let near = between(p.outer, p.w, p.h, q.x, q.y)
            if near < 0.002 { return .zero }
            let sure = between(p.inner, p.w, p.h, q.x, q.y)
            if sure > 0.998 { return .one }
            let c = p.tint(look(p.shot, Motion.at(p.from, p.w, p.h, q.x, q.y))), (old, d, at, next) = past(q, c)
            // In front of somebody else, what differs from their clothes on average may just as well be a fold.
            let there = between(p.matte, p.w, p.h, q.x, q.y), evidence = rise(d, 0.035, 0.10) * (1 - next)
            // By the wall if that is known and different enough, else by the outline that follows the colours.
            let k = Motion.at(p.follow, p.w, p.h, q.x, q.y), byColour = min(max(simd_dot(SIMD3(k.x, k.y, k.z), c) + k.w, 0), 1)
            let e = between(p.rim, p.w, p.h, q.x, q.y) - old, l = simd_length_squared(e), byWall = min(max(simd_dot(c - old, e) / max(l, 1e-5), 0), 1)
            let trust = rise(l.squareRoot(), 0.12, 0.30) * (1 - between(p.gap, p.w, p.h, min(max(at.x, 0), Float(p.w - 1)), min(max(at.y, 0), Float(p.h - 1))) * (1 - next))
            var part = byColour + (byWall - byColour) * trust
            part = max(part, Self.least(c, old) * (1 - next))
            part *= max(evidence, rise(there, 0.05, 0.4))
            part = min(max(part, sure), near)
            return SIMD2(part, max(max(evidence, rise(part, 0.05, 0.3)) * near, sure))
        }
        /// The wall that is mixed into this pixel in the other shot, how much the pixel differs from it, and where the main shot has it. The last value: how much of it is somebody else instead.
        private func past(_ q: SIMD2<Float>, _ c: SIMD3<Float>) -> (SIMD3<Float>, Float, SIMD2<Float>, Float) {
            let at = q + Motion.at(p.behind, p.w, p.h, q.x, q.y), haze = between(p.haze, p.w, p.h, q.x, q.y)
            var old = wall(at) + haze, d = simd_length(c - old)
            let next = p.next.isEmpty ? .zero : Motion.at(p.next, p.w, p.h, q.x, q.y)
            if next.w > 0.002 { old += (SIMD3(next.x, next.y, next.z) - old) * next.w; return (old, simd_length(c - old), at, next.w) }
            // Whatever isn't the wall that is known to be there belongs to the person. A line that only lies a little beside its place doesn't count.
            if d > 0.03 { for (x, y) in Self.beside { let v = wall(at + SIMD2(x, y)) + haze, e = simd_length(c - v); if e < d { d = e; old = v } } }
            return (old, d, at, 0)
        }
        /// The colour, and how much of it is the person.
        func colour(_ q: SIMD2<Float>, _ s: SIMD2<Float>) -> SIMD4<Float> {
            if s.x < 0.002, s.y < 0.002 { return SIMD4(wall(q), 0) }
            let c = p.tint(look(p.shot, Motion.at(p.from, p.w, p.h, q.x, q.y))), tone = p.tone.isEmpty ? .zero : between(p.tone, p.w, p.h, q.x, q.y)
            if s.x > 0.998, s.y > 0.998 { return SIMD4(c + tone, 1) }
            let new = wall(q), (old, _, _, next) = past(q, c), part = max(s.x, Self.least(c, old) * s.y * (1 - next))
            var v = new + (c - old) * s.y + (old - new) * part
            // In front of somebody else, the average of their clothes isn't exact enough to be taken out of a mixed pixel. The colour of the rim itself is.
            if next > 0.002, part < 0.998 { let rim = between(p.rim, p.w, p.h, q.x, q.y); v += (new * (1 - part) + (rim + (c - rim) * rise(part, 0.75, 1)) * part - v) * next }
            return SIMD4(v + tone * part, part)
        }
        /// No more wall can be in a pixel than the pixel itself is bright, and the same for what it lacks to white. The rest has to be the person.
        private static func least(_ c: SIMD3<Float>, _ old: SIMD3<Float>) -> Float {
            let less = SIMD3<Float>.one - (c + 0.03) / simd_max(old + 0.03, SIMD3(repeating: 0.03)), more = SIMD3<Float>.one - (1.03 - c) / simd_max(1.03 - old, SIMD3(repeating: 0.03))
            return min(max(less.max(), more.max(), 0), 1)
        }
    }

    // MARK: Finding out how it fits

    /// `complete` also asks the remaining shots for what neither of the two shows. That isn't needed to find out how well somebody fits.
    /// `byOutline`: how the person moved is measured on their outline as well. That helps with plain clothes, but folds and patterns alone are more exact.
    func work(_ person: Int, _ n: Int, _ main: Int, complete: Bool = true, byOutline: Bool = false) -> Patch? {
        guard n != main, people.indices.contains(person), let here = people[person].looks[main], let there = people[person].looks[n], let mask = cut(person, main), let maskThere = cut(person, n) else { return nil }
        let A = sheet(main), B = sheet(n), across = lead(from: main, to: n)
        let face = Float(here.box.width) * Float(A.w), c = SIMD2(Float(here.box.midX) * Float(A.w), Float(here.box.midY) * Float(A.h))
        let zoom = min(1, 150 / face), F = face * zoom, x0 = max(c.x - face * 2.0, 0), x1 = min(c.x + face * 2.0, Float(A.w)), y0 = max(c.y - face * 2.1, 0), y1 = min(c.y + face * 2.9, Float(A.h))
        let w = Int((x1 - x0) * zoom), h = Int((y1 - y0) * zoom), count = w * h
        guard w > 40, h > 40, F > 18 else { return nil }
        func xy(_ i: Int) -> SIMD2<Float> { SIMD2(Float(i % w), Float(i / w)) }
        func place(_ q: SIMD2<Float>) -> SIMD2<Float> { SIMD2(x0 + (q.x + 0.5) / zoom, y0 + (q.y + 0.5) / zoom) }
        /// From a place in the maps, with fractions, to the other shot.
        func over(_ q: SIMD2<Float>) -> SIMD2<Float> { Self.apply(across, place(q)) }
        let size = 1 / zoom, mid = SIMD2((c.x - x0) * zoom - 0.5, (c.y - y0) * zoom - 0.5)
        let a = grid(w, h) { A.at(place(xy($0)), size) }, plain = grid(w, h) { B.at(over(xy($0)), size) }
        // Who is where. The people and the wall move by themselves, and are measured one without the other.
        // Single hairs on somebody else's shoulder may stay: they are thin, and what is behind them is real.
        let now = grid(w, h) { mask.at(place(xy($0))) }, mine = now.map { $0.x * (1 - rise($0.y, 0.3, 0.6)) }, both = grid(w, h) { maskThere.at(over(xy($0))) }, theirMask = both.map { $0.x }
        let (flow, sure) = byOutline ? Motion.flow(Self.silhouette(a, now.map { $0.x }, w, h, F), Self.silhouette(plain, theirMask, w, h, F), w, h)
            : Motion.flow(a.map(Self.grey), plain.map(Self.grey), w, h, use: (now.map { $0.x > 0.9 ? 1 : 0 }, theirMask.map { $0 > 0.9 ? 1 : 0 }))
        let moved = grid(w, h) { i in B.at(over(xy(i) + flow[i]), size) }
        // How much brighter or warmer the main shot is.
        guard let onWall = Self.gain(a, plain, { now[$0].x < 0.03 && theirMask[$0] < 0.03 }) ?? Self.gain(a, plain, { _ in true }) else { return nil }
        let wallTint = Tint(onWall), tint = Self.gain(a, moved, { mine[$0] > 0.9 && sure[$0] > 0.002 }).map(Tint.init) ?? wallTint
        // How the wall lies is taken from where nobody is, and carried on behind the people.
        let still = wall(a, plain, now.map { $0.x < 0.03 ? 1 : 0 }, theirMask.map { $0 < 0.03 ? 1 : 0 }, wallTint, w, h, F)
        func matches(_ i: Int) -> Float { let d = simd_length(Self.opponent(a[i]) - Self.opponent(tint(moved[i]))) / 0.09; return 1 / (1 + d * d * d * d) }

        // The head goes with the shoulders it sits on. How they moved is found from the neck and the shoulders alone, as one turn, one size and one shift.
        func motion(_ to: [SIMD2<Float>], _ pick: (Int, SIMD2<Float>) -> Float) -> (SIMD4<Float>, Float) {
            var k = SIMD4<Float>(1, 0, 0, 0), rest: Float = 0, weight: [(SIMD2<Float>, SIMD2<Float>, Float)] = []
            for i in stride(from: 0, to: count, by: 3) { let p = xy(i), v = pick(i, (p - mid) / F); if v > 0.02 { weight.append((p - mid, p + to[i] - mid, v)) } }
            guard weight.reduce(0, { $0 + $1.2 }) > F * F * 0.02 else { return (k, 9) }
            var trust = weight.map { $0.2 }
            for _ in 0..<6 {
                var n: Float = 0, mp = SIMD2<Float>.zero, mq = mp
                for (j, v) in weight.enumerated() { n += trust[j]; mp += v.0 * trust[j]; mq += v.1 * trust[j] }
                mp /= max(n, 1e-6); mq /= max(n, 1e-6)
                var s: Float = 1e-3, d: Float = 0, e: Float = 0
                for (j, v) in weight.enumerated() { let p = v.0 - mp, q = v.1 - mq; s += simd_length_squared(p) * trust[j]; d += simd_dot(p, q) * trust[j]; e += (p.x * q.y - p.y * q.x) * trust[j] }
                k = SIMD4(d / s, e / s, 0, 0); let t = mq - SIMD2(k.x * mp.x - k.y * mp.y, k.y * mp.x + k.x * mp.y); k.z = t.x; k.w = t.y
                rest = 0; var all: Float = 0
                for (j, v) in weight.enumerated() { let g = SIMD2(k.x * v.0.x - k.y * v.0.y, k.y * v.0.x + k.x * v.0.y) + t, o = simd_distance(g, v.1) / (F * 0.02); trust[j] = v.2 / (1 + o * o); rest += min(o, 5) * v.2; all += v.2 }
                rest = rest / max(all, 1e-6) * 0.02
            }
            return (k, rest)
        }
        var (k, rest) = motion(flow) { i, q in q.y > 0.62 && q.y < 1.9 && abs(q.x) < 1.25 && mine[i] > 0.5 ? matches(i) * min(sure[i] * 40, 1) : 0 }
        // Without shoulders in the picture, the wall has to do.
        if rest > 0.5 { (k, rest) = motion(still) { i, q in simd_length(q) < 1.7 && now[i].x < 0.03 ? 1 : 0 } }
        let scale = hypot(k.x, k.y), turn = atan2(k.y, k.x)
        guard rest < 0.5, scale > 0.88, scale < 1.14, abs(turn) < 0.22 else { return nil }
        func body(_ p: SIMD2<Float>) -> SIMD2<Float> { let q = p - mid; return SIMD2(k.x * q.x - k.y * q.y, k.y * q.x + k.x * q.y) + SIMD2(k.z, k.w) + mid }

        // Where the new head will be, seen from the middle of the old one. The seam has to run around both.
        let target = SIMD2(Float(there.box.midX) * Float(B.w), Float(there.box.midY) * Float(B.h))
        var q = mid
        for _ in 0..<12 { let e = target - over(body(q)), dx = over(body(q + SIMD2(1, 0))) - over(body(q)), dy = over(body(q + SIMD2(0, 1))) - over(body(q)); q += simd_float2x2(columns: (dx, dy)).inverse * e }
        let shift = q - mid
        guard simd_length(shift) < F * 0.6 else { return nil }
        /// The outline of a head with its hair, in face widths, in this direction.
        func outline(_ t: Float) -> Float { let x = cos(t), y = sin(t), b: Float = y < 0 ? 0.98 : 0.74; return 1 / ((x / 0.66) * (x / 0.66) + (y / b) * (y / b)).squareRoot() }
        func least(_ t: Float) -> Float { let u = SIMD2(cos(t), sin(t)); return outline(t) * F + max(simd_dot(shift, u), 0) }

        // MARK: The two layers

        /// The movement of everything `weight` picks, carried on beyond it.
        func spread(_ close: Int, _ far: Int, _ weight: (Int) -> Float) -> [SIMD2<Float>] {
            let v = grid(w, h) { i -> SIMD4<Float> in SIMD4(flow[i].x, flow[i].y, 1, 0) * weight(i) }, p = Motion.box(v, w, h, close), q = Motion.box(Motion.box(v, w, h, far), w, h, far)
            return (0..<count).map { let s = p[$0] + q[$0] * 0.05; return s.z > 1e-7 ? SIMD2(s.x, s.y) / s.z : .zero }
        }
        let theirs = spread(max(Int(F * 0.05), 2), max(Int(F * 0.2), 4)) { i in mine[i] > 0.6 ? matches(i) * min(sure[i] * 40, 1) + 1e-5 : 0 }
        // The wall, first of all from the main shot itself. Close to the old head it could still show some of its hair; there the other shot is asked.
        // Even the faintest trace of a person counts: those are single hairs.
        func clean(_ m: [Float]) -> [Float] { Self.distance(m.map { $0 > 0.03 }, w, h).map { rise($0 / F, 0.004, 0.035) } }
        /// The middle of the face in one of the shots, in these maps.
        func middle(_ m: Int) -> SIMD2<Float> {
            guard let b = people[person].looks[m]?.box else { return mid }
            let S = sheet(m), t = Self.apply(lead(from: main, to: m).inverse, SIMD2(Float(b.midX) * Float(S.w), Float(b.midY) * Float(S.h)))
            return SIMD2((t.x - x0) * zoom - 0.5, (t.y - y0) * zoom - 0.5)
        }
        var loose = Self.loose(a, mine, now.map { $0.x }, mid, w, h, F)
        if loose.contains(1) {
            // The same in the other shot, in the same place of the wall: then it is the wall, like a dark fold of a curtain. All of it, even if only a part can be seen there.
            let same = grid(w, h) { i -> SIMD2<Float> in
                let p = over(xy(i) + still[i])
                return loose[i] > 0 && maskThere.at(p).x < 0.03 ? SIMD2(1, simd_length(a[i] - wallTint(B.at(p, size))) < 0.08 ? 1 : 0) : .zero
            }
            var left = loose.map { $0 > 0 }
            for s in 0..<count where left[s] {
                var list = [s], j = 0, sum = SIMD2<Float>.zero; left[s] = false
                while j < list.count { let i = list[j], x = i % w; j += 1; sum += same[i]; for o in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, i >= w ? i - w : i, i < count - w ? i + w : i] where left[o] { left[o] = false; list.append(o) } }
                if sum.y > max(sum.x * 0.3, Float(list.count) * 0.04) { for i in list { loose[i] = 0 } }
            }
        }
        var trusted = clean((0..<count).map { max(mine[$0], loose[$0]) }), known = trusted, plate = a
        let oldEdge = Self.distance(mine.map { $0 > 0.03 }, w, h), oldOut = Self.distance(mine.map { $0 < 0.5 }, w, h)
        var helpers: [(shot: Int, from: [SIMD2<Float>], seen: [Float], tint: Tint, tone: [SIMD3<Float>])] = []
        /// One more shot shows its wall. `seen` says where it can be trusted: not close to people.
        func ask(_ m: Int, _ from: [SIMD2<Float>], _ shows: [Float], _ tint: Tint) {
            let S = sheet(m), v = grid(w, h) { tint(S.at(from[$0], size)) }
            // What the light differs by, measured where both show the wall.
            let d = grid(w, h) { i -> SIMD4<Float> in let s = known[i] > 0.9 && shows[i] > 0.9 && (now[i].x < 0.1 || trusted[i] < 0.5) ? 1 / (1 + pow(simd_length(plate[i] - v[i]) / 0.08, 4)) : 0; return SIMD4(plate[i] - v[i], 1) * s }
            let tone = Self.carried(d, w, h, max(Int(F * 0.035), 2), max(Int(F * 0.16), 4)).map { simd_clamp($0, SIMD3(repeating: -0.1), SIMD3(repeating: 0.1)) }
            // Only where it fits what is known around there. Behind folds that repeat, the movement can be mistaken.
            let apart = Self.carried(grid(w, h) { i in known[i] > 0.9 && shows[i] > 0.9 && (now[i].x < 0.1 || trusted[i] < 0.5) ? SIMD4(min(simd_length(plate[i] - v[i] - tone[i]), 0.3), 0, 0, 1) : .zero }, w, h, max(Int(F * 0.05), 2), max(Int(F * 0.12), 4))
            let seen = (0..<count).map { shows[$0] * (1 - rise(apart[$0].x, 0.07, 0.13)) }
            // A hair of the old head that sticks out further: the main shot shows something there that isn't the wall.
            if helpers.isEmpty {
                let hair = Self.carried(grid(w, h) { i in SIMD4(a[i], 1) * (mine[i] > 0.9 && oldOut[i] < F * 0.12 ? 1 : 0) }, w, h, max(Int(F * 0.05), 2), max(Int(F * 0.16), 4))
                var hairs = (0..<count).map { i -> SIMD2<Float> in
                    guard oldEdge[i] < F * 0.09, xy(i).y - mid.y < F * 0.3, seen[i] > 0.5, now[i].x < 0.3 else { return .zero }
                    let t = v[i] + tone[i], x = i % w, y = i / w, r = max(Int(F * 0.015), 1)
                    // Shots don't fit to the pixel: a line that lies a little beside its place is the same line.
                    var least = simd_length(a[i] - t)
                    if least > 0.05 { for y in max(y - r, 0)...min(y + r, h - 1) { for x in max(x - r, 0)...min(x + r, w - 1) { least = min(least, simd_length(a[i] - v[y * w + x] - tone[i])) } } }
                    return SIMD2(rise(least, 0.05, 0.12) * rise(simd_length(t - hair[i]) - simd_length(a[i] - hair[i]), 0.02, 0.08), 0)
                }
                // Hairs end. What goes on beyond them, like a wire or a branch, belongs to the wall.
                var on = hairs.map { $0.x > 0.3 }
                for s in 0..<count where on[s] {
                    var list = [s], j = 0, reach: Float = 0; on[s] = false
                    while j < list.count { let i = list[j], x = i % w, y = i / w; j += 1; reach = max(reach, oldEdge[i]); for v in max(y - 1, 0)...min(y + 1, h - 1) { for u in max(x - 1, 0)...min(x + 1, w - 1) where on[v * w + u] { on[v * w + u] = false; list.append(v * w + u) } } }
                    if reach > F * 0.08 { for i in list { hairs[i] = .zero } }
                }
                // Or a third shot shows the same as this one.
                if complete, hairs.reduce(0, { $0 + ($1.x > 0.3 ? 1 : 0) }) > Int(F * 0.2), let k = sheets(near: main).first(where: { $0 != n }), let f = lay(person, k, main, a, now.map { $0.x < 0.03 }, x0, y0, zoom, w, h, F) {
                    let S = sheet(k), third = grid(w, h) { i -> SIMD2<Float> in hairs[i].x > 0 && f.mask.at(f.from[i]).x < 0.03 && simd_length(f.tint(S.at(f.from[i], size)) - a[i]) < 0.08 ? SIMD2(1, 0) : .zero }
                    for i in 0..<count where third[i].x > 0 { hairs[i] = .zero }
                }
                let odd = Motion.box(hairs, w, h, 1)
                for i in 0..<count where odd[i].x > 0 { trusted[i] *= 1 - min(odd[i].x * 1.6, 1) * seen[i] }
                known = trusted
            }
            for i in 0..<count where seen[i] > known[i] { plate[i] += (v[i] + tone[i] - plate[i]) * rise(seen[i] - known[i], 0, 0.4); known[i] = seen[i] }
            helpers.append((m, from, seen, tint, tone))
        }
        let wallThere = grid(w, h) { over(xy($0) + still[$0]) }
        func seen(_ from: [SIMD2<Float>], _ m: Cut, _ k: Int) -> [Float] {
            let S = sheet(k), who = grid(w, h) { m.at(from[$0]) }, hair = Self.loose(grid(w, h) { S.at(from[$0], size) }, who.map { $0.x * (1 - $0.y) }, who.map { $0.x }, middle(k), w, h, F)
            let e = clean((0..<count).map { max(who[$0].x, hair[$0]) })
            return (0..<count).map { let p = from[$0]; return p.x > 1 && p.y > 1 && p.x < Float(S.w) - 1 && p.y < Float(S.h) - 1 ? e[$0] : 0 }
        }
        ask(n, wallThere, seen(wallThere, maskThere, n), wallTint)
        // Somebody beside them whom the old head partly hides. The other shot shows more of them, but there they stood differently: they are moved to where they are in this one.
        var beside: Wall?, claimed = [Float](repeating: 0, count: count)
        if complete {
            let ua = now.map { $0.x > 0.9 && $0.y > 0.5 ? Float(1) : 0 }, ub = both.map { $0.x > 0.9 && $0.y > 0.5 ? Float(1) : 0 }
            let touching = (0..<count).reduce(0) { $0 + (ua[$1] > 0.5 && oldEdge[$1] < F * 0.05 && xy($1).y - mid.y < F * 0.9 ? 1 : 0) }
            if touching > Int(F * 0.15) {
                let (f, sure) = Motion.flow(a.map(Self.grey), plain.map(Self.grey), w, h, use: (ua, ub)), there = grid(w, h) { i in B.at(over(xy(i) + f[i]), size) }
                let tint = Self.gain(a, there, { ua[$0] > 0.5 && sure[$0] > 0.002 && ub[$0] > 0.5 }).map(Tint.init) ?? tint
                func fits(_ i: Int) -> Float { let d = simd_length(Self.opponent(a[i]) - Self.opponent(tint(there[i]))) / 0.09; return min(sure[i] * 40, 1) / (1 + d * d * d * d) }
                let v = grid(w, h) { i -> SIMD4<Float> in ua[i] > 0.5 ? SIMD4(f[i].x, f[i].y, 1, 0) * (fits(i) + 1e-5) : .zero }
                // Plain skin and plain cloth tell nothing. What has a structure has to match.
                var good: Float = 0, all: Float = 0, total: Float = 0
                for i in 0..<count where ua[i] > 0.5 && oldEdge[i] < F * 0.35 { good += v[i].z; all += min(sure[i] * 40, 1); total += 1 }
                if good > all * 0.6, all > total * 0.04 {
                    let p = Motion.box(v, w, h, max(Int(F * 0.05), 2)), far = max(Int(F * 0.2), 4), q = Motion.box(Motion.box(v, w, h, far), w, h, far)
                    let from = grid(w, h) { i -> SIMD2<Float> in let s = p[i] + q[i] * 0.05; return over(xy(i) + (s.z > 1e-7 ? SIMD2(s.x, s.y) / s.z : .zero)) }
                    let who = grid(w, h) { maskThere.at(from[$0]) }, free = Self.distance(who.map { $0.x * (1 - $0.y) > 0.03 }, w, h), look = grid(w, h) { tint(B.at(from[$0], size)) }
                    // At the borders the colours of two people are mixed, which would tint everything.
                    let deepHere = Self.distance(ua.map { $0 < 0.5 }, w, h), deepThere = Self.distance(who.map { $0.x * $0.y < 0.9 }, w, h)
                    let tone = Self.carried(grid(w, h) { i in let s = deepHere[i] > F * 0.03 && deepThere[i] > F * 0.03 ? 1 / (1 + pow(simd_length(a[i] - look[i]) / 0.08, 4)) : 0; return SIMD4(a[i] - look[i], 1) * s }, w, h, max(Int(F * 0.035), 2), max(Int(F * 0.16), 4)).map { simd_clamp($0, SIMD3(repeating: -0.1), SIMD3(repeating: 0.1)) }
                    var apart: Float = 0, near: Float = 0
                    for i in 0..<count where trusted[i] > 0.9 && oldEdge[i] < F * 0.35 { apart += abs(who[i].x * who[i].y - now[i].x * now[i].y); near += max(who[i].x * who[i].y, now[i].x * now[i].y) }
                    // Patterns repeat: only if their outline lies in the right place as well, they were followed.
                    let found = apart < near * 0.06
                    claimed = (0..<count).map { found && from[$0].x > 1 && from[$0].y > 1 && from[$0].x < Float(B.w) - 1 && from[$0].y < Float(B.h) - 1 && trusted[$0] < 0.999 ? who[$0].x * who[$0].y * rise(free[$0] / F, 0.004, 0.03) : 0 }
                    if found { beside = Wall(shot: n, from: from, share: claimed, tint: tint, tone: tone, w: w, h: h) }
                    for i in 0..<count where claimed[i] > known[i] { plate[i] += (look[i] + tone[i] - plate[i]) * rise(claimed[i] - known[i], 0, 0.4); known[i] = claimed[i] }
                }
            }
        }
        // Close to the head there can be places that neither shows. Often one of the remaining shots does.
        let close = (0..<count).map { i -> Bool in let q = (xy(i) - mid) / F; return simd_length(SIMD2(q.x, q.y < 0 ? q.y * 0.8 : q.y)) < 1.35 && mine[i] < 0.9 || oldEdge[i] == 0 && q.y < 0.7 }
        if complete {
            let whoNow = grid(w, h) { maskThere.at(over(body(xy($0)))).x }
            func open() -> Int { (0..<count).reduce(0) { $0 + (close[$1] && known[$1] < 0.3 && whoNow[$1] < 0.97 ? 1 : 0) } }
            let enough = Int(F * F * 0.004)
            if open() > enough {
                let rest = Array(sheets(near: main).filter { $0 != n }.prefix(4))
                final class Box: @unchecked Sendable { let lock = NSLock(); var all: [Int: (from: [SIMD2<Float>], mask: Cut, tint: Tint)] = [:] }
                // They are laid over what is known of the wall by now, so that everything goes together.
                let box = Box(), target = plate, bare = (0..<count).map { known[$0] > 0.6 && claimed[$0] < 0.1 && (now[$0].x < 0.1 || trusted[$0] < 0.5) }
                DispatchQueue.concurrentPerform(iterations: rest.count) { i in if let f = lay(person, rest[i], main, target, bare, x0, y0, zoom, w, h, F) { box.lock.lock(); box.all[rest[i]] = f; box.lock.unlock() } }
                for m in rest { if let f = box.all[m], open() > enough { ask(m, f.from, seen(f.from, f.mask, m), f.tint) } }
            }
        }
        // Everywhere, the one that shows it most clearly. The main shot comes first.
        var room = [Float](repeating: 1, count: count)
        func portion(_ c: [Float]) -> [Float] { (0..<count).map { let s = room[$0] * c[$0] * c[$0] * c[$0]; room[$0] *= 1 - rise(c[$0], 0.5, 0.95); return s } }
        var own = portion(trusted); let neighbour = beside.map { Wall(shot: $0.shot, from: $0.from, share: portion($0.share), tint: $0.tint, tone: $0.tone, w: w, h: h) }
        var walls = (neighbour.map { [$0] } ?? []) + helpers.map { Wall(shot: $0.shot, from: $0.from, share: portion($0.seen), tint: $0.tint, tone: $0.tone, w: w, h: h) }, gap = known.map { 1 - rise($0, 0.05, 0.3) }

        // What nobody knows has to be made up. It is better hidden behind the new head: a few millimetres up or to the side are lost in the neck, and nobody sees 3 %.
        func nudged(_ p: SIMD2<Float>, _ n: SIMD3<Float>, _ f: Float) -> SIMD2<Float> { let q = p - SIMD2(n.x, n.y) * f - mid - shift; return mid + shift + q * (1 - n.z / (1 + n.z) * f) }
        let nudge = { () -> SIMD3<Float> in
            let one = max(F / 75, 1), step = F > 60 ? 2 : 1, part = (0..<count).filter { let q = (xy($0) - mid) / F; return $0 % w % step == 0 && $0 / w % step == 0 && gap[$0] > 0.5 && q.y < 0.45 && abs(q.x) < 1.1 && q.y > -1.6 }.map(xy)
            guard part.count > 4 else { return .zero }
            var best = (cost: Float.infinity, at: SIMD3<Float>.zero)
            func test(_ d: SIMD3<Float>) {
                guard hypot(d.x, d.y) < F * 0.062, d.z >= 0, d.z < 0.04 else { return }
                var c = ((d.x * d.x + d.y * d.y) * 0.9) / (F * F) + d.z * d.z * 16
                for k in part { c += max(0.9 - maskThere.at(over(body(nudged(k, d, 1)))).x, 0) * Float(step * step) / (F * F); if c > best.cost { return } }
                best = (c, d)
            }
            // First in large steps, then in small ones around the best.
            for z in [Float(0), 0.024] { for j in -2...2 { for i in -2...2 { test(SIMD3(Float(i * 2) * one, Float(j * 2) * one, z)) } } }
            let near = best.at
            for z in [Float(-0.012), 0, 0.012] { for j in -1...1 { for i in -1...1 { test(near + SIMD3(Float(i) * one, Float(j) * one, z)) } } }
            return best.at
        }()
        // The head stays as it was taken. Below the chin, everything is led to where it lies in the main shot.
        let held = grid(w, h) { i -> SIMD2<Float> in
            let p = xy(i), d = p - mid, down = rise(d.y / F, 0.25, 0.6), t = rise(simd_length(d) / least(atan2(d.y, d.x)), 1.02, 1.34) * down
            return body(nudged(p, nudge, 1 - rise(d.y / F, 0.35, 1.15))) * (1 - t) + (p + theirs[i]) * t
        }
        let person = person, first = grid(w, h) { tint(B.at(over(held[$0]), size)) }, who = grid(w, h) { maskThere.at(over(held[$0])) }

        // Somebody else in the other shot: whoever stands beside them stays as in the main shot. But a hand on their shoulder comes along.
        var matte = who.map { $0.x }
        // Where the main shot shows this person and it looks the same, it is the same: these masks aren't always sure about a shoulder.
        let like = Motion.box(grid(w, h) { i in SIMD2<Float>(now[i].x * (1 - now[i].y) > 0.5 ? 1 - rise(simd_length(first[i] - a[i]), 0.08, 0.2) : 0, 0) }, w, h, max(Int(F * 0.03), 2)).map { $0.x > 0.5 }
        // Where the masks can't decide, neighbouring pixels have to agree.
        let most = Motion.box((0..<count).map { SIMD2<Float>(who[$0].x > 0.02 && who[$0].y > 0.4 && !like[$0] ? 1 : 0, 0) }, w, h, max(Int(F * 0.015), 1))
        let foreign = (0..<count).map { who[$0].x > 0.02 && !like[$0] && most[$0].x > 0.5 }
        var next: [SIMD4<Float>] = [], gone = [Float](repeating: 0, count: count)
        if foreign.contains(true) {
            var seen = foreign.map { !$0 }, drop = [SIMD2<Float>](repeating: .zero, count: count), list: [Int] = []
            for s in 0..<count where !seen[s] {
                list = [s]; seen[s] = true; var j = 0, on = 0
                while j < list.count { let i = list[j], x = i % w; j += 1; if mine[i] > 0.5 { on += 1 }; for o in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, i >= w ? i - w : i, i < count - w ? i + w : i] where !seen[o] { seen[o] = true; list.append(o) } }
                if on * 2 < list.count { for i in list { drop[i].x = 1 } }
            }
            // With their soft edge, but nothing of the person in the middle.
            let rim = Motion.box(drop, w, h, 2)
            for i in 0..<count where rim[i].x > 0 { drop[i].x = who[i].x < 0.6 ? 1 : rise(who[i].y, 0.05, drop[i].x > 0 ? 0.6 : 0.95) }
            // Behind the old head, they come from the other shot moved into place, if at all: just taken along, they would stand there twice.
            gone = (0..<count).map { drop[$0].x * (complete && xy($0).y - mid.y < F * 0.9 ? 1 : max(trusted[$0], claimed[$0])) }
            for i in 0..<count { matte[i] *= 1 - gone[i] }
            // Where they cover a shoulder there, or the masks give it to them, the shoulder of the main shot stays. But not the hair that hung over it.
            let crown = (0..<count).filter { let p = (xy($0) - mid) / F; return mine[$0] > 0.9 && p.y < -0.45 && p.y > -0.85 && abs(p.x) < 0.4 }
            if crown.count > 20 {
                func half(_ k: Int) -> Float { let v = crown.map { a[$0][k] }.sorted(); return v[v.count / 2] }
                let H = SIMD3(half(0), half(1), half(2))
                let stay = (0..<count).map { i -> Bool in let d = xy(i) - mid; return gone[i] > 0.5 && mine[i] > 0.5 && d.y > F * 0.42 && simd_length(d) > least(atan2(d.y, d.x)) * 1.12 && simd_length(a[i] - H) > 0.18 }
                if stay.contains(true) {
                    for i in 0..<count where stay[i] { own[i] = 1; gap[i] = 0 }
                    walls = walls.map { v in Wall(shot: v.shot, from: v.from, share: (0..<count).map { stay[$0] ? 0 : v.share[$0] }, tint: v.tint, tone: v.tone, w: w, h: h) }
                }
            }
            // What is mixed into the edge in front of them is their colour, not the wall's.
            if gone.contains(where: { $0 > 0.9 }) {
                let near = Self.distance(gone.map { $0 > 0.9 }, w, h), hers = Self.distance(matte.map { $0 > 0.3 }, w, h)
                let colour = Self.carried(grid(w, h) { i in SIMD4(first[i], 1) * (gone[i] > 0.97 && who[i].x > 0.9 && hers[i] > F * 0.012 ? 1 : 0) }, w, h, max(Int(F * 0.025), 2), max(Int(F * 0.10), 4))
                next = (0..<count).map { SIMD4(colour[$0], colour[$0] == .zero ? 0 : 1 - rise(near[$0] / F, 0.015, 0.04)) }
            }
        }

        // The corners between chin and shoulders: loose hair hangs there, which no mask shows completely. So all of the corner comes along: beside the neck it goes with the head,
        // and at its border with the wall, so that everything around it stays in its place. If it doesn't look the same there, it is better left alone.
        var pos = held, layer = first
        do {
            let old = Self.filled(mine, w, h, F), new = Self.filled(matte, w, h, F), someone = Self.distance((0..<count).map { foreign[$0] || now[$0].x > 0.1 && now[$0].y > 0.4 }, w, h)
            var corner = (0..<count).map { (old[$0] || new[$0]) && matte[$0] < 0.97 && someone[$0] > F * 0.02 && xy($0).y - q.y > 0 && xy($0).y - q.y < F * 1.1 && abs(xy($0).x - q.x) < F }
            let hers = Self.distance(matte.map { $0 > 0.5 }, w, h)
            func around() -> [Float] { Self.distance((0..<count).map { !corner[$0] && matte[$0] < 0.03 && now[$0].x < 0.03 }, w, h) }
            // Not the thin strips along a shoulder, only what is wide enough for hair.
            let thick = around(); for i in 0..<count where hers[i] + thick[i] < F * 0.07 { corner[i] = false }
            let open = around()
            let led = (0..<count).map { i -> SIMD2<Float> in
                guard corner[i] else { return .zero }
                // Ears and earrings go with the head, however close the border is.
                let t = rise(hers[i] / F, 0.08, 0.24)
                return held[i] * (1 - t) + (xy(i) + still[i]) * t
            }
            let seen = grid(w, h) { i in corner[i] ? tint(B.at(over(led[i]), size)) : .zero }
            var done = corner.map { !$0 }, list: [Int] = []
            for s in 0..<count where !done[s] {
                list = [s]; done[s] = true; var j = 0
                while j < list.count { let i = list[j], x = i % w; j += 1; for o in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, i >= w ? i - w : i, i < count - w ? i + w : i] where !done[o] { done[o] = true; list.append(o) } }
                guard list.count > Int(F * F * 0.004) else { continue }
                // Along the shoulder it borders on what comes from the same shot anyway.
                let border = list.filter { open[$0] < F * 0.05 && hers[$0] > F * 0.06 }
                guard border.count > Int(F * 0.2) else { continue }
                let mean = border.reduce(SIMD3<Float>.zero) { $0 + seen[$1] - a[$1] } / Float(border.count), shade = simd_clamp(mean, SIMD3(repeating: -0.05), SIMD3(repeating: 0.05))
                let e = border.reduce(Float(0)) { $0 + min(simd_length(seen[$1] - a[$1] - shade), 0.4) } / Float(border.count)
                if e < 0.06 { for i in list { matte[i] = max(matte[i], rise(open[i] / F, 0, 0.05)); pos[i] = led[i]; layer[i] = seen[i] } }
            }
        }

        // The wall behind the new head: which place of the main shot shows it.
        let behind = grid(w, h) { i -> SIMD2<Float> in let to = pos[i]; var p = to - still[i]; for _ in 0..<3 { p = to - Motion.at(still, w, h, p.x, p.y) }; return p - xy(i) }
        // A wire or a branch that leads up to the hair: where nobody knows the wall behind it, it would be taken for hair and end beside its place. But it goes on outside, and hair doesn't.
        do {
            let near = Self.distance(matte.map { $0 > 0.03 }, w, h), ground = Self.carried(grid(w, h) { i in SIMD4(layer[i], 1) * (near[i] > F * 0.02 && near[i] < F * 0.3 && gone[i] < 0.02 ? 1 : 0) }, w, h, max(Int(F * 0.06), 2), max(Int(F * 0.16), 4))
            func contrast(_ i: Int) -> Float { gone[i] < 0.02 ? simd_length(layer[i] - ground[i]) : 0 }
            func stands(_ i: Int) -> Bool { contrast(i) > 0.12 }
            func unknown(_ i: Int) -> Bool { let t = xy(i) + behind[i]; return Self.between(gap, w, h, t.x, t.y) > 0.3 }
            var rest = (0..<count).map { near[$0] > F * 0.015 && near[$0] < F * 0.11 && stands($0) }, line = [Bool](repeating: false, count: count)
            for s in 0..<count where rest[s] {
                var list = [s], j = 0; rest[s] = false
                while j < list.count { let i = list[j], x = i % w, y = i / w; j += 1; for v in max(y - 1, 0)...min(y + 1, h - 1) { for u in max(x - 1, 0)...min(x + 1, w - 1) where rest[v * w + u] { rest[v * w + u] = false; list.append(v * w + u) } } }
                // Its core, without the glow and the noise around it.
                let peak = list.map(contrast).sorted()[list.count * 9 / 10]
                list = list.filter { contrast($0) > peak * 0.5 }
                guard list.count > Int(F * 0.05), list.contains(where: { near[$0] < F * 0.035 }) else { continue }
                // Long and thin?
                let n = Float(list.count), m = list.reduce(SIMD2<Float>.zero) { $0 + xy($1) } / n
                var xx: Float = 0, yy: Float = 0, xyy: Float = 0
                for i in list { let d = xy(i) - m; xx += d.x * d.x / n; yy += d.y * d.y / n; xyy += d.x * d.y / n }
                let root = ((xx - yy) * (xx - yy) / 4 + xyy * xyy).squareRoot(), long = (xx + yy) / 2 + root, thin = max((xx + yy) / 2 - root, 0), an = 0.5 * atan2(2 * xyy, xx - yy), u = SIMD2(cos(an), sin(an)), v = SIMD2(-u.y, u.x)
                guard long.squareRoot() > F * 0.018, thin.squareRoot() < max(F * 0.016, 1.3), long > thin * 4 else { continue }
                let end = list.map { simd_dot(xy($0) - m, u) }, lo = end.min()! - F * 0.22, hi = end.max()! + F * 0.22, half = max(F * 0.016, 1.6) + thin.squareRoot()
                for i in 0..<count where near[i] < F * 0.03 && matte[i] < 0.6 { let d = xy(i) - m, t = simd_dot(d, u); if abs(simd_dot(d, v)) < half, t > lo, t < hi, stands(i), unknown(i) { line[i] = true } }
            }
            if line.contains(true) {
                let wide = Self.distance(line, w, h)
                if next.isEmpty { next = [SIMD4<Float>](repeating: .zero, count: count) }
                for i in 0..<count where wide[i] < 1.2 && matte[i] < 0.6 && next[i].w < 0.5 { next[i] = SIMD4(layer[i], 1); matte[i] = min(matte[i], 0.02) }
            }
        }
        // Where the outline of the person is certain, and how far a hair may reach beyond it.
        let deep = Self.distance(matte.map { $0 < 0.95 }, w, h), wide = Self.distance(matte.map { $0 > 0.03 }, w, h)
        let inner = deep.map { rise($0 / F, 0.008, 0.022) }, outer = wide.map { 1 - rise($0 / F, 0.006, 0.022) }
        let shots: Colours = { m, p in m == main ? A.at(p, size) : self.sheet(m).at(p, size) }
        // What has to be made up may be continued from somebody's clothes, but never from a head.
        let heads = people.enumerated().compactMap { m, p in m == person ? nil : p.looks[main].map { l in (SIMD2((Float(l.box.midX) * Float(A.w) - x0) * zoom, (Float(l.box.midY) * Float(A.h) - y0) * zoom), Float(l.box.width) * Float(A.w) * zoom) } }
        let hersToo = Motion.box(grid(w, h) { i in SIMD2<Float>(who[i].x > 0.9 && who[i].y < 0.4 ? 1 - rise(simd_length(layer[i] - a[i]), 0.08, 0.2) : 0, 0) }, w, h, max(Int(F * 0.03), 2))
        let clothes = grid(w, h) { i -> Bool in now[i].y > 0.6 && hersToo[i].x < 0.3 && !heads.contains { let d = (xy(i) - $0.0) / $0.1; return hypot(d.x, d.y / (d.y < 0 ? 1.2 : 0.8)) < 1 } }
        // Nor from the soft rim around anybody else: a trace of them would be drawn out into the wall.
        let rimOf = Self.distance((0..<count).map { now[$0].x > 0.03 && !clothes[$0] }, w, h), fixed = rimOf.map { $0 < F * 0.02 ? Float(1) : 0 }
        func patch(_ haze: [SIMD3<Float>], _ rim: [SIMD3<Float>], _ follow: [SIMD4<Float>]) -> Patch {
            Patch(main: main, shot: n, x: x0, y: y0, zoom: zoom, w: w, h: h, face: F, from: grid(w, h) { over(pos[$0]) }, matte: matte, inner: inner, outer: outer, follow: follow, rim: rim, tint: tint, own: own, walls: walls, gap: gap, behind: behind, haze: haze, people: fixed)
        }
        let empty = [SIMD3<Float>](repeating: .zero, count: count), rough = Painter(p: patch(empty, empty, []), look: shots)
        let past = grid(w, h) { rough.wall(xy($0) + behind[$0]) }
        let haze = Self.carried(grid(w, h) { i in let t = xy(i) + behind[i], s: Float = matte[i] < 0.02 && gone[i] < 0.02 && wide[i] > F * 0.012 && t.x > 0 && t.y > 0 && t.x < Float(w - 1) && t.y < Float(h - 1) && Self.between(gap, w, h, t.x, t.y) < 0.1 ? 1 / (1 + pow(simd_length(layer[i] - past[i]) / 0.10, 4)) : 0; return SIMD4(layer[i] - past[i], 1) * s }, w, h, max(Int(F * 0.03), 2), max(Int(F * 0.14), 4))
        let rim = Self.carried(grid(w, h) { i in SIMD4(layer[i], 1) * (inner[i] > 0.6 && deep[i] < F * 0.16 ? 1 : 0) }, w, h, max(Int(F * 0.03), 2), max(Int(F * 0.12), 4))
        let result = patch(haze, rim, Self.follow(layer, matte, w, h, max(Int(F * 0.02), 2), 6e-4))
        result.next = next
        let paint = Painter(p: result, look: shots)
        // Where the main shot shows this person and the new picture would have a hole, no seam may pass.
        let b = grid(w, h) { i -> SIMD3<Float> in gap[i] > 0.5 && matte[i] < 0.5 ? a[i] + (mine[i] > 0.5 ? (a[i].x > 0.5 ? -0.4 : 0.4) : 0) : paint(xy(i)) }

        // MARK: The seam

        // How different the two are at every place, and how much more so at edges.
        let oa = a.map(Self.opponent), ob = b.map(Self.opponent), diff = Motion.box((0..<count).map { i -> SIMD2<Float> in
            let x = i % w, y = i / w, r = x < w - 1 ? i + 1 : i, u = y < h - 1 ? i + w : i, d = simd_length(oa[i] - ob[i])
            return SIMD2(d + 0.7 * (simd_length(oa[r] - oa[i] - ob[r] + ob[i]) + simd_length(oa[u] - oa[i] - ob[u] + ob[i])), d)
        }, w, h, 1)
        // Nobody else's face is touched, neither where it is nor where it was in the other shot.
        var others: [(SIMD2<Float>, Float)] = []
        for (m, p) in people.enumerated() where m != person {
            if let l = p.looks[main] { others.append((SIMD2((Float(l.box.midX) * Float(A.w) - x0) * zoom, (Float(l.box.midY) * Float(A.h) - y0) * zoom), Float(l.box.width) * Float(A.w) * zoom)) }
            if let l = p.looks[n] { let t = Self.apply(across.inverse, SIMD2(Float(l.box.midX) * Float(B.w), Float(l.box.midY) * Float(B.h))); others.append((SIMD2((t.x - x0) * zoom, (t.y - y0) * zoom), Float(l.box.width) * Float(A.w) * zoom)) }
        }
        func taken(_ p: SIMD2<Float>) -> Bool { others.contains { let d = (p - $0.0) / $0.1; return hypot(d.x / 0.62, d.y / (d.y < 0 ? 0.88 : 0.72)) < 1 } }
        // The closed way around the head along which both look the same. Worked out direction by direction.
        let N = 240, M = 90, head = (0..<count).map { max(mine[$0], matte[$0] * (1 - who[$0].y)) > 0.3 }
        var lo = [Float](repeating: 0, count: N), step = lo
        for t in 0..<N {
            let an = Float(t) / Float(N) * 2 * .pi, u = SIMD2(cos(an), sin(an)), l = least(an) * 1.03 + 2
            var far = u.y > 0 ? F * (1.55 + 0.9 * u.y) : F * (1.55 + 0.35 * -u.y), r = l
            while r < far { let p = mid + u * r; if taken(p) || p.x < 1 || p.y < 1 || p.x > Float(w - 2) || p.y > Float(h - 2) { break }; r += 1 }
            // At the border of the photo there is no seam: the piece simply goes on to it.
            let p = mid + u * r, edge = p.x < 1 && x0 <= 0 || p.y < 1 && y0 <= 0 || p.x > Float(w - 2) && x1 >= Float(A.w) || p.y > Float(h - 2) && y1 >= Float(A.h)
            far = max(edge ? r + 3 : r - 1, l + 1)
            // Above the shoulders, hair, hats and turbans are never cut through, neither the old ones nor the new ones.
            var inside = l
            if u.y < 0.3 { r = l; var bare: Float = 0; while r < min(far, F * 1.7), bare < F * 0.06 { let p = mid + u * r, k = Int(p.y + 0.5) * w + Int(p.x + 0.5); if k >= 0, k < count, head[k] { inside = r + F * 0.03; bare = 0 } else { bare += 1 }; r += 1 } }
            lo[t] = min(inside, far - 1); step[t] = (far - lo[t]) / Float(M - 1)
        }
        func value(_ t: Int, _ r: Int) -> Float {
            let an = Float(t) / Float(N) * 2 * .pi, p = mid + SIMD2(cos(an), sin(an)) * (lo[t] + step[t] * Float(r))
            if p.x < 0 || p.y < 0 || p.x > Float(w - 1) || p.y > Float(h - 1) { return 0.004 }
            if taken(p) { return 3 }
            let d = diff[Int(p.y + 0.5) * w + Int(p.x + 0.5)].x
            return 0.006 + d + d * d * 9
        }
        // Something beside the head that only one of them has, like somebody's hand on a shoulder, is better left out: it belongs to an arm that isn't there.
        var extra = [Float](repeating: 0, count: N * M)
        for t in 0..<N { var sum: Float = 0; let an = Float(t) / Float(N) * 2 * .pi, u = SIMD2(cos(an), sin(an)); for r in 0..<M { let p = mid + u * (lo[t] + step[t] * Float(r)); if p.x >= 0, p.y >= 0, p.x < Float(w - 1), p.y < Float(h - 1) { sum += max(diff[Int(p.y + 0.5) * w + Int(p.x + 0.5)].y - 0.05, 0) * step[t] / F }; extra[t * M + r] = sum * 3 + max(u.y, 0) * step[t] * Float(r) / F * 0.09 } }
        // Twice around, so that the second round begins where it ends.
        var cost = [Float](repeating: 0, count: M), back = [Int16](repeating: 0, count: 2 * N * M)
        for r in 0..<M { cost[r] = value(0, r) + extra[r] }
        for t in 1..<(2 * N) {
            var next = cost
            for r in 0..<M {
                // The same distance from the middle lies at another step in the next direction.
                let same = (lo[t % N] + step[t % N] * Float(r) - lo[(t - 1) % N]) / max(step[(t - 1) % N], 1e-3), m = Int(same.rounded())
                var b = Float.infinity, from = min(max(m, 0), M - 1)
                for q in max(m - 3, 0)...max(min(m + 3, M - 1), max(m - 3, 0)) where q < M { let c = cost[q] + 0.010 * abs(Float(q) - same) * step[t % N] / (F * 0.02); if c < b { b = c; from = q } }
                if b == .infinity { b = cost[from] + 0.5 }
                next[r] = b + extra[(t % N) * M + r] + value(t % N, r) * (lo[t % N] + step[t % N] * Float(r)) / F; back[t * M + r] = Int16(from)
            }
            cost = next
        }
        var foreignToo: Float = 0
        var r = cost.indices.min { cost[$0] < cost[$1] }!, seam = [Float](repeating: 0, count: N), along: [Float] = []
        for t in stride(from: 2 * N - 1, through: N, by: -1) {
            foreignToo += extra[(t - N) * M + r] - max(sin(Float(t - N) / Float(N) * 2 * .pi), 0) * step[t - N] * Float(r) / F * 0.09; seam[t - N] = lo[t - N] + step[t - N] * Float(r)
            let an = Float(t - N) / Float(N) * 2 * .pi, p = mid + SIMD2(cos(an), sin(an)) * seam[t - N]
            if p.x > 1, p.y > 1, p.x < Float(w - 2), p.y < Float(h - 2) { along.append(diff[Int(p.y + 0.5) * w + Int(p.x + 0.5)].y) }
            r = Int(back[t * M + r])
        }
        guard along.count > N / 4 else { return nil }
        // A short piece where it doesn't fit can be seen as well, however good the rest is.
        // Blurred, because a pattern that is shifted a little isn't seen.
        let broad = Motion.box((0..<count).map { SIMD4(oa[$0] - ob[$0], 0) }, w, h, max(Int(F * 0.035), 2)).map { simd_length(SIMD3($0.x, $0.y, $0.z)) }
        let ring = (0..<N).map { t -> Float in
            let an: Float = Float(t) / Float(N) * 2 * .pi, p = mid + SIMD2<Float>(cos(an), sin(an)) * seam[t]
            guard p.x > 1, p.y > 1, p.x < Float(w - 2), p.y < Float(h - 2) else { return 0 }
            return broad[Int(p.y + 0.5) * w + Int(p.x + 0.5)]
        }
        let piece = 7, runs = (0..<N).map { k -> Float in var sum: Float = 0; for j in 0..<piece { sum += ring[(k + j) % N] }; return sum / Float(piece) }, worst = runs.max() ?? 0
        along.sort()
        // What matters is the worst part of it, not the average.
        result.misfit = along[along.count * 88 / 100] * 0.7 + along[along.count / 2] * 0.3 + max(rest - 0.02, 0) * 0.4 + foreignToo / Float(N) * 0.35 + max(worst - 0.10, 0) * 0.12

        // A soft border, and the last difference in tone spread inwards like a skin.
        let soft = max(F * 0.035, 1.5)
        func edge(_ d: SIMD2<Float>) -> Float { var an = atan2(d.y, d.x) / (2 * .pi); if an < 0 { an += 1 }; let q = an * Float(N), i = Int(q) % N, f = q - Float(Int(q)); return seam[i] * (1 - f) + seam[(i + 1) % N] * f }
        result.share = grid(w, h) { i -> Float in let d = xy(i) - mid; return rise((edge(d) - simd_length(d)) / soft + 0.5, 0, 1) }
        let inside = grid(w, h) { i in let d = xy(i) - mid; return simd_length(d) < edge(d) + soft }
        var bound = [Bool](repeating: false, count: count), tone = [SIMD3<Float>](repeating: .zero, count: count)
        let left = Motion.box(grid(w, h) { i -> SIMD4<Float> in let d = a[i] - b[i], s = 1 / (1 + pow(simd_length(d) / 0.10, 4)); return SIMD4(d, 1) * s }, w, h, max(Int(F * 0.03), 2))
        for y in 1..<(h - 1) { for x in 1..<(w - 1) { let i = y * w + x; if inside[i], !inside[i - 1] || !inside[i + 1] || !inside[i - w] || !inside[i + w] { bound[i] = true; let g = left[i]; tone[i] = simd_clamp(SIMD3(g.x, g.y, g.z) / max(g.w, 0.15), SIMD3(repeating: -0.09), SIMD3(repeating: 0.09)) } } }
        if bound.contains(true) { Remover.stretch(&tone, inside, bound, w, h) }
        result.tone = tone
        // Only what will be seen has to be filled in: the wall beside the new head, and the wall that is mixed into its edge.
        var hole = (0..<count).map { gap[$0] > 0.02 && result.share[$0] > 0 && matte[$0] < 0.97 }
        for i in 0..<count where result.share[i] > 0 && matte[i] < 0.97 && outer[i] > 0 { let t = xy(i) + behind[i], x = Int(t.x + 0.5), y = Int(t.y + 0.5); for v in -1...1 { for u in -1...1 where x + u >= 0 && y + v >= 0 && x + u < w && y + v < h && gap[(y + v) * w + x + u] > 0.02 { hole[(y + v) * w + x + u] = true } } }
        result.hole = hole.contains(true) ? hole : []
        return complete ? result.trimmed(margin: Int(F * 0.12)) : result
    }

    /// Lays the wall of one more shot over what is known of it: where it lies there, who stands in front of it, and how its light differs.
    private func lay(_ person: Int, _ m: Int, _ main: Int, _ plate: [SIMD3<Float>], _ bare: [Bool], _ x0: Float, _ y0: Float, _ zoom: Float, _ w: Int, _ h: Int, _ F: Float) -> (from: [SIMD2<Float>], mask: Cut, tint: Tint)? {
        guard let mask = cut(person, m) else { return nil }
        let S = sheet(m), across = lead(from: main, to: m), size = 1 / zoom
        func over(_ q: SIMD2<Float>) -> SIMD2<Float> { Self.apply(across, SIMD2(x0 + (q.x + 0.5) / zoom, y0 + (q.y + 0.5) / zoom)) }
        func xy(_ i: Int) -> SIMD2<Float> { SIMD2(Float(i % w), Float(i / w)) }
        let plain = grid(w, h) { S.at(over(xy($0)), size) }, there = grid(w, h) { mask.at(over(xy($0))).x < 0.03 ? Float(1) : 0 }
        guard let gain = Self.gain(plate, plain, { bare[$0] && there[$0] > 0.5 }) else { return nil }
        let tint = Tint(gain), still = wall(plate, plain, bare.map { $0 ? 1 : 0 }, there, tint, w, h, F)
        return (grid(w, h) { over(xy($0) + still[$0]) }, mask, tint)
    }
    /// How the wall moved from one shot to the other, without the people in front of it, and carried on behind them.
    private func wall(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>], _ useA: [Float], _ useB: [Float], _ tint: Tint, _ w: Int, _ h: Int, _ F: Float) -> [SIMD2<Float>] {
        let (flow, sure) = Motion.flow(a.map(Self.grey), b.map(Self.grey), w, h, use: (useA, useB))
        // Close to people there can be hair that no mask shows. It would tell how they moved, not the wall.
        let off = Self.distance(useA.map { $0 < 0.5 }, w, h)
        let v = grid(w, h) { i -> SIMD4<Float> in
            guard useA[i] > 0.5 else { return .zero }
            let d = simd_length(Self.opponent(a[i]) - Self.opponent(tint(Motion.at(b, w, h, Float(i % w) + flow[i].x, Float(i / w) + flow[i].y)))) / 0.09
            let match: Float = min(sure[i] * 40, 1) / (1 + d * d * d * d), clear: Float = 0.03 + 0.97 * rise(off[i] / F, 0.03, 0.10)
            return SIMD4<Float>(flow[i].x, flow[i].y, 1, 0) * (match * clear + 1e-5)
        }
        let p = Motion.box(v, w, h, max(Int(F * 0.04), 2)), far = max(Int(F * 0.2), 4), q = Motion.box(Motion.box(v, w, h, far), w, h, far)
        return p.indices.map { let s = p[$0] + q[$0] * 0.03; return s.z > 1e-8 ? SIMD2(s.x, s.y) / s.z : .zero }
    }

    /// Everything around somebody that lies in a corner of their outline, like the one between chin and shoulder.
    private static func filled(_ m: [Float], _ w: Int, _ h: Int, _ F: Float) -> [Bool] {
        let R = F * 0.55, far = distance(m.map { $0 > 0.5 }, w, h).map { $0 > R }
        return distance(far, w, h).map { $0 > R - 1 }
    }
    /// Loose hair beside the neck that the masks leave out: whatever stands out there from the wall around that corner, and is joined to the person. 0 or 1.
    /// `m`: how much of the person is where, `all`: the same for everybody, `c`: the middle of the face.
    private static func loose(_ v: [SIMD3<Float>], _ m: [Float], _ all: [Float], _ c: SIMD2<Float>, _ w: Int, _ h: Int, _ F: Float) -> [Float] {
        let round = filled(m, w, h, F)
        let corner = (0..<(w * h)).map { i -> Bool in let x = Float(i % w) - c.x, y = Float(i / w) - c.y; return round[i] && all[i] < 0.5 && y > 0 && y < F * 1.1 && abs(x) < F }
        var out = [Float](repeating: 0, count: w * h)
        guard corner.contains(true) else { return out }
        let near = distance(corner, w, h)
        let wall = carried(grid(w, h) { i in SIMD4(v[i], 1) * (!corner[i] && all[i] < 0.03 && near[i] < F * 0.12 ? 1 : 0) }, w, h, max(Int(F * 0.05), 2), max(Int(F * 0.2), 4))
        func stands(_ i: Int) -> Bool { corner[i] && wall[i] != .zero && simd_length(v[i] - wall[i]) > 0.10 }
        var edge = (0..<(w * h)).filter { i in let x = i % w; return stands(i) && (x > 0 && m[i - 1] >= 0.5 || x < w - 1 && m[i + 1] >= 0.5 || i >= w && m[i - w] >= 0.5 || i < w * (h - 1) && m[i + w] >= 0.5) }
        for i in edge { out[i] = 1 }
        while !edge.isEmpty {
            var next: [Int] = []
            for i in edge { let x = i % w; for o in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, i >= w ? i - w : i, i < w * (h - 1) ? i + w : i] where out[o] == 0 && stands(o) { out[o] = 1; next.append(o) } }
            edge = next
        }
        guard out.contains(1) else { return out }
        // Its thin ends too.
        let ends = distance(out.map { $0 > 0 }, w, h)
        return ends.indices.map { ends[$0] < F * 0.03 && all[$0] < 0.5 ? 1 : 0 }
    }
    /// The people alone, in grey, in front of an empty ground that stands out from them a little: on a plain shirt only the outline shows how somebody moved.
    private static func silhouette(_ v: [SIMD3<Float>], _ m: [Float], _ w: Int, _ h: Int, _ F: Float) -> [Float] {
        let g = v.map(grey), p = m.indices.map { SIMD4<Float>(g[$0], 0, 0, 1) * (m[$0] > 0.9 ? 1 : 0) }, c = carried(p, w, h, max(Int(F * 0.05), 2), max(Int(F * 0.16), 4))
        return m.indices.map { let ground = c[$0].x + (c[$0].x > 0.45 ? -0.25 : 0.25); return ground + (g[$0] - ground) * m[$0] }
    }
    /// How much brighter the first is than the second, for each colour.
    private static func gain(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>], _ use: (Int) -> Bool) -> SIMD3<Float>? {
        var ratios: [SIMD3<Float>] = []
        for i in stride(from: 0, to: a.count, by: 5) { let p = light(a[i]), q = light(b[i]); if min(p.min(), q.min()) > 0.01, max(a[i].max(), b[i].max()) < 0.97, use(i) { ratios.append(p / q) } }
        guard ratios.count > 60 else { return nil }
        func middle(_ k: Int) -> Float { let v = ratios.map { $0[k] }.sorted(); return min(max(v[v.count / 2], 0.6), 1.7) }
        return SIMD3(middle(0), middle(1), middle(2))
    }
    private static func light(_ v: SIMD3<Float>) -> SIMD3<Float> { v * v * (0.3 * v + 0.7) }         // close to linear, and quick
    private static func grey(_ v: SIMD3<Float>) -> Float { v.x * 0.3 + v.y * 0.6 + v.z * 0.1 }
    private static func opponent(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3((v.x + v.y + v.z) * 0.577, (v.x - v.y) * 0.9, ((v.x + v.y) * 0.5 - v.z) * 0.65) }
    /// The average of what is there (the fourth value says how much), carried on to where there is nothing.
    private static func carried(_ v: [SIMD4<Float>], _ w: Int, _ h: Int, _ close: Int, _ far: Int) -> [SIMD3<Float>] {
        let p = Motion.box(v, w, h, close), q = Motion.box(Motion.box(v, w, h, far), w, h, far)
        return v.indices.map { let s = p[$0] + q[$0] * 0.03; return s.w > 1e-5 ? SIMD3(s.x, s.y, s.z) / s.w : .zero }
    }
    /// The mask as a function of colour within small neighbourhoods (a guided filter). Asked with the colours of the full photo, it follows its edges exactly.
    private static func follow(_ c: [SIMD3<Float>], _ m: [Float], _ w: Int, _ h: Int, _ r: Int, _ e: Float) -> [SIMD4<Float>] {
        let A = Motion.box(grid(w, h) { SIMD4(c[$0], m[$0]) }, w, h, r), B = Motion.box(grid(w, h) { SIMD4(c[$0] * m[$0], 0) }, w, h, r)
        let C = Motion.box(grid(w, h) { SIMD4(c[$0] * c[$0].x, 0) }, w, h, r), D = Motion.box(grid(w, h) { SIMD4(c[$0].y * c[$0].y, c[$0].y * c[$0].z, c[$0].z * c[$0].z, 0) }, w, h, r)
        return Motion.box(grid(w, h) { i -> SIMD4<Float> in
            let u = SIMD3(A[i].x, A[i].y, A[i].z), p = A[i].w, k = SIMD3(B[i].x, B[i].y, B[i].z) - u * p
            let xx = C[i].x - u.x * u.x + e, xy = C[i].y - u.x * u.y, xz = C[i].z - u.x * u.z, yy = D[i].x - u.y * u.y + e, yz = D[i].y - u.y * u.z, zz = D[i].z - u.z * u.z + e
            let g = simd_float3x3(columns: (SIMD3(xx, xy, xz), SIMD3(xy, yy, yz), SIMD3(xz, yz, zz))).inverse * k
            return SIMD4(g, p - simd_dot(g, u))
        }, w, h, r)
    }
    /// How far each pixel is from the marked ones.
    static func distance(_ m: [Bool], _ w: Int, _ h: Int) -> [Float] {
        var d = m.map { $0 ? Float(0) : 1e6 }
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<h { for x in 0..<w { let i = y * w + x; var v = d[i]; if x > 0 { v = min(v, d[i - 1] + 1) }; if y > 0 { v = min(v, d[i - w] + 1); if x > 0 { v = min(v, d[i - w - 1] + 1.414) }; if x < w - 1 { v = min(v, d[i - w + 1] + 1.414) } }; d[i] = v } }
            for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) { let i = y * w + x; var v = d[i]; if x < w - 1 { v = min(v, d[i + 1] + 1) }; if y < h - 1 { v = min(v, d[i + w] + 1); if x < w - 1 { v = min(v, d[i + w + 1] + 1.414) }; if x > 0 { v = min(v, d[i + w - 1] + 1.414) } }; d[i] = v } }
        }
        return d
    }

    // MARK: Drawing it

    /// One person as they are laid into the main shot, at `k` times its working size: where, and the colours as display values. The fourth value is how much shows.
    struct Piece {
        var x = 0, y = 0, w = 0, h = 0, px: [SIMD4<Float>] = []
        /// How much of a pixel is only the main shot once more, and how much is the person. Only kept if this piece meets another one.
        var parts: [SIMD2<Float>] = []
        var frame: CGRect { CGRect(x: x, y: y, width: w, height: h) }
        /// Only what lies in this frame.
        func cropped(_ to: CGRect) -> Piece? {
            let r = to.intersection(frame)
            guard !r.isEmpty, !parts.isEmpty else { return nil }
            let a = Int(r.minX) - x, b = Int(r.minY) - y, W = Int(r.width), H = Int(r.height)
            func part<T>(_ v: [T]) -> [T] { (b..<(b + H)).flatMap { v[($0 * w + a)..<($0 * w + a + W)] } }
            return Piece(x: x + a, y: y + b, w: W, h: H, px: part(px), parts: part(parts))
        }
        /// Neighbours who are both exchanged. Each piece was worked out with everybody else as in the main shot. So wherever it only repeats the main shot, what the others brought stays,
        /// and the wall that somebody leaves behind never covers somebody else.
        func joined(with others: [Piece], main: (_ x: Int, _ y: Int) -> SIMD3<Float>) -> Piece {
            let near = others.filter { $0.frame.intersects(frame) }
            guard !near.isEmpty, !parts.isEmpty else { return self }
            let all = near + [self]
            var r = self
            r.px = GroupShot.each(w, h) { i in
                guard px[i].w > 0 else { return .zero }
                let X = x + i % w, Y = y + i / w
                func at(_ q: Piece) -> Int? { let u = X - q.x, v = Y - q.y; guard u >= 0, v >= 0, u < q.w, v < q.h, q.px[v * q.w + u].w > 0 else { return nil }; return v * q.w + u }
                guard near.contains(where: { at($0) != nil }) else { return px[i] }
                // The more of a person there is in a pixel, the later it comes.
                let old = main(X, Y)
                var c = old, done = 0
                while true {
                    var next = -1, least = Float.infinity
                    for (n, q) in all.enumerated() where done & (1 << n) == 0 { if let k = at(q), q.parts[k].y < least { least = q.parts[k].y; next = n } }
                    guard next >= 0 else { break }
                    done |= 1 << next
                    let q = all[next], k = at(q)!, v = q.px[k]
                    c += (SIMD3(v.x, v.y, v.z) + (c - old) * q.parts[k].x - c) * v.w
                }
                return SIMD4(simd_max(c, .zero), 1)
            }
            return r
        }
    }
    /// `meets`: another piece reaches into this one.
    func piece(_ p: Patch, scale k: Float, width: Int, height: Int, meets: Bool = false, look: @escaping Colours) -> Piece {
        let a = p.area
        guard !a.isNull else { return Piece() }
        let X = max(Int(Float(a.minX) * k), 0), Y = max(Int(Float(a.minY) * k), 0), w = min(Int(Float(a.maxX) * k) + 1, width) - X, h = min(Int(Float(a.maxY) * k) + 1, height) - Y
        guard w > 0, h > 0 else { return Piece() }
        var paint = Painter(p: p, look: look)
        if !p.hole.isEmpty { paint.filled = fill(p, k, paint) }
        let done = paint
        func at(_ i: Int) -> SIMD2<Float> { SIMD2(((Float(X + i % w) + 0.5) / k - p.x) * p.zoom - 0.5, ((Float(Y + i / w) + 0.5) / k - p.y) * p.zoom - 0.5) }
        let split = grid(w, h) { i -> SIMD2<Float> in let q = at(i); return Self.between(p.share, p.w, p.h, q.x, q.y) > 0.002 ? done.split(q) : .zero }
        var parts = [SIMD2<Float>](repeating: SIMD2(1, 0), count: meets ? w * h : 0)
        let px = parts.withUnsafeMutableBufferPointer { b in nonisolated(unsafe) let parts = b; return grid(w, h) { i -> SIMD4<Float> in
            let q = at(i), s = Self.between(p.share, p.w, p.h, q.x, q.y)
            guard s > 0.002 else { return .zero }
            var m = split[i]
            // Hairs are lines. A pixel that is alone with its opinion is only noise.
            if m.y > 0.002, m.y < 0.998 || m.x < 0.998 {
                var sum = SIMD2<Float>.zero, n: Float = 0
                let x = i % w, y = i / w
                for v in max(y - 1, 0)...min(y + 1, h - 1) { for u in max(x - 1, 0)...min(x + 1, w - 1) { sum += split[v * w + u]; n += 1 } }
                m = simd_min(m, sum / n * 2.6)
            }
            let c = done.colour(q, m)
            if meets { parts[i] = SIMD2(c.w > 0.998 ? 0 : done.kept(q) * (1 - c.w), c.w) }
            return SIMD4(simd_max(SIMD3(c.x, c.y, c.z), .zero), s)
        } }
        return Piece(x: X, y: Y, w: w, h: h, px: px, parts: parts)
    }
    /// What no shot shows is continued from the wall around it.
    func fill(_ p: Patch, _ scale: Float, _ paint: Painter) -> (at: SIMD2<Float>, k: Float, w: Int, h: Int, c: [SIMD3<Float>])? {
        var x0 = p.w, y0 = p.h, x1 = -1, y1 = -1
        for j in 0..<p.h { for i in 0..<p.w where p.hole[j * p.w + i] { x0 = min(x0, i); x1 = max(x1, i); y0 = min(y0, j); y1 = j } }
        guard x1 >= x0 else { return nil }
        let room = Int(p.face * 0.4)
        x0 = max(x0 - room, 0); y0 = max(y0 - room, 0); x1 = min(x1 + room, p.w - 1); y1 = min(y1 + room, p.h - 1)
        // As fine as the picture, but a very large one doesn't need that.
        let fine = scale / p.zoom, k = min(fine, (4_000_000 / Float((x1 - x0 + 1) * (y1 - y0 + 1))).squareRoot()), W = Int(Float(x1 - x0) * k) + 1, H = Int(Float(y1 - y0) * k) + 1
        guard W > 16, H > 16 else { return nil }
        let at = SIMD2(Float(x0), Float(y0))
        func q(_ i: Int) -> SIMD2<Float> { at + SIMD2(Float(i % W), Float(i / W)) / k }
        let map = p.hole.map { $0 ? Float(1) : 0 }
        let hole = grid(W, H) { i in let t = q(i); return Self.between(map, p.w, p.h, t.x, t.y) > 0.4 }
        // Neither the people nor the rest that nobody knows may be continued into it.
        let away = grid(W, H) { i in let t = q(i); return !hole[i] && (Self.between(p.gap, p.w, p.h, t.x, t.y) > 0.3 || Self.between(p.people, p.w, p.h, t.x, t.y) > 0.3 && Self.between(p.own, p.w, p.h, t.x, t.y) > 0.3) }
        let seen = grid(W, H) { paint.wall(q($0)) }, picture = Remover.Picture(W, H, seen, hole: hole, barred: away, aside: away)
        guard hole.contains(true), zip(hole, away).contains(where: { !$0 && !$1 }) else { return nil }
        Remover.fill(picture)
        return (at, k, W, H, picture.c)
    }

    static func between(_ v: [Float], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float {
        let x = min(max(x, 0), Float(w - 1)), y = min(max(y, 0), Float(h - 1)), i = min(Int(x), w - 2), j = min(Int(y), h - 2), a = x - Float(i), b = y - Float(j), k = j * w + i
        return (v[k] * (1 - a) + v[k + 1] * a) * (1 - b) + (v[k + w] * (1 - a) + v[k + w + 1] * a) * b
    }
    static func between(_ v: [SIMD3<Float>], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> SIMD3<Float> {
        let x = min(max(x, 0), Float(w - 1)), y = min(max(y, 0), Float(h - 1)), i = min(Int(x), w - 2), j = min(Int(y), h - 2), a = x - Float(i), b = y - Float(j), k = j * w + i
        return (v[k] * (1 - a) + v[k + 1] * a) * (1 - b) + (v[k + w] * (1 - a) + v[k + w + 1] * a) * b
    }
}

/// Works something out for every pixel, on all processor cores.
private func grid<T>(_ w: Int, _ h: Int, _ f: (Int) -> T) -> [T] {
    [T](unsafeUninitializedCapacity: w * h) { b, n in
        nonisolated(unsafe) let b = b, f = f
        DispatchQueue.concurrentPerform(iterations: h) { y in for i in (y * w)..<((y + 1) * w) { (b.baseAddress! + i).initialize(to: f(i)) } }
        n = w * h
    }
}
private func rise(_ x: Float, _ a: Float, _ b: Float) -> Float { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
private func between(_ v: [Float], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float { GroupShot.between(v, w, h, x, y) }
private func between(_ v: [SIMD3<Float>], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> SIMD3<Float> { GroupShot.between(v, w, h, x, y) }
