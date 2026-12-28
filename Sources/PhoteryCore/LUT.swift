import Foundation
import CoreGraphics
import ImageIO
import simd

/// The kind of picture a LUT was made for.
public enum LUTSpace: String, Codable, CaseIterable, Sendable {
    case wide        // built-in looks only
    case srgb        // normal photo LUTs
    case rec709      // video LUTs for finished footage
    case slog3       // LUTs that expect Sony S-Log3 / S-Gamut3.Cine footage

    public var title: String {
        switch self {
        case .wide: "Photery"
        case .srgb: "Photo (sRGB)"
        case .rec709: "Video (Rec. 709)"
        case .slog3: "Sony S-Log3"
        }
    }
    var code: Float { switch self { case .wide: 0; case .srgb: 1; case .rec709: 2; case .slog3: 3 } }
}

public struct LUTError: LocalizedError {
    public let errorDescription: String?
    public init(_ s: String) { errorDescription = s }
}

/// A 3D colour table. Red changes fastest, as in .cube files.
public struct LUT3D: Sendable {
    public let size: Int
    public let data: [Float]     // size³ × 3

    public init(size: Int, data: [Float]) {
        precondition(data.count == size * size * size * 3)
        self.size = size; self.data = data
    }

    public init(size: Int, _ f: @Sendable (SIMD3<Double>) -> SIMD3<Double>) {
        var d = [Float](repeating: 0, count: size * size * size * 3)
        let n = Double(size - 1)
        d.withUnsafeMutableBufferPointer { p in
            nonisolated(unsafe) let out = p
            DispatchQueue.concurrentPerform(iterations: size) { b in
                var i = b * size * size * 3
                for g in 0..<size {
                    for r in 0..<size {
                        let v = f(SIMD3(Double(r) / n, Double(g) / n, Double(b) / n))
                        out[i] = Float(v.x); out[i + 1] = Float(v.y); out[i + 2] = Float(v.z)
                        i += 3
                    }
                }
            }
        }
        self.init(size: size, data: d)
    }

    /// Same tetrahedral interpolation as the GPU kernel. Used for checks and for resampling.
    public func sample(_ x: SIMD3<Double>) -> SIMD3<Double> {
        let n = Double(size - 1)
        let p = simd_clamp(x, .zero, .one) * n
        let i = SIMD3(min(p.x.rounded(.down), n - 1), min(p.y.rounded(.down), n - 1), min(p.z.rounded(.down), n - 1))
        let f = p - i
        func at(_ o: SIMD3<Double>) -> SIMD3<Double> {
            let q = i + o
            let k = (Int(q.x) + Int(q.y) * size + Int(q.z) * size * size) * 3
            return SIMD3(Double(data[k]), Double(data[k + 1]), Double(data[k + 2]))
        }
        var order = [(f.x, SIMD3(1.0, 0, 0)), (f.y, SIMD3(0, 1.0, 0)), (f.z, SIMD3(0, 0, 1.0))]
        order.sort { $0.0 > $1.0 }
        let a = order[0].1, b = a + order[1].1
        var sum: SIMD3<Double> = at(.zero) * (1 - order[0].0)
        sum += at(a) * (order[0].0 - order[1].0)
        sum += at(b) * (order[1].0 - order[2].0)
        sum += at(.one) * order[2].0
        return sum
    }

    public func resampled(to newSize: Int) -> LUT3D { LUT3D(size: newSize) { sample($0) } }

    // MARK: Files

    public static let fileExtensions = ["cube", "3dl", "png", "tif", "tiff"]

    public init(contentsOf url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "cube": self = try LUT3D.parseCube(Data(contentsOf: url))
        case "3dl": self = try LUT3D.parse3DL(String(decoding: Data(contentsOf: url), as: UTF8.self))
        case "png", "tif", "tiff": self = try LUT3D.parseHald(url)
        default: throw LUTError("Photery can import .cube, .3dl and HaldCLUT image files.")
        }
    }

    static func parseCube(_ file: Data) throws -> LUT3D {
        var size3 = 0, size1 = 0
        var lo = SIMD3<Double>(repeating: 0), hi = SIMD3<Double>(repeating: 1)
        var values: [Float] = []
        // Reading bytes directly keeps a 65³ file (274,625 lines) well under a second.
        var bytes = [UInt8](file)
        bytes.append(0)
        try bytes.withUnsafeBufferPointer { raw in
            try raw.withMemoryRebound(to: CChar.self) { buf in
                var p = buf.baseAddress!
                let end = p + buf.count - 1
                if buf.count > 3, bytes[0] == 0xEF { p += 3 }
                while p < end {
                    while p < end, p.pointee == 32 || p.pointee == 9 || p.pointee == 13 || p.pointee == 10 { p += 1 }
                    if p >= end { break }
                    let c = p.pointee
                    let numeric = (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46
                    if numeric {
                        for _ in 0..<3 {
                            var q: UnsafeMutablePointer<CChar>?
                            let v = strtof(p, &q)
                            guard let q, UnsafePointer(q) > p else { throw LUTError("This .cube file has a line that isn't three numbers.") }
                            guard v.isFinite else { throw LUTError("This .cube file contains invalid numbers.") }
                            values.append(v)
                            p = UnsafePointer(q)
                        }
                        while p < end, p.pointee != 10, p.pointee != 13 { p += 1 }
                    } else {
                        let start = p
                        while p < end, p.pointee != 10, p.pointee != 13 { p += 1 }
                        let line = String(decoding: UnsafeRawBufferPointer(start: start, count: p - start), as: UTF8.self)
                        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                        let nums = parts.dropFirst().compactMap(Double.init)
                        switch parts.first?.uppercased() {
                        case "LUT_3D_SIZE": size3 = Int(nums.first ?? 0); values.reserveCapacity(max(0, min(size3, 256)) * size3 * size3 * 3)
                        case "LUT_1D_SIZE": size1 = Int(nums.first ?? 0)
                        case "DOMAIN_MIN": if nums.count == 3 { lo = SIMD3(nums[0], nums[1], nums[2]) }
                        case "DOMAIN_MAX": if nums.count == 3 { hi = SIMD3(nums[0], nums[1], nums[2]) }
                        case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                            if nums.count == 2 { lo = SIMD3(repeating: nums[0]); hi = SIMD3(repeating: nums[1]) }
                        default: break
                        }
                    }
                }
            }
        }
        guard hi.x > lo.x, hi.y > lo.y, hi.z > lo.z else { throw LUTError("This .cube file has an invalid input range.") }
        let plain = lo == .zero && hi == .one
        if size3 > 1 {
            guard size3 <= 256 else { throw LUTError("This LUT is larger than any known format (\(size3)³).") }
            guard values.count == size3 * size3 * size3 * 3 else {
                throw LUTError("This .cube file is incomplete: it should have \(size3 * size3 * size3) colours but has \(values.count / 3).")
            }
            let lut = LUT3D(size: size3, data: values)
            if plain { return lut }
            let a = lo, s = hi - lo
            return LUT3D(size: size3) { lut.sample(($0 - a) / s) }
        }
        if size1 > 1 {
            guard values.count == size1 * 3 else { throw LUTError("This .cube file is incomplete.") }
            let v = values, a = lo, s = hi - lo, n = size1
            return LUT3D(size: 65) { x in
                let u = simd_clamp((x - a) / s, .zero, .one) * Double(n - 1)
                func one(_ t: Double, _ c: Int) -> Double {
                    let i = min(Int(t), n - 2), f = t - Double(i)
                    return Double(v[i * 3 + c]) * (1 - f) + Double(v[(i + 1) * 3 + c]) * f
                }
                return SIMD3(one(u.x, 0), one(u.y, 1), one(u.z, 2))
            }
        }
        throw LUTError("This .cube file doesn't say how large it is, so it can't be read.")
    }

    static func parse3DL(_ text: String) throws -> LUT3D {
        var rows: [[Double]] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let n = line.split(whereSeparator: \.isWhitespace).map { Double($0) }
            if n.isEmpty || n.contains(where: { $0 == nil }) { continue }
            rows.append(n.compactMap { $0 })
        }
        if let first = rows.first, first.count > 3 { rows.removeFirst() }   // the input mesh
        rows = rows.filter { $0.count == 3 }
        let size = Int(cbrt(Double(rows.count)).rounded())
        guard size > 1, size * size * size == rows.count else { throw LUTError("This .3dl file is incomplete.") }
        let peak = rows.flatMap { $0 }.max() ?? 1
        let scale = peak <= 1.5 ? 1.0 : pow(2, ceil(log2(peak + 1))) - 1
        var data = [Float](repeating: 0, count: rows.count * 3)
        for (i, row) in rows.enumerated() {              // blue changes fastest in this format
            let b = i % size, g = (i / size) % size, r = i / (size * size)
            let k = (r + g * size + b * size * size) * 3
            for c in 0..<3 { data[k + c] = Float(row[c] / scale) }
        }
        return LUT3D(size: size, data: data)
    }

    static func parseHald(_ url: URL) throws -> LUT3D {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw LUTError("This image can't be read.") }
        let level = Int(cbrt(Double(img.width)).rounded())
        guard img.width == img.height, level > 1, level * level * level == img.width else {
            throw LUTError("This image isn't a HaldCLUT. To edit it as a photo, open it with ⌘O instead.")
        }
        let w = img.width, n = level * level
        var px = [UInt16](repeating: 0, count: w * w * 4)
        // Drawn in the image's own colour space so the numbers stay exactly as stored.
        let space = img.colorSpace?.model == .rgb ? img.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: &px, width: w, height: w, bitsPerComponent: 16, bytesPerRow: w * 8, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        else { throw LUTError("This image can't be read.") }
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: w))
        var data = [Float](repeating: 0, count: n * n * n * 3)
        for i in 0..<(n * n * n) { for c in 0..<3 { data[i * 3 + c] = Float(px[i * 4 + c]) / 65535 } }
        let lut = LUT3D(size: n, data: data)
        return n > 65 ? lut.resampled(to: 65) : lut
    }

    /// Writes a standard .cube file that Lightroom (through a profile), Photoshop, Resolve and Premiere can read.
    public func writeCube(to url: URL, title: String) throws {
        var s = "TITLE \"\(title.replacingOccurrences(of: "\"", with: "'"))\"\nLUT_3D_SIZE \(size)\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n"
        s.reserveCapacity(data.count * 10)
        for i in stride(from: 0, to: data.count, by: 3) {
            s += "\(fixed(data[i])) \(fixed(data[i + 1])) \(fixed(data[i + 2]))\n"
        }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }
    private func fixed(_ v: Float) -> String {
        let n = Int((Double(min(max(v, 0), 1)) * 1_000_000).rounded())
        let frac = String(n % 1_000_000)
        return "\(n / 1_000_000)." + String(repeating: "0", count: 6 - frac.count) + frac
    }
}
