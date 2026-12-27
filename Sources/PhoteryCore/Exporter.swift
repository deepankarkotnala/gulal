import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public struct ExportSettings: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case jpeg, heic, tiff, png
        public var title: String {
            switch self { case .jpeg: "JPEG"; case .heic: "HEIC (10-bit)"; case .tiff: "TIFF (16-bit)"; case .png: "PNG (16-bit)" }
        }
        public var fileExtension: String { switch self { case .jpeg: "jpg"; case .heic: "heic"; case .tiff: "tif"; case .png: "png" } }
        public var isLossy: Bool { self == .jpeg || self == .heic }
    }
    public enum Size: Codable, Equatable, Sendable {
        case original
        case longSide(Int)
        /// Paper size in inches. The photo is resized so its shape fits inside at `dpi`.
        case paper(width: Double, height: Double)
    }
    public enum Sharpening: String, Codable, CaseIterable, Sendable {
        case none, screen, glossy, matte
        public var title: String {
            switch self { case .none: "Off"; case .screen: "For screens"; case .glossy: "For glossy paper"; case .matte: "For matte paper" }
        }
    }

    public var format = Format.jpeg
    /// 1...100. Apple's JPEG writer halves the colour resolution below 100, which softens red
    /// embroidery and coloured text, so 100 is the default.
    public var quality = 100.0
    public var space = OutputSpace.srgb
    public var size = Size.original
    public var dpi = 300
    public var sharpening = Sharpening.none
    public var keepCameraInfo = true
    public var keepLocation = false
    public var watermark = Watermark()
    public var frame = Frame()

    public init() {}
    // Every key is optional when reading, so settings saved by an older version stay.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ExportSettings()
        format = (try? c.decode(Format.self, forKey: .format)) ?? d.format; quality = (try? c.decode(Double.self, forKey: .quality)) ?? d.quality
        space = (try? c.decode(OutputSpace.self, forKey: .space)) ?? d.space; size = (try? c.decode(Size.self, forKey: .size)) ?? d.size
        dpi = (try? c.decode(Int.self, forKey: .dpi)) ?? d.dpi; sharpening = (try? c.decode(Sharpening.self, forKey: .sharpening)) ?? d.sharpening
        keepCameraInfo = (try? c.decode(Bool.self, forKey: .keepCameraInfo)) ?? d.keepCameraInfo; keepLocation = (try? c.decode(Bool.self, forKey: .keepLocation)) ?? d.keepLocation
        watermark = (try? c.decode(Watermark.self, forKey: .watermark)) ?? d.watermark; frame = (try? c.decode(Frame.self, forKey: .frame)) ?? d.frame
    }

    public static var fullQuality: ExportSettings { ExportSettings() }
    public static var instagram: ExportSettings {
        var s = ExportSettings(); s.size = .longSide(1350); s.quality = 92; s.sharpening = .screen; return s
    }
    public static var printLab: ExportSettings {
        var s = ExportSettings(); s.sharpening = .glossy; return s
    }
    public static var master: ExportSettings {
        var s = ExportSettings(); s.format = .tiff; s.space = .adobeRGB; return s
    }
}

/// A name or a logo in the corner of every exported photo.
public struct Watermark: Codable, Equatable, Sendable {
    public var isOn = false
    /// A picture file; nil uses the text.
    public var logo: String?
    public var text = ""
    public var font = "CormorantGaramond-Medium"
    /// 0...100
    public var size = 25.0, opacity = 70.0
    /// Black instead of white. Logos keep their own colours.
    public var isDark = false
    /// Row and column, 0...2 each: 8 is the bottom right corner.
    public var place = 8
    public init() {}
    var shows: Bool { isOn && opacity > 0 && (logo != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
}

/// An even border around exported photos, if wanted up to a certain shape.
public struct Frame: Codable, Equatable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case photo, square, portrait, story
        public var title: String { switch self { case .photo: "Shape of the photo"; case .square: "1 : 1"; case .portrait: "4 : 5"; case .story: "9 : 16" } }
        var ratio: Double? { switch self { case .photo: nil; case .square: 1; case .portrait: 0.8; case .story: 9.0 / 16 } }
    }
    public var isOn = false
    /// Percent of the photo's longer side.
    public var width = 4.0
    public var isDark = false
    public var shape = Shape.photo
    public init() {}
}

public final class Exporter: Sendable {
    let engine: Engine
    public init(engine: Engine = .shared) { self.engine = engine }

    /// The size of the file, border included.
    public static func outputSize(_ photo: CGSize, _ a: Adjustments, _ s: ExportSettings) -> CGSize { layout(photo, a, s).sheet }
    /// The size of the file, and where the photo lies in it.
    public static func layout(_ photo: CGSize, _ a: Adjustments, _ s: ExportSettings) -> (sheet: CGSize, photo: CGRect) {
        let c = Engine.croppedSize(photo, a.geometry)
        var whole = c
        if s.frame.isOn {
            let b = max(s.frame.width, 0) / 100 * max(c.width, c.height)
            whole = CGSize(width: c.width + 2 * b, height: c.height + 2 * b)
            if let r = s.frame.shape.ratio { if whole.width / whole.height > r { whole.height = whole.width / r } else { whole.width = whole.height * r } }
        }
        let k: CGFloat
        switch s.size {
        case .original: k = 1
        case .longSide(let n): k = min(1, CGFloat(n) / max(whole.width, whole.height))   // never enlarges
        case .paper(let w, let h):
            let landscape = whole.width >= whole.height
            let pw = landscape ? max(w, h) : min(w, h), ph = landscape ? min(w, h) : max(w, h)
            k = min(pw * Double(s.dpi) / whole.width, ph * Double(s.dpi) / whole.height)
        }
        let sheet = Photo.scaled(whole, k)
        guard s.frame.isOn else { return (sheet, CGRect(origin: .zero, size: sheet)) }
        var inner = Photo.scaled(c, k)
        inner.width = min(inner.width, sheet.width); inner.height = min(inner.height, sheet.height)
        return (sheet, CGRect(origin: CGPoint(x: ((sheet.width - inner.width) / 2).rounded(.down), y: ((sheet.height - inner.height) / 2).rounded(.down)), size: inner))
    }

    /// The finished picture at its final pixel size. 8-bit results are dithered; 16-bit ones don't need it.
    public func cgImage(_ photo: Photo, _ a: Adjustments, size: CGSize, space: OutputSpace = .srgb,
                        sharpening: ExportSettings.Sharpening = .none, dpi: Int = 300, bits: Int = 8, alpha: Bool = false, watermark: Watermark? = nil, frame: (sheet: CGSize, photo: CGRect, dark: Bool)? = nil) throws -> CGImage {
        photo.prepare(a, noise: true, engine: engine)
        let pass = try Pass(engine.gpu), deep = bits == 16, keepAlpha = alpha && photo.hasAlpha
        var (picture, small) = try engine.render(pass, photo, a, base: try photo.full(engine: engine))
        picture = Engine.Picture(tex: try engine.resize(pass, picture.tex, to: size), region: CGRect(origin: .zero, size: size), size: size)
        // Paper softens a photo a little; this puts it back. The radius is a fixed distance on paper.
        switch sharpening {
        case .none: break
        case .screen: picture.tex = try engine.sharpen(pass, picture.tex, radius: 0.55, amount: 0.55, masking: 0.08)
        case .glossy: picture.tex = try engine.sharpen(pass, picture.tex, radius: max(0.6, Double(dpi) / 300 * 0.85), amount: 0.75, masking: 0.08)
        case .matte: picture.tex = try engine.sharpen(pass, picture.tex, radius: max(0.7, Double(dpi) / 300 * 1.15), amount: 1.05, masking: 0.06)
        }
        picture = try TextRenderer.shared.draw(pass, a.texts, over: picture)
        if let w = watermark, w.shows { picture = try Stamp.draw(pass, w, over: picture) }
        if let f = frame {
            let v: Float = f.dark ? 0 : 1
            picture.tex = try pass.make("frame", Int(f.sheet.width), Int(f.sheet.height), [picture.tex], (SIMD4<Float>(Float(f.photo.minX), Float(f.photo.minY), 0, 0), SIMD4<Float>(v, v, v, 1)))
        }
        let out = try engine.output(pass, picture.tex, reach: engine.reach(pass, small, space), space: space, format: deep ? .rgba16Unorm : .rgba8Unorm, dither: !deep, flatten: !keepAlpha)
        let (buffer, row) = try pass.readable(out.texture, bytesPerPixel: deep ? 8 : 4)
        try pass.finish()
        // The image keeps the buffer alive for as long as it needs the pixels.
        let data = Data(bytesNoCopy: buffer.contents(), count: row * out.height, deallocator: .custom { _, _ in _ = buffer })
        let info = (keepAlpha ? CGImageAlphaInfo.last : .noneSkipLast).rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: out.width, height: out.height, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: row, space: space.cgColorSpace,
                               bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
        else { throw LUTError("There isn't enough free memory to export this photo.") }
        return cg
    }

    /// A small version of the finished file, with its border and watermark.
    public func preview(_ photo: Photo, _ a: Adjustments, _ s: ExportSettings, longSide: CGFloat) -> CGImage? {
        let place = Exporter.layout(photo.size, a, s), k = min(1, longSide / max(place.sheet.width, place.sheet.height))
        photo.prepare(a, engine: engine)
        let sheet = Photo.scaled(place.sheet, k)
        var r = CGRect(x: (place.photo.minX * k).rounded(), y: (place.photo.minY * k).rounded(), width: max((place.photo.width * k).rounded(), 1), height: max((place.photo.height * k).rounded(), 1))
        r.size.width = min(r.width, sheet.width - r.minX); r.size.height = min(r.height, sheet.height - r.minY)
        guard let pass = try? Pass(engine.gpu), var (picture, small) = try? engine.render(pass, photo, a, base: photo.screen), let t = try? engine.resize(pass, picture.tex, to: r.size) else { return nil }
        picture = Engine.Picture(tex: t, region: CGRect(origin: .zero, size: r.size), size: r.size)
        guard let lettered = try? TextRenderer.shared.draw(pass, a.texts, over: picture), let stamped = s.watermark.shows ? try? Stamp.draw(pass, s.watermark, over: lettered) : lettered else { return nil }
        let v: Float = s.frame.isDark ? 0 : 1
        guard let whole = try? pass.make("frame", Int(sheet.width), Int(sheet.height), [stamped.tex], (SIMD4<Float>(Float(r.minX), Float(r.minY), 0, 0), SIMD4<Float>(v, v, v, 1))),
              let out = try? engine.output(pass, whole, reach: engine.reach(pass, small, s.space), space: .displayP3, format: .rgba8Unorm, dither: false, flatten: true),
              let (b, row) = try? pass.readable(out.texture, bytesPerPixel: 4), (try? pass.finish()) != nil, let d = CGDataProvider(data: Data(bytes: b.contents(), count: row * out.height) as CFData) else { return nil }
        return CGImage(width: out.width, height: out.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: OutputSpace.displayP3.cgColorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Camera details carried over from the original, corrected for the new file.
    func metadata(_ photo: Photo, _ s: ExportSettings, size: CGSize) -> [CFString: Any] {
        var out: [CFString: Any] = [kCGImagePropertyDPIWidth: s.dpi, kCGImagePropertyDPIHeight: s.dpi, kCGImagePropertyOrientation: 1]
        var tiff: [CFString: Any] = [:]
        if s.keepCameraInfo {
            var exif = photo.properties[kCGImagePropertyExifDictionary as String] as? [CFString: Any] ?? [:]
            exif[kCGImagePropertyExifPixelXDimension] = Int(size.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(size.height)
            exif[kCGImagePropertyExifMakerNote] = nil
            exif[kCGImagePropertyExifColorSpace] = nil       // set again by the writer for the new colour space
            out[kCGImagePropertyExifDictionary] = exif
            tiff = photo.properties[kCGImagePropertyTIFFDictionary as String] as? [CFString: Any] ?? [:]
            for k in [kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFPhotometricInterpretation, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { tiff[k] = nil }
            if let iptc = photo.properties[kCGImagePropertyIPTCDictionary as String] { out[kCGImagePropertyIPTCDictionary] = iptc }
        }
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFXResolution] = s.dpi
        tiff[kCGImagePropertyTIFFYResolution] = s.dpi
        tiff[kCGImagePropertyTIFFResolutionUnit] = 2
        tiff[kCGImagePropertyTIFFSoftware] = "Photery"
        if s.format == .tiff { tiff[kCGImagePropertyTIFFCompression] = 5 }   // LZW, lossless
        out[kCGImagePropertyTIFFDictionary] = tiff
        if s.keepLocation, let gps = photo.properties[kCGImagePropertyGPSDictionary as String] { out[kCGImagePropertyGPSDictionary] = gps }
        return out
    }

    /// Writes the photo. The file appears only once it is complete, and the original is never overwritten.
    public func export(_ photo: Photo, _ a: Adjustments, _ s: ExportSettings, to url: URL) throws {
        guard url.standardizedFileURL.resolvingSymlinksInPath() != photo.url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw LUTError("Choose another name or folder. Photery doesn't overwrite your original photo.")
        }
        let place = Exporter.layout(photo.size, a, s), size = place.sheet
        let cg = try cgImage(photo, a, size: place.photo.size, space: s.space, sharpening: s.sharpening, dpi: s.dpi, bits: s.format == .jpeg ? 8 : 16, alpha: s.format == .png || s.format == .tiff,
                             watermark: s.watermark, frame: s.frame.isOn ? (place.sheet, place.photo, s.frame.isDark) : nil)
        let meta = metadata(photo, s, size: size)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(s.format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }

        if s.format == .heic {
            let stringKeyed = Dictionary(uniqueKeysWithValues: meta.map { ($0.key as String, $0.value) })
            try engine.decoder.writeHEIF10Representation(of: CIImage(cgImage: cg).settingProperties(stringKeyed), to: temp, colorSpace: s.space.cgColorSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): s.quality / 100])
        } else {
            let type: UTType = switch s.format { case .jpeg: .jpeg; case .png: .png; default: .tiff }
            guard let d = CGImageDestinationCreateWithURL(temp as CFURL, type.identifier as CFString, 1, nil) else {
                throw LUTError("Photery can't write to that folder.")
            }
            var opts = meta
            if s.format == .jpeg { opts[kCGImageDestinationLossyCompressionQuality] = s.quality / 100 }
            CGImageDestinationAddImage(d, cg, opts as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw LUTError("The file couldn't be written. The disk may be full.") }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}
