import Foundation
import CoreGraphics
import CoreML
import Metal
import Vision
import simd

/// A wider aperture than the photo was taken with: what is behind or in front of the subject goes out of focus, the more the
/// further away it is.
public struct Lens: Codable, Equatable, Sendable {
    /// The aperture to imitate, for example 1.4.
    public var aperture: Double
    /// What is sharp, as shares of the photo from the top left. Nil: the main face, or else the main subject.
    public var focus: CGPoint?
    /// 0...100: how brightly lamps and other small lights shine when they become discs.
    public var lights = 50.0
    /// Keeps everything of a person sharp. A real lens would already lose a hand or an ear at these apertures.
    public var people = true
    /// 25...200 percent of what a real lens would do.
    public var strength = 100.0
    public init(aperture: Double) { self.aperture = aperture }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aperture = try c.decode(Double.self, forKey: .aperture); focus = try? c.decodeIfPresent(CGPoint.self, forKey: .focus)
        lights = (try? c.decode(Double.self, forKey: .lights)) ?? 50; people = (try? c.decode(Bool.self, forKey: .people)) ?? true; strength = (try? c.decode(Double.self, forKey: .strength)) ?? 100
    }
    public static let stops: [Double] = [0.95, 1.2, 1.4, 1.8, 2, 2.8, 4, 5.6, 8]
}

/// Works out how far away everything in a photo is. The network gives one over the distance, up to a scale; the sky is 0.
public enum DepthFinder {
    /// Where the network is. The app sets this to the copy in its bundle.
    public nonisolated(unsafe) static var modelURL: URL?
    private static let lock = NSLock(), side = 770
    private nonisolated(unsafe) static var loaded: MLModel?
    public static var isAvailable: Bool { modelURL != nil }
    /// Gives its memory back, about 200 MB. Loading it again takes less than a tenth of a second.
    public static func forgetModel() { lock.lock(); loaded = nil; lock.unlock() }

    static func depth(of picture: CGImage) -> (values: [Float], side: Int)? {
        lock.lock(); defer { lock.unlock() }
        // On the graphics processor. The Neural Engine would prepare it for 20 seconds after every new version of the app.
        if loaded == nil, let u = modelURL { let c = MLModelConfiguration(); c.computeUnits = .cpuAndGPU; loaded = try? MLModel(contentsOf: u, configuration: c) }
        guard let m = loaded else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let b = buffer else { return nil }
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b), width: side, height: side, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: OutputSpace.srgb.cgColorSpace,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.interpolationQuality = .high
        ctx?.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        CVPixelBufferUnlockBaseAddress(b, [])
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: b)]), let d = try? m.prediction(from: input).featureValue(for: "depth")?.imageBufferValue else { return nil }
        CVPixelBufferLockBaseAddress(d, .readOnly); defer { CVPixelBufferUnlockBaseAddress(d, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(d) == kCVPixelFormatType_OneComponent16Half, let p = CVPixelBufferGetBaseAddress(d) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(d)
        var out = [Float](repeating: 0, count: side * side)
        for y in 0..<side { let q = (p + y * row).assumingMemoryBound(to: Float16.self); for x in 0..<side { out[y * side + x] = max(Float(q[x]), 0) } }
        return (out, side)
    }
}

/// Everything the lens needs to know about a photo, for one place in focus. The aperture isn't part of it, so that its slider is quick.
final class LensMap: @unchecked Sendable {
    /// What stays sharp, and one over the distance: both as edge-following coefficients, like masks.
    let sharp, depth: Tex
    /// The colour of what is sharp near its edge; alpha: how well the colours tell it from what is behind.
    let front: Tex
    /// The colour of what is behind; alpha: how close the edge is.
    let back: Tex
    /// Red: one over the distance of what is behind the subject. Green: 1 along its outline and right beside it. Blue: burnt-out light. Alpha: how near the subject is, for loose hairs.
    let behind: Tex
    /// One over the distance as the network gave it, without following the edges.
    let plain: Tex
    /// One over the distance of what is sharp, and that distance in millimetres.
    let focus: Float, distance: Double
    /// Whether something stands in front of what is sharp.
    let nearer: Bool
    /// Where the focus is, as shares of the photo.
    let place: CGPoint
    init(sharp: Tex, depth: Tex, plain: Tex, front: Tex, back: Tex, behind: Tex, focus: Float, distance: Double, nearer: Bool, place: CGPoint) { self.nearer = nearer; self.place = place; self.sharp = sharp; self.depth = depth; self.plain = plain; self.front = front; self.back = back; self.behind = behind; self.focus = focus; self.distance = distance }
}

extension SceneAnalysis {
    /// One over the distance for every pixel, up to a scale. Nil without the network.
    func depth() -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        if let d = _depth { return d }
        guard let (v, n) = DepthFinder.depth(of: picture) else { return nil }
        _depth = resample(n, n) { v[$1 * n + $0] }
        return _depth
    }

    /// Coefficients in half precision. For a blur that is exact enough, and it takes half the memory.
    private func half(_ v: [SIMD4<Float>]) -> Tex? { texture(each { SIMD4<Float16>(simd_clamp(v[$0], SIMD4(repeating: -6e4), SIMD4(repeating: 6e4))) }, width, height) }
    private func single(_ v: [Float16]) -> Tex? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = gpu.device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: v, bytesPerRow: width * 2)
        return Tex(shared: t)
    }
    /// A quarter of the pixels, for what changes slowly.
    private func halved(_ v: [SIMD4<Float16>]) -> Tex? {
        let w = max(width / 2, 1), h = max(height / 2, 1)
        var px = [SIMD4<Float16>](repeating: .zero, count: w * h)
        for y in 0..<h { for x in 0..<w { let a = 2 * y * width + 2 * x, b = min(2 * y + 1, height - 1) * width + 2 * x, c = min(1, width - 1); px[y * w + x] = SIMD4<Float16>((SIMD4<Float>(v[a]) + SIMD4<Float>(v[a + c]) + SIMD4<Float>(v[b]) + SIMD4<Float>(v[b + c])) / 4) } }
        return texture(px, w, h)
    }

    /// The things macOS would lift out of the photo, and which of them is at a place.
    private func subject(at p: Int?) -> [Float]? {
        let r = VNGenerateForegroundInstanceMaskRequest(), h = VNImageRequestHandler(cgImage: picture, orientation: .up)
        guard (try? h.perform([r])) != nil, let o = r.results?.first, !o.allInstances.isEmpty else { return nil }
        func mask(_ s: IndexSet) -> [Float]? {
            guard let b = try? o.generateScaledMaskForImage(forInstances: s, from: h) else { return nil }
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b) / 4
            guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: Float.self) else { return nil }
            return resample(w, h) { base[$1 * row + $0] }
        }
        guard let p else { return mask(o.allInstances) }
        for i in o.allInstances { if let m = mask([i]), m[p] > 0.5 { return m } }
        return nil
    }

    /// Hands folded in front of the body, or a phone held up, are at another distance than what is around them. They belong to the person all the
    /// same if they are mostly surrounded by them. Somebody else behind or beside isn't.
    private func addEnclosed(_ theirs: inout [Bool], _ thing: [Float]) {
        let w = width, h = height
        var seen = theirs, list: [Int] = []
        for start in 0..<(w * h) where !seen[start] && thing[start] > 0.5 {
            list.removeAll(keepingCapacity: true); list.append(start); seen[start] = true
            var at = 0, inside = 0, around = 0
            while at < list.count {
                let i = list[at], x = i % w, y = i / w
                at += 1
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let a = x + dx, b = y + dy
                    guard a >= 0, b >= 0, a < w, b < h else { continue }
                    let k = b * w + a
                    if theirs[k] { inside += 1; around += 1 } else if thing[k] <= 0.5 { around += 1 } else if !seen[k] { seen[k] = true; list.append(k) }
                }
            }
            if inside * 100 > around * 45 { for i in list { theirs[i] = true } }
        }
    }

    private func pixel(_ p: CGPoint) -> Int { min(max(Int(p.y * Double(height)), 0), height - 1) * width + min(max(Int(p.x * Double(width)), 0), width - 1) }
    /// The middle value around a place.
    private func middle(_ v: [Float], around p: Int, _ r: Int, where ok: (Int) -> Bool = { _ in true }) -> Float {
        var s: [Float] = []
        for y in max(p / width - r, 0)...min(p / width + r, height - 1) { for x in max(p % width - r, 0)...min(p % width + r, width - 1) where ok(y * width + x) { s.append(v[y * width + x]) } }
        return s.isEmpty ? v[p] : s.sorted()[s.count / 2]
    }

    /// What is sharp if nobody says so: the main face, or else the middle of the main subject.
    func mainPlace() -> CGPoint {
        let list = faces.filter { $0.box.width * Double(width) > 14 }
        if let f = list.max(by: { a, b in func v(_ f: Face) -> Double { f.box.width * f.box.height * (1.3 - hypot(f.box.midX - 0.5, f.box.midY - 0.45)) }; return v(a) < v(b) }) {
            return CGPoint(x: f.box.midX, y: f.box.midY)
        }
        guard let m = subject(at: nil) else { return CGPoint(x: 0.5, y: 0.55) }
        // The place that is deepest inside it.
        let deep = blur(blur(m, max(width, height) / 40), max(width, height) / 40); var best = 0
        for i in deep.indices where deep[i] > deep[best] { best = i }
        return CGPoint(x: (Double(best % width) + 0.5) / Double(width), y: (Double(best / width) + 0.5) / Double(height))
    }

    /// - focal: the focal length as it would be on a 35 mm camera.
    func lensMap(_ lens: Lens, focal: Double) -> LensMap? {
        lock.lock(); defer { lock.unlock() }
        guard let D = depth() else { return nil }
        let long = Float(max(width, height)), n = width * height, place = lens.focus ?? mainPlace(), at = pixel(place), body = person(), onPerson = body[at] > 0.5
        let near = middle(D, around: at, max(Int(long * 0.006), 2)) { !onPerson || body[$0] > 0.5 }, focus = max(near, 0.02)

        // What stays sharp as a whole: the person in focus with what they hold, or the thing that was chosen. An arm may reach
        // far towards the camera; it belongs to them because the distance changes little by little on the way. Somebody
        // standing further back doesn't, because there it jumps.
        let held = subject(at: onPerson ? nil : at)
        func off(_ i: Int) -> Float { abs(D[i] / focus - 1) }
        var whole = held ?? [Float](repeating: 0, count: n)
        if onPerson {
            let thing: [Float] = each { max(body[$0], off($0) < 0.6 ? held?[$0] ?? 0 : 0) }
            var theirs = spread(from: each { body[$0] > 0.6 && off($0) < 0.15 }, n) { thing[$1] > 0.35 && (abs(D[$1] - D[$0]) < 0.03 * focus || off($1) < 0.30) }.map { $0 >= 0 }
            addEnclosed(&theirs, thing)
            let part = blur(each { theirs[$0] ? 1 : 0 }, max(Int(long * 0.004), 2))
            whole = each { thing[$0] * min(part[$0] * 5, 1) }
        }
        var sharp = whole
        if !lens.people {
            // As in a real lens: only what is at the right distance.
            let r = Int(long * 0.004) + 1, wide = Int(long * 0.03), on: [SIMD4<Float>] = each { whole[$0] > 0.9 ? SIMD4(D[$0], 1, 0, 0) : .zero }, core = blur4(blur4(on, r), r), around = blur4(blur4(on, wide), wide)
            sharp = each { i in
                let c = core[i] + around[i] * 1e-3
                guard whole[i] > 0.002, c.y > 1e-7 else { return 0 }
                let t = min(max((abs(c.x / c.y / focus - 1) - 0.05) / 0.07, 0), 1)
                return whole[i] * (1 - t * t * (3 - 2 * t))
            }
        }

        // The colours on both sides of its edge, each from where there is nothing of the other.
        let C = light(), onIt = blur(each { sharp[$0] > 0.97 ? 1 : 0 }, 2), offIt = blur(each { whole[$0] > 0.03 ? 1 : 0 }, 3)
        func side(_ pick: (Int) -> Bool, _ radii: [Float]) -> (mean: [SIMD4<Float>], spread: [Float]) {
            let v: [SIMD4<Float>] = each { pick($0) ? SIMD4(C[$0], 1) : .zero }, q: [SIMD4<Float>] = each { pick($0) ? SIMD4(simd_length_squared(C[$0]), 0, 0, 0) : .zero }
            var a = [SIMD4<Float>](repeating: .zero, count: n), b = a, k: Float = 1
            for r in radii { let r = max(Int(long * r), 1), x = blur4(blur4(v, r), r), y = blur4(blur4(q, r), r); let a0 = a, b0 = b, f = k; a = each { a0[$0] + x[$0] * f }; b = each { b0[$0] + y[$0] * f }; k *= 0.01 }
            let mean: [SIMD4<Float>] = each { a[$0].w > 1e-9 ? a[$0] / a[$0].w : .zero }
            return (mean, each { a[$0].w > 1e-9 ? max(b[$0].x / a[$0].w - simd_length_squared(SIMD3(mean[$0].x, mean[$0].y, mean[$0].z)), 0) : 1 })
        }
        // Smooth and far away: that is background too, also where the outline of loose hair takes it in.
        let calm = blur4(each { SIMD4(rgb[$0], 1) }, 2), detail = blur(each { simd_distance(rgb[$0], SIMD3(calm[$0].x, calm[$0].y, calm[$0].z)) }, 1)
        let F = side({ onIt[$0] > 0.999 }, [0.004, 0.012, 0.04]), B = side({ offIt[$0] < 0.001 || whole[$0] < 0.85 && D[$0] < focus * 0.55 && detail[$0] < 0.012 }, [0.003, 0.010, 0.04, 0.15])
        // Loose hairs can only be told from a background without fine detail of its own. How much of that there is shows in what differs from its
        // surroundings the other way, away from the colour of the hair: leaves and patterns do, hairs don't.
        let even = blur4(each { SIMD4(C[$0], 1) }, 2)
        let against: [SIMD4<Float>] = each { i in
            guard offIt[i] < 0.001, D[i] < focus * 0.6, F.mean[i].w > 0, B.mean[i].w > 0 else { return .zero }
            let d = F.mean[i] - B.mean[i], v = SIMD3(d.x, d.y, d.z), s = simd_dot(C[i] - SIMD3(even[i].x, even[i].y, even[i].z), v) / max(simd_length_squared(v), 1e-4), t = min(max(-s, 0), 1)
            return SIMD4(t * t, 1, 0, 0)
        }
        let r1 = max(Int(long * 0.006), 2), r2 = Int(long * 0.02), here = blur4(blur4(against, r1), r1), about = blur4(blur4(against, r2), r2)
        let calmness: [Float] = each { i in
            guard about[i].y > 1e-5 else { return 0 }
            let v = max(about[i].x / about[i].y, here[i].y > 1e-4 ? here[i].x / here[i].y : 0).squareRoot(), t = min(max((v - 0.030) / 0.045, 0), 1)
            return 1 - t * t * (3 - 2 * t)
        }
        let band = blur(sharp, max(Int(long * 0.008), 2)), wide = blur(sharp, max(Int(long * 0.018), 3))
        // How far away what is behind the subject is: from outside its outline inwards.
        let clear = blur(each { whole[$0] > 0.08 ? 1 : 0 }, max(Int(long * 0.0035), 2)), inside = blur(each { whole[$0] > 0.96 ? 1 : 0 }, 2)
        let d1 = blur4(blur4(each { clear[$0] < 0.001 ? SIMD4(D[$0], 1, 0, 0) : .zero }, Int(long * 0.008) + 1), Int(long * 0.008) + 1), d2 = blur4(blur4(each { clear[$0] < 0.001 ? SIMD4(D[$0], 1, 0, 0) : .zero }, Int(long * 0.06)), Int(long * 0.06))

        // There is an outline only where the distance jumps. Where a surface goes on, nothing is cut out or filled in.
        let ownR = Int(long * 0.006) + 1, own: [SIMD4<Float>] = blur4(blur4(each { sharp[$0] > 0.9 ? SIMD4(D[$0], 1, 0, 0) : .zero }, ownR), ownR), beside: [SIMD4<Float>] = blur4(blur4(each { sharp[$0] < 0.1 ? SIMD4(D[$0], 1, 0, 0) : .zero }, ownR), ownR)
        let jump: [Float] = each { i in
            guard own[i].y > 1e-5, beside[i].y > 1e-5 else { return 0 }
            return min(max((abs(own[i].x / own[i].y - beside[i].x / beside[i].y) / focus - 0.07) / 0.10, 0), 1)
        }
        // How much of the photo lies clearly in front of the focus.
        var before = 0
        for i in stride(from: 0, to: n, by: 7) where D[i] > focus * 1.10 && sharp[i] < 0.5 { before += 1 }

        // The distance in millimetres, from the size of the face in focus. An adult's eyes are 63 mm apart.
        var distance = 2200.0
        let px = focal / 36 * Double(long)
        if let f = faces.min(by: { a, b in func v(_ f: Face) -> Double { hypot(f.box.midX * Double(width) - Double(at % width), f.box.midY * Double(height) - Double(at / width)) }; return v(a) < v(b) }), onPerson || lens.focus == nil {
            let w = f.box.width * Double(width); var d = px * 150 / max(w, 1)
            if f.eyes.count == 2, f.eyes.allSatisfy({ $0.count > 2 }) { let e = f.eyes.map { $0.reduce(.zero, +) / Float($0.count) }; d = min(d * 1.2, px * 63 / Double(max(simd_distance(e[0], e[1]), 1))) }
            // The face may be at another distance than what is in focus.
            let there = middle(D, around: pixel(CGPoint(x: f.box.midX, y: f.box.midY)), max(Int(long * 0.004), 1))
            distance = d * Double(max(there, 0.02) / focus)
        }
        distance = min(max(distance, 250), 60_000)

        let top = max(D.max() ?? 1, 1e-3)
        guard let a = half(follow(sharp, radius: 3, epsilon: 1.5e-4)), let b = half(follow(each { D[$0] / top }, radius: 5, epsilon: 6e-4)), let raw = single(each { Float16(D[$0] / top) }),
              let f = halved(each { i in let m = F.mean[i], g = B.mean[i], d = simd_distance_squared(SIMD3(m.x, m.y, m.z), SIMD3(g.x, g.y, g.z)); return SIMD4<Float16>(Float16(min(m.x, 60)), Float16(min(m.y, 60)), Float16(min(m.z, 60)), Float16(m.w == 0 || g.w == 0 ? 0 : d / (d + 2.5 * (F.spread[i] + B.spread[i]) + 2e-4))) }),
              let g = halved(each { i in let m = B.mean[i], t = min(max(band[i] / 0.10, 0), 1) * min(max((1 - band[i]) / 0.05, 0), 1) * jump[i]; return SIMD4<Float16>(Float16(min(m.x, 60)), Float16(min(m.y, 60)), Float16(min(m.z, 60)), Float16(t)) }),
              let e = texture(each { i in let v = d1[i] + d2[i] * 0.002; return SIMD4<Float16>(Float16((v.y > 1e-7 ? v.x / v.y : min(D[i], focus)) / top), Float16(min(clear[i] * 4, 1) * min(max((1 - inside[i]) / 0.4, 0), 1) * jump[i]), rgb[i].min() > 0.985 ? 1 : 0, Float16(min(wide[i] / 0.06, 1) * calmness[i])) }, width, height) else { return nil }
        return LensMap(sharp: a, depth: b, plain: raw, front: f, back: g, behind: e, focus: focus / top, distance: distance, nearer: before * 7 > n / 400, place: place)
    }
}

/// Everything that the picture after the lens depends on.
struct LensKey: Equatable {
    private let lens: Lens, sky: Sky?, retouch: Retouch, geometry: Geometry, numbers: [Double], at: CGRect, base: ObjectIdentifier, map: ObjectIdentifier?, ready: [Bool]
    init?(_ a: Adjustments, _ photo: Photo, base t: Tex, at: CGRect, spots: Int, skin: Bool, engine: Engine) {
        guard let l = a.lens, let m = photo.lensMap(l, wait: false, engine: engine).map else { return nil }
        lens = l; sky = a.sky; retouch = a.retouch; geometry = a.geometry; self.at = at; base = ObjectIdentifier(t.texture); map = ObjectIdentifier(m)
        numbers = [a.noiseLuminance, a.noiseColor, a.defringe, Double(spots)]
        // Things that are still being worked out when the photo is first drawn.
        ready = [skin, !a.reducesNoise || photo.knowsNoise, a.sky == nil || photo.skyShape(wait: false, engine: engine).ready && a.sky.map { engine.sky($0.id, wait: false) != nil } ?? true, photo.hasRemoved(a.retouch),
                 !a.retouch.brightensFaces || photo.faceDetails(wait: false, engine: engine).ready, a.retouch.circles == 0 || photo.underEyes(wait: false, engine: engine).ready]
    }
}

extension Photo {
    func lensPicture(_ k: LensKey) -> Tex? { maskLock.lock(); defer { maskLock.unlock() }; return _lensPicture?.key == k ? _lensPicture?.tex : nil }
    func keep(lens t: Tex, _ k: LensKey) { maskLock.lock(); _lensPicture = (k, t); maskLock.unlock() }
    /// Gives back the picture kept for quick drawing.
    public func releaseLens() { maskLock.lock(); _lensPicture = nil; maskLock.unlock() }

    /// What is needed to imitate a lens. With `wait` off it only answers if the work is already done.
    func lensMap(_ lens: Lens, wait: Bool, engine: Engine) -> (map: LensMap?, ready: Bool) {
        var key = lens; key.aperture = 1; key.lights = 0; key.strength = 100
        maskLock.lock()
        if let m = _lensMap, m.key == key { maskLock.unlock(); return (m.map, true) }
        maskLock.unlock()
        guard wait else { return (nil, false) }
        // The screen and the panel may ask at the same moment.
        lensLock.lock(); defer { lensLock.unlock() }
        maskLock.lock()
        if let m = _lensMap, m.key == key { maskLock.unlock(); return (m.map, true) }
        maskLock.unlock()
        let m = scene(engine: engine)?.lensMap(key, focal: focal35)
        maskLock.lock(); _lensMap = (key, m); maskLock.unlock()
        return (m, true)
    }
    /// Where the focus is with this lens. Nil if the distances can't be worked out. The first call takes about a second.
    public func sharpPlace(_ lens: Lens, engine: Engine = .shared) -> CGPoint? { lensMap(lens, wait: true, engine: engine).map?.place }
    /// Phones and compact cameras: with them, apertures are meant as on a 35 mm camera.
    public var hasSmallSensor: Bool { crop > 2.2 }
    private var exif: [String: Any] { properties["{Exif}"] as? [String: Any] ?? [:] }
    /// The aperture it was taken with, if the file says so.
    public var aperture: Double? { (exif["FNumber"] as? Double).flatMap { $0 > 0.5 ? $0 : nil } }
    /// How much smaller the sensor is than 35 mm film: 1.5 for APS-C, about 6 for phones.
    private var crop: Double { if let f = exif["FocalLength"] as? Double, f > 0, let g = (exif["FocalLenIn35mmFilm"] as? Double) ?? (exif["FocalLenIn35mmFilm"] as? Int).map(Double.init), g > 0 { return max(g / f, 0.5) }; return 1 }
    var focal35: Double { if let g = (exif["FocalLenIn35mmFilm"] as? Double) ?? (exif["FocalLenIn35mmFilm"] as? Int).map(Double.init), g > 5 { return g }; if let f = exif["FocalLength"] as? Double, f > 5 { return f }; return 50 }

    /// How strong the noise is in a copy of this size, in square roots of light. Measured in the calmest places.
    func lensNoise(_ t: Tex, engine: Engine) -> Float {
        let k = Int(t.longSide)
        maskLock.lock(); let known = _lensNoise[k]; maskLock.unlock()
        if let known { return known }
        guard let pass = try? Pass(engine.gpu) else { return 0 }
        // The difference between neighbours, in squares all over the photo. In each, the calmest quarter of the pixels says how strong the noise is:
        // edges and patterns never reach all of them. Then only the calmest squares count.
        let n = 14, side = 24
        guard let small = try? pass.make("lensCalm", n * side, n * side, [t], SIMD4<Float>(Float(n), Float(side), 0, 0)), let v = try? engine.floats(pass, small) else { return 0 }
        var found: [Float] = []
        for j in 0..<n { for i in 0..<n {
            var all: [Float] = [], light: Float = 0
            all.reserveCapacity(side * side)
            for y in 0..<side { for x in 0..<side { let k = ((j * side + y) * n * side + i * side + x) * 4; all.append(v[k]); light += v[k + 1] } }
            light /= Float(side * side)
            // With a normal distribution, a quarter of the values lie below 0.319 times its width.
            if light > 0.12, light < 0.92 { found.append(all.sorted()[all.count / 4].squareRoot() / 0.319) }
        } }
        // No camera has more noise than this at its sensitivity.
        let most = 0.0045 * (Float(iso ?? 1600) / 100).squareRoot()
        let noise = found.count < 8 ? 0 : min(max(found.sorted()[found.count / 5] - 0.0012, 0), most)
        maskLock.lock(); _lensNoise[k] = noise; maskLock.unlock()
        return noise
    }
    /// How much brighter than white small burnt-out spots are taken to be. At night they are lamps; in the sun mostly gaps of sky between leaves.
    var lampGain: Double {
        guard let n = aperture, let t = exif["ExposureTime"] as? Double, t > 0 else { return 12 }
        let light = log2(n * n / t) - log2(Double(iso ?? 100) / 100)
        return 40 * pow(0.09, min(max((light - 5) / 6, 0), 1))
    }
    /// The radius of the disc that a point infinitely far away becomes, as a share of the longer side: only what has to be added to the blur that is there.
    func lensRadius(_ lens: Lens, _ map: LensMap) -> Double {
        // With a small sensor every aperture is deep. There, the numbers are meant as on a 35 mm camera.
        let c = crop > 2.2 ? 1 : crop, f = focal35, s = max(map.distance, f * 1.5)
        func disc(_ n: Double) -> Double { f * f / (n * c * (s - f)) / 36 / 2 }
        let own = aperture.map { crop > 2.2 ? $0 * crop : $0 } ?? 100
        guard lens.aperture < own else { return 0 }
        let a = disc(lens.aperture), b = disc(own)
        return min((a * a - b * b).squareRoot() * lens.strength / 100, 0.075)
    }
}
