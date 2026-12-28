import CoreGraphics
import Foundation

/// Pages for printing, laid out by themselves from chosen photos: in the order they were taken, moments kept together, the best ones larger.
///
/// Every page is cut into rectangles again and again, side by side or one above the other, in all the ways that keep the order. The one that suits the shapes of the photos best wins,
/// so hardly anything is cropped, and never a head.
public struct Album: Codable, Equatable, Identifiable, Sendable {
    /// One page, in inches. With a fold, two pages lie next to each other on one sheet.
    public struct Paper: Codable, Equatable, Hashable, Identifiable, Sendable {
        public let name: String, width: Double, height: Double, fold: Bool
        public var id: String { name }
        public static let all = [Paper(name: "A4 landscape", width: 11.693, height: 8.268, fold: false), Paper(name: "A4 portrait", width: 8.268, height: 11.693, fold: false),
                                 Paper(name: "8 × 10 in", width: 10, height: 8, fold: false), Paper(name: "8 × 8 in", width: 8, height: 8, fold: false), Paper(name: "12 × 12 in", width: 12, height: 12, fold: false), Paper(name: "12 × 18 in", width: 18, height: 12, fold: false),
                                 Paper(name: "8 × 24 in, folded", width: 12, height: 8, fold: true), Paper(name: "10 × 24 in, folded", width: 12, height: 10, fold: true), Paper(name: "12 × 36 in, folded", width: 18, height: 12, fold: true)]
        public var sheet: CGSize { CGSize(width: fold ? width * 2 : width, height: height) }
    }
    public enum Ground: String, Codable, CaseIterable, Sendable { case white, ivory, black
        public var title: String { switch self { case .white: "White"; case .ivory: "Ivory"; case .black: "Black" } }
        public var color: SIMD3<Double> { switch self { case .white: SIMD3(1, 1, 1); case .ivory: SIMD3(0.973, 0.957, 0.925); case .black: SIMD3(0.055, 0.052, 0.05) } }
        /// Lettering on it.
        public var ink: SIMD3<Double> { self == .black ? SIMD3(0.95, 0.94, 0.92) : SIMD3(0.13, 0.11, 0.10) }
    }
    public enum Amount: String, Codable, CaseIterable, Sendable { case few, normal, many
        public var title: String { switch self { case .few: "Few"; case .normal: "Some"; case .many: "Many" } }
        var target: Double { switch self { case .few: 1.6; case .normal: 2.9; case .many: 4.4 } }
    }
    public struct Picture: Codable, Equatable, Sendable {
        /// The original, and its fingerprint in case it was moved.
        public var file: String, key: String?
        /// Width by height, how good it is (0 to about 1.5), when it was taken, and the faces as fractions.
        public var ratio: Double, value: Double, taken: Double?, faces: [CGRect]
        public init(file: String, key: String? = nil, ratio: Double, value: Double = 0.5, taken: Double? = nil, faces: [CGRect] = []) { self.file = file; self.key = key; self.ratio = ratio; self.value = value; self.taken = taken; self.faces = faces }
    }
    public struct Page: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var photos: [Int]
        /// Which of the good layouts: 0 is the best one.
        public var variant = 0
        /// A line above the photos.
        public var heading = ""
        /// The names, large. On a folded sheet beside the first photo, else on it.
        public var isTitle = false
        public init(_ photos: [Int], title: Bool = false) { self.photos = photos; isTitle = title }
    }
    /// Where a photo lies on its page, in inches from the top left, and the part of it that shows, as fractions.
    public struct Place: Equatable, Sendable { public let photo: Int, rect: CGRect, crop: CGRect }

    public var id = UUID()
    public var title = "", line = "", font = "CormorantGaramond-Medium"
    public var paper = Paper.all[0], ground = Ground.white, amount = Amount.normal
    /// In millimetres.
    public var gap = 3.0, margin = 12.0
    public var pictures: [Picture] = [], pages: [Page] = []
    public var made = Date()
    public init() {}

    // MARK: One page

    /// A way of cutting a page: each node lies side by side (0) or one above the other (1), or is a photo (2, the number in `a`).
    struct Tree { var nodes: [(kind: UInt8, a: Int, b: Int)]; var root: Int { nodes.count - 1 } }
    static let most = 6
    /// All ways for 1 to 6 photos that keep their order. Two that look the same are listed once.
    static let trees: [[Tree]] = (0...most).map { n in
        guard n > 0 else { return [] }
        func make(_ lo: Int, _ hi: Int, not kind: UInt8?) -> [Tree] {
            if hi - lo == 1 { return [Tree(nodes: [(2, lo, 0)])] }
            var out: [Tree] = []
            for k: UInt8 in [0, 1] where k != kind { for m in (lo + 1)..<hi { for l in make(lo, m, not: k) { for r in make(m, hi, not: nil) {
                let s = l.nodes.count
                out.append(Tree(nodes: l.nodes + r.nodes.map { $0.kind == 2 ? $0 : ($0.kind, $0.a + s, $0.b + s) } + [(k, l.root, s + r.root)]))
            } } } }
            return out
        }
        return make(0, n, not: nil)
    }
    /// The shape everything together would have if no photo were cropped.
    static func shape(_ t: Tree, _ ratios: [Double]) -> Double {
        var s = [Double](repeating: 1, count: t.nodes.count)
        for (i, n) in t.nodes.enumerated() { s[i] = n.kind == 2 ? ratios[n.a] : n.kind == 0 ? s[n.a] + s[n.b] : 1 / (1 / s[n.a] + 1 / s[n.b]) }
        return s[t.root]
    }
    /// The rectangles of the photos in `box` for one way of cutting it.
    static func cut(_ t: Tree, _ ratios: [Double], _ box: CGRect, gap: Double) -> [CGRect] {
        var shape = [Double](repeating: 1, count: t.nodes.count), at = [CGRect](repeating: .zero, count: t.nodes.count), out = [CGRect](repeating: .zero, count: ratios.count)
        for (i, n) in t.nodes.enumerated() { shape[i] = n.kind == 2 ? ratios[n.a] : n.kind == 0 ? shape[n.a] + shape[n.b] : 1 / (1 / shape[n.a] + 1 / shape[n.b]) }
        at[t.root] = box
        for i in stride(from: t.root, through: 0, by: -1) {
            let n = t.nodes[i], r = at[i]
            switch n.kind {
            case 2: out[n.a] = r
            case 0:
                let w = max(r.width - gap, 0) * shape[n.a] / (shape[n.a] + shape[n.b])
                at[n.a] = CGRect(x: r.minX, y: r.minY, width: w, height: r.height); at[n.b] = CGRect(x: r.minX + w + gap, y: r.minY, width: max(r.width - gap - w, 0), height: r.height)
            default:
                let h = max(r.height - gap, 0) * (1 / shape[n.a]) / (1 / shape[n.a] + 1 / shape[n.b])
                at[n.a] = CGRect(x: r.minX, y: r.minY, width: r.width, height: h); at[n.b] = CGRect(x: r.minX, y: r.minY + h + gap, width: r.width, height: max(r.height - gap - h, 0))
            }
        }
        return out
    }
    /// The part of a photo that shows in a rectangle of this shape, placed by the faces, and how much of a head is lost (0...1).
    static func crop(_ p: Picture, _ shape: Double) -> (part: CGRect, lost: Double) {
        let w = min(shape / p.ratio, 1), h = min(p.ratio / shape, 1)
        guard w < 0.9999 || h < 0.9999 else { return (CGRect(x: 0, y: 0, width: 1, height: 1), 0) }
        let heads = p.faces.map { CGRect(x: $0.minX - $0.width * 0.2, y: $0.minY - $0.height * 0.4, width: $0.width * 1.4, height: $0.height * 1.55).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
        guard let first = heads.first else { return (CGRect(x: (1 - w) / 2, y: (1 - h) * 0.42, width: w, height: h), 0) }
        let all = heads.dropFirst().reduce(first) { $0.union($1) }
        func start(_ lo: Double, _ hi: Double, _ size: Double, _ want: Double) -> Double {
            // People in the best place, but nobody cut off if that is possible.
            var s = (lo + hi) / 2 - size * want
            if hi - lo <= size { s = min(max(s, hi - size), lo) }
            return min(max(s, 0), 1 - size)
        }
        let part = CGRect(x: start(all.minX, all.maxX, w, 0.5), y: start(all.minY, all.maxY, h, 0.42), width: w, height: h)
        return (part, heads.map { let i = $0.intersection(part); return i.isNull ? 1 : 1 - Double(i.width * i.height / ($0.width * $0.height)) }.max() ?? 0)
    }
    /// How good a layout is: 0 is perfect.
    private func cost(_ rects: [CGRect], _ list: [Picture], _ box: CGRect) -> Double {
        let whole = rects.reduce(0) { $0 + Double($1.width * $1.height) }, weights = list.map { 0.55 + min(max($0.value, 0), 1.6) }, sum = weights.reduce(0, +), least = min(box.width, box.height) * 0.20
        var c = 0.0
        for (r, (p, w)) in zip(rects, zip(list, weights)) {
            guard r.width > 0.2, r.height > 0.2 else { return 1e6 }
            let shape = Double(r.width / r.height), gone = 1 - min(shape / p.ratio, p.ratio / shape)
            c += pow(gone / 0.13, 2) * 0.5 + Album.crop(p, shape).lost * 9
            let size = log(Double(r.width * r.height) / whole / (w / sum)); c += size * size * 0.30
            if min(r.width, r.height) < least { c += 1.5 }
        }
        return c / Double(max(list.count, 1)).squareRoot()
    }
    private func room(_ page: Page) -> CGRect {
        var r = CGRect(x: 0, y: 0, width: paper.width, height: paper.height).insetBy(dx: margin / 25.4, dy: margin / 25.4)
        if !page.heading.isEmpty { let h = headingHeight; r.origin.y += h; r.size.height -= h }
        return r
    }
    /// The space a heading takes, in inches.
    public var headingHeight: Double { min(paper.width, paper.height) * 0.105 }

    /// The best layouts for a page, the best one first.
    func ways(_ page: Page) -> [(cost: Double, rects: [CGRect])] {
        let list = page.photos.map { pictures[$0] }, box = room(page)
        guard !list.isEmpty, list.count <= Album.most else { return [] }
        if list.count == 1 {
            let p = list[0], sheet = CGRect(x: 0, y: 0, width: paper.width, height: paper.height), shape = Double(sheet.width / sheet.height), gone = 1 - min(shape / p.ratio, p.ratio / shape)
            // A photo of nearly the same shape as the page may fill it. Any other one stays whole, with room around it.
            let k = min(box.width / p.ratio, box.height), size = CGSize(width: k * p.ratio, height: k), whole = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
            let small = whole.insetBy(dx: whole.width * 0.11, dy: whole.height * 0.11)
            let fills = gone <= 0.2 && Album.crop(p, shape).lost < 0.02 && page.heading.isEmpty
            return (fills ? [(0.1 + gone, [sheet])] : []) + [(0.2, [whole]), (0.5, [small])]
        }
        let r = list.map(\.ratio), B = Double(box.width / box.height)
        var out: [(cost: Double, rects: [CGRect])] = []
        for t in Album.trees[list.count] {
            let A = Album.shape(t, r)
            // The photos may fill the page and lose a little at their edges, or stay whole and leave some paper free, or something in between.
            for mix in abs(log(A / B)) < 0.03 ? [1.0] : [1.0, 0.5, 0.0] {
                let q = pow(A, 1 - mix) * pow(B, mix), w = min(Double(box.width), Double(box.height) * q), h = w / q
                let part = CGRect(x: Double(box.midX) - w / 2, y: Double(box.midY) - h / 2, width: w, height: h), c = Album.cut(t, r, part, gap: gap / 25.4), free = 1 - w * h / Double(box.width * box.height)
                out.append((cost(c, list, box) + pow(free / 0.42, 2) * 0.55, c))
            }
        }
        return out.sorted { $0.cost < $1.cost }
    }
    /// Where the photos lie. `variant` goes through the good layouts, and starts again after the last one.
    public func places(_ page: Page) -> [Place] {
        let w = ways(page)
        guard let best = w.first else { return [] }
        let good = w.filter { $0.cost < max(best.cost * 2.2, best.cost + 0.9) }.prefix(12), rects = good[page.variant % good.count].rects
        return zip(page.photos, rects).map { n, r in Place(photo: n, rect: r, crop: Album.crop(pictures[n], Double(r.width / r.height)).part) }
    }

    // MARK: All pages

    /// Shares the photos out to pages. Headings and changes made by hand are gone after this.
    public mutating func arrange() {
        let n = pictures.count
        pages = []
        guard n > 0 else { return }
        let order = pictures.indices.sorted { (pictures[$0].taken ?? .infinity, $0) < (pictures[$1].taken ?? .infinity, $1) }, cover = pictures.indices.max { a, b in value(a) < value(b) }!
        // Long pauses between two photos: another moment, which may begin on a new page.
        let steps = zip(order, order.dropFirst()).map { a, b -> Double in guard let s = pictures[a].taken, let t = pictures[b].taken else { return 0 }; return t - s }, middle = steps.sorted()[safe: steps.count / 2] ?? 0
        func pause(_ i: Int) -> Double { let s = steps[i]; return s > max(middle * 5, 900) ? 1 : 0 }
        // Only few photos are so good that they get a page of their own.
        let sorted = pictures.map(\.value).sorted(by: >), limit = sorted[min(n / 9, n - 1)], usual = sorted[n / 2]
        var best = [Double](repeating: .infinity, count: n + 1), from = [Int](repeating: 0, count: n + 1); best[0] = 0
        for i in 0..<n where best[i] < .infinity { for k in 1...min(Album.most, n - i) {
            let part = Array(order[i..<(i + k)])
            var c = ways(Page(part)).first?.cost ?? 1e6
            c += pow(Double(k) - amount.target, 2) * 0.16
            if k == 1 { let v = pictures[part[0]].value; c += v >= limit && n > 4 ? -0.35 - max(v - usual, 0) * 2 : amount == .few ? 0.1 : 0.5 }
            for j in i..<(i + k - 1) { c += pause(j) * 2.6 }
            if best[i] + c < best[i + k] { best[i + k] = best[i] + c; from[i + k] = i }
        } }
        var i = n; while i > 0 { pages.insert(Page(Array(order[from[i]..<i])), at: 0); i = from[i] }
        // Two pages after each other shouldn't be cut in the same way.
        for i in pages.indices.dropFirst() where pages[i].photos.count > 2 && pages[i].photos.count == pages[i - 1].photos.count {
            func pattern(_ p: Page) -> [Int] { places(p).flatMap { [Int($0.rect.minX * 4), Int($0.rect.minY * 4)] } }
            let before = pattern(pages[i - 1])
            for v in 0..<4 { pages[i].variant = v; if pattern(pages[i]) != before { break } }
        }
        var first = Page([cover], title: true)
        if title.isEmpty && line.isEmpty && !paper.fold { first.isTitle = false }
        if first.isTitle { pages.insert(first, at: 0) }
    }
    private func value(_ n: Int) -> Double { let p = pictures[n], page = paper.width / paper.height; return p.value + (p.faces.isEmpty ? 0 : 0.6) + (paper.fold || (p.ratio > 1) == (page > 1) ? 0.5 : 0) }

    /// What is printed on one sheet: one page, or two beside each other. The names then have the left one to themselves.
    public var sheets: [[Page?]] {
        guard paper.fold else { return pages.map { [$0] } }
        var out: [[Page?]] = [], rest = pages[...]
        if let t = rest.first, t.isTitle { out.append([nil, t]); rest = rest.dropFirst() }
        while let a = rest.popFirst() { out.append([a, rest.popFirst()]) }
        return out
    }

    // MARK: By hand

    /// Takes one more photo from the next page.
    public mutating func more(_ n: Int) {
        guard pages.indices.contains(n + 1), !pages[n].isTitle, pages[n].photos.count < Album.most else { return }
        pages[n].photos.append(pages[n + 1].photos.removeFirst()); pages[n].variant = 0; pages[n + 1].variant = 0
        if pages[n + 1].photos.isEmpty { pages.remove(at: n + 1) }
    }
    /// Gives the last photo to the next page.
    public mutating func fewer(_ n: Int) {
        guard pages.indices.contains(n), !pages[n].isTitle, pages[n].photos.count > 1 else { return }
        let p = pages[n].photos.removeLast(); pages[n].variant = 0
        if pages.indices.contains(n + 1), pages[n + 1].photos.count < Album.most { pages[n + 1].photos.insert(p, at: 0); pages[n + 1].variant = 0 } else { pages.insert(Page([p]), at: n + 1) }
    }
    /// Two photos change places, also between two pages. On the title page, the new one is only shown there as well.
    public mutating func swap(_ a: (page: Int, photo: Int), _ b: (page: Int, photo: Int)) {
        guard pages.indices.contains(a.page), pages.indices.contains(b.page), let i = pages[a.page].photos.firstIndex(of: a.photo), let j = pages[b.page].photos.firstIndex(of: b.photo) else { return }
        if pages[a.page].isTitle { pages[a.page].photos[i] = b.photo; return }
        if pages[b.page].isTitle { pages[b.page].photos[j] = a.photo; return }
        pages[a.page].photos[i] = b.photo; pages[b.page].photos[j] = a.photo
    }
    public mutating func remove(_ photo: Int, from page: Int) {
        guard pages.indices.contains(page), !pages[page].isTitle else { return }
        pages[page].photos.removeAll { $0 == photo }; pages[page].variant = 0
        if pages[page].photos.isEmpty { pages.remove(at: page) }
    }
}
private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
