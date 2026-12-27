import ColorSync
import CoreGraphics
import Foundation
import simd

/// A kind of paper in a certain printer.
public struct PaperProfile: Identifiable, Hashable, Sendable {
    /// Where the profile is, or the name of a general paper for which no profile is needed.
    public let id: String
    public let paper: String, printer: String

    public static let glossy = PaperProfile(id: "glossy", paper: "Any glossy paper", printer: ""), matte = PaperProfile(id: "matte", paper: "Any matte paper", printer: "")
    public var isMatte: Bool { let n = paper.lowercased(); return n.contains("matt") || n.contains("plain") || n.contains("standard") || n.contains("ink jet") }

    /// The profiles that printer drivers have put on this Mac, and those added by hand.
    public static func installed() -> [PaperProfile] {
        var files: [URL] = []
        for (root, deep) in [("/Library/Printers", true), ("/Library/ColorSync/Profiles", false), (NSHomeDirectory() + "/Library/ColorSync/Profiles", false)] {
            let u = URL(fileURLWithPath: root)
            let found = deep ? FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [] : (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
            files += found.filter { ["icc", "icm"].contains($0.pathExtension.lowercased()) }
        }
        var seen: Set<String> = [], out: [PaperProfile] = []
        for f in files {
            guard let p = ColorSyncProfileCreateWithURL(f as CFURL, nil)?.takeRetainedValue(), isPrinter(p) else { continue }
            // Some profiles stand for a printer in general and say nothing about any paper.
            guard let white = white(p), white.y < 0.985 else { continue }
            let name = f.deletingPathExtension().lastPathComponent
            // "EPSON L8050 Series Premium Glossy": the printer first, then the paper.
            let parts = name.components(separatedBy: " Series "), papers = ["Ultra ", "Premium ", "Photo ", "Matte", "Standard", "Velvet", "Plain", "Glossy", "Luster", "Semigloss"]
            let cut = parts.count == 2 ? nil : papers.compactMap { name.range(of: " " + $0)?.lowerBound }.min()
            let printer = parts.count == 2 ? parts[0] : cut.map { String(name[..<$0]) } ?? "", paper = parts.count == 2 ? parts[1] : cut.map { String(name[$0...]).trimmingCharacters(in: .whitespaces) } ?? name
            if seen.insert(name).inserted { out.append(PaperProfile(id: f.path, paper: paper, printer: printer.trimmingCharacters(in: .whitespaces))) }
        }
        return out.sorted { ($0.printer, $0.paper) < ($1.printer, $1.paper) }
    }
    /// The white of the paper compared with a perfect one, as XYZ under the light that profiles are made for.
    static func white(_ p: ColorSyncProfile) -> SIMD3<Double>? {
        guard let t = ColorSyncProfileCopyTag(p, "wtpt" as CFString)?.takeRetainedValue() as Data?, t.count >= 20 else { return nil }
        func n(_ at: Int) -> Double { let b = t[t.startIndex + at ..< t.startIndex + at + 4]; return Double(Int32(bitPattern: b.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })) / 65536 }
        let v = SIMD3(n(8) / 0.9642, n(12), n(16) / 0.8249)
        return v.min() > 0.4 && v.max() < 1.15 ? v : nil
    }
    private static func isPrinter(_ p: ColorSyncProfile) -> Bool {
        guard let h = ColorSyncProfileCopyHeader(p)?.takeRetainedValue() as Data?, h.count >= 20 else { return false }
        func word(_ at: Int) -> String { String(decoding: h[h.startIndex + at ..< h.startIndex + at + 4], as: UTF8.self) }
        // The kind of device and its colours are four letters each, which ColorSync gives in the Mac's own byte order.
        // Photo printers are driven in RGB; presses, which work in CMYK, aren't meant here.
        return ["prtr", "rtrp"].contains(word(12)) && ["RGB ", " BGR"].contains(word(16))
    }
}

/// Shows on the screen how a picture will look on paper: its white is less white, its black less black, and the
/// strongest colours are out of its reach.
public enum Proof {
    /// - marking: paints everything that this paper can't show in grey-violet stripes.
    /// - lost: the share of the picture whose colours change visibly on this paper, 0...1.
    /// - paper: whether to show the picture as on paper, or as it is with only the lost colours marked.
    public static func picture(_ cg: CGImage, on paper: PaperProfile, marking: Bool = false, paper onPaper: Bool = true) -> (picture: CGImage, lost: Double)? {
        let w = cg.width, h = cg.height, space = CGColorSpace(name: CGColorSpace.displayP3)!, info = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info), let base = c.data else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = w * h, from = Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: n * 4))
        var seen = from, near = from
        if paper.id == "glossy" || paper.id == "matte" { (seen, near) = simple(from, matte: paper.id == "matte") }
        else {
            guard let a = convert(from, w, h, paper.id, asSeen: true), let b = convert(from, w, h, paper.id, asSeen: false) else { return nil }
            seen = a; near = b
        }
        // What can't be printed is what comes back different even with the closest printable colour.
        let table = (0..<256).map { ColorMath.decode(Double($0) / 255) }, m = ColorMath.p3ToSRGB
        func lab(_ v: [UInt8], _ i: Int) -> SIMD3<Double> { ColorMath.srgbToOKLab(m * SIMD3(table[Int(v[i * 4])], table[Int(v[i * 4 + 1])], table[Int(v[i * 4 + 2])])) }
        if !onPaper { seen = from }
        var lost = 0, tested = 0
        let step = marking ? 1 : 5
        for i in stride(from: 0, to: n, by: step) {
            let a = lab(from, i), b = lab(near, i), d = a - b
            tested += 1
            // Only the strength and kind of a colour count. That black is less black is the paper's own look.
            guard d.y * d.y + d.z * d.z > 0.03 * 0.03 else { continue }
            lost += 1
            if marking, (i % w + i / w) / 3 % 2 == 0 { seen[i * 4] = 150; seen[i * 4 + 1] = 90; seen[i * 4 + 2] = 235 }
        }
        guard let d = CGDataProvider(data: Data(seen) as CFData),
              let out = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return (out, Double(lost) / Double(max(tested, 1)))
    }

    /// The colour of the bare paper, as Display P3 values.
    public static func white(of paper: PaperProfile) -> SIMD3<Double> {
        guard let c = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .one }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let i = c.makeImage(), let q = picture(i, on: paper)?.picture, let d = q.dataProvider?.data, let p = CFDataGetBytePtr(d) else { return .one }
        return SIMD3(Double(p[20]), Double(p[21]), Double(p[22])) / 255
    }

    private final class Ways { let near: ColorSyncTransform, print: ColorSyncTransform, back: ColorSyncTransform, white: SIMD3<Double>; init(_ n: ColorSyncTransform, _ p: ColorSyncTransform, _ b: ColorSyncTransform, _ w: SIMD3<Double>) { near = n; print = p; back = b; white = w } }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var ways: [String: Ways] = [:]
    /// The conversions for one paper, and the colour of its white as linear Display P3.
    private static func ways(_ file: String) -> Ways? {
        lock.lock(); defer { lock.unlock() }
        if let w = ways[file] { return w }
        guard let screen = ColorSyncProfileCreateWithName(kColorSyncDisplayP3Profile.takeUnretainedValue())?.takeRetainedValue(), let paper = ColorSyncProfileCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil)?.takeRetainedValue() else { return nil }
        func way(_ a: ColorSyncProfile, _ b: ColorSyncProfile, _ intent: CFString) -> ColorSyncTransform? {
            let P = kColorSyncProfile.takeUnretainedValue() as String, I = kColorSyncRenderingIntent.takeUnretainedValue() as String, T = kColorSyncTransformTag.takeUnretainedValue() as String
            let steps: [[String: Any]] = [[P: a, I: intent, T: kColorSyncTransformDeviceToPCS.takeUnretainedValue()], [P: b, I: intent, T: kColorSyncTransformPCSToDevice.takeUnretainedValue()]]
            return ColorSyncTransformCreate(steps as CFArray, nil)?.takeRetainedValue()
        }
        let relative = kColorSyncRenderingIntentRelative.takeUnretainedValue()
        guard let n = way(screen, paper, relative), let p = way(screen, paper, kColorSyncRenderingIntentPerceptual.takeUnretainedValue()), let b = way(paper, screen, relative) else { return nil }
        // The light that falls on the paper is taken as white, as the eye does, so only the difference to a perfect white counts.
        // (ColorSync's own absolute intent leaves out this step, which turns every paper yellow.)
        let white = PaperProfile.white(paper).map { simd_min(ColorMath.p3ToXYZ.inverse * (ColorMath.p3ToXYZ * SIMD3<Double>.one * $0), .one) } ?? .one
        let w = Ways(n, p, b, white)
        ways[file] = w
        return w
    }
    /// Screen → paper → screen. `asSeen` keeps the white and the black of the paper; otherwise only the colours that the paper can't reach change.
    private static func convert(_ v: [UInt8], _ w: Int, _ h: Int, _ file: String, asSeen: Bool) -> [UInt8]? {
        guard let q = ways(file) else { return nil }
        // Printers work with the perceptual intent. Finer steps in between, so that nothing gets lost by rounding.
        var ink = [UInt16](repeating: 0, count: v.count), r = [UInt8](repeating: 0, count: v.count)
        let small = ColorSyncDataLayout(CGImageAlphaInfo.noneSkipLast.rawValue), wide = small | ColorSyncDataLayout(CGBitmapInfo.byteOrder16Little.rawValue)
        let ok = ink.withUnsafeMutableBytes { d in v.withUnsafeBytes { s in ColorSyncTransformConvert(asSeen ? q.print : q.near, w, h, d.baseAddress!, kColorSync16BitInteger, wide, w * 8, s.baseAddress!, kColorSync8BitInteger, small, w * 4, nil) } }
            && r.withUnsafeMutableBytes { d in ink.withUnsafeBytes { s in ColorSyncTransformConvert(q.back, w, h, d.baseAddress!, kColorSync8BitInteger, small, w * 4, s.baseAddress!, kColorSync16BitInteger, wide, w * 8, nil) } }
        guard ok else { return nil }
        if asSeen {
            let t = (0..<3).map { k in (0..<256).map { UInt8((ColorMath.encode(ColorMath.decode(Double($0) / 255) * q.white[k]) * 255).rounded()) } }
            for i in stride(from: 0, to: r.count, by: 4) { r[i] = t[0][Int(r[i])]; r[i + 1] = t[1][Int(r[i + 1])]; r[i + 2] = t[2][Int(r[i + 2])] }
        }
        return r
    }

    /// General papers: how bright their white is, how dark their black, and how strong their colours.
    private static func simple(_ v: [UInt8], matte: Bool) -> ([UInt8], [UInt8]) {
        let white = matte ? SIMD3(0.875, 0.868, 0.845) : SIMD3(0.905, 0.902, 0.892), black = matte ? 0.021 : 0.0045, strong = matte ? 0.84 : 0.95
        let decode = (0..<256).map { ColorMath.decode(Double($0) / 255) }, encode = (0...4095).map { UInt8((ColorMath.encode(Double($0) / 4095) * 255).rounded()) }
        var a = v, b = v
        a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in v.withUnsafeBufferPointer { v in
            nonisolated(unsafe) let a = a, b = b, v = v
            DispatchQueue.concurrentPerform(iterations: 64) { s in
                let n = v.count / 4
                for i in (n * s / 64)..<(n * (s + 1) / 64) {
                    var c = SIMD3(decode[Int(v[i * 4])], decode[Int(v[i * 4 + 1])], decode[Int(v[i * 4 + 2])])
                    let y = c.x * 0.229 + c.y * 0.692 + c.z * 0.079
                    // Only strong colours lose strength.
                    let far = max(c.max() - c.min(), 0) / max(c.max(), 1e-4)
                    c = SIMD3(repeating: y) + (c - y) * (1 - (1 - strong) * min(far * far * 1.6, 1))
                    let p = c * (white - black) + black
                    for k in 0..<3 { b[i * 4 + k] = encode[Int(min(max(c[k], 0), 1) * 4095)]; a[i * 4 + k] = encode[Int(min(max(p[k], 0), 1) * 4095)] }
                }
            }
        } } }
        return (a, b)
    }
}
