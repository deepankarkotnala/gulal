/// Lists in the order the user dragged them into.
public enum Arranged {
    /// `list` in the saved order. What isn't in it yet, such as a look from a new version, stays behind its natural neighbour.
    public static func by<T>(_ saved: [String], _ list: [T], _ id: (T) -> String) -> [T] {
        guard !saved.isEmpty else { return list }
        let at = Dictionary(saved.enumerated().map { ($1, $0) }) { a, _ in a }
        var out = list.filter { at[id($0)] != nil }.sorted { at[id($0)]! < at[id($1)]! }
        for (i, x) in list.enumerated() where at[id(x)] == nil {
            let before = i == 0 ? nil : out.firstIndex { id($0) == id(list[i - 1]) }
            out.insert(x, at: before.map { $0 + 1 } ?? 0)
        }
        return out
    }
    public static func moved(_ ids: [String], _ id: String, to i: Int) -> [String] {
        guard let from = ids.firstIndex(of: id) else { return ids }
        var r = ids
        r.remove(at: from); r.insert(id, at: min(max(i, 0), r.count))
        return r
    }
}
