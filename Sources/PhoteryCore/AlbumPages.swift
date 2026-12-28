import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension Album {
    /// Draws one sheet. `scale`: pixels to an inch. `picture` gives the visible part of a photo, best in exactly the size asked for.
    /// The window and the printed file are drawn by the same lines, so what you see is what is printed.
    public func draw(_ sheet: [Page?], in c: CGContext, scale d: Double, picture: (Place, CGSize) throws -> CGImage?) rethrows {
        let H = (paper.height * d).rounded(), whole = CGRect(x: 0, y: 0, width: (paper.sheet.width * d).rounded(), height: H)
        func fill(_ v: SIMD3<Double>, _ a: Double = 1) { c.setFillColor(CGColor(srgbRed: v.x, green: v.y, blue: v.z, alpha: a)) }
        fill(ground.color); c.fill(whole)
        for (half, page) in sheet.enumerated() {
            let left = Double(half) * paper.width
            /// From inches at the top left to whole pixels at the bottom left.
            func pixels(_ r: CGRect) -> CGRect {
                let x0 = ((left + r.minX) * d).rounded(), x1 = ((left + r.maxX) * d).rounded(), y0 = (r.minY * d).rounded(), y1 = (r.maxY * d).rounded()
                return CGRect(x: x0, y: H - y1, width: max(x1 - x0, 1), height: max(y1 - y0, 1))
            }
            let paperHalf = pixels(CGRect(x: 0, y: 0, width: paper.width, height: paper.height))
            guard let page else {
                // The names on their own, beside the first photo.
                fill(ground.ink); names(in: c, paperHalf, room: CGRect(x: 0.2, y: 0.28, width: 0.6, height: 0.46), stacked: true); continue
            }
            for p in places(page) {
                let r = pixels(p.rect)
                if let i = try picture(p, r.size) { c.saveGState(); c.clip(to: r); c.interpolationQuality = CGFloat(i.width) == r.width && CGFloat(i.height) == r.height ? .none : .high; c.draw(i, in: r); c.restoreGState() } else { fill(ground == .black ? SIMD3(0.16, 0.16, 0.16) : SIMD3(0.86, 0.85, 0.84)); c.fill(r) }
                if page.isTitle, !paper.fold, !(title.isEmpty && line.isEmpty) {
                    // Letters on a photo need something dark behind them.
                    c.saveGState(); c.clip(to: r)
                    let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0.04, green: 0.03, blue: 0.03, alpha: 0.72), CGColor(srgbRed: 0.04, green: 0.03, blue: 0.03, alpha: 0)] as CFArray, locations: [0, 1])!
                    c.drawLinearGradient(shade, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.minY + r.height * 0.6), options: []); c.restoreGState()
                    fill(SIMD3(1, 1, 1)); let tall = r.height > r.width * 1.05
                    names(in: c, r, room: tall ? CGRect(x: 0.14, y: 0.07, width: 0.72, height: 0.36) : CGRect(x: 0.2, y: 0.085, width: 0.6, height: 0.20), stacked: tall)
                }
            }
            if !page.heading.isEmpty, !page.isTitle {
                fill(ground.ink)
                let m = margin / 25.4, r = pixels(CGRect(x: m, y: m, width: paper.width - 2 * m, height: headingHeight * 0.80)), path = Gallery.outlines(page.heading, font: Self.font(font, for: page.heading), stacked: false), b = path.boundingBoxOfPath
                if !b.isNull, b.width > 0 {
                    // Every heading has the same letter size, unless it is too long.
                    let k = min(r.height * 0.62 / 72, r.width / b.width); place(path, in: c, k, CGPoint(x: r.midX - b.midX * k, y: r.midY - 34 * k))
                }
            }
        }
    }
    private func place(_ p: CGPath, in c: CGContext, _ k: CGFloat, _ at: CGPoint) { var t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: at.x, ty: at.y); if let q = p.copy(using: &t) { c.addPath(q); c.fillPath() } }
    /// The names and the line below, as large as fits into `room` (fractions of `r`, from the bottom left).
    private func names(in c: CGContext, _ r: CGRect, room: CGRect, stacked: Bool) {
        let box = CGRect(x: r.minX + room.minX * r.width, y: r.minY + room.minY * r.height, width: room.width * r.width, height: room.height * r.height)
        let big = Gallery.outlines(title, font: Self.font(font, for: title), stacked: stacked), b = big.boundingBoxOfPath, small = Gallery.outlines(line, font: Self.font(font, for: line), stacked: false), s = small.boundingBoxOfPath
        let below = line.isEmpty ? 0 : min(r.height, r.width) * 0.075
        var y = box.minY
        if !line.isEmpty, !s.isNull, s.width > 0 { let k = min(min(r.height, r.width) * 0.036 / 72, box.width / s.width); place(small, in: c, k, CGPoint(x: box.midX - s.midX * k, y: title.isEmpty ? box.midY : y)); y += below }
        guard !b.isNull, b.width > 0 else { return }
        let k = min(box.width / b.width, (box.maxY - y) / b.height); place(big, in: c, k, CGPoint(x: box.midX - b.midX * k, y: y + (box.maxY - y - b.height * k) / 2 - b.minY * k))
    }
    /// Latin fonts have no Hindi letters.
    static func font(_ name: String, for text: String) -> String { text.unicodeScalars.contains { (0x900...0x97F).contains($0.value) } && !["TiroDevanagariHindi-Regular", "RozhaOne-Regular"].contains(name) ? "TiroDevanagariHindi-Regular" : name }

    public static func write(_ cg: CGImage, dpi: Int, to u: URL) throws {
        guard let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw LUTError("Photery can't write to that folder.") }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 1.0, kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFSoftware: "Photery"]] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw LUTError("The file couldn't be written. The disk may be full.") }
    }
    /// Puts finished pages into one PDF. The JPEG files go in as they are, without being packed a second time.
    public static func pdf(_ files: [URL], size: CGSize, title: String, to u: URL) throws {
        var box = CGRect(x: 0, y: 0, width: size.width * 72, height: size.height * 72)
        guard let c = CGContext(u as CFURL, mediaBox: &box, [kCGPDFContextTitle: title, kCGPDFContextCreator: "Photery"] as CFDictionary) else { throw LUTError("Photery can't write to that folder.") }
        for f in files {
            guard let p = CGDataProvider(url: f as CFURL), let i = CGImage(jpegDataProviderSource: p, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric) else { throw LUTError("A page couldn't be read again.") }
            c.beginPDFPage(nil); c.draw(i, in: box); c.endPDFPage()
        }
        c.closePDF()
    }
}

extension Exporter {
    /// One sheet of an album in its real size. Every photo is made to fit once, from its own full pixels, and sharpened for paper.
    public func sheet(_ album: Album, _ n: Int, dpi: Int = 300, matte: Bool = false, open: (Album.Picture) throws -> (Photo, Adjustments)) throws -> CGImage {
        let d = Double(dpi), W = Int((album.paper.sheet.width * d).rounded()), H = Int((album.paper.height * d).rounded())
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw LUTError("There isn't enough free memory for a page of this size.") }
        try album.draw(album.sheets[n], in: c, scale: d) { p, size in try autoreleasepool {
            let (photo, a) = try open(album.pictures[p.photo]), w = Int((size.width / p.crop.width).rounded()), h = Int((size.height / p.crop.height).rounded())
            defer { photo.releaseFull(); photo.releaseScene() }
            let cg = try cgImage(photo, a, size: CGSize(width: max(w, Int(size.width)), height: max(h, Int(size.height))), space: .srgb, sharpening: matte ? .matte : .glossy, dpi: dpi)
            let x = min(Int((p.crop.minX * CGFloat(cg.width)).rounded()), cg.width - Int(size.width)), y = min(Int((p.crop.minY * CGFloat(cg.height)).rounded()), cg.height - Int(size.height))
            return cg.cropping(to: CGRect(x: max(x, 0), y: max(y, 0), width: Int(size.width), height: Int(size.height)))
        } }
        guard let out = c.makeImage() else { throw LUTError("There isn't enough free memory for a page of this size.") }
        return out
    }
}
