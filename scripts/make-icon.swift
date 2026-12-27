import AppKit
// Draws Photery's app icon: a P painted with a landscape, and the brush. Usage: make-icon out.iconset
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s)       // everything below is in parts of the icon's width, from the bottom left
    func round(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
    func ramp(_ k: [CGColor], _ at: [CGFloat]? = nil) -> CGGradient { CGGradient(colorsSpace: cs, colors: k as CFArray, locations: at)! }
    func shadowed(_ dy: CGFloat, _ blur: CGFloat, _ a: CGFloat, _ body: () -> Void) {
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -dy * s), blur: blur * s, color: rgb(0.22, 0.0, 0.14, a)); c.beginTransparencyLayer(auxiliaryInfo: nil); body(); c.endTransparencyLayer(); c.restoreGState()
    }
    /// The picture: sky, sun and hills.
    func scene(_ p: CGRect, sun: (CGFloat, CGFloat, CGFloat)) {
        let w = p.width, h = p.height
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: p.minX + x * w, y: p.minY + y * h) }
        c.drawLinearGradient(ramp([rgb(0.10, 0.48, 0.92), rgb(0.45, 0.80, 0.98), rgb(1.0, 0.92, 0.66)], [0, 0.55, 1]), start: at(0, 1), end: at(0, 0.30), options: [.drawsAfterEndLocation])
        let q = sun.2 * w; c.setFillColor(rgb(1.0, 0.86, 0.22)); c.fillEllipse(in: CGRect(x: at(sun.0, 0).x - q, y: at(0, sun.1).y - q, width: 2 * q, height: 2 * q))
        func hill(_ f: CGColor, _ y0: CGFloat, _ pts: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)]) {
            c.move(to: at(0, 0)); c.addLine(to: at(0, y0)); for q in pts { c.addCurve(to: at(q.4, q.5), control1: at(q.0, q.1), control2: at(q.2, q.3)) }
            c.addLine(to: at(1, 0)); c.closePath(); c.setFillColor(f); c.fillPath()
        }
        hill(rgb(0.16, 0.70, 0.62), 0.44, [(0.12, 0.60, 0.22, 0.70, 0.34, 0.62), (0.50, 0.50, 0.58, 0.38, 0.72, 0.44), (0.82, 0.48, 0.92, 0.54, 1, 0.52)])
        hill(rgb(0.05, 0.42, 0.46), 0.28, [(0.18, 0.24, 0.30, 0.22, 0.46, 0.32), (0.62, 0.42, 0.76, 0.42, 1, 0.26)])
    }
    let tile = round(box(0.098, 0.098, 0.804, 0.804), 0.181)
    /// A paint brush, its tip at (x, y), its handle pointing in the direction `angle` (0 is straight up, positive leans right).
    func brush(_ x: CGFloat, _ y: CGFloat, _ angle: CGFloat, _ size: CGFloat, paint: CGColor, handle: CGColor) {
        c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: size, y: size); c.rotate(by: -angle)
        shadowed(0.012, 0.035, 0.45) {
            let tip = CGMutablePath(); tip.move(to: CGPoint(x: 0, y: 0)); tip.addCurve(to: CGPoint(x: 0.052, y: 0.160), control1: CGPoint(x: 0.045, y: 0.045), control2: CGPoint(x: 0.062, y: 0.095)); tip.addLine(to: CGPoint(x: -0.052, y: 0.160)); tip.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: -0.062, y: 0.095), control2: CGPoint(x: -0.045, y: 0.045))
            c.addPath(tip); c.setFillColor(paint); c.fillPath()
            c.setFillColor(rgb(0.80, 0.83, 0.88)); c.fill(box(-0.052, 0.157, 0.104, 0.062)); c.setFillColor(rgb(0.62, 0.66, 0.74)); c.fill(box(-0.052, 0.179, 0.104, 0.012))
            let h = CGMutablePath(); h.move(to: CGPoint(x: -0.050, y: 0.217)); h.addLine(to: CGPoint(x: 0.050, y: 0.217)); h.addCurve(to: CGPoint(x: 0.022, y: 0.500), control1: CGPoint(x: 0.066, y: 0.32), control2: CGPoint(x: 0.026, y: 0.40)); h.addArc(center: CGPoint(x: 0, y: 0.500), radius: 0.022, startAngle: 0, endAngle: .pi, clockwise: false); h.addCurve(to: CGPoint(x: -0.050, y: 0.217), control1: CGPoint(x: -0.026, y: 0.40), control2: CGPoint(x: -0.066, y: 0.32))
            c.addPath(h); c.setFillColor(handle); c.fillPath()
        }
        c.restoreGState()
    }
    c.addPath(tile); c.clip()
    c.drawLinearGradient(ramp([rgb(1.0, 0.98, 0.94), rgb(0.96, 0.90, 0.83)]), start: CGPoint(x: 0, y: 0.902), end: CGPoint(x: 0, y: 0.098), options: [])
    // The P is painted, and the picture shows in the paint.
    let stem = CGMutablePath(); stem.move(to: CGPoint(x: 0.335, y: 0.255)); stem.addLine(to: CGPoint(x: 0.335, y: 0.740))
    let bowl = CGMutablePath(); bowl.move(to: CGPoint(x: 0.335, y: 0.740)); bowl.addLine(to: CGPoint(x: 0.545, y: 0.740)); bowl.addArc(center: CGPoint(x: 0.545, y: 0.595), radius: 0.145, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true); bowl.addLine(to: CGPoint(x: 0.335, y: 0.450))
    let paint = CGMutablePath(); for l in [stem, bowl] { paint.addPath(l.copy(strokingWithWidth: 0.150, lineCap: .round, lineJoin: .round, miterLimit: 1)) }
    c.saveGState(); c.addPath(paint); c.clip(using: .winding); scene(box(0.235, 0.170, 0.555, 0.660), sun: (0.80, 0.78, 0.085)); c.restoreGState()
    brush(0.445, 0.215, 1.17, 0.80, paint: rgb(0.90, 0.18, 0.47), handle: rgb(0.17, 0.15, 0.30))
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
for n in [16, 32, 128, 256, 512] {
    try! draw(n).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n).png"))
    try! draw(n * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)@2x.png"))
}
