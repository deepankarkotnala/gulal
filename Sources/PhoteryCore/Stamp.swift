import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

/// Draws the watermark at the final pixel size.
enum Stamp {
    /// Where something of this size goes: in one of nine places, with some room to the edge.
    static func place(_ n: Int, _ size: CGSize, in photo: CGSize) -> CGRect {
        let room = min(photo.width, photo.height) * 0.035, column = CGFloat(n % 3) / 2, row = CGFloat(n / 3) / 2
        return CGRect(x: room + (photo.width - size.width - 2 * room) * column, y: room + (photo.height - size.height - 2 * room) * row, width: size.width, height: size.height)
    }

    static func draw(_ pass: Pass, _ w: Watermark, over picture: Engine.Picture) throws -> Engine.Picture {
        let photo = picture.size, short = min(photo.width, photo.height)
        guard let file = w.logo else {
            var t = TextLayer(text: w.text, font: w.font)
            t.size = 0.012 + w.size / 100 * 0.075; t.opacity = w.opacity; t.shadow = w.isDark ? 0 : 18
            t.color = w.isDark ? RGBAColor(0.06, 0.06, 0.06) : RGBAColor(1, 1, 1)
            t.alignment = [.left, .center, .right][w.place % 3]; t.tuckJoiner = false
            let r = place(w.place, TextRenderer.boxSize(t, canvas: photo), in: photo)
            t.x = r.midX / photo.width; t.y = r.midY / photo.height
            return try TextRenderer.shared.draw(pass, [t], over: picture)
        }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil), let logo = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw LUTError("The logo for the watermark can't be found. Choose it again in the export window.") }
        let long = short * (0.06 + w.size / 100 * 0.44), k = long / CGFloat(max(logo.width, logo.height)), size = CGSize(width: max((CGFloat(logo.width) * k).rounded(), 1), height: max((CGFloat(logo.height) * k).rounded(), 1))
        let r = place(w.place, size, in: photo), W = Int(size.width), H = Int(size.height)
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let base = c.data else { throw LUTError("There isn't enough free memory for the logo.") }
        c.interpolationQuality = .high
        c.draw(logo, in: CGRect(x: 0, y: 0, width: W, height: H))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: W, height: H, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = pass.gpu.device.makeTexture(descriptor: d) else { throw LUTError("There isn't enough free memory for the logo.") }
        t.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: base, bytesPerRow: W * 4)
        var out = picture
        let at = SIMD4<Float>(Float((r.minX - picture.region.minX).rounded()), Float((r.minY - picture.region.minY).rounded()), Float(w.opacity / 100), 0)
        out.tex = try pass.make("drawLogo", out.tex.width, out.tex.height, [out.tex, Tex(shared: t)], at)
        return out
    }
}

enum StampKernels {
    static let source = """

    // ==== Watermark and border ================================================================

    kernel void drawLogo(Read src [[texture(0)]], Read logo [[texture(1)]], Write dst [[texture(2)]], constant float4 &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 s = src.read(gid);
        int2 q = int2(gid) - int2(p.xy);
        if (all(q >= 0) && q.x < int(logo.get_width()) && q.y < int(logo.get_height())) {
            float4 l = logo.read(uint2(q));
            if (l.a > 0.0) { float a = l.a * p.z; s = float4(mix(s.rgb, SRGB2W * dec(l.rgb / l.a), a), max(s.a, a)); }
        }
        dst.write(s, gid);
    }
    struct FrameParams { float4 at, color; };
    kernel void frame(Read src [[texture(0)]], Write dst [[texture(1)]], constant FrameParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 q = int2(gid) - int2(p.at.xy);
        dst.write(all(q >= 0) && q.x < int(src.get_width()) && q.y < int(src.get_height()) ? src.read(uint2(q)) : p.color, gid);
    }
    """
}
