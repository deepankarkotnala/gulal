/// Keeps track of the small pictures in a list: which ones are on screen, and which of them show the photo as it is now.
public struct PictureWatch: Sendable {
    private var seen: [String: Int] = [:]
    public private(set) var fresh: Set<String> = []
    public init() {}

    /// Appearances are counted. When one list takes the place of another, a look that is in both comes into the new one before it leaves the old one.
    public mutating func appeared(_ id: String) { seen[id, default: 0] += 1 }
    public mutating func disappeared(_ id: String) { if let n = seen[id] { seen[id] = n > 1 ? n - 1 : nil } }
    /// Another photo is open, or something was changed in it.
    public mutating func outdate() { fresh = [] }
    public mutating func drew(_ id: String) { fresh.insert(id) }
    /// The next picture that has to be drawn. What isn't on screen can wait.
    public var next: String? { seen.keys.lazy.filter { !fresh.contains($0) }.min() }
}
