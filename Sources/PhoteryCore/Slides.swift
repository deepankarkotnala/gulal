import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo made ready for Instagram: in one of its shapes, cut or whole, and if wanted spread over several slides that continue each other.
public struct Slides: Codable, Equatable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case tall, portrait, square, wide, story
        public var title: String { switch self { case .tall: "3 : 4"; case .portrait: "4 : 5"; case .square: "1 : 1"; case .wide: "1.91 : 1"; case .story: "9 : 16" } }
        /// In exactly these sizes Instagram shows a picture without making it smaller.
        public var size: CGSize { switch self { case .tall: CGSize(width: 1080, height: 1440); case .portrait: CGSize(width: 1080, height: 1350); case .square: CGSize(width: 1080, height: 1080); case .wide: CGSize(width: 1080, height: 566); case .story: CGSize(width: 1080, height: 1920) } }
    }
    /// The photo fills the slides and is cut to do so, or it stays whole in front of something.
    public enum Ground: String, Codable, CaseIterable, Sendable {
        case fill, white, black, blur
        public var title: String { switch self { case .fill: "Fill"; case .white: "White"; case .black: "Black"; case .blur: "Blurred" } }
    }
    /// Where the photo lies: -1...1 through the room there is, and how much larger than necessary it is.
    public struct Place: Codable, Equatable, Sendable {
        public var x = 0.0, y = 0.0, zoom = 1.0
        public init(x: Double = 0, y: Double = 0, zoom: Double = 1) { self.x = x; self.y = y; self.zoom = zoom }
    }
    public var shape = Shape.portrait
    public var count = 1
    public var ground = Ground.fill
    /// What stays free around a whole photo, in percent of the width of a slide.
    public var margin = 0.0
    public init() {}

    /// Instagram takes up to 20 in one post.
    public static let most = 20
    /// All slides side by side.
    public var canvas: CGSize { CGSize(width: shape.size.width * CGFloat(count), height: shape.size.height) }

    /// Where a photo of this size lies on the canvas, in pixels from the top left. It may reach beyond.
    public func frame(_ photo: CGSize, _ p: Place) -> CGRect {
        let c = canvas, m = ground == .fill || ground == .blur ? 0 : CGFloat(margin) / 100 * shape.size.width
        let k = (ground == .fill ? max(c.width / photo.width, c.height / photo.height) : min((c.width - 2 * m) / photo.width, (c.height - 2 * m) / photo.height)) * CGFloat(max(p.zoom, 1))
        let s = CGSize(width: photo.width * k, height: photo.height * k)
        return CGRect(x: (c.width - s.width) / 2 * CGFloat(1 + p.x), y: (c.height - s.height) / 2 * CGFloat(1 + p.y), width: s.width, height: s.height)
    }
    /// How often the photo is enlarged beyond its own pixels. Above 1.25 it begins to look soft.
    public func enlargement(_ photo: CGSize, _ p: Place = Place()) -> Double { Double(frame(photo, p).width / photo.width) }
    /// For how many slides the photo has enough pixels. One is always possible.
    public func enough(for photo: CGSize) -> Int {
        var s = self, n = 1
        while n < Slides.most { s.count = n + 1; if s.enlargement(photo) > 1.25 { break }; n += 1 }
        return n
    }

    /// A head with its hair, on the canvas. `face` as fractions of the photo.
    private func head(_ face: CGRect, _ f: CGRect) -> CGRect {
        let r = CGRect(x: f.minX + face.minX * f.width, y: f.minY + face.minY * f.height, width: face.width * f.width, height: face.height * f.height)
        return CGRect(x: r.minX - r.width * 0.16, y: r.minY - r.height * 0.32, width: r.width * 1.32, height: r.height * 1.42)
    }
    /// The cuts that run through somebody's head, counted from 1: the one between the first and the second slide.
    public func crossed(_ faces: [CGRect], _ photo: CGSize, _ p: Place) -> [Int] {
        guard count > 1 else { return [] }
        let f = frame(photo, p), heads = faces.map { head($0, f) }
        return (1..<count).filter { n in let x = shape.size.width * CGFloat(n); return heads.contains { $0.minX < x && $0.maxX > x } }
    }
    /// Slides on which nothing of the photo can be seen, counted from 1.
    public func empty(_ photo: CGSize, _ p: Place) -> [Int] {
        guard count > 1, ground != .fill else { return [] }
        let f = frame(photo, p), w = shape.size.width
        return (1...count).filter { min(f.maxX, w * CGFloat($0)) - max(f.minX, w * CGFloat($0 - 1)) < w * 0.04 }
    }
    /// The best place: nobody's head is cut, neither between two slides nor at the rim, and people are where one looks first.
    public func place(_ faces: [CGRect], _ photo: CGSize) -> Place {
        guard !faces.isEmpty else { return Place() }
        let large = faces.map(\.width).max() ?? 1, c = canvas
        var best = (cost: Double.infinity, at: Place())
        for zoom in count > 1 ? [1, 1.05, 1.1, 1.16, 1.24] : [1] {
            let f = frame(photo, Place(zoom: zoom)), wide = abs(c.width - f.width) > 1, high = abs(c.height - f.height) > 1
            for i in wide ? -20...20 : 0...0 { for j in high ? -10...10 : 0...0 {
                let p = Place(x: Double(i) / 20, y: Double(j) / 10, zoom: zoom), f = frame(photo, p)
                var cost = (zoom - 1) * 2 + abs(p.x) * 0.02 + abs(p.y) * 0.02, x = 0.0, y = 0.0, n = 0.0
                for face in faces {
                    let h = head(face, f), weight = Double(face.width / large)
                    for k in 1..<max(count, 1) where count > 1 { let at = shape.size.width * CGFloat(k); if h.minX < at, h.maxX > at { cost += weight * (1 + 4 * Double(min(at - h.minX, h.maxX - at) / h.width)) } }
                    let seen = h.intersection(CGRect(origin: .zero, size: c)), part = seen.isNull ? 0 : Double(seen.width * seen.height / (h.width * h.height))
                    cost += weight * 4 * (1 - part)
                    x += Double(h.midX / c.width) * weight; y += Double(h.midY / c.height) * weight; n += weight
                }
                if ground == .fill { cost += abs(y / n - 0.40) * 0.6; if count == 1 { cost += abs(x / n - 0.5) * 0.6 } }
                if cost < best.cost - 1e-9 { best = (cost, p) }
            } }
        }
        return best.at
    }

    /// The photo itself, large and out of focus, for the room beside it.
    public static func backdrop(_ photo: CGImage, _ size: CGSize) -> CGImage? {
        func draw(_ i: CGImage, _ w: Int, _ h: Int, _ r: CGRect) -> CGContext? {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.interpolationQuality = .high; c?.draw(i, in: r); return c
        }
        let w = max(Int(size.width / 12), 8), h = max(Int(size.height / 12), 8), k = max(CGFloat(w) / CGFloat(photo.width), CGFloat(h) / CGFloat(photo.height)) * 1.08, s = CGSize(width: CGFloat(photo.width) * k, height: CGFloat(photo.height) * k)
        guard let c = draw(photo, w, h, CGRect(x: (CGFloat(w) - s.width) / 2, y: (CGFloat(h) - s.height) / 2, width: s.width, height: s.height)), let d = c.data else { return nil }
        // Three even averages after each other are as good as a real blur.
        let px = d.assumingMemoryBound(to: UInt8.self), r = max(min(w, h) / 9, 2)
        var v = (0..<(w * h)).map { SIMD4<Float>(Float(px[$0 * 4]), Float(px[$0 * 4 + 1]), Float(px[$0 * 4 + 2]), 0) }
        for _ in 0..<3 { v = Motion.box(v, w, h, r) }
        // A little darker, so that the photo in front stands out.
        for i in 0..<(w * h) { for j in 0..<3 { px[i * 4 + j] = UInt8(min(max(v[i][j] * 0.86, 0), 255)) } }
        guard let small = c.makeImage() else { return nil }
        return draw(small, Int(size.width), Int(size.height), CGRect(origin: .zero, size: size))?.makeImage()
    }
}

extension Exporter {
    /// The finished slides, from the first to the last. The photo is made to fit once, straight from its own pixels.
    public func slides(_ photo: Photo, _ a: Adjustments, _ s: Slides, _ p: Slides.Place, watermark: Watermark? = nil) throws -> [CGImage] {
        let c = s.canvas, f = s.frame(Engine.croppedSize(photo.size, a.geometry), p), W = Int(c.width), H = Int(c.height)
        var size = CGSize(width: max(f.width.rounded(), 1), height: max(f.height.rounded(), 1)), at = CGPoint(x: f.minX.rounded(), y: f.minY.rounded())
        if s.ground == .fill {
            size = CGSize(width: max(size.width, c.width), height: max(size.height, c.height))
            at = CGPoint(x: min(max(at.x, c.width - size.width), 0), y: min(max(at.y, c.height - size.height), 0))
        }
        let picture = try cgImage(photo, a, size: size, space: .srgb, sharpening: .screen, watermark: watermark)
        guard let g = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw LUTError("There isn't enough free memory for this.") }
        g.setFillColor(gray: s.ground == .black ? 0 : 1, alpha: 1); g.fill(CGRect(origin: .zero, size: c))
        if s.ground == .blur, let b = Slides.backdrop(picture, c) { g.draw(b, in: CGRect(origin: .zero, size: c)) }
        g.interpolationQuality = .none
        g.draw(picture, in: CGRect(x: at.x, y: c.height - at.y - size.height, width: size.width, height: size.height))
        guard let whole = g.makeImage() else { throw LUTError("There isn't enough free memory for this.") }
        let w = Int(s.shape.size.width)
        return (0..<s.count).compactMap { whole.cropping(to: CGRect(x: $0 * w, y: 0, width: w, height: H)) }
    }
    /// Writes slides as JPEG files without losses in colour detail. Their times follow each other by a second, so that they stay in order on an iPhone.
    public static func write(_ slides: [CGImage], named names: [String], to folder: URL, from start: Date = Date()) throws -> [URL] {
        let time = DateFormatter(); time.locale = Locale(identifier: "en_US_POSIX"); time.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return try zip(slides, names).enumerated().map { n, s in
            var u = folder.appendingPathComponent(s.1).appendingPathExtension("jpg"), k = 2
            while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(s.1)-\(k)").appendingPathExtension("jpg"); k += 1 }
            let t = time.string(from: start.addingTimeInterval(Double(n)))
            guard let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw LUTError("Photery can't write to that folder.") }
            CGImageDestinationAddImage(d, s.0, [kCGImageDestinationLossyCompressionQuality: 1.0, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: t, kCGImagePropertyExifDateTimeDigitized: t], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFSoftware: "Photery", kCGImagePropertyTIFFDateTime: t]] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw LUTError("The file couldn't be written. The disk may be full.") }
            return u
        }
    }
}
