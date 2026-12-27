import CoreGraphics
import simd

/// Leads from a place in the shown picture to the original photo. Because of perspective it can be more than an affine map.
struct PhotoMap {
    private var m: simd_double3x3

    static let identity = PhotoMap(m: matrix_identity_double3x3)
    private init(m: simd_double3x3) { self.m = m }
    init(_ a: CGAffineTransform) { m = simd_double3x3(columns: (SIMD3(a.a, a.b, 0), SIMD3(a.c, a.d, 0), SIMD3(a.tx, a.ty, 1))) }
    /// Divides by 1 + x · kx + y · ky, with x and y running from -1 to 1 over a picture of this size, and enlarges it so that no corner stays empty.
    init(leaning kx: Double, _ ky: Double, _ size: CGSize) {
        let w = size.width / 2, h = size.height / 2, s = 1 - abs(kx) - abs(ky)
        let unit = simd_double3x3(columns: (SIMD3(1 / w, 0, 0), SIMD3(0, 1 / h, 0), SIMD3(-1, -1, 1))), back = simd_double3x3(columns: (SIMD3(w, 0, 0), SIMD3(0, h, 0), SIMD3(w, h, 1)))
        m = back * simd_double3x3(columns: (SIMD3(s, 0, kx), SIMD3(0, s, ky), SIMD3(0, 0, 1))) * unit
    }
    /// First this map, then the other.
    func then(_ o: PhotoMap) -> PhotoMap { PhotoMap(m: o.m * m) }
    func then(_ a: CGAffineTransform) -> PhotoMap { then(PhotoMap(a)) }
    /// The same map for a piece that starts at (x, y).
    func from(_ x: CGFloat, _ y: CGFloat) -> PhotoMap { PhotoMap(CGAffineTransform(translationX: x, y: y)).then(self) }
    func apply(_ p: CGPoint) -> CGPoint { let v = m * SIMD3(p.x, p.y, 1); return CGPoint(x: v.x / v.z, y: v.y / v.z) }
    func inverted() -> PhotoMap { PhotoMap(m: m.inverse) }
    /// Photo pixels per pixel around a point.
    func scale(at p: CGPoint) -> Double {
        let a = apply(p), b = apply(CGPoint(x: p.x + 1, y: p.y)), c = apply(CGPoint(x: p.x, y: p.y + 1))
        return abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)).squareRoot()
    }
    /// The smallest upright rectangle around what `r` shows.
    func bounds(_ r: CGRect) -> CGRect {
        let p = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)].map(apply), x = p.map(\.x), y = p.map(\.y)
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
    }

    /// For the kernels: three float4, see `Back` there.
    struct Packed { var m, offset, w: SIMD4<Float> }
    var packed: Packed {
        let n = m * (1 / m.columns.2.z)
        return Packed(m: SIMD4(Float(n.columns.0.x), Float(n.columns.1.x), Float(n.columns.0.y), Float(n.columns.1.y)), offset: SIMD4(Float(n.columns.2.x), Float(n.columns.2.y), 0, 0), w: SIMD4(Float(n.columns.0.z), Float(n.columns.1.z), 1, 0))
    }
}
