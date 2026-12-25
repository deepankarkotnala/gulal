import Foundation
import CoreGraphics
import Vision
import simd

/// Finds faces, including ones that are small compared with the picture, as in a group photo.
enum FaceFinder {
    /// A face, and the piece of the picture it was found in. Vision's coordinates refer to that piece.
    typealias Found = (face: VNFaceObservation, piece: CGRect)

    /// Where a face is, as fractions of the whole picture with the origin at the top left.
    static func place(_ o: VNFaceObservation, _ piece: CGRect, _ s: CGSize) -> CGRect {
        let b = o.boundingBox
        return CGRect(x: (piece.minX + b.minX * piece.width) / s.width, y: (piece.minY + (1 - b.maxY) * piece.height) / s.height, width: b.width * piece.width / s.width, height: b.height * piece.height / s.height)
    }

    /// Looks in the whole photo, then in ever smaller overlapping pieces of it: macOS misses faces that are small
    /// compared with the picture. Portraits are done after the first look.
    /// - large: a bigger copy for the closer look, only asked for when it is needed.
    /// - share: the smallest face of interest, as a share of the largest one.
    /// - enough: how wide a face has to be for macOS to find it, as a share of the picture it looks at.
    static func search(_ picture: CGImage, large: () -> CGImage?, share: CGFloat, grids: [Int], enough: CGFloat = 0.05,
                       look: @escaping @Sendable (CGImage) -> [VNFaceObservation], isSkin: (CGRect) -> Bool) -> [Found] {
        let size = CGSize(width: picture.width, height: picture.height), whole = CGRect(origin: .zero, size: size)
        func width(_ f: Found) -> CGFloat { place(f.face, f.piece, size).width }
        var found: [Found] = look(picture).filter { $0.confidence > 0.4 }.map { ($0, whole) }.filter { width($0) * size.width > 14 }
        var big: CGImage?
        for g in grids {
            let top = found.map(width).max() ?? 0, least = max(top * share, 12 / size.width), across = CGFloat(g - 1) * 0.7 + 1
            if top > 0, least * (across - 0.7) > enough { break }
            if big == nil { big = large() }
            guard let big else { break }
            let k = CGFloat(big.width) / size.width, tile = CGSize(width: size.width / across, height: size.height / across), all = CGRect(x: 0, y: 0, width: big.width, height: big.height)
            let pieces = (0..<(g * g)).map { n in CGRect(x: CGFloat(n % g) * tile.width * 0.7 * k, y: CGFloat(n / g) * tile.height * 0.7 * k, width: tile.width * k, height: tile.height * k).integral.intersection(all) }
            let results = Results(count: pieces.count)
            DispatchQueue.concurrentPerform(iterations: pieces.count) { n in if let i = big.cropping(to: pieces[n]) { results.set(n, look(i).filter { $0.confidence > 0.4 }) } }
            var new: [Found] = []
            for (n, list) in results.all.enumerated() {
                let p = pieces[n], piece = CGRect(x: p.minX / k, y: p.minY / k, width: p.width / k, height: p.height / k)
                for o in list {
                    // A face cut off by the edge of a piece lies whole in the next one.
                    let b = o.boundingBox, cut = b.minX < 0.01 && piece.minX > 1 || b.maxX > 0.99 && piece.maxX < size.width - 1 || b.minY < 0.01 && piece.maxY < size.height - 1 || b.maxY > 0.99 && piece.minY > 1
                    if !cut, width((o, piece)) >= least, isSkin(place(o, piece, size)) { new.append((o, piece)) }
                }
            }
            for f in new.sorted(by: { $0.face.confidence * Float($0.face.boundingBox.width) > $1.face.confidence * Float($1.face.boundingBox.width) }) {
                let b = place(f.face, f.piece, size)
                if !found.contains(where: { let c = place($0.face, $0.piece, size), i = c.intersection(b); return !i.isNull && i.width * i.height > 0.35 * min(b.width * b.height, c.width * c.height) }) { found.append(f) }
            }
        }
        let top = found.map(width).max() ?? 0
        return found.filter { $0.piece == whole || width($0) >= top * share }
    }

    /// Tells people from statues and patterns: skin of any shade is warm. `lab` gives the OKLab colour of a pixel.
    static func isSkin(_ b: CGRect, _ width: Int, _ height: Int, lab: (Int) -> SIMD3<Float>) -> Bool {
        var warm = 0, all = 0
        for j in 0..<12 { for i in 0..<12 {
            let x = Int((b.minX + b.width * (0.22 + 0.05 * Double(i))) * Double(width)), y = Int((b.minY + b.height * (0.25 + 0.05 * Double(j))) * Double(height))
            guard x >= 0, y >= 0, x < width, y < height else { continue }
            let c = lab(y * width + x)
            all += 1; if c.y > 0.008, c.z > -0.012, hypot(c.y, c.z) > 0.022 { warm += 1 }
        } }
        return warm * 10 > all * 6
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var all: [[VNFaceObservation]]
        init(count: Int) { all = Array(repeating: [], count: count) }
        func set(_ n: Int, _ v: [VNFaceObservation]) { lock.lock(); all[n] = v; lock.unlock() }
    }
}
