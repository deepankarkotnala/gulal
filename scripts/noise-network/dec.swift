import Foundation
import CoreImage
// dec: reads photo paths from stdin; for each writes width, height and RGB bytes the way Photery opens it (Core Image), not turned upright
let ctx = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf]), srgb = CGColorSpace(name: CGColorSpace.sRGB)!
while let line = readLine() { autoreleasepool {
  guard let i = CIImage(contentsOf: URL(fileURLWithPath: line)) else { FileHandle.standardOutput.write(Data(count: 8)); return }
  let w = Int(i.extent.width), h = Int(i.extent.height); var px = [UInt8](repeating: 0, count: w * h * 4)
  ctx.render(i, toBitmap: &px, rowBytes: w * 4, bounds: i.extent, format: .RGBA8, colorSpace: srgb)
  var out = Data(count: 8 + w * h * 3); out.withUnsafeMutableBytes { o in o.storeBytes(of: Int32(w), as: Int32.self); o.storeBytes(of: Int32(h), toByteOffset: 4, as: Int32.self); let p = o.baseAddress!.assumingMemoryBound(to: UInt8.self) + 8; px.withUnsafeBufferPointer { s in for k in 0..<(w * h) { p[k * 3] = s[k * 4]; p[k * 3 + 1] = s[k * 4 + 1]; p[k * 3 + 2] = s[k * 4 + 2] } } }
  FileHandle.standardOutput.write(out) } }
