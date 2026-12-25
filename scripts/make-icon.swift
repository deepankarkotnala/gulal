import AppKit
// Draws the app icon: a bowl heaped with gulal, the coloured powder of Holi. Usage: make-icon out.iconset
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s)       // everything below is in parts of the icon's width, from the bottom left
    var seed: UInt64 = 11       // the same grains at every size
    func random(_ a: CGFloat, _ b: CGFloat) -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return a + (b - a) * CGFloat(seed >> 40) / CGFloat(1 << 24) }
    func shade(_ colors: [CGColor], _ at: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: at)! }
    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ k: (CGFloat, CGFloat, CGFloat), _ a: CGFloat) {
        c.drawRadialGradient(shade([rgb(k.0, k.1, k.2, a), rgb(k.0, k.1, k.2, a * 0.35), rgb(k.0, k.1, k.2, 0)], [0, 0.5, 1]), startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }

    // The tile
    let box = CGRect(x: 0.098, y: 0.098, width: 0.804, height: 0.804)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 0.181, cornerHeight: 0.181, transform: nil)); c.clip()
    c.drawLinearGradient(shade([rgb(1.0, 0.80, 0.42), rgb(0.99, 0.60, 0.30)], [0, 1]), start: CGPoint(x: 0, y: 0.902), end: CGPoint(x: 0, y: 0.098), options: [])

    // Powder in the air
    glow(0.50, 0.66, 0.36, (1.0, 0.30, 0.50), 0.55); glow(0.33, 0.70, 0.20, (1.0, 0.42, 0.52), 0.42); glow(0.68, 0.72, 0.20, (0.95, 0.22, 0.52), 0.42)
    if px >= 64 {
        for _ in 0..<150 {
            let a = random(0.12, .pi - 0.12), d = 0.25 + 0.21 * pow(random(0, 1), 1.5), r = random(0.0022, 0.0085) * (0.62 / (d + 0.28))
            let p = CGPoint(x: 0.5 + cos(a) * d * 0.98, y: 0.47 + sin(a) * d)
            c.setFillColor(rgb(random(0.84, 0.98), random(0.06, 0.24), random(0.36, 0.54), random(0.45, 0.95)))
            c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
    }

    // The heap
    let heap = CGMutablePath()
    heap.move(to: CGPoint(x: 0.222, y: 0.445))
    heap.addCurve(to: CGPoint(x: 0.455, y: 0.700), control1: CGPoint(x: 0.300, y: 0.500), control2: CGPoint(x: 0.372, y: 0.655))
    heap.addCurve(to: CGPoint(x: 0.552, y: 0.697), control1: CGPoint(x: 0.490, y: 0.720), control2: CGPoint(x: 0.522, y: 0.719))
    heap.addCurve(to: CGPoint(x: 0.778, y: 0.445), control1: CGPoint(x: 0.640, y: 0.632), control2: CGPoint(x: 0.700, y: 0.500))
    heap.addCurve(to: CGPoint(x: 0.222, y: 0.445), control1: CGPoint(x: 0.700, y: 0.370), control2: CGPoint(x: 0.300, y: 0.370))
    c.saveGState(); c.addPath(heap); c.clip()
    c.drawLinearGradient(shade([rgb(1.0, 0.28, 0.56), rgb(0.90, 0.07, 0.42), rgb(0.66, 0.02, 0.32)], [0, 0.55, 1]), start: CGPoint(x: 0.40, y: 0.72), end: CGPoint(x: 0.62, y: 0.38), options: [])
    glow(0.415, 0.600, 0.17, (1.0, 0.62, 0.76), 0.60)
    if px >= 128 {
        for _ in 0..<1500 {
            let x = random(0.22, 0.78), y = random(0.38, 0.72), r = random(0.0010, 0.0030), light = random(0, 1) > 0.45 + (x - 0.5) * 0.9
            c.setFillColor(light ? rgb(1, 0.66, 0.80, 0.42) : rgb(0.45, 0, 0.22, 0.30))
            c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
    }
    c.restoreGState()

    // The bowl, in front of the heap's foot
    let bowl = CGMutablePath()
    bowl.move(to: CGPoint(x: 0.196, y: 0.452))
    bowl.addCurve(to: CGPoint(x: 0.804, y: 0.452), control1: CGPoint(x: 0.300, y: 0.385), control2: CGPoint(x: 0.700, y: 0.385))
    bowl.addCurve(to: CGPoint(x: 0.600, y: 0.208), control1: CGPoint(x: 0.796, y: 0.325), control2: CGPoint(x: 0.715, y: 0.232))
    bowl.addCurve(to: CGPoint(x: 0.400, y: 0.208), control1: CGPoint(x: 0.545, y: 0.196), control2: CGPoint(x: 0.455, y: 0.196))
    bowl.addCurve(to: CGPoint(x: 0.196, y: 0.452), control1: CGPoint(x: 0.285, y: 0.232), control2: CGPoint(x: 0.204, y: 0.325))
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -0.012 * s), blur: 0.035 * s, color: rgb(0.45, 0.12, 0.05, 0.45)); c.setFillColor(rgb(0.45, 0.22, 0.08)); c.addPath(bowl); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(bowl); c.clip()
    c.drawLinearGradient(shade([rgb(0.40, 0.17, 0.10), rgb(0.62, 0.30, 0.13), rgb(0.42, 0.17, 0.10), rgb(0.27, 0.10, 0.08)], [0, 0.28, 0.62, 1]), start: CGPoint(x: 0.196, y: 0), end: CGPoint(x: 0.804, y: 0), options: [])
    glow(0.355, 0.345, 0.13, (1.0, 0.74, 0.42), 0.55)
    c.restoreGState()
    let rim = CGMutablePath()
    rim.move(to: CGPoint(x: 0.196, y: 0.452))
    rim.addCurve(to: CGPoint(x: 0.804, y: 0.452), control1: CGPoint(x: 0.300, y: 0.385), control2: CGPoint(x: 0.700, y: 0.385))
    c.setLineCap(.round); c.addPath(rim); c.setLineWidth(0.026); c.setStrokeColor(rgb(0.98, 0.78, 0.46)); c.strokePath()
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
for n in [16, 32, 128, 256, 512] {
    try! draw(n).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n).png"))
    try! draw(n * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)@2x.png"))
}
