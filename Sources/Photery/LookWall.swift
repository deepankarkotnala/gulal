import SwiftUI
import PhoteryCore

/// Which six looks are shown next to each other.
struct LookWall: Equatable { var group: String, page = 0 }

extension AppModel {
    static let onWall = 6
    private var wallGroups: [LookSection] { lookSections.filter { $0.entries.contains { $0.preset == nil } } }
    func wallLooks(_ w: LookWall) -> [LookEntry] { wallGroups.first { $0.title == w.group }?.entries.filter { $0.preset == nil } ?? [] }
    var wallTitles: [String] { wallGroups.map(\.title) }

    /// Shows the photo in six looks at once, starting with the group of the look it has.
    func toggleWall() {
        if wall != nil { wall = nil; return }
        guard photo != nil, !picking else { return }
        use(.edit)
        let all = wallGroups
        if let s = all.first(where: { s in s.entries.contains { s.key($0) == lookCursor && isOn($0.selection) } }) ?? all.first(where: { $0.entries.contains { isOn($0.selection) } }), let i = s.entries.filter({ $0.preset == nil }).firstIndex(where: { isOn($0.selection) }) {
            wall = LookWall(group: s.title, page: i / Self.onWall)
        } else if let s = all.first { wall = LookWall(group: s.title) } else { flash("There are no looks here to show side by side") }
    }
    /// The next six, or the previous ones. After the last of a group comes the next group.
    func turnWall(_ d: Int) {
        guard let w = wall else { return }
        let groups = wallTitles, pages = (wallLooks(w).count + Self.onWall - 1) / Self.onWall
        if (0..<pages).contains(w.page + d) { wall?.page += d; return }
        guard let i = groups.firstIndex(of: w.group), groups.indices.contains(i + d) else { return }
        var n = LookWall(group: groups[i + d])
        if d < 0 { n.page = max((wallLooks(n).count - 1) / Self.onWall, 0) }
        wall = n
    }
    /// Puts look number 0...5 on the photo and closes the wall.
    func chooseFromWall(_ i: Int) {
        guard let w = wall else { return }
        let all = wallLooks(w), k = w.page * Self.onWall + i
        guard all.indices.contains(k) else { return }
        lookCursor = "\(w.group)|\(all[k].unique)"
        chooseLook(all[k].selection)
        wall = nil
    }
}

/// The photo in six looks at once.
struct LookWallView: View {
    let model: AppModel
    let wall: LookWall
    @State private var pictures: [String: CGImage] = [:]
    @State private var over: String?
    private struct Shown: Equatable { var wall: LookWall, photo: URL?, side: Int, order: [String] }

    var body: some View {
        let all = model.wallLooks(wall), n = AppModel.onWall, part = Array(all.dropFirst(wall.page * n).prefix(n)), pages = max((all.count + n - 1) / n, 1)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: Binding(get: { wall.group }, set: { model.wall = LookWall(group: $0) })) { ForEach(model.wallTitles, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
                Text("\(wall.page + 1) of \(pages)").monospacedDigit().foregroundStyle(Theme.dim)
                Spacer()
                Text("Click one, or press its number").foregroundStyle(Theme.dim).lineLimit(1)
                KeyButton(title: "Back", key: "↑") { model.turnWall(-1) }
                KeyButton(title: "Next Six", key: "↓", prominent: true) { model.turnWall(1) }
                KeyButton(title: "Close", key: "esc") { model.wall = nil }
            }.font(.system(size: 12)).padding(.horizontal, 14).frame(height: 44)
            GeometryReader { g in
                let shape = model.photo.map { let s = Engine.croppedSize($0.size, model.adj.geometry); return s.width / s.height } ?? 1.5, gap: CGFloat = 8, label: CGFloat = 24
                let best = [(3, 2), (2, 3), (6, 1), (1, 6)].map { c, r -> (Int, CGFloat) in
                    let w = (g.size.width - gap * CGFloat(c + 1)) / CGFloat(c), h = (g.size.height - (gap + label) * CGFloat(r) - gap) / CGFloat(r)
                    return (c, min(w, h * shape))
                }.max { $0.1 < $1.1 }!
                let w = max(best.1, 40), h = w / shape, side = Int(max(w, h) * model.backing)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: gap), count: best.0), spacing: gap) {
                    ForEach(Array(part.enumerated()), id: \.element.unique) { i, e in cell(i, e).frame(width: w, height: h + label) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: Shown(wall: wall, photo: model.photo?.url, side: side, order: part.map(\.unique))) { await draw(part, side) }
            }.padding(.bottom, 6)
        }
    }
    private func cell(_ i: Int, _ e: LookEntry) -> some View {
        let on = model.isOn(e.selection), starred = model.library.favourites.contains(e.unique)
        return Button { model.chooseFromWall(i) } label: {
            VStack(spacing: 0) {
                Color(white: 0.16).overlay { if let p = pictures[e.unique] { Image(decorative: p, scale: 1).resizable().scaledToFit() } else { ProgressView().controlSize(.small) } }
                    .overlay(Rectangle().strokeBorder(on ? Theme.accent : over == e.unique ? Color(white: 0.6) : .clear, lineWidth: 2))
                HStack(spacing: 7) {
                    Text("\(i + 1)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.dim).frame(width: 16, height: 16).background(Theme.raised, in: RoundedRectangle(cornerRadius: 3))
                    Text(e.name).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                }.frame(height: 24)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(e.help).accessibilityLabel("\(e.name) look")
            .overlay(alignment: .topTrailing) {
                if over == e.unique || starred {
                    Button { model.star(e) } label: { Image(systemName: starred ? "star.fill" : "star").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).shadow(color: .black, radius: 3).frame(width: 32, height: 32).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help(starred ? "Remove from Favourites" : "Add to Favourites")
                }
            }
            .onHover { over = $0 ? e.unique : over == e.unique ? nil : over }
    }
    private func draw(_ part: [LookEntry], _ side: Int) async {
        guard let photo = model.photo else { return }
        pictures = [:]
        let base = model.adj
        for e in part {
            if Task.isCancelled { return }
            var a = base
            a.take(e.selection)
            let edits = a
            let cg = await Task.detached(priority: .userInitiated) { Engine.shared.thumbnail(photo, edits, longSide: CGFloat(min(side, 2000)), text: true) }.value
            if Task.isCancelled { return }
            pictures[e.unique] = cg
        }
    }
}
