import SwiftUI
import PhoteryCore

/// One look in the list, or one of the user's own presets.
struct LookEntry: Identifiable {
    let id: String, name: String
    var help: String
    var recipe: FujiRecipe?, own: OwnRecipe?, preset: Preset?
    /// The user's own remark on it.
    var note = ""
    var selection: LookSelection { recipe?.selection ?? LookSelection(listed: id) }
    /// Two of one's own recipes can have the same colours, and then the same id.
    var unique: String { own?.id.uuidString ?? id }
}
struct LookSection {
    static let favourites = "Favourites"
    let title: String, entries: [LookEntry]
    var startsOpen = true
    /// Shown without a title, right below the tabs.
    var plain = false
    func key(_ e: LookEntry) -> String { "\(title)|\(e.unique)" }
}
/// The list has a few tabs, so that only a part of it is in sight.
enum LookTab: String, CaseIterable, Identifiable {
    case stars, people, places, film, mono, mine
    var id: String { rawValue }
    var shelf: LookShelf? { LookShelf(rawValue: rawValue) }
    var title: String { shelf?.title ?? (self == .stars ? LookSection.favourites : "Mine") }
}
/// One line of the list: the title of a group, or two looks side by side. In one long list of lines, any of them can be scrolled to.
struct LookRow: Identifiable {
    let id: String, section: LookSection
    var pair: [LookEntry] = []
}

extension AppModel {
    /// The tabs there are: "Mine" only once there is something of one's own.
    var lookTabs: [LookTab] { LookTab.allCases.filter { $0 != .mine || !library.presets.isEmpty || !library.lightroom.isEmpty || !library.luts.isEmpty || !library.recipes.isEmpty } }
    var shownTab: LookTab { lookTabs.contains(lookTab) ? lookTab : .people }

    /// What the list shows: one tab, or everything that the search finds.
    var lookSections: [LookSection] { lookSearch.isEmpty ? sections(of: shownTab) : allLookSections }
    func sections(of tab: LookTab) -> [LookSection] {
        let all = allLookSections
        func group(_ t: String) -> LookSection? { all.first { $0.title == t } }
        guard let shelf = tab.shelf else {
            if tab == .stars { return [group(LookSection.favourites)].compactMap { $0 } }
            let built = Set(BuiltInLook.groups + ["Fujifilm recipes", LookSection.favourites])
            return all.filter { !built.contains($0.title) }
        }
        var known: [String: LookEntry] = [:]
        for s in all where s.title != LookSection.favourites { for e in s.entries { known[e.unique] = e; if e.recipe != nil, e.own == nil { known[e.name] = e } } }
        func section(_ title: String, _ ids: [String], plain: Bool) -> LookSection {
            LookSection(title: title, entries: Arranged.by(library.order[title] ?? [], ids.compactMap { known[$0] }, \.unique), startsOpen: plain, plain: plain)
        }
        let groups = (shelf == .film ? ["Fujifilm recipes"] : []) + shelf.groups
        let below = shelf == .mono ? [section("More black and white", LookShelf.moreMono, plain: false)] : Arranged.by(library.groupOrder, groups.compactMap(group), \.title)
        return [section(shelf.bestTitle, shelf.best, plain: true)] + below.map { var s = $0; s.startsOpen = false; return s }
    }
    /// Everything that can be put on a photo, group by group. The search leaves out what doesn't fit.
    var allLookSections: [LookSection] {
        func fits(_ n: String, _ group: String) -> Bool { lookSearch.isEmpty || n.localizedCaseInsensitiveContains(lookSearch) || group.localizedCaseInsensitiveContains(lookSearch) }
        func noted(_ e: LookEntry) -> LookEntry { library.notes[e.unique].map { var n = e; n.help += "\n\($0)"; n.note = $0; return n } ?? e }
        func section(_ title: String, _ all: [LookEntry], _ text: (LookEntry) -> String) -> LookSection {
            LookSection(title: title, entries: Arranged.by(library.order[title] ?? [], all, \.unique).map(noted).filter { !library.hidden.contains($0.unique) && fits(text($0) + " " + $0.note, title) })
        }
        func entry(_ p: LightroomPreset) -> LookEntry {
            let how = p.difference.map { _ in "Matched to Lightroom's own rendering." } ?? "From the preset's slider values."
            return LookEntry(id: p.id, name: p.name, help: ([p.name + ".", how] + p.missing).joined(separator: " "))
        }
        let mine = library.presets.map { LookEntry(id: $0.look, name: $0.name, help: "\($0.name). Your own preset: its look and all its sliders.", preset: $0) }
        let ready = FujiRecipe.readyMade.map { LookEntry(id: $0.id, name: $0.name, help: "\($0.name). Made with \($0.film.name). Right-click to change it.", recipe: $0) }
        let own = library.recipes.map { LookEntry(id: $0.recipe.id, name: $0.recipe.name, help: $0.recipe.film.name, recipe: $0.recipe, own: $0) }
        let built = BuiltInLook.all.map { (group: $0.group, entry: LookEntry(id: $0.id, name: $0.name, help: $0.note)) }
        let luts = library.luts.map { LookEntry(id: $0.id, name: $0.name, help: "\($0.name). Made for \($0.space.title). Right-click for options.") }
        let lightroom = library.lightroom.map { (group: $0.group, entry: entry($0)) }
        func both(_ e: LookEntry) -> String { e.name + " " + e.help }
        var out = [section("My presets", mine, \.name)]
        out += library.lightroomGroups.map { g in section(g, lightroom.filter { $0.group == g }.map(\.entry), \.name) }
        out += [section("Imported LUTs", luts, \.name), section("My Fujifilm recipes", own, both), section("Fujifilm recipes", ready, both)]
        out += BuiltInLook.groups.map { g in section(g, built.filter { $0.group == g }.map(\.entry), both) }
        out = Arranged.by(library.groupOrder, out.filter { !$0.entries.isEmpty }, \.title)
        // Stars, in their own order, always at the top. The looks stay in their groups as well.
        let all = Dictionary((mine + built.map(\.entry) + lightroom.map(\.entry) + luts + own + ready).map { ($0.unique, $0) }) { a, _ in a }
        let stars = library.favourites.compactMap { all[$0] }.map(noted).filter { fits($0.name + " " + $0.note, LookSection.favourites) }
        return (stars.isEmpty && !lookSearch.isEmpty ? [] : [LookSection(title: LookSection.favourites, entries: stars, plain: lookSearch.isEmpty)]) + out
    }
    var lookRows: [LookRow] {
        lookSections.flatMap { s in
            let n = s.entries.count
            return (s.plain ? [] : [LookRow(id: s.title, section: s)]) + (s.plain || looksOpen(s.title, s.startsOpen) ? stride(from: 0, to: n, by: 2).map { LookRow(id: s.key(s.entries[$0]), section: s, pair: Array(s.entries[$0..<min($0 + 2, n)])) } : [])
        }
    }
    /// Searching opens everything.
    func looksOpen(_ title: String, _ start: Bool) -> Bool { !lookSearch.isEmpty || lookFolds[title] ?? (UserDefaults.standard.object(forKey: "looks.\(title)") as? Bool) ?? start }
    func openLooks(_ title: String, _ open: Bool) { lookFolds[title] = open; UserDefaults.standard.set(open, forKey: "looks.\(title)") }

    // MARK: Stars and order

    func star(_ e: LookEntry) {
        if library.favourites.contains(e.unique) { library.favourites.removeAll { $0 == e.unique } } else { library.favourites.append(e.unique) }
    }
    /// The look on the photo goes to the favourites, or out of them.
    func starCurrent() {
        guard adj.look != nil, let e = allLookSections.lazy.flatMap(\.entries).first(where: { $0.preset == nil && self.isOn($0.selection) }) else { flash("Choose a look first, then press F to keep it under Favourites"); return }
        star(e)
        flash(library.favourites.contains(e.unique) ? "“\(e.name)” is now a favourite" : "“\(e.name)” is no longer a favourite")
    }
    func moveLook(_ id: String, in title: String, to i: Int) {
        if title == LookSection.favourites { library.favourites = Arranged.moved(library.favourites, id, to: i); return }
        guard let s = lookSections.first(where: { $0.title == title }) else { return }
        library.order[title] = Arranged.moved(s.entries.map(\.unique), id, to: i)
    }
    /// The groups of this tab that can be moved.
    var lookGroups: [String] { lookSections.filter { !$0.plain }.map(\.title) }
    func moveGroup(_ title: String, to i: Int) { let here = lookGroups; library.groupOrder = library.groupOrder.filter { !here.contains($0) } + Arranged.moved(here, title, to: i) }

    // MARK: Hiding

    /// Looks that are never used can go. They come back all at once from the + menu.
    func hideLook(_ e: LookEntry) {
        flash(adj.look != nil && isOn(e.selection) ? "“\(e.name)” is hidden, but stays on this photo" : "“\(e.name)” is hidden. The + menu brings it back")
        library.favourites.removeAll { $0 == e.unique }; library.hidden.append(e.unique)
    }
    func showHidden() { library.hidden = [] }
    /// Shows the tab with what was just imported, saved or made.
    func showMine(open title: String) { lookSearch = ""; openLooks(title, true); lookTab = .mine }
}

/// Follows a look or a group while it is dragged, and moves it as soon as the pointer is over another place.
@MainActor @Observable
final class LookDragger {
    struct Dragged: Equatable { let entry: String?, section: String }
    private(set) var dragged: Dragged?
    private(set) var toFavourites = false
    var at = CGPoint.zero
    /// Letting go also counts as a click on what is under the pointer. That click is not meant.
    @ObservationIgnored private(set) var justDragged = false
    /// Where everything is, in the visible part of the list.
    @ObservationIgnored var tiles: [String: Place] = [:]
    @ObservationIgnored var titles: [String: Place] = [:]
    struct Place { let rect: CGRect, by: UUID }
    @ObservationIgnored var height: CGFloat = 0
    @ObservationIgnored var width: CGFloat = 240
    /// The order when the drag began.
    @ObservationIgnored private var before: [String]?
    @ObservationIgnored weak var anchor: NSView?
    @ObservationIgnored private var idle = false
    /// While a group is moved, all groups are shown as a short list. This is where it starts.
    private(set) var listTop: CGFloat = 0
    static let line: CGFloat = 30
    /// The tabs and “No look” above the list, which don't scroll.
    static let top: CGFloat = 71

    func changed(_ v: DragGesture.Value, _ model: AppModel) {
        guard model.lookSearch.isEmpty else { return }
        at = v.location
        if dragged == nil {
            guard !idle else { return }
            if let k = tiles.first(where: { $0.value.rect.contains(v.startLocation) })?.key, let bar = k.firstIndex(of: "|") { dragged = Dragged(entry: String(k[k.index(after: bar)...]), section: String(k[..<bar])) }
            else if let t = titles.first(where: { $0.value.rect.contains(v.startLocation) })?.key, let i = model.lookGroups.firstIndex(of: t) {
                // The group that was grabbed is right under the pointer, so nothing moves until it does.
                listTop = v.startLocation.y - (CGFloat(i) + 0.5) * Self.line
                dragged = Dragged(entry: nil, section: t)
            }
            else { idle = true; return }
            before = model.library.order[dragged!.section]
            justDragged = true
            scroll(model)
        }
        place(model)
    }
    func ended(_ model: AppModel) {
        if toFavourites, let id = dragged?.entry, !model.library.favourites.contains(id) { withAnimation { model.library.favourites.append(id) } }
        withAnimation(.easeOut(duration: 0.15)) { dragged = nil; toFavourites = false }
        idle = false
        Task { try? await Task.sleep(for: .milliseconds(80)); justDragged = false }
    }
    private func place(_ model: AppModel) {
        guard let d = dragged else { return }
        let rows = model.lookSections
        if let id = d.entry {
            let star = LookSection.favourites, over = d.section != star && titles[star]?.rect.contains(at) == true
            if over != toFavourites {
                toFavourites = over
                // The looks it passed on its way to the star go back to their places.
                if over { withAnimation(.easeOut(duration: 0.18)) { model.library.order[d.section] = before } }
            }
            guard !over, let hit = tiles.first(where: { $0.key.hasPrefix(d.section + "|") && $0.value.rect.contains(at) })?.key, hit != "\(d.section)|\(id)",
                  let s = rows.first(where: { $0.title == d.section }), let i = s.entries.firstIndex(where: { s.key($0) == hit }) else { return }
            withAnimation(.easeOut(duration: 0.18)) { model.moveLook(id, in: d.section, to: i) }
        } else {
            let all = model.lookGroups, i = min(max(Int((at.y - listTop) / Self.line), 0), all.count - 1)
            if all[i] != d.section { withAnimation(.easeOut(duration: 0.18)) { model.moveGroup(d.section, to: i) } }
        }
    }
    /// Near the upper or lower edge the list scrolls by itself.
    private func scroll(_ model: AppModel) {
        Task {
            while dragged != nil {
                try? await Task.sleep(for: .milliseconds(16))
                let edge: CGFloat = 40, top = Self.top, push = at.y < top ? 0 : at.y < top + edge ? at.y - top - edge : at.y > height - edge ? at.y - (height - edge) : 0
                if push != 0, dragged?.entry == nil {
                    let end = listTop + CGFloat(model.lookGroups.count) * Self.line
                    if push < 0 ? listTop < top + 8 : end > height - 8 { listTop -= min(max(push, -60), 60) * 0.12; place(model) }
                    continue
                }
                guard push != 0, let v = anchor?.enclosingScrollView, let doc = v.documentView else { continue }
                let clip = v.contentView, room = max(doc.frame.height - clip.bounds.height, 0)
                let y = min(max(clip.bounds.minY + min(max(push, -60), 60) * 0.3, 0), room)
                guard abs(y - clip.bounds.minY) > 0.1 else { continue }
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y)); v.reflectScrolledClipView(clip)
                place(model)
            }
        }
    }
}

/// Tells the dragger where a look or a group is. When looks change places, the old picture can go after the new one has come, so each takes back only what it reported itself.
struct Placed: ViewModifier {
    let dragger: LookDragger, list: ReferenceWritableKeyPath<LookDragger, [String: LookDragger.Place]>, key: String
    @State private var me = UUID()
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("looks")) } action: { dragger[keyPath: list][key] = .init(rect: $0, by: me) }
            .onDisappear { if dragger[keyPath: list][key]?.by == me { dragger[keyPath: list][key] = nil } }
    }
}

/// The small picture of a look, with a star to keep it under Favourites.
struct LookTile: View {
    let model: AppModel, dragger: LookDragger, entry: LookEntry, section: LookSection
    @State private var over = false

    var body: some View {
        let on = entry.preset == nil && model.isOn(entry.selection), starred = model.library.favourites.contains(entry.unique)
        Button {
            guard !dragger.justDragged else { return }
            if let p = entry.preset { model.apply(p.style); return }
            guard !on || model.spreads else { return }
            model.lookCursor = section.key(entry)
            model.chooseLook(entry.selection)
            model.tellAboutKeys()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                LookPicture(model: model, id: entry.id).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(model.arrows == .photos ? Color(white: 0.75) : Theme.accent, lineWidth: on ? 2 : 0))
                Text(entry.name).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(on ? Theme.text : Color(white: 0.75))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(entry.help).accessibilityLabel("\(entry.name) look").accessibilityAddTraits(on ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if over || starred, dragger.dragged == nil {
                Button { model.star(entry) } label: {
                    Image(systemName: starred ? "star.fill" : "star").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white).shadow(color: .black, radius: 2.5).frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).help(starred ? "Remove from Favourites" : "Add to Favourites").accessibilityLabel(starred ? "Remove from favourites" : "Add to favourites")
            }
        }
        .onHover { over = $0 }
        .opacity(dragger.dragged == .init(entry: entry.unique, section: section.title) ? 0.25 : 1)
        .onAppear { model.lookAppeared(entry.id) }.onDisappear { model.lookDisappeared(entry.id) }
    }
}
struct LookPicture: View {
    let model: AppModel, id: String
    var body: some View {
        Color(white: 0.2).aspectRatio(1, contentMode: .fit)
            .overlay { if let t = model.lookThumbs[id] { Image(decorative: t, scale: 1).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}
/// What is being dragged, under the pointer. A picture stays inside the list and never covers the tabs, so that the star can be aimed at.
struct DraggedLook: View {
    let model: AppModel, dragger: LookDragger
    var body: some View {
        if let d = dragger.dragged {
            Group {
                if let id = d.entry {
                    let e = model.lookSections.lazy.flatMap(\.entries).first { $0.unique == id }
                    VStack(alignment: .leading, spacing: 4) {
                        LookPicture(model: model, id: e?.id ?? id).frame(width: 92)
                        Text(dragger.toFavourites ? "★ Favourites" : e?.name ?? "").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    }.padding(5).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(d.section).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).padding(.horizontal, 12).frame(height: 28).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                }
            }.shadow(color: .black.opacity(0.5), radius: 8, y: 3).fixedSize()
                .position(d.entry == nil ? dragger.at : CGPoint(x: min(max(dragger.at.x, 57), max(dragger.width - 57, 57)), y: max(dragger.at.y, LookDragger.top + 62))).allowsHitTesting(false)
        }
    }
}
/// All groups as a short list, while one of them is moved.
struct GroupSorter: View {
    let model: AppModel, dragger: LookDragger
    var body: some View {
        if let d = dragger.dragged, d.entry == nil {
            ZStack(alignment: .topLeading) {
                Theme.panel
                ForEach(Array(model.lookGroups.enumerated()), id: \.element) { i, t in
                    Text(t).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.dim).lineLimit(1).padding(.horizontal, 26).frame(maxWidth: .infinity, minHeight: LookDragger.line, maxHeight: LookDragger.line, alignment: .leading)
                        .opacity(t == d.section ? 0.2 : 1).offset(y: dragger.listTop + CGFloat(i) * LookDragger.line)
                }
            }.mask { Rectangle().padding(.top, LookDragger.top) }.allowsHitTesting(false)
        }
    }
}
/// Gives access to the AppKit scroll view around it.
struct ScrollAnchor: NSViewRepresentable {
    let found: (NSView) -> Void
    func makeNSView(context: Context) -> NSView { let v = NSView(); found(v); return v }
    func updateNSView(_ v: NSView, context: Context) {}
}
