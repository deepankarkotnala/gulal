import Foundation
import Metal
import simd

/// A texture that goes back to a pool when nothing uses it any more.
public final class Tex: @unchecked Sendable {
    public let texture: MTLTexture
    private weak var pool: GPU?
    fileprivate init(_ t: MTLTexture, _ p: GPU?) { texture = t; pool = p }
    /// For textures made elsewhere, which are not reused.
    init(shared t: MTLTexture) { texture = t; pool = nil }
    deinit { pool?.recycle(texture) }
    public var width: Int { texture.width }
    var height: Int { texture.height }
    public var size: CGSize { CGSize(width: texture.width, height: texture.height) }
    var longSide: CGFloat { CGFloat(max(texture.width, texture.height)) }
}

/// Owns the Metal device, the compiled kernels and the texture pool.
///
/// Everything runs on one queue. Metal then keeps reads and writes of a texture in order by itself,
/// which is what makes it safe to reuse pooled textures straight away.
public final class GPU: @unchecked Sendable {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var free: [MTLTexture] = []
    private var freeBytes = 0
    private let lock = NSLock()
    static let maxSide = 16384

    init() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { fatalError("Photery needs a Mac with Metal graphics.") }
        device = d; queue = q
        do { library = try d.makeLibrary(source: Kernels.source, options: nil) } catch { fatalError("The image kernels did not compile: \(error)") }
    }

    func pipeline(_ name: String) throws -> MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        guard let f = library.makeFunction(name: name) else { fatalError("No kernel called \(name)") }
        let p = try device.makeComputePipelineState(function: f)
        pipelines[name] = p
        return p
    }

    private static func bytes(_ t: MTLTexture) -> Int {
        let b: Int = switch t.pixelFormat { case .rgba32Float: 16; case .rgba16Float, .rgba16Unorm: 8; case .r8Unorm: 1; case .r16Float: 2; default: 4 }
        return t.width * t.height * b
    }
    fileprivate func recycle(_ t: MTLTexture) {
        lock.lock(); defer { lock.unlock() }
        free.append(t); freeBytes += GPU.bytes(t)
        while freeBytes > 700_000_000 || free.count > 60, !free.isEmpty { freeBytes -= GPU.bytes(free.removeFirst()) }
    }
    /// Gives pooled memory back, for example after exporting very large photos.
    public func trim() { lock.lock(); free = []; freeBytes = 0; lock.unlock() }

    func make(_ w: Int, _ h: Int, _ format: MTLPixelFormat = .rgba16Float) throws -> Tex {
        guard w > 0, h > 0, w <= GPU.maxSide, h <= GPU.maxSide else { throw LUTError("This picture is too large: \(w) × \(h) pixels.") }
        lock.lock()
        if let i = free.lastIndex(where: { $0.width == w && $0.height == h && $0.pixelFormat == format }) {
            let t = free.remove(at: i); freeBytes -= GPU.bytes(t)
            lock.unlock()
            return Tex(t, self)
        }
        lock.unlock()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory for this photo.") }
        return Tex(t, self)
    }
}

/// One batch of GPU work. Nothing is ever dropped silently: `finish` throws if the GPU reports a problem.
public final class Pass {
    let gpu: GPU
    public let buffer: MTLCommandBuffer
    private var encoder: MTLComputeCommandEncoder?

    init(_ gpu: GPU) throws {
        self.gpu = gpu
        guard let b = gpu.queue.makeCommandBuffer() else { throw LUTError("The graphics processor is busy. Try again.") }
        buffer = b
    }

    func run<P>(_ name: String, _ textures: [MTLTexture], _ params: P, buffers: [MTLBuffer] = [], over size: (Int, Int)) throws {
        let p = try gpu.pipeline(name)
        if encoder == nil { encoder = buffer.makeComputeCommandEncoder() }
        guard let e = encoder else { throw LUTError("The graphics processor is busy. Try again.") }
        e.setComputePipelineState(p)
        for (i, t) in textures.enumerated() { e.setTexture(t, index: i) }
        withUnsafeBytes(of: params) { e.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        for (i, b) in buffers.enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
        let w = p.threadExecutionWidth
        e.dispatchThreads(MTLSize(width: size.0, height: size.1, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: w, height: p.maxTotalThreadsPerThreadgroup / w, depth: 1))
    }
    /// Runs a kernel that writes a whole new texture (always the last one bound).
    func make<P>(_ name: String, _ w: Int, _ h: Int, _ inputs: [Tex], _ params: P, buffers: [MTLBuffer] = [], format: MTLPixelFormat = .rgba16Float) throws -> Tex {
        let out = try gpu.make(w, h, format)
        try run(name, inputs.map(\.texture) + [out.texture], params, buffers: buffers, over: (w, h))
        return out
    }
    func endEncoding() { encoder?.endEncoding(); encoder = nil }

    public func finish() throws {
        endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let e = buffer.error { throw LUTError("The graphics processor couldn't finish: \(e.localizedDescription)") }
    }

    /// Copies a texture into memory the CPU can read. Call `finish` before using the result.
    func readable(_ t: MTLTexture, region: MTLRegion? = nil, bytesPerPixel: Int) throws -> (buffer: MTLBuffer, row: Int) {
        endEncoding()
        let r = region ?? MTLRegionMake2D(0, 0, t.width, t.height)
        let row = r.size.width * bytesPerPixel
        guard let b = gpu.device.makeBuffer(length: row * r.size.height, options: .storageModeShared), let blit = buffer.makeBlitCommandEncoder() else {
            throw LUTError("There isn't enough free memory for this photo.")
        }
        blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: r.origin, sourceSize: r.size, to: b, destinationOffset: 0,
                  destinationBytesPerRow: row, destinationBytesPerImage: row * r.size.height)
        blit.endEncoding()
        return (b, row)
    }
}
