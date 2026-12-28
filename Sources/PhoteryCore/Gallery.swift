import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos to choose from: a web page on which a couple marks the ones they love, and what comes back from them.
public struct Gallery: Codable, Equatable, Identifiable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        /// The original, and its fingerprint in case it was moved.
        public var file: String, key: String?
        /// The size of the finished picture.
        public var width = 0, height = 0
        public init(file: String, key: String?) { self.file = file; self.key = key }
    }
    public enum Language: String, Codable, CaseIterable, Sendable { case english = "en", hindi = "hi"; public var title: String { self == .english ? "English" : "हिन्दी" } }
    public var id: String
    /// "Aarav & Meera", and a line below: a date, a place.
    public var title = "", line = ""
    public var language = Language.english
    /// With country code; favourites then go straight to this number on WhatsApp.
    public var phone = ""
    /// The photo at the top, by number from 1, and where the people are in it, as fractions. Wide screens can have another one than phones.
    public struct Cover: Codable, Equatable, Sendable { public var number = 1, focus = CGPoint(x: 0.5, y: 0.35); public init(number: Int = 1, focus: CGPoint = CGPoint(x: 0.5, y: 0.35)) { self.number = number; self.focus = focus } }
    public var cover = Cover(), wide = Cover()
    /// How the names are written, and where the finished page is.
    public var font = "CormorantGaramond-Medium", folder = ""
    public var made = Date()
    public var items: [Item] = []
    /// What came in, one list for each phone or message.
    public var hearts: [String: [Int]] = [:]

    public init(id: String = Gallery.newID()) { self.id = id }
    /// Short enough to read out, without letters that look like others.
    public static func newID() -> String { String((0..<5).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()! }) }
    /// The photos anybody loves, by number.
    public var favourites: [Int] { Array(Set(hearts.values.joined())).filter { $0 >= 1 && $0 <= items.count }.sorted() }

    /// The best photos for the top: an upright one for phones and a wide one for computers. `photos`: the shape (width by height), how good it is, and the middle of the faces if there are any.
    public static func covers(_ photos: [(shape: Double, value: Double, focus: CGPoint?)]) -> (phone: Cover, wide: Cover) {
        func best(_ fits: (Double) -> Double) -> Cover {
            guard let n = photos.indices.max(by: { a, b in photos[a].value + (photos[a].focus == nil ? 0 : 1) + fits(photos[a].shape) < photos[b].value + (photos[b].focus == nil ? 0 : 1) + fits(photos[b].shape) }) else { return Cover() }
            return Cover(number: n + 1, focus: photos[n].focus ?? CGPoint(x: 0.5, y: 0.4))
        }
        return (best { $0 <= 1 ? 10 : 0 }, best { $0 >= 1.2 ? 10 : 0 })
    }

    // MARK: What comes back

    /// 1, 4, 9-12, 33
    public static func short(_ numbers: [Int]) -> String {
        var parts: [String] = [], from: Int?, last = 0
        func close() { if let f = from { parts.append(f == last ? "\(f)" : f + 1 == last ? "\(f), \(last)" : "\(f)-\(last)") } }
        for n in Set(numbers).sorted() { if from != nil, n == last + 1 { last = n } else { close(); from = n; last = n } }
        close()
        return parts.joined(separator: ", ")
    }
    /// Understands the message the page writes, whatever stands around it, and also numbers somebody typed by hand.
    /// `who`: the phone it comes from, so that a second message from it replaces the first.
    public static func read(_ text: String) -> (id: String?, who: String?, numbers: [Int]) {
        // Hindi keyboards have their own digits.
        let plain = String(text.unicodeScalars.map { s in s.value >= 0x966 && s.value <= 0x96F ? Character(Unicode.Scalar(s.value - 0x966 + 48)!) : Character(s) }).replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        var id: String?, who: String?, list = plain
        if let r = plain.range(of: #"photery\s+[A-Za-z0-9]{5}(/[A-Za-z0-9]{1,24})?\s*:\s*[0-9,\-\s]*"#, options: [.regularExpression, .caseInsensitive]) {
            let found = String(plain[r]), parts = found.split(separator: ":", maxSplits: 1).map(String.init), name = (parts[0].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "").split(separator: "/").map(String.init)
            id = name.first?.uppercased(); who = name.count > 1 ? name[1] : nil; list = parts.count > 1 ? parts[1] : ""
        }
        var out: Set<Int> = []
        let e = try! NSRegularExpression(pattern: #"(\d{1,5})(?:\s*-\s*(\d{1,5}))?"#), s = list as NSString
        for m in e.matches(in: list, range: NSRange(location: 0, length: s.length)) {
            guard let a = Int(s.substring(with: m.range(at: 1))) else { continue }
            let b = m.range(at: 2).location == NSNotFound ? a : Int(s.substring(with: m.range(at: 2))) ?? a
            if b >= a, b - a < 5000 { out.formUnion(a...b) } else { out.formUnion([a, b]) }
        }
        return (id, who, out.sorted())
    }

    // MARK: Lettering

    /// The names as outlines, so that the page needs no font: next to each other for wide screens, one above the other for phones.
    public static func lettering(_ title: String, font: String, stacked: Bool) -> (d: String, size: CGSize) {
        let path = outlines(title, font: font, stacked: stacked), b = path.boundingBoxOfPath
        guard !b.isNull, b.width > 0 else { return ("", CGSize(width: 1, height: 1)) }
        var d = ""
        func p(_ q: CGPoint) -> String { String(format: "%.1f %.1f", q.x - b.minX, b.maxY - q.y) }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: d += "M" + p(q[0]); case .addLineToPoint: d += "L" + p(q[0]); case .addQuadCurveToPoint: d += "Q" + p(q[0]) + " " + p(q[1])
            case .addCurveToPoint: d += "C" + p(q[0]) + " " + p(q[1]) + " " + p(q[2]); case .closeSubpath: d += "Z"; @unknown default: break
            }
        }
        return (d, b.size)
    }
    /// The same as a path, 100 units to the em, upwards as in every drawing on the Mac.
    static func outlines(_ title: String, font name: String, stacked: Bool) -> CGPath {
        let words = names(title), font = CTFontCreateWithName(name as CFString, 100, nil), path = CGMutablePath()
        func outline(_ s: String, _ scale: CGFloat) -> CGPath {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), p = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run), f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                var g = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &g); CTRunGetPositions(run, CFRange(), &at)
                for i in 0..<n { if let o = CTFontCreatePathForGlyph(f, g[i], nil) { p.addPath(o, transform: CGAffineTransform(translationX: at[i].x, y: at[i].y)) } }
            }
            var t = CGAffineTransform(scaleX: scale, y: scale); return p.copy(using: &t) ?? p
        }
        if stacked, words.count == 3 {
            // The word between them is small, and both names come close to it.
            var y: CGFloat = 0
            for (i, w) in words.enumerated() {
                let o = outline(w, i == 1 ? 0.52 : 1), b = o.boundingBoxOfPath
                if i > 0 { y -= b.height + (i == 1 ? 16 : 18) } else { y -= b.height }
                path.addPath(o, transform: CGAffineTransform(translationX: -b.midX, y: y - b.minY))
            }
        } else {
            var x: CGFloat = 0
            for (i, w) in words.enumerated() { let o = outline(w, words.count == 3 && i == 1 ? 0.6 : 1), b = o.boundingBoxOfPath; if b.isNull { continue }; path.addPath(o, transform: CGAffineTransform(translationX: x - b.minX, y: 0)); x += b.width + 30 }
        }
        return path
    }
    /// "Aarav & Meera" → Aarav, &, Meera. Anything else stays in one piece.
    static func names(_ title: String) -> [String] {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for j in ["&", "+", "weds", "and", "संग", "और", "एवं", "❤️", "♥"] { if let r = t.range(of: " \(j) ", options: .caseInsensitive) { return [String(t[..<r.lowerBound]), j, String(t[r.upperBound...])] } }
        return [t]
    }

    // MARK: Files

    static func number(_ n: Int) -> String { String(format: "%04d.jpg", n) }
    /// Writes one photo in both of its sizes: large for looking at it, small for the overview.
    public static func write(_ cg: CGImage, number n: Int, to folder: URL, quality: Double = 0.84) throws {
        for (dir, long, q) in [("photos", max(cg.width, cg.height), quality), ("small", 760, 0.8)] {
            guard let i = max(cg.width, cg.height) > long ? cg.shrunk(to: long)?.makeImage() : cg, let d = CGImageDestinationCreateWithURL(folder.appendingPathComponent(dir).appendingPathComponent(number(n)) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw LUTError("Photery can't write to that folder.") }
            CGImageDestinationAddImage(d, i, [kCGImageDestinationLossyCompressionQuality: q, kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw LUTError("The file couldn't be written. The disk may be full.") }
        }
    }
}

extension Exporter {
    /// A finished photo for the web. Made from the copy that is used on screen, which has more pixels than this needs.
    public func web(_ photo: Photo, _ a: Adjustments, longSide: CGFloat = 2048, watermark: Watermark? = nil) throws -> CGImage {
        let c = Engine.croppedSize(photo.size, a.geometry), size = Photo.scaled(c, min(1, longSide / max(c.width, c.height)))
        // A tight crop needs the full photo.
        let enough = max(photo.screen.size.width, photo.screen.size.height) / max(photo.size.width, photo.size.height) * max(c.width, c.height) >= max(size.width, size.height) * 0.98
        return try cgImage(photo, a, size: size, space: .srgb, sharpening: .screen, watermark: watermark, quick: enough)
    }
}
