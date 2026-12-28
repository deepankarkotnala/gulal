import CoreGraphics
import Foundation
import ImageIO
import Metal
import Vision
import simd

/// Several shots of the same people, put together so that everyone looks good: each person comes from the shot that shows them best.
///
/// The shots are only read. The result is a photo of its own.
public final class GroupShot: @unchecked Sendable {
    /// One face in one of the shots.
    public struct Look: Sendable {
        /// As fractions of that shot.
        public let box: CGRect
        /// Higher is better; means nothing between different people.
        public internal(set) var score: Float
        public let closed: Bool, soft: Bool
        public let picture: CGImage?
        let openness: Float?
    }
    public struct Person: Identifiable, Sendable {
        public let id: Int
        /// One for each shot, nil where this person wasn't found.
        public internal(set) var looks: [Look?]
        /// A framed picture on the wall or a face on a poster: the same in every shot.
        public internal(set) var isPicture = false
    }
    /// A shot at working size, 8 bits, as it was taken.
    final class Sheet: @unchecked Sendable {
        let w: Int, h: Int, picture: CGImage
        /// The picture and the code here read the same memory.
        private let data: CFData, px: UnsafePointer<UInt8>
        init?(_ photo: Photo, _ engine: Engine) {
            guard let p = try? engine.pixels(photo, Adjustments(), longSide: GroupShot.longSide, space: .srgb, text: false) else { return nil }
            data = Data(p.pixels) as CFData
            guard let start = CFDataGetBytePtr(data), let c = GroupShot.picture(data, p.width, p.height) else { return nil }
            w = p.width; h = p.height; px = start; picture = c
        }
        var pixels: [UInt8] { Array(UnsafeBufferPointer(start: px, count: w * h * 4)) }
        @inline(__always) private func one(_ i: Int, _ j: Int) -> SIMD3<Float> { let k = (min(max(j, 0), h - 1) * w + min(max(i, 0), w - 1)) * 4; return SIMD3(Float(px[k]), Float(px[k + 1]), Float(px[k + 2])) }
        /// Display values between the pixels, averaged over `size` of them.
        func at(_ p: SIMD2<Float>, _ size: Float) -> SIMD3<Float> {
            if size > 1.4 {
                let n = size > 2.6 ? 3 : 2, s = size / Float(n); var sum = SIMD3<Float>.zero
                for j in 0..<n { for i in 0..<n { sum += at(p + SIMD2((Float(i) - Float(n - 1) / 2) * s, (Float(j) - Float(n - 1) / 2) * s), 1) } }
                return sum / Float(n * n)
            }
            let x = p.x - 0.5, y = p.y - 0.5, i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), a = x - Float(i), b = y - Float(j)
            return ((one(i, j) * (1 - a) + one(i + 1, j) * a) * (1 - b) + (one(i, j + 1) * (1 - a) + one(i + 1, j + 1) * a) * b) / 255
        }
    }
    static func picture(_ d: CFData, _ w: Int, _ h: Int) -> CGImage? {
        guard let p = CGDataProvider(data: d) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    static let longSide: CGFloat = 2400
    /// More shots than this only cost time.
    public static let most = 12

    /// The shots that go together.
    public let urls: [URL]
    /// Shots that show something else, or the same group from another place.
    public let others: [URL]
    public private(set) var people: [Person] = []
    /// The shot that everything else comes from.
    public let best: Int
    let engine: Engine
    private let sheets: [Sheet]
    /// Leads from every shot to the first one, in pixels of the working size.
    private let toFirst: [simd_float3x3]
    private let lock = NSLock()
    private var cuts: [SIMD2<Int32>: Cut?] = [:], misfits: [SIMD3<Int32>: (value: Float, outline: Bool)] = [:]
    /// The last few exchanges, ready for drawing. Each needs about 30 MB.
    private var made: [(key: SIMD3<Int32>, patch: Patch?)] = []
    private var large: (n: Int, tex: Tex)?, ended = false

    /// Opens the shots and finds out who is where. Takes about half a second for each; not for the main thread.
    /// `checks`: what is known about the shots already.
    public init(_ urls: [URL], checks known: [ShotCheck?] = [], engine: Engine = .shared, progress: @escaping @Sendable (Int) -> Void = { _ in }) throws {
        guard urls.count > 1 else { throw LUTError("Choose at least two shots of the same people.") }
        self.engine = engine
        final class Box: @unchecked Sendable { let lock = NSLock(); var sheets: [Int: Sheet] = [:], checks: [Int: ShotCheck] = [:], error: Error?, done = 0 }
        let box = Box(), turn = DispatchSemaphore(value: 2)
        // Two at a time: opening a photo needs a lot of memory for a moment.
        DispatchQueue.concurrentPerform(iterations: urls.count) { n in
            turn.wait(); defer { turn.signal() }
            autoreleasepool {
                do {
                    let p = try Photo(url: urls[n], engine: engine), s = Sheet(p, engine), c = (n < known.count ? known[n] : nil) ?? ShotCheck.examine(urls[n])?.check
                    box.lock.lock(); box.sheets[n] = s; box.checks[n] = c; box.done += 1; let d = box.done; box.lock.unlock()
                    progress(d)
                } catch { box.lock.lock(); box.error = error; box.lock.unlock() }
            }
        }
        if let e = box.error { throw e }
        guard box.sheets.count == urls.count, box.checks.count == urls.count else { throw LUTError("One of these photos couldn't be read.") }
        // All are laid over one of them. If that one turns out to be the odd one out, another one is tried.
        let every = urls.indices.map { box.sheets[$0]! }, tiny = every.map(Self.tiny)
        var over: [simd_float3x3?] = []
        for r in [0, urls.count - 1, urls.count / 2] {
            let m = every.indices.map { $0 == r ? matrix_identity_float3x3 : Self.overlay(every[$0], on: every[r], tiny[$0], tiny[r]) }
            if m.filter({ $0 != nil }).count > over.filter({ $0 != nil }).count { over = m }
            if over.filter({ $0 != nil }).count * 2 > urls.count { break }
        }
        let kept = urls.indices.filter { over[$0] != nil }
        guard kept.count > 1 else { throw LUTError("These photos don't show the same group from the same place. This works with shots taken one right after the other.") }
        self.urls = kept.map { urls[$0] }; others = urls.indices.filter { over[$0] == nil }.map { urls[$0] }
        sheets = kept.map { every[$0] }
        let checks = kept.map { box.checks[$0]! }, all = sheets, lead = kept.map { over[$0]! }
        toFirst = lead

        // The same person is at nearly the same place in every shot.
        var list: [(at: [SIMD2<Float>], width: Float, looks: [Look?])] = []
        for n in all.indices.sorted(by: { checks[$0].faces.count > checks[$1].faces.count }) {
            var free = Set(list.indices)
            let faces = checks[n].faces.map { f -> (ShotCheck.Face, SIMD2<Float>, Float) in
                let c = Self.apply(lead[n], SIMD2(Float(f.box.midX) * Float(all[n].w), Float(f.box.midY) * Float(all[n].h))), e = Self.apply(lead[n], SIMD2(Float(f.box.maxX) * Float(all[n].w), Float(f.box.midY) * Float(all[n].h)))
                return (f, c, simd_distance(c, e) * 2)
            }
            // The clearest pairs first.
            var pairs: [(Float, Int, Int)] = []
            for (i, f) in faces.enumerated() { for k in free { let q = list[k], c = q.at.reduce(.zero, +) / Float(q.at.count), d = simd_distance(c, f.1) / max(q.width, f.2), r = f.2 / q.width; if d < 1.1, r > 0.6, r < 1.65 { pairs.append((d, i, k)) } } }
            var used = Set<Int>()
            func look(_ f: ShotCheck.Face) -> Look { Look(box: f.box, score: Self.score(f), closed: f.blinks || (f.openness ?? 1) < 0.115 && (f.mouth ?? 0) < 0.4, soft: (f.blur ?? 0) > 1.4, picture: Self.portrait(all[n], f.box), openness: f.openness) }
            for (_, i, k) in pairs.sorted(by: { $0.0 < $1.0 }) where !used.contains(i) && free.contains(k) { used.insert(i); free.remove(k); list[k].at.append(faces[i].1); list[k].looks[n] = look(faces[i].0) }
            for (i, f) in faces.enumerated() where !used.contains(i) { var l = [Look?](repeating: nil, count: all.count); l[n] = look(f.0); list.append(([f.1], f.2, l)) }
        }
        let first = all[0]
        var found = list.sorted { $0.at[0].x < $1.at[0].x }.enumerated().map { n, q in Person(id: n, looks: q.looks) }
        for i in found.indices {
            // Some people's eyes are narrow when they are open. What counts is how far this person's own eyes open.
            let open = found[i].looks.compactMap { $0?.openness }.sorted(), wide = open.isEmpty ? 0.25 : open[open.count * 3 / 4]
            for k in found[i].looks.indices { if let o = found[i].looks[k]?.openness, wide > 0.12, o < wide * 0.62 { found[i].looks[k]!.score -= 0.45 * min((wide * 0.62 - o) / (wide * 0.25), 1) } }
            // Never moves against the wall, and looks alike to the pixel: a picture of somebody.
            let q = list.sorted { $0.at[0].x < $1.at[0].x }[i], middle = q.at.reduce(.zero, +) / Float(q.at.count)
            found[i].isPicture = q.at.count > 1 && q.at.allSatisfy { simd_distance($0, middle) < q.width * 0.03 } && (q.looks.compactMap { $0 }.map(\.score).max() ?? 1) < 0.45 && q.width < Float(first.w) * 0.2
        }
        people = found
        // The best main shot is the one in which the most people look their best already.
        let persons = found.filter { !$0.isPicture }
        best = all.indices.max { a, b in
            func value(_ n: Int) -> Float { persons.reduce(0) { sum, p in let top = p.looks.compactMap { $0?.score }.max() ?? 0; return sum + (p.looks[n].map { max($0.score - top, -0.5) } ?? -1.5) } }
            return value(a) < value(b)
        } ?? 0
    }

    /// For tests, where people are drawn: who is where is known then, and doesn't have to be found.
    init(_ photos: [Photo], people: [Person], engine: Engine = .shared, who: @escaping (_ person: Int, _ shot: Int, _ x: Float, _ y: Float) -> SIMD2<Float>) throws {
        self.engine = engine; self.people = people
        urls = photos.map(\.url); others = []; best = 0
        let all = try photos.map { try Sheet($0, engine) ?? { throw LUTError("no picture") }() }, tiny = all.map(Self.tiny)
        sheets = all
        toFirst = all.indices.map { $0 == 0 ? matrix_identity_float3x3 : Self.overlay(all[$0], on: all[0], tiny[$0], tiny[0]) ?? matrix_identity_float3x3 }
        for p in people { for (n, l) in p.looks.enumerated() where l != nil { cuts[SIMD2(Int32(p.id), Int32(n))] = Cut(all[n].w, all[n].h) { who(p.id, n, $0, $1) } } }
    }

    private static func score(_ f: ShotCheck.Face) -> Float {
        var s = f.quality
        if let o = f.openness, o < 0.15, (f.mouth ?? 0) < 0.4 { s -= 0.5 * min((0.15 - o) / 0.05, 1) }
        if let b = f.blur, b > 0.95 { s -= min((b - 0.95) * 0.6, 0.5) }
        return s
    }
    private static func portrait(_ s: Sheet, _ b: CGRect) -> CGImage? {
        let r = CGRect(x: b.minX * CGFloat(s.w), y: b.minY * CGFloat(s.h), width: b.width * CGFloat(s.w), height: b.height * CGFloat(s.h)), k = max(r.width, r.height) * 1.5
        return s.picture.cropping(to: CGRect(x: r.midX - k / 2, y: r.midY - k * 0.52, width: k, height: k).integral)?.shrunk(to: 200)?.makeImage()
    }

    func sheet(_ n: Int) -> Sheet { sheets[n] }

    // MARK: Choosing

    /// The shot to take each person from: the best one that goes together with the main shot. Small differences aren't worth a change.
    public func suggestion(main: Int) -> [Int: Int] {
        var tries: [(person: Int, shot: Int)] = []
        for p in people where !p.isPicture {
            guard let own = p.looks[main] else { continue }
            let better = p.looks.indices.filter { n in n != main && (p.looks[n].map { l in l.score > own.score + (own.closed ? 0.05 : 0.10) && !(l.closed && !own.closed) } ?? false) }.sorted { p.looks[$0]!.score > p.looks[$1]!.score }
            tries += better.prefix(4).map { (p.id, $0) }
        }
        together(tries.count) { i in _ = misfit(tries[i].person, tries[i].shot, main) }
        var best: [Int: (shot: Int, value: Float)] = [:]
        for (p, n) in tries { let m = misfit(p, n, main); if m < Self.limit { let v = people[p].looks[n]!.score - m * 4; if v > best[p]?.value ?? -.infinity { best[p] = (n, v) } } }
        return best.mapValues(\.shot)
    }
    /// How well this person goes into the main shot: `good`, `close` if the join could show, or `no`.
    public enum Match: Sendable { case good, close, no }
    public func match(person: Int, from n: Int, into main: Int) -> Match { let m = n == main ? 0 : misfit(person, n, main); return m < 0.028 ? .good : m < Self.limit ? .close : .no }
    /// Finds out about everybody and every shot, several at a time. `wanted` is asked before each one.
    public func matches(main: Int, wanted: @Sendable () -> Bool, _ found: @Sendable (_ person: Int, _ shot: Int, Match) -> Void) {
        let list = people.filter { !$0.isPicture && $0.looks[main] != nil }.flatMap { p in p.looks.indices.filter { $0 != main && p.looks[$0] != nil }.map { (p.id, $0) } }
        together(list.count) { i in if wanted() { found(list[i].0, list[i].1, match(person: list[i].0, from: list[i].1, into: main)) } }
    }
    /// A small copy of a shot.
    public func thumbnail(_ n: Int, _ size: Int) -> CGImage? { sheets[n].picture.shrunk(to: size)?.makeImage() }
    /// Nobody waits for the rest any more.
    public func end() { lock.lock(); ended = true; lock.unlock() }

    /// Up to here, exchanges look as if they had been photographed. Beyond it, people stood too differently.
    static let limit: Float = 0.04
    /// How different both shots are along the seam.
    func misfit(_ person: Int, _ n: Int, _ main: Int) -> Float { way(person, n, main).value }
    /// The same, and which of the two ways of measuring the movement gave it.
    private func way(_ person: Int, _ n: Int, _ main: Int) -> (value: Float, outline: Bool) {
        let key = SIMD3(Int32(person), Int32(n), Int32(main))
        lock.lock(); if let m = misfits[key] { lock.unlock(); return m }; let stop = ended; lock.unlock()
        if stop { return (9, false) }
        func test(_ outline: Bool) -> Float { autoreleasepool { work(person, n, main, complete: false, byOutline: outline)?.misfit ?? 9 } }
        var m = (value: test(false), outline: false)
        if m.value > 0.028 { let v = test(true); if v < m.value * 0.9 { m = (v, true) } }
        lock.lock(); misfits[key] = m; lock.unlock()
        return m
    }
    /// Several at the same time, but not all: each needs memory while it is worked out.
    private func together(_ n: Int, _ f: @Sendable (Int) -> Void) {
        let turn = DispatchSemaphore(value: 3)
        DispatchQueue.concurrentPerform(iterations: n) { i in turn.wait(); defer { turn.signal() }; f(i) }
    }

    // MARK: Laying one shot over another

    static func apply(_ m: simd_float3x3, _ p: SIMD2<Float>) -> SIMD2<Float> { let v = m * SIMD3(p, 1); return SIMD2(v.x, v.y) / v.z }
    /// Leads from a place in `a` to the same place in `b`, going by what is in the background. Nil if they show something else.
    private static func overlay(_ a: Sheet, on b: Sheet, _ ta: Tiny, _ tb: Tiny) -> simd_float3x3? {
        let plain = simd_float3x3(diagonal: SIMD3(Float(b.w) / Float(a.w), Float(b.h) / Float(a.h), 1))
        var best = (m: plain, alike: alike(ta, tb, a, b, plain))
        if let p = a.picture.shrunk(to: 1000)?.makeImage(), let q = b.picture.shrunk(to: 1000)?.makeImage() {
            let r = VNHomographicImageRegistrationRequest(targetedCGImage: p)
            if (try? VNImageRequestHandler(cgImage: q, orientation: .up).perform([r])) != nil, let m = r.results?.first?.warpTransform {
                // Vision counts from the bottom, in pixels of the small copies.
                func inn(_ s: CGImage, _ w: Int, _ h: Int) -> simd_float3x3 { simd_float3x3(rows: [SIMD3(Float(s.width) / Float(w), 0, 0), SIMD3(0, -Float(s.height) / Float(h), Float(s.height)), SIMD3(0, 0, 1)]) }
                let t = inn(q, b.w, b.h).inverse * m * inn(p, a.w, a.h)
                // It has to be a small movement, or something went wrong.
                let c = SIMD2(Float(a.w), Float(a.h)) / 2, d = simd_distance(apply(t, c), c * SIMD2(Float(b.w) / Float(a.w), Float(b.h) / Float(a.h))), e = simd_distance(apply(t, c + SIMD2(100, 0)), apply(t, c)) / 100
                if d < Float(b.w) * 0.35, e > 0.6, e < 1.6 { let k = alike(ta, tb, a, b, t); if k > best.alike - 0.01 { best = (t, k) } }
            }
        }
        return best.alike > 0.72 ? best.m : nil
    }
    /// A very small copy in grey, to see whether two shots show the same.
    typealias Tiny = (w: Int, h: Int, v: [Float])
    private static func tiny(_ s: Sheet) -> Tiny {
        let w = 96, h = max(96 * s.h / s.w, 8)
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)
            c?.interpolationQuality = .high; c?.draw(s.picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (w, h, px.map { Float($0) / 255 })
    }
    /// 1: the same picture, 0: nothing in common.
    private static func alike(_ ta: Tiny, _ tb: Tiny, _ a: Sheet, _ b: Sheet, _ m: simd_float3x3) -> Float {
        let back = m.inverse, ka = SIMD2(Float(ta.w) / Float(a.w), Float(ta.h) / Float(a.h)), kb = SIMD2(Float(b.w) / Float(tb.w), Float(b.h) / Float(tb.h))
        var n: Float = 0, x: Float = 0, y: Float = 0, xx: Float = 0, yy: Float = 0, xy: Float = 0
        for j in 0..<tb.h { for i in 0..<tb.w {
            let p = apply(back, SIMD2(Float(i) + 0.5, Float(j) + 0.5) * kb) * ka - 0.5
            guard p.x >= 0, p.y >= 0, p.x < Float(ta.w - 1), p.y < Float(ta.h - 1) else { continue }
            let u = between(ta.v, ta.w, ta.h, p.x, p.y), v = tb.v[j * tb.w + i]
            n += 1; x += u; y += v; xx += u * u; yy += v * v; xy += u * v
        } }
        guard n > Float(tb.w * tb.h) * 0.4 else { return 0 }
        return (xy / n - x * y / n / n) / (max((xx / n - x * x / n / n) * (yy / n - y * y / n / n), 1e-9)).squareRoot()
    }

    /// What is needed to take somebody over.
    func patch(person: Int, from n: Int, into main: Int) -> Patch? {
        let key = SIMD3(Int32(person), Int32(n), Int32(main))
        lock.lock(); if let i = made.firstIndex(where: { $0.key == key }) { let p = made.remove(at: i); made.append(p); lock.unlock(); return p.patch }; lock.unlock()
        let outline = way(person, n, main).outline, p = autoreleasepool { work(person, n, main, byOutline: outline) }
        lock.lock(); made.append((key, p)); if made.count > 8 { made.removeFirst() }; lock.unlock()
        return p
    }
    /// Everybody who is taken from another shot.
    private func patches(main: Int, _ choice: [Int: Int]) -> [Patch] {
        let list = choice.filter { $0.value != main && people.indices.contains($0.key) && sheets.indices.contains($0.value) }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        final class Box: @unchecked Sendable { let lock = NSLock(); var all: [Int: Patch] = [:] }
        let box = Box()
        together(list.count) { i in if let p = patch(person: list[i].key, from: list[i].value, into: main), !p.area.isNull { box.lock.lock(); box.all[i] = p; box.lock.unlock() } }
        return list.indices.compactMap { box.all[$0] }
    }
    /// Who is where around this person in one of the shots.
    func cut(_ person: Int, _ n: Int) -> Cut? {
        let key = SIMD2(Int32(person), Int32(n))
        lock.lock(); if let c = cuts[key] { lock.unlock(); return c }; lock.unlock()
        let c = people[person].looks[n].flatMap { Cut(sheets[n], $0.box) }
        lock.lock(); cuts[key] = .some(c); lock.unlock()
        return c
    }
    /// The other shots, the ones taken closest to this one first.
    func sheets(near n: Int) -> [Int] { sheets.indices.filter { $0 != n }.sorted { abs($0 - n) < abs($1 - n) } }
    /// Leads from a place in one shot to the same place in another one.
    func lead(from a: Int, to b: Int) -> simd_float3x3 { toFirst[b].inverse * toFirst[a] }
    static func each<T>(_ w: Int, _ h: Int, _ f: (Int) -> T) -> [T] {
        [T](unsafeUninitializedCapacity: w * h) { b, n in
            nonisolated(unsafe) let b = b, f = f
            DispatchQueue.concurrentPerform(iterations: h) { y in for i in (y * w)..<((y + 1) * w) { (b.baseAddress! + i).initialize(to: f(i)) } }
            n = w * h
        }
    }

    // MARK: Putting it together

    /// The finished group at working size. `choice`: which shot each person comes from.
    public func preview(main: Int, _ choice: [Int: Int]) -> CGImage? {
        let A = sheets[main], list = patches(main: main, choice)
        if list.isEmpty { return A.picture }
        var px = A.pixels
        let sheets = sheets
        joined(list, scale: 1) { p, meets in piece(p, scale: 1, width: A.w, height: A.h, meets: meets) { sheets[$0].at($1, 1) } } main: { x, y in A.at(SIMD2(Float(x) + 0.5, Float(y) + 0.5), 1) } use: { Self.lay($0, on: &px, 0, 0, A.w, A.h) }
        return Self.picture(Data(px) as CFData, A.w, A.h)
    }
    /// Draws one after the other. Where two of them meet, the later one already contains both.
    private func joined(_ list: [Patch], scale k: CGFloat, _ draw: (Patch, Bool) throws -> Piece, main: (_ x: Int, _ y: Int) -> SIMD3<Float>, use: (Piece) throws -> Void) rethrows {
        // A little larger than the pieces will be.
        let frames = list.map { CGRect(x: $0.area.minX * k, y: $0.area.minY * k, width: $0.area.width * k, height: $0.area.height * k).insetBy(dx: -2, dy: -2).integral }
        // Of a piece that is done, only the strips are kept that reach into later ones.
        var strips: [Int: [Piece]] = [:]
        for (i, p) in list.enumerated() {
            let later = frames.indices.filter { $0 > i && frames[$0].intersects(frames[i]) }, before = strips.removeValue(forKey: i) ?? []
            let q = try draw(p, !later.isEmpty || !before.isEmpty)
            for j in later { if let c = q.cropped(frames[j]) { strips[j, default: []].append(c) } }
            try use(q.joined(with: before, main: main))
        }
    }
    /// Lays one person over 8-bit colours that begin at `x`, `y`.
    private static func lay(_ q: Piece, on px: inout [UInt8], _ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        for i in 0..<(q.w * q.h) where q.px[i].w > 0 {
            let u = q.x + i % q.w - x, v = q.y + i / q.w - y, c = q.px[i]
            guard u >= 0, v >= 0, u < w, v < h else { continue }
            for j in 0..<3 { let k = (v * w + u) * 4 + j; px[k] = UInt8(min(max(Float(px[k]) * (1 - c.w) + c[j] * 255 * c.w + 0.5, 0), 255)) }
        }
    }
    /// The part around one person at full size, as it was and just as it will be saved. `area` says where it lies, as fractions of the photo.
    public func detail(main: Int, _ choice: [Int: Int], person: Int) throws -> (before: CGImage, after: CGImage, area: CGRect)? {
        guard people.indices.contains(person), let b = people[person].looks[main]?.box else { return nil }
        lock.lock(); var known = large; lock.unlock()
        // It is kept, because the next one to be looked at is probably in the same shot.
        if known?.n != main { let t = try Photo(url: urls[main], engine: engine).full(engine: engine); known = (main, t); lock.lock(); large = known; lock.unlock() }
        let full = known!.tex, W = CGFloat(full.width), H = CGFloat(full.height), F = b.width * W
        let r = CGRect(x: b.midX * W - F * 2.1, y: b.midY * H - F * 1.6, width: F * 4.2, height: F * 3.6).intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
        let here = try Part(full, r, engine), k = CGFloat(full.width) / CGFloat(sheets[main].w)
        var px = [UInt8](repeating: 255, count: here.w * here.h * 4)
        for i in 0..<(here.w * here.h) { let c = here.v[i]; for j in 0..<3 { px[i * 4 + j] = UInt8(min(max(Float(c[j]) * 255 + 0.5, 0), 255)) } }
        guard let before = Self.picture(Data(px) as CFData, here.w, here.h) else { return nil }
        let list = patches(main: main, choice).filter { CGRect(x: $0.area.minX * k, y: $0.area.minY * k, width: $0.area.width * k, height: $0.area.height * k).intersects(r) }
        if !list.isEmpty { try pieces(list, main: main, full) { Self.lay($0, on: &px, here.x, here.y, here.w, here.h) } }
        guard let after = list.isEmpty ? before : Self.picture(Data(px) as CFData, here.w, here.h) else { return nil }
        return (before, after, CGRect(x: CGFloat(here.x) / W, y: CGFloat(here.y) / H, width: CGFloat(here.w) / W, height: CGFloat(here.h) / H))
    }
    /// The parts of the main shot that change, as fractions of it.
    public func changed(main: Int, _ choice: [Int: Int]) -> [CGRect] {
        let w = CGFloat(sheets[main].w), h = CGFloat(sheets[main].h)
        return patches(main: main, choice).map { CGRect(x: $0.area.minX / w, y: $0.area.minY / h, width: $0.area.width / w, height: $0.area.height / h) }
    }
    /// A part of a photo at full size, for reading between its pixels.
    struct Part: @unchecked Sendable {
        let x: Int, y: Int, w: Int, h: Int, v: [SIMD4<Float16>]
        /// Values are kept as shown brightness, like those of the small copies. Colours beyond sRGB lie below zero or above one.
        init(_ t: Tex, _ r: CGRect, _ e: Engine) throws {
            let r = r.integral.intersection(CGRect(origin: .zero, size: t.size))
            guard r.width >= 1, r.height >= 1 else { x = 0; y = 0; w = 1; h = 1; v = [.zero]; return }
            x = Int(r.minX); y = Int(r.minY); w = Int(r.width); h = Int(r.height)
            let pass = try Pass(e.gpu), (b, row) = try pass.readable(t.texture, region: MTLRegionMake2D(x, y, w, h), bytesPerPixel: 8), W = w
            try pass.finish()
            nonisolated(unsafe) let p = UnsafePointer(b.contents().assumingMemoryBound(to: Float16.self))
            v = GroupShot.each(w, h) { i in let k = i / W * (row / 2) + i % W * 4; return SIMD4<Float16>(SIMD4(GroupShot.display(SIMD3(Float(p[k]), Float(p[k + 1]), Float(p[k + 2]))), 0)) }
        }
        /// As sharp as it can be without inventing anything.
        func at(_ p: SIMD2<Float>) -> SIMD3<Float> {
            let a = p.x - 0.5 - Float(x), b = p.y - 0.5 - Float(y), i = Int(a.rounded(.down)), j = Int(b.rounded(.down)), f = a - Float(i), g = b - Float(j)
            func weights(_ t: Float) -> SIMD4<Float> { SIMD4(((2 - t) * t - 1) * t, (3 * t - 5) * t * t + 2, ((4 - 3 * t) * t + 1) * t, (t - 1) * t * t) * 0.5 }
            let u = weights(f), q = weights(g)
            var sum = SIMD4<Float>.zero
            for m in 0..<4 { let l = min(max(j + m - 1, 0), h - 1) * w; var s = SIMD4<Float>.zero; for n in 0..<4 { s += SIMD4<Float>(v[l + min(max(i + n - 1, 0), w - 1)]) * u[n] }; sum += s * q[m] }
            return SIMD3(sum.x, sum.y, sum.z)
        }
    }
    /// Between the light of the full photo and the display values everything here is worked out in.
    static func display(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(ColorMath.encode(ColorMath.workToSRGB * SIMD3<Double>(v))) }
    static func linear(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(ColorMath.srgbToWork * ColorMath.decode(SIMD3<Double>(v))) }
    /// Draws everybody who is exchanged at full size, one after the other.
    private func pieces(_ list: [Patch], main: Int, _ full: Tex, next: () -> Void = {}, _ use: (Piece) throws -> Void) throws {
        let k = Float(full.width) / Float(sheets[main].w)
        // One full photo needs 200 MB. So they are opened one after the other, and only the parts that are needed are kept.
        var parts: [SIMD2<Int>: Part] = [:], scale: [Int: Float] = [main: k]
        func around(_ from: [SIMD2<Float>], _ used: (Int) -> Bool, _ m: Float) -> CGRect {
            var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
            for j in stride(from: 0, to: from.count, by: 3) where used(j) { lo = simd_min(lo, from[j]); hi = simd_max(hi, from[j]) }
            return hi.x > lo.x ? CGRect(x: CGFloat(lo.x * m) - 16, y: CGFloat(lo.y * m) - 16, width: CGFloat((hi.x - lo.x) * m) + 32, height: CGFloat((hi.y - lo.y) * m) + 32) : .null
        }
        for n in Set(list.flatMap(\.shots)).sorted() {
            try autoreleasepool {
                let other = try Photo(url: urls[n], engine: engine).full(engine: engine), m = Float(other.width) / Float(sheets[n].w)
                scale[n] = m
                for (i, p) in list.enumerated() where p.shots.contains(n) {
                    var r = p.shot == n ? around(p.from, { p.share[$0] > 0 }, m) : .null
                    for v in p.walls where v.shot == n { r = r.union(around(v.from, { v.share[$0] > 0 }, m)) }
                    if !r.isNull { parts[SIMD2(i, n)] = try Part(other, r, engine) }
                }
            }
            next()
        }
        // What the graphics processor keeps for the next photo isn't needed for a while.
        engine.gpu.trim()
        var i = 0, mine: [Int: Part] = [:]
        try joined(list, scale: CGFloat(k)) { p, meets in
            parts[SIMD2(i, main)] = try Part(full, CGRect(x: CGFloat(p.x * k) - 8, y: CGFloat(p.y * k) - 8, width: CGFloat(Float(p.w) / p.zoom * k) + 16, height: CGFloat(Float(p.h) / p.zoom * k) + 16), engine)
            let own = parts.filter { $0.key.x == i }.reduce(into: [Int: Part]()) { $0[$1.key.y] = $1.value }, scale = scale
            mine = own
            return piece(p, scale: k, width: full.width, height: full.height, meets: meets) { n, at in own[n]?.at(at * (scale[n] ?? 1)) ?? .zero }
        } main: { x, y in mine[main]?.at(SIMD2(Float(x) + 0.5, Float(y) + 0.5)) ?? .zero } use: { q in
            try use(q)
            for n in list[i].shots + [main] { parts[SIMD2(i, n)] = nil }
            mine = [:]; i += 1
            next()
        }
    }
    /// Writes the finished group as a photo of its own, at full size and with the camera data of the main shot. The shots themselves aren't touched.
    /// Returns by how many stops it was darkened to keep everything a RAW file holds above white; the edits have to make it brighter by as much.
    @discardableResult public func write(main: Int, _ choice: [Int: Int], to url: URL, progress: @Sendable (Double) -> Void = { _ in }) throws -> Double {
        // The photo that is kept for looking closely isn't needed now, and takes 200 MB.
        lock.lock(); large = nil; lock.unlock()
        let photo = try Photo(url: urls[main], engine: engine), full = try photo.full(engine: engine), list = patches(main: main, choice)
        var step = 0.0, patches: [FillPatch] = []
        let steps = Double(Set(list.flatMap(\.shots)).count + list.count + 1)
        try pieces(list, main: main, full, next: { step += 1; progress(min(step / steps, 0.98)) }) { q in
            let px = Self.each(q.w, q.h) { j -> SIMD4<Float16> in let v = q.px[j]; return v.w > 0 ? SIMD4<Float16>(SIMD4(simd_max(Self.linear(SIMD3(v.x, v.y, v.z)), .zero), v.w)) : .zero }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: q.w, height: q.h, mipmapped: false); d.usage = .shaderRead; d.storageMode = .shared
            guard let t = engine.gpu.device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory for this.") }
            t.replace(region: MTLRegionMake2D(0, 0, q.w, q.h), mipmapLevel: 0, withBytes: px, bytesPerRow: q.w * 8)
            patches.append(FillPatch(strokes: [], rect: CGRect(x: q.x, y: q.y, width: q.w, height: q.h), full: Tex(shared: t), hole: [], gone: false, single: false))
        }
        let pass = try Pass(engine.gpu), done = try engine.lay(pass, full, patches, map: Engine.sourceMap(photo.size, Geometry()), base: photo.size, photo: photo.size)
        try pass.finish()
        patches = []
        photo.replaceFull(done)
        engine.gpu.trim()
        var s = ExportSettings.fullQuality, a = Adjustments()
        s.keepLocation = true
        let profile = photo.properties[kCGImagePropertyProfileName as String] as? String ?? ""
        s.space = profile.contains("Adobe RGB") ? .adobeRGB : photo.isRaw || profile.contains("P3") ? .displayP3 : .srgb
        s.format = url.pathExtension.lowercased() == "tif" ? .tiff : .jpeg
        // A RAW file holds more than white. Darkened by as much, all of it fits into the new file.
        let stops = photo.peak > 1.001 ? log2(photo.peak) : 0
        a.exposure = -stops
        try Exporter(engine: engine).export(photo, a, s, to: url)
        progress(1)
        return stops
    }
    /// What the new file is called: next to the main shot, with a name that isn't taken.
    public func freeName(main: Int) -> URL {
        let u = urls[main], raw = Photo.rawExtensions.contains(u.pathExtension.lowercased()), folder = u.deletingLastPathComponent(), name = u.deletingPathExtension().lastPathComponent + " best faces", e = raw || ["tif", "tiff", "png"].contains(u.pathExtension.lowercased()) ? "tif" : "jpg"
        var n = 1
        while true { let f = folder.appendingPathComponent(name + (n == 1 ? "" : " \(n)")).appendingPathExtension(e); if !FileManager.default.fileExists(atPath: f.path) { return f }; n += 1 }
    }
}
