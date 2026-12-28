import Foundation

/// The photos chosen in the filmstrip, for doing something to all of them.
public struct PhotoChoice: Equatable, Sendable {
    public private(set) var ids: Set<URL> = []
    /// Made with the checkboxes. Such a choice stays while other photos are looked at. Any other ends with the next click, as in Finder.
    public private(set) var ticked = false
    /// Where a range begins, and where it was last pulled to.
    private var anchor: URL?, reach: URL?
    public init() {}

    /// More than the one photo that is open.
    public var isMarked: Bool { ticked || ids.count > 1 }
    /// Whether this photo's checkbox is on. The open photo alone has none, or it would look as if somebody had chosen it.
    public func marks(_ u: URL) -> Bool { isMarked && ids.contains(u) }
    /// Whether an edit of the open photo goes on the others as well. Not if they were ticked and this one is only being looked at.
    public func spreads(from current: URL?) -> Bool { ids.count > 1 && (current.map(ids.contains) ?? false) }

    /// Another photo is on screen, after a click or an arrow key.
    public mutating func opened(_ u: URL) { if !ticked { ids = [u] }; anchor = u; reach = nil }
    public mutating func choose(_ new: Set<URL>) { ids = new; ticked = false; reach = nil }
    public mutating func clear(_ current: URL?) { choose(current.map { [$0] } ?? []); anchor = current }

    /// A click on a checkbox. With a range, everything from the last one on. `order` is the filmstrip.
    public mutating func tick(_ u: URL, range: Bool, current: URL?, order: [URL]) {
        let from = anchor ?? current
        // The photo that happens to be open isn't meant as long as nobody ticked it.
        if !isMarked { ids = [] }
        ticked = true; reach = nil
        if range, let from, let r = Self.range(from, u, order) { ids.formUnion(r) } else if ids.contains(u) { ids.remove(u) } else { ids.insert(u) }
        if ids.isEmpty { clear(current) }
        anchor = u
    }
    /// Shift and a click on the photo itself.
    public mutating func extend(to u: URL, current: URL?, order: [URL]) {
        guard let from = anchor ?? current, let r = Self.range(from, u, order) else { return }
        ids.formUnion(r); reach = u
    }
    /// ⌘ and a click. The open photo stays chosen, unless the checkboxes are in use.
    public mutating func toggle(_ u: URL, current: URL?) {
        if !ids.contains(u) { ids.insert(u) } else if ticked || u != current { ids.remove(u) }
        if ids.isEmpty { clear(current) }
        anchor = u; reach = nil
    }
    /// Shift and an arrow key: the range gets longer or shorter by one photo. Gives back where it ends now.
    public mutating func stretch(_ d: Int, current: URL?, order: [URL]) -> URL? {
        guard let a = anchor ?? current, let from = order.firstIndex(of: a), let last = order.firstIndex(of: reach ?? a), order.indices.contains(last + d) else { return nil }
        let end = last + d, r = order[min(from, end)...max(from, end)]
        if ticked { ids.formUnion(r) } else { ids = Set(r) }
        anchor = a; reach = order[end]
        return reach
    }
    private static func range(_ a: URL, _ b: URL, _ order: [URL]) -> ArraySlice<URL>? {
        guard let i = order.firstIndex(of: a), let j = order.firstIndex(of: b) else { return nil }
        return order[min(i, j)...max(i, j)]
    }

    /// Only what can be seen stays chosen: nobody should delete a photo that the filter hides.
    public mutating func keep(_ shown: Set<URL>, current: URL?) { guard isMarked else { return }; ids.formIntersection(shown); reach = nil; if ids.isEmpty { clear(current) } }
    /// Photos were taken out of the filmstrip.
    public mutating func remove(_ gone: Set<URL>, current: URL?) {
        ids.subtract(gone); if let a = anchor, gone.contains(a) { anchor = nil }; reach = nil
        if ids.isEmpty { clear(current) }
    }
    /// Files were moved.
    public mutating func follow(_ moved: [URL: URL]) { ids = Set(ids.map { moved[$0] ?? $0 }); anchor = anchor.map { moved[$0] ?? $0 }; reach = nil }
}
