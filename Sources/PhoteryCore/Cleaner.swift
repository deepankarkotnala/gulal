import CoreML
import CoreVideo
import Foundation
import Metal
import simd

/// Finds the noise in a photo with a small neural network, which was trained on pairs of photos of the same scene.
///
/// It runs on the Neural Engine, tile by tile, and leaves the graphics processor free for the screen. The result is the noise
/// itself, so the sliders can take away as much of it as wanted without any waiting.
public enum Cleaner {
    /// Where the network is. The app sets this to the copy in its bundle.
    public nonisolated(unsafe) static var modelURL: URL?
    private static let lock = NSLock()
    private nonisolated(unsafe) static var loaded: MLModel?, failed = false
    static let tile = 512, margin = 24         // on every side, where tiles overlap and fade into each other

    /// Gives its memory back. It is loaded again when it is needed.
    public static func forgetModel() { lock.lock(); loaded = nil; lock.unlock() }
    private static func model() -> MLModel? {
        lock.lock(); defer { lock.unlock() }
        if let m = loaded { return m }
        guard !failed, let u = modelURL else { return nil }
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine
        loaded = try? MLModel(contentsOf: u, configuration: c)
        failed = loaded == nil
        return loaded
    }
    public static var isAvailable: Bool { lock.lock(); defer { lock.unlock() }; return !failed && modelURL != nil }

    /// Memory that the graphics processor and the Neural Engine share: three planes of a tile, one below the other.
    private final class Plate: @unchecked Sendable {
        let array: MLMultiArray, texture: MTLTexture
        private let pixels: CVPixelBuffer, link: CVMetalTexture
        init?(_ device: MTLDevice, _ cache: CVMetalTextureCache) {
            let T = Cleaner.tile
            var b: CVPixelBuffer?, t: CVMetalTexture?
            CVPixelBufferCreate(nil, T, T * 3, kCVPixelFormatType_OneComponent16Half, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
            guard let b else { return nil }
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, [kCVMetalTextureUsage: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary, .r16Float, T, T * 3, 0, &t)
            guard let t, let m = CVMetalTextureGetTexture(t) else { return nil }
            pixels = b; link = t; texture = m
            array = MLMultiArray(pixelBuffer: b, shape: [1, 3, T as NSNumber, T as NSNumber])
        }
    }
    private final class Problem: @unchecked Sendable { private let lock = NSLock(); private var e: Error?; var first: Error? { lock.lock(); defer { lock.unlock() }; return e }; func set(_ n: Error) { lock.lock(); if e == nil { e = n }; lock.unlock() } }

    /// What has to be added to the photo's display values to make it clean. Nil without the network.
    static func noise(in photo: Tex, engine: Engine) throws -> Tex? {
        guard let model = model() else { return nil }
        let W = photo.width, H = photo.height, T = tile, step = T - 2 * margin, gpu = engine.gpu
        func starts(_ n: Int) -> [Int] { n <= T ? [0] : Array(stride(from: 0, to: n - T, by: step)) + [n - T] }
        let places = starts(H).flatMap { y in starts(W).map { x in SIMD2(Int32(x), Int32(y)) } }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, gpu.device, nil, &cache)
        guard let cache else { return nil }
        let sum = try gpu.make(W, H)
        let begin = try Pass(gpu)
        try begin.run("cleanStart", [sum.texture], SIMD4<Float>(), over: (W, H))
        try begin.finish()
        let problem = Problem()
        // Two tiles at once: while the Neural Engine works on one, the next is written and the last one added.
        let hands = 3
        DispatchQueue.concurrentPerform(iterations: hands) { hand in
            do {
                guard let into = Plate(gpu.device, cache), let out = Plate(gpu.device, cache) else { throw LUTError("There isn't enough free memory to remove noise.") }
                let options = MLPredictionOptions(); options.outputBackings = ["y": out.array]
                let input = try MLDictionaryFeatureProvider(dictionary: ["x": MLFeatureValue(multiArray: into.array)])
                for n in stride(from: hand, to: places.count, by: hands) where problem.first == nil {
                    try autoreleasepool {
                        let p = SIMD4(places[n].x, places[n].y, Int32(T), Int32(margin))
                        let a = try Pass(gpu)
                        try a.run("cleanIn", [photo.texture, into.texture], p, over: (T, T * 3))
                        try a.finish()
                        _ = try model.prediction(from: input, options: options)
                        let b = try Pass(gpu)
                        try b.run("cleanAdd", [out.texture, sum.texture], p, over: (T, T))
                        try b.finish()
                    }
                }
            } catch { problem.set(error) }
        }
        if let e = problem.first { throw e }
        let end = try Pass(gpu), noise = try end.make("cleanEnd", W, H, [sum], SIMD4<Float>())
        try end.finish()
        return noise
    }
}

extension Photo {
    /// The noise of this photo for a copy of a certain size. With `wait` off it only answers if the work is already done.
    func noise(for size: CGSize, wait: Bool, engine: Engine) -> Tex? {
        // The screen never waits for the network: until the noise is known, it uses the simpler filter.
        if wait { noiseLock.lock() } else if !noiseLock.try() { return nil }
        defer { noiseLock.unlock() }
        if _noise == nil, !noiseFailed {
            guard wait else { return nil }
            do { _noise = try Cleaner.noise(in: full(engine: engine), engine: engine); noiseFailed = _noise == nil } catch { noiseFailed = true }
        }
        guard let whole = _noise else { return nil }
        if whole.size == size { return whole }
        if let s = noiseCopies.first(where: { $0.size == size }) { return s }
        guard let pass = try? Pass(engine.gpu), let s = try? engine.resize(pass, whole, to: size), (try? pass.finish()) != nil else { return nil }
        if noiseCopies.count > 2 { noiseCopies.removeFirst() }
        noiseCopies.append(s)
        return s
    }
    /// Whether the noise is known, or can't be found out.
    public var knowsNoise: Bool { guard Cleaner.isAvailable, noiseLock.try() else { return !Cleaner.isAvailable }; defer { noiseLock.unlock() }; return _noise != nil || noiseFailed }
    /// Slider values that take away the noise this photo has, and leave a trace of it so that nothing looks like plastic.
    public func suggestedNoiseReduction(engine: Engine = .shared) -> (light: Double, colour: Double)? {
        guard let n = noise(for: size, wait: true, engine: engine), let pass = try? Pass(engine.gpu) else { return nil }
        // Single pixels from all over the photo.
        let w = 360, h = max(Int(Double(w) * size.height / size.width), 1)
        let map = PhotoMap(CGAffineTransform(scaleX: size.width / CGFloat(w), y: size.height / CGFloat(h)))
        guard let t = try? pass.make("place", w, h, [n], (map.packed, SIMD4<Float>(1, 0, 0, 0))), let v = try? engine.floats(pass, t) else { return nil }
        return Cleaner.strength(for: v)
    }
    public func releaseNoise() { noiseLock.lock(); _noise = nil; noiseCopies = []; noiseLock.unlock() }
}

extension Cleaner {
    /// Slider values for noise of this strength. Four values for every pixel.
    static func strength(for v: [Float]) -> (light: Double, colour: Double) {
        var light: [Double] = [], colour: [Double] = []
        for i in stride(from: 0, to: v.count, by: 4) {
            let d = SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) - 0.5, l = d.x * 0.299 + d.y * 0.587 + d.z * 0.114
            light.append(abs(l)); colour.append(simd_length(d - l) / 3.0.squareRoot())
        }
        // The middle of all values: a few places where the network took away fine detail don't count.
        func middle(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] / 0.6745 }
        let a = middle(light), b = middle(colour)
        return ((min(max(1 - 0.003 / max(a, 1e-6), 0), 0.9) * 20).rounded() * 5, (min(max((b - 0.0013) / 0.0028, 0), 1) * 20).rounded() * 5)
    }
}

enum CleanKernels {
    static let source = """

    // ==== Noise ===============================================================================

    static float3 encAny(float3 x) { return sign(x) * enc(abs(x)); }          // also beyond white and outside sRGB
    static float3 decAny(float3 x) { return sign(x) * dec(abs(x)); }
    kernel void cleanStart(Write dst [[texture(0)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) { dst.write(float4(0.0), gid); }
    // A tile in display values, its three colours one below the other. Outside the photo it is mirrored.
    kernel void cleanIn(Read src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]], constant int4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int plane = int(gid.y) / p.z;
        int2 q = int2(gid.x, int(gid.y) % p.z) + p.xy, last = int2(src.get_width(), src.get_height()) - 1;
        q = select(q, 2 * last - q, q > last);
        float3 c = enc(clamp(W2SRGB * src.read(uint2(clamp(q, 0, last))).rgb, 0.0, 1.0));
        dst.write(float4(c[plane]), gid);
    }
    // Adds a finished tile. Towards its edges it counts less and less, except at the edge of the photo.
    kernel void cleanAdd(Read tile [[texture(0)]], texture2d<float, access::read_write> sum [[texture(1)]], constant int4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 at = int2(gid) + p.xy, size = int2(sum.get_width(), sum.get_height());
        if (any(at >= size)) return;
        float3 r = float3(tile.read(gid).r, tile.read(gid + uint2(0, p.z)).r, tile.read(gid + uint2(0, 2 * p.z)).r);
        float2 lo = float2(gid) + 0.5, hi = float(p.z) - lo;
        float2 a = select(saturate((lo - 8.0) / float(2 * p.w - 16)), float2(1.0), p.xy == 0), b = select(saturate((hi - 8.0) / float(2 * p.w - 16)), float2(1.0), p.xy + p.z >= size);
        float w = max(min(a.x, b.x) * min(a.y, b.y), 1e-5);
        sum.write(sum.read(uint2(at)) + float4(r * w, w), uint2(at));
    }
    kernel void cleanEnd(Read sum [[texture(0)]], Write dst [[texture(1)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = sum.read(gid);
        // Half is added, because other steps cut off what is below zero.
        dst.write(float4(s.rgb / max(s.w, 1e-6) + 0.5, 1.0), gid);
    }
    // Takes noise away: x says how much of the brightness noise, y how much of the colour noise.
    kernel void cleanMix(Read src [[texture(0)]], Read noise [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        float3 d = noise.read(gid).rgb - 0.5;
        float l = dot(d, float3(0.299, 0.587, 0.114));
        dst.write(float4(SRGB2W * decAny(encAny(W2SRGB * s.rgb) + l * p.x + (d - l) * p.y), s.a), gid);
    }
    """
}
