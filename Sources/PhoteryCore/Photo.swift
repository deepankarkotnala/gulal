import Foundation
import CoreImage
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// One opened photo. Reads the file, never writes to it.
///
/// Three sizes are kept on the GPU in 16-bit float: a tiny one that drives the local tone and haze
/// maps, a screen-size one for fast sliders, and the full one, loaded only for zooming and exporting.
public final class Photo: @unchecked Sendable {
    public let url: URL
    public let isRaw: Bool
    /// Upright size in pixels.
    public let size: CGSize
    public let properties: [String: Any]
    /// Brightest value in the file, where 1 is display white. RAW files hold more than the screen can show.
    public let peak: Double
    let hasAlpha: Bool
    /// The camera's white balance, for RAW photos.
    public let asShot: (kelvin: Double, tint: Double)?

    /// Opens the file again. The opened image isn't kept, because macOS holds the decoded picture (50 MB and more) for as long as it exists.
    private let open: @Sendable () -> CIImage?
    /// The colours that this file can hold; nil for RAW, which holds everything the camera saw.
    private let gamut: Engine.Gamut?
    public let screen: Tex
    let mini: Tex

    let maskLock = NSLock(), sceneLock = NSLock(), lensLock = NSLock()
    var masksReady: [String: Tex?] = [:], maskRatios: [Mask.Kind: Float] = [:]
    var _scene: SceneAnalysis?
    var _faceSkin: FaceSkin??
    var _skyInfo: SkyShape??
    var _lensMap: (key: Lens, map: LensMap?)?, _lensNoise: [Int: Float] = [:], _lensPicture: (key: LensKey, tex: Tex)?
    var _faceDetails: Tex??, _underEyes: Tex??, _pimples: [Retouch.Spot]?
    var patches: [UUID: FillPatch] = [:], patchFailed: Set<UUID> = [], overs: [UUID: (key: SceneKey, strokes: [Retouch.Stroke], patch: FillPatch?)] = [:]
    let noiseLock = NSRecursiveLock()
    var _noise: Tex?, noiseCopies: [Tex] = [], noiseFailed = false
    private let lock = NSLock()
    private var _full: Tex?
    private var _window: Tex?

    public static let screenLongSide: CGFloat = 2560
    static let miniLongSide: CGFloat = 640
    /// Whether this is only the small copy. A photo that is small itself has just one copy, which is the real thing.
    func isMini(_ t: Tex) -> Bool { t.texture === mini.texture && mini.texture !== screen.texture }

    /// What the open panel accepts. macOS decides by content, so this covers JPEG, PNG, TIFF, HEIC/HEIF,
    /// WebP, AVIF, JPEG XL, DNG/ProRAW and the RAW formats of every camera macOS supports.
    public static let contentTypes: [UTType] = [.image, .rawImage]

    static let rawExtensions: Set<String> = ["dng", "arw", "sr2", "srf", "nef", "nrw", "cr2", "cr3", "crw", "raf", "orf",
                                             "rw2", "pef", "srw", "raw", "3fr", "fff", "iiq", "erf", "mrw", "dcr", "mos", "rwl", "gpr"]

    public static func isPhoto(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if rawExtensions.contains(ext) { return true }
        guard let t = UTType(filenameExtension: ext) else { return false }
        return t.conforms(to: .image) && !t.conforms(to: .svg) && !t.conforms(to: .icns) && !t.conforms(to: .gif)
    }

    /// `quick` reads a reduced picture, which is several times faster and enough for a filmstrip thumbnail.
    public init(url: URL, quick: Bool = false, engine: Engine = .shared) throws {
        self.url = url
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw LUTError("Photery can't read “\(url.lastPathComponent)”. It may have moved, or need permission in System Settings → Privacy & Security → Files and Folders.")
        }
        let src = CGImageSourceCreateWithURL(url as CFURL, nil)
        let index = src.map { CGImageSourceGetPrimaryImageIndex($0) } ?? 0
        properties = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, index, nil) as? [String: Any] } ?? [:]

        let ext = url.pathExtension.lowercased()
        let type = src.flatMap { CGImageSourceGetType($0) as String? }.flatMap { UTType($0) }
        let looksRaw = Photo.rawExtensions.contains(ext) || (type?.conforms(to: .rawImage) ?? false)

        var image: CIImage?
        var rawPreview: CIImage?
        var raw = false, shot: (Double, Double)?
        if looksRaw, let f = CIRAWFilter(imageURL: url) {
            Photo.configure(f)
            shot = (Double(f.neutralTemperature), Double(f.neutralTint))
            image = f.outputImage
            if let image, let small = CIRAWFilter(imageURL: url) {
                Photo.configure(small)
                small.scaleFactor = Float(min(1, Photo.screenLongSide / max(image.extent.width, image.extent.height)))
                rawPreview = small.outputImage
            }
            raw = image != nil
        }
        var trueSize: CGSize?
        if quick, image == nil, let src, let w = properties[kCGImagePropertyPixelWidth as String] as? Double, let h = properties[kCGImagePropertyPixelHeight as String] as? Double,
           let cg = CGImageSourceCreateThumbnailAtIndex(src, index, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: Photo.miniLongSide] as CFDictionary) {
            image = CIImage(cgImage: cg)
            trueSize = (w > h) == (cg.width > cg.height) ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
        }
        if image == nil {
            image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        }
        guard var img = image, !img.extent.isInfinite, img.extent.width >= 1, img.extent.height >= 1 else {
            throw LUTError("“\(url.lastPathComponent)” isn't a photo that macOS can read. If it's a RAW file from a very new camera, a macOS update may add support.")
        }
        isRaw = raw
        asShot = raw ? shot.flatMap { $0.0 > 1500 ? (kelvin: $0.0, tint: $0.1) : nil } : nil
        img = Photo.fitted(img)
        hasAlpha = !raw && (properties[kCGImagePropertyHasAlpha as String] as? Bool ?? false)
        nonisolated(unsafe) let small = trueSize == nil ? nil : img
        let developed = raw
        open = {
            if let small { return small }
            if developed { return CIRAWFilter(imageURL: url).flatMap { Photo.configure($0); return $0.outputImage }.map(Photo.fitted) }
            return CIImage(contentsOf: url, options: [.applyOrientationProperty: true]).map(Photo.fitted)
        }
        gamut = raw ? nil : Engine.Gamut(image?.colorSpace ?? OutputSpace.srgb.cgColorSpace)
        size = trueSize ?? img.extent.size

        let long = max(size.width, size.height)
        let target = min(1, (trueSize == nil ? Photo.screenLongSide : max(img.extent.width, img.extent.height)) / long)
        let decoded: Tex
        if let p = rawPreview {
            let e = p.extent.integral
            decoded = try engine.load(p.cropped(to: e).transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)))
        } else { decoded = try engine.load(img) }
        let pass = try Pass(engine.gpu)
        if let gamut { try engine.keep(pass, decoded, inside: gamut) }
        screen = try engine.resize(pass, decoded, to: Photo.scaled(size, target))
        // Making a picture smaller sharpens its hard edges a little, which can also lead outside.
        if let gamut, screen.texture !== decoded.texture { try engine.keep(pass, screen, inside: gamut) }
        mini = try engine.resize(pass, screen, to: Photo.scaled(size, min(1, Photo.miniLongSide / long)))
        if let gamut, mini.texture !== screen.texture { try engine.keep(pass, mini, inside: gamut) }
        if raw {
            let v = try engine.floats(pass, mini)
            var top: Float = 1
            for i in stride(from: 0, to: v.count, by: 4) { top = max(top, v[i], v[i + 1], v[i + 2]) }
            peak = min(Double(top), 6)
        } else {
            try pass.finish()
            peak = 1
        }
    }

    /// Panoramas wider than the graphics processor can hold are brought down to its limit; the corner goes to zero.
    private static func fitted(_ image: CIImage) -> CIImage {
        var img = image
        let widest = max(img.extent.width, img.extent.height)
        if widest > CGFloat(GPU.maxSide) { img = img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: CGFloat(GPU.maxSide) / widest]) }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        return img.cropped(to: CGRect(x: 0, y: 0, width: img.extent.width.rounded(.down), height: img.extent.height.rounded(.down)))
    }
    private static func configure(_ f: CIRAWFilter) {
        f.isGamutMappingEnabled = false          // keep every colour; Photery fits the gamut at the very end
        f.extendedDynamicRangeAmount = 1         // keep highlight detail above display white
        if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = true }
    }
    static func scaled(_ s: CGSize, _ k: CGFloat) -> CGSize {
        CGSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
    }

    /// The full-resolution photo, decoded once.
    public func full(engine: Engine = .shared) throws -> Tex {
        lock.lock(); defer { lock.unlock() }
        if let f = _full { return f }
        let f: Tex
        if max(size.width, size.height) <= Photo.screenLongSide { f = screen } else {
            guard let image = open() else { throw LUTError("“\(url.lastPathComponent)” can't be read any more. It may have been moved, or its disk isn't connected.") }
            f = try engine.load(image)
        }
        if let gamut, f.texture !== screen.texture { let pass = try Pass(engine.gpu); try engine.keep(pass, f, inside: gamut); try pass.finish() }
        _full = f
        return f
    }
    /// Another picture in place of the one in the file, for writing it out.
    func replaceFull(_ t: Tex) { lock.lock(); _full = t; lock.unlock() }
    public var fullIfLoaded: Tex? { lock.lock(); defer { lock.unlock() }; return _full }
    /// The full-size picture takes 200 MB, and what is known about its noise as much again.
    public func releaseFull(noise: Bool = true) { lock.lock(); _full = nil; lock.unlock(); if noise { releaseNoise() } }
    /// Forgets how the photo was taken apart. The masks made from it stay, so nothing changes on screen; it is worked out again if needed.
    public func releaseScene() { releaseLens(); if sceneLock.try() { _scene = nil; sceneLock.unlock() } }

    /// The best copy for showing the photo at `scale` screen pixels per photo pixel. When it has exactly
    /// that many pixels, sliders only work on what the window shows. `exact` asks for such a copy to be made
    /// and remembered; leave it off while zooming. Returns nil if the full-size photo has to be loaded first.
    public func copy(for scale: CGFloat, exact: Bool, engine: Engine = .shared) -> Tex? {
        let have = CGFloat(screen.width) / size.width
        let from: Tex
        if scale <= have * 1.0001 || have >= 1 { from = screen } else if let f = fullIfLoaded { from = f } else { return nil }
        let want = Photo.scaled(size, min(scale, 1))
        guard exact, want.width < CGFloat(from.width) else { return from }
        lock.lock(); defer { lock.unlock() }
        if let w = _window, w.size == want { return w }
        guard let pass = try? Pass(engine.gpu), let w = try? engine.resize(pass, from, to: want), (try? pass.finish()) != nil else { return from }
        _window = w
        return w
    }

    /// A smaller, upright copy of a photo. At exactly a half or a quarter of its size, macOS leaves the work to the
    /// Mac's JPEG hardware, which is several times faster than any size in between.
    /// - embedded: take the preview inside the file if it has one.
    static func reduced(_ s: CGImageSource, at index: Int, atLeast side: Int, properties p: [String: Any]? = nil, embedded: Bool = false) -> CGImage? {
        let p = p ?? CGImageSourceCopyPropertiesAtIndex(s, index, nil) as? [String: Any] ?? [:]
        let long = max(p[kCGImagePropertyPixelWidth as String] as? Int ?? 0, p[kCGImagePropertyPixelHeight as String] as? Int ?? 0)
        var target = long > 0 ? long : 4096
        for f in [2, 4] where long / f >= side { target = (long + f - 1) / f }
        return CGImageSourceCreateThumbnailAtIndex(s, index, [(embedded ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                              kCGImageSourceThumbnailMaxPixelSize: target, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    /// A picture for the filmstrip.
    public static func preview(_ url: URL, side: Int = 320) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(s), raw = CGImageSourceGetType(s).flatMap { UTType($0 as String) }?.conforms(to: .rawImage) ?? false
        // Cameras put black bars in the tiny preview inside a JPEG, so read the photo itself. RAW files carry a good one.
        return reduced(s, at: index, atLeast: side, embedded: raw).flatMap { $0.shrunk(to: side)?.makeImage() }
    }

    /// Identifies a photo by its contents, so edits survive moving or renaming the file.
    public static func fingerprint(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd() else { return nil }
        var hash = SHA256()
        withUnsafeBytes(of: end.littleEndian) { hash.update(bufferPointer: $0) }
        let block = 262_144
        try? h.seek(toOffset: 0)
        if let d = try? h.read(upToCount: block) { hash.update(data: d) }
        if end > UInt64(block) {
            try? h.seek(toOffset: end - UInt64(block))
            if let d = try? h.read(upToCount: block) { hash.update(data: d) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Camera details for the info line.
    public var summary: String {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        var parts: [String] = []
        if let m = tiff[kCGImagePropertyTIFFModel as String] as? String { parts.append(m) }
        if let f = exif[kCGImagePropertyExifFocalLength as String] as? Double { parts.append("\(Int(f.rounded())) mm") }
        if let a = exif[kCGImagePropertyExifFNumber as String] as? Double { parts.append("ƒ/\(String(format: "%g", (a * 10).rounded() / 10))") }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double, t > 0 {
            parts.append(t < 0.4 ? "1/\(Int((1 / t).rounded())) s" : "\(String(format: "%g", (t * 10).rounded() / 10)) s")
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any])?.first { parts.append("ISO \(iso)") }
        return parts.joined(separator: "  ·  ")
    }
}

extension CGImage {
    /// Draws the picture so that its longer side has at most `side` pixels: 8 bits, red first, in its own colour space.
    func shrunk(to side: Int) -> CGContext? {
        let k = min(1, CGFloat(side) / CGFloat(max(width, height))), w = max(Int((CGFloat(width) * k).rounded()), 1), h = max(Int((CGFloat(height) * k).rounded()), 1)
        func context(_ s: CGColorSpace) -> CGContext? { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: s, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) }
        guard let c = colorSpace.flatMap({ $0.model == .rgb && $0.supportsOutput ? context($0) : nil }) ?? context(OutputSpace.srgb.cgColorSpace) else { return nil }
        // Halving needs no filter: every new pixel is the average of four.
        c.interpolationQuality = k > 0.45 ? .low : .high
        c.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c
    }
}
