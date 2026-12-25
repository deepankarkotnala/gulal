import AppKit
// Draws the app icon: a flower of overlapping powder colours. Usage: make-icon out.iconset
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let s = CGFloat(px), cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let box = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.098, dy: s * 0.098)
    c.addPath(CGPath(roundedRect: box, cornerWidth: box.width * 0.225, cornerHeight: box.width * 0.225, transform: nil)); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.16, green: 0.15, blue: 0.16, alpha: 1), CGColor(srgbRed: 0.07, green: 0.065, blue: 0.07, alpha: 1)] as CFArray, locations: nil)!,
                         start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.93, 0.16, 0.42), (0.98, 0.36, 0.22), (1.0, 0.62, 0.12), (0.98, 0.80, 0.24), (0.36, 0.72, 0.52), (0.20, 0.56, 0.80), (0.48, 0.32, 0.78), (0.82, 0.20, 0.64)]
    c.setBlendMode(.screen)
    for (i, k) in colors.enumerated() {
        c.saveGState()
        c.translateBy(x: s / 2, y: s / 2); c.rotate(by: .pi / 2 - CGFloat(i) * .pi / 4)
        let petal = CGRect(x: s * 0.045, y: -s * 0.088, width: s * 0.265, height: s * 0.176)
        c.addPath(CGPath(roundedRect: petal, cornerWidth: s * 0.088, cornerHeight: s * 0.088, transform: nil)); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: k.0, green: k.1, blue: k.2, alpha: 0.72), CGColor(srgbRed: k.0, green: k.1, blue: k.2, alpha: 1)] as CFArray, locations: nil)!,
                             start: CGPoint(x: petal.minX, y: 0), end: CGPoint(x: petal.maxX, y: 0), options: [])
        c.restoreGState()
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
for n in [16, 32, 128, 256, 512] {
    try! draw(n).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n).png"))
    try! draw(n * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)@2x.png"))
}
