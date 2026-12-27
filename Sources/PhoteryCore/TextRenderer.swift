import Foundation
import Metal
import CoreText
import AppKit
import simd

/// Draws text layers at the final pixel size, so lettering is razor sharp in a print
/// no matter how large the photo was on screen.
public final class TextRenderer: @unchecked Sendable {
    public static let shared = TextRenderer()
    private struct Key: Hashable { let layer: String; let side: Int }
    /// Lettering as coverage on the GPU, its shadow, and where the text's centre lies inside each.
    private struct Mask { let ink: Tex; let shade: Tex; let inkCenter: CGPoint; let shadeCenter: CGPoint; let shadeScale: CGFloat; let letter: CGFloat }
    private var cache: [Key: Mask] = [:]
    private var order: [Key] = []
    private let lock = NSLock()

    static let joiners: Set<String> = ["&", "and", "weds", "x", "+", "और", "संग", "❤︎", "♥"]

    struct Layout {
        var lines: [(line: CTLine, origin: CGPoint)] = []
        /// Visible letters, used for placing and for the on-screen handles.
        var box = CGRect.null
        /// Everything that could be inked, including long script swashes.
        var ink = CGRect.null
    }

    static func layout(_ t: TextLayer, letter: CGFloat) -> Layout {
        var out = Layout()
        let rows = t.text.components(separatedBy: "\n")
        func isJoiner(_ i: Int) -> Bool {
            t.tuckJoiner && i > 0 && i < rows.count - 1 && joiners.contains(rows[i].trimmingCharacters(in: .whitespaces).lowercased())
        }
        let leading = letter * t.lineSpacing / 100
        var y: CGFloat = 0
        var laid: [(CTLine, CGFloat, CGFloat)] = []         // line, width, baseline
        var baseline: [Int: CGFloat] = [:]
        for i in rows.indices where !isJoiner(i) {
            baseline[i] = y
            y -= leading
        }
        // Some fonts redraw their letters for each size. Pinning that keeps the print identical to the screen.
        let look = CTFontDescriptorCreateWithAttributes([kCTFontOpticalSizeAttribute: 24] as CFDictionary)
        let main = CTFontCreateCopyWithAttributes(CTFontCreateWithName(t.font as CFString, letter, nil), letter, nil, look)
        for (i, row) in rows.enumerated() {
            let joiner = isJoiner(i)
            let size = joiner ? letter * t.joinerScale / 100 : letter
            let font = joiner ? CTFontCreateCopyWithAttributes(main, size, nil, nil) : main
            let kern = size * t.tracking / 1000
            let s = NSAttributedString(string: row, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTKernAttributeName as String): kern,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
            let line = CTLineCreateWithAttributedString(s)
            let width = max(0, CTLineGetTypographicBounds(line, nil, nil, nil) - (row.isEmpty ? 0 : kern))
            var base = baseline[i] ?? 0
            if joiner, let above = baseline[i - 1], let below = baseline[i + 1] {
                let cap = CTFontGetCapHeight(main), small = CTFontGetCapHeight(font)
                base = (above + below + cap) / 2 - small / 2
            }
            laid.append((line, width, base))
        }
        let widest = laid.map(\.1).max() ?? 0
        let cap = CTFontGetCapHeight(main)
        for (line, width, base) in laid {
            let x: CGFloat = switch t.alignment {
            case .left: 0
            case .center: (widest - width) / 2
            case .right: widest - width
            }
            out.lines.append((line, CGPoint(x: x, y: base)))
            out.box = out.box.union(CGRect(x: x, y: base, width: max(width, 1), height: cap))
            let g = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            if !g.isNull && !g.isInfinite { out.ink = out.ink.union(g.offsetBy(dx: x, dy: base)) }
        }
        out.ink = out.ink.isNull ? out.box : out.ink.union(out.box)
        return out
    }

    /// Size of the text in pixels when the photo is `canvas` big, before rotation.
    public static func boxSize(_ t: TextLayer, canvas: CGSize) -> CGSize {
        layout(t, letter: CGFloat(t.size) * min(canvas.width, canvas.height)).box.size
    }

    private func bitmap(_ l: Layout, _ rect: CGRect, scale: CGFloat, turn: CGAffineTransform, _ gpu: GPU) throws -> Tex {
        let w = max(1, Int((rect.width * scale).rounded(.up))), h = max(1, Int((rect.height * scale).rounded(.up)))
        guard w <= GPU.maxSide, h <= GPU.maxSide,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw LUTError("This text is too large to draw.") }
        ctx.setShouldSmoothFonts(false)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setShouldSubpixelQuantizeFonts(false)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.concatenate(turn)
        for (line, origin) in l.lines { ctx.textPosition = origin; CTLineDraw(line, ctx) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.storageMode = .shared; d.usage = [.shaderRead]
        guard let data = ctx.data, let t = gpu.device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory for this text.") }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return Tex(shared: t)
    }

    private func mask(_ pass: Pass, _ t: TextLayer, canvas: CGSize) throws -> Mask? {
        var plain = t
        plain.x = 0; plain.y = 0; plain.opacity = 0; plain.shadow = 0; plain.color = RGBAColor(0, 0, 0)
        let letter = CGFloat(t.size) * min(canvas.width, canvas.height)
        guard letter >= 1, let data = try? JSONEncoder().encode(plain) else { return nil }
        let key = Key(layer: String(decoding: data, as: UTF8.self), side: Int(letter * 64))
        lock.lock()
        if let m = cache[key] { lock.unlock(); return m }
        lock.unlock()

        let l = TextRenderer.layout(t, letter: letter)
        let around = CGAffineTransform(translationX: -l.box.midX, y: -l.box.midY).concatenating(CGAffineTransform(rotationAngle: -t.rotation * .pi / 180))
        let ink = l.ink.applying(around).insetBy(dx: -4, dy: -4).integral
        guard ink.width >= 1, ink.height >= 1 else { return nil }
        // The shadow is soft, so a small drawing of it is enough however large the print is.
        let spread = letter * 0.10, k = min(1, 6 / spread), wide = ink.insetBy(dx: -spread * 3.2, dy: -spread * 3.2)
        let small = try bitmap(l, wide, scale: k, turn: around, pass.gpu)
        let across = try pass.make("blur", small.width, small.height, [small], SIMD4<Float>(Float(spread * k), 1, 0, 0), format: .r16Float)
        let shade = try pass.make("blur", small.width, small.height, [across], SIMD4<Float>(Float(spread * k), 0, 1, 0), format: .r16Float)
        // Bitmaps are stored from the top down; text is laid out from the bottom up.
        let m = Mask(ink: try bitmap(l, ink, scale: 1, turn: around, pass.gpu), shade: shade, inkCenter: CGPoint(x: -ink.minX, y: ink.maxY),
                     shadeCenter: CGPoint(x: -wide.minX, y: CGFloat(small.height) / k + wide.minY), shadeScale: 1 / k, letter: letter)
        lock.lock()
        cache[key] = m; order.append(key)
        if order.count > 24 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return m
    }

    /// Draws the layers over the picture, in linear light like the rest of the pipeline.
    func draw(_ pass: Pass, _ layers: [TextLayer], over picture: Engine.Picture) throws -> Engine.Picture {
        var out = picture
        for t in layers where !t.text.isEmpty && t.opacity > 0 {
            guard let m = try mask(pass, t, canvas: picture.size) else { continue }
            let x = (t.x * picture.size.width).rounded() - picture.region.minX, y = (t.y * picture.size.height).rounded() - picture.region.minY
            let c = ColorMath.srgbToWork * ColorMath.decode(SIMD3(t.color.r, t.color.g, t.color.b))
            let p = (SIMD4<Float>(Float(x - m.inkCenter.x), Float(y - m.inkCenter.y), 1, 0),
                     SIMD4<Float>(Float(x - m.shadeCenter.x), Float(y - m.shadeCenter.y + m.letter * 0.02), Float(m.shadeScale), 0),
                     SIMD4<Float>(Float(c.x), Float(c.y), Float(c.z), Float(t.opacity / 100)), SIMD4<Float>(Float(t.shadow / 100), 0, 0, 0))
            out.tex = try pass.make("drawText", out.tex.width, out.tex.height, [out.tex, m.ink, m.shade], p)
        }
        return out
    }
}
