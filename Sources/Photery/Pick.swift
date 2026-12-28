import AppKit
import SwiftUI
import PhoteryCore

/// Which photos the filmstrip shows.
enum ShowFilter: Hashable {
    case all, kept, rejected, best, blinking, soft, stars(Int), unrated

    var title: String {
        switch self {
        case .all: "All photos"
        case .kept: "Without rejected"
        case .rejected: "Rejected"
        case .best: "Best of each series"
        case .blinking: "Eyes closed"
        case .soft: "Not in focus"
        case .stars(5): "5 stars"
        case .stars(let n): n == 1 ? "1 star and up" : "\(n) stars and up"
        case .unrated: "Not rated yet"
        }
    }
}

/// Two shots side by side, until one is left.
struct Duel: Equatable {
    var left: URL, right: URL
    var waiting: [URL]
    /// Set aside because both were good.
    var kept: [URL] = []
    let all: [URL]
    /// The last one standing.
    var winner: URL?
    var round: Int { all.count - waiting.count - 1 }
}

extension AppModel {

    // MARK: Ratings

    /// Gives stars (1...5), rejects (-1) or clears (0): the selected photos, or just the current one.
    func mark(_ m: Int, _ targets: [PhotoItem]? = nil) {
        let list = targets ?? (spreads ? items.filter { selected.contains($0.id) } : [current].compactMap { $0 })
        guard !list.isEmpty else { return }
        let next = neighbour(1), one = targets == nil && list.count == 1
        change(Dictionary(list.map { ($0.url, m) }) { a, _ in a })
        if list.count > 1 { flash(m < 0 ? "\(list.count) photos rejected" : m == 0 ? "Rating removed from \(list.count) photos" : "\(String(repeating: "★", count: m)) for \(list.count) photos") }
        guard one, let c = current else { return }
        // Rejecting the best of a series brings up the second best.
        if filter == .best, m < 0, let s = c.seriesID, let b = allSeries[s].first(where: \.isBest) { show(b.url); return }
        // The photo may just have left the filmstrip, for example when it was rejected.
        if place(c) == nil { if let n = next ?? shown.last { show(n.url) } }
        else if picking, movesOn, m != 0, let next { show(next.url) }
    }
    /// Rejecting twice takes the photo back.
    func reject() {
        guard let c = current else { return }
        mark(c.isRejected && !spreads ? 0 : -1)
    }

    /// Keeps this photo, rejects the rest of its series, and goes on to the next one.
    func keepOnlyThis() {
        guard let c = current else { return }
        var marks: [URL: Int] = c.isRejected ? [c.url: 0] : [:]
        // Shots you gave stars to stay.
        for o in series(of: c) where o !== c && o.mark == 0 { marks[o.url] = -1 }
        if !marks.isEmpty { change(marks); flash("Kept \(c.url.deletingPathExtension().lastPathComponent), rejected \(marks.values.filter { $0 < 0 }.count)") }
        if let next = nextSeries(1) { show(next.url) } else { say("That was the last series. “Show” can now list what is left: Without rejected.") }
    }

    func setFilter(_ f: ShowFilter) {
        filter = f
        choice.keep(Set(shown.map(\.id)), current: currentID)
        guard let c = current, place(c) == nil else { return }
        if let n = neighbour(1) ?? neighbour(-1) { show(n.url) }
    }
    func count(_ f: ShowFilter) -> Int { items.reduce(0) { $0 + (matches($1, f) ? 1 : 0) } }
    func matches(_ i: PhotoItem, _ f: ShowFilter) -> Bool {
        switch f {
        case .all: true
        case .kept: i.mark >= 0
        case .rejected: i.mark < 0
        case .best: i.mark >= 0 && (i.seriesID == nil || i.isBest)
        case .blinking: (i.check?.blinking ?? 0) > 0
        case .soft: i.check?.isSoft ?? false
        case .stars(let n): i.mark >= n
        case .unrated: i.mark == 0
        }
    }
    /// Counted when it opens, not all the time: that would mean looking through thousands of photos at every change.
    func filterMenu() -> NSMenu {
        let menu = NSMenu(), checked = items.contains { $0.check != nil }
        menu.autoenablesItems = false
        func row(_ f: ShowFilter) {
            let n = count(f), needs = f == .best || f == .blinking || f == .soft, i = ActionItem(f.title, on: filter == f) { [weak self] in self?.setFilter(f) }
            i.isEnabled = n > 0 && (checked || !needs)
            if checked || !needs { i.badge = NSMenuItemBadge(count: n) } else { i.toolTip = "Check the photos first" }
            menu.addItem(i)
        }
        [.all, .kept, .rejected].forEach(row)
        menu.addItem(.separator())
        [.best, .blinking, .soft].forEach(row)
        if !isChecking, canCheck { menu.addItem(ActionItem("Check Photos…") { [weak self] in self?.checkPhotos() }) }
        menu.addItem(.separator())
        (1..<6).forEach { row(.stars($0)) }
        row(.unrated)
        return menu
    }
    /// Every photo that is shown. Rejected ones are left out, unless they are what is being looked at.
    func selectAll() {
        let all = shown.filter { filter == .rejected || !$0.isRejected }
        guard !all.isEmpty else { return }
        if !all.contains(where: { $0.id == currentID }) { show(all[0].url) }
        selected = Set(all.map(\.id))
    }

    // MARK: Series

    func series(of i: PhotoItem) -> [PhotoItem] { i.seriesID.map { allSeries[$0] } ?? [i] }

    /// The best shot of the next (1) or previous (-1) series. Single photos count as a series of their own; rejected ones are passed by.
    func nextSeries(_ d: Int) -> PhotoItem? {
        guard let c = current else { return shown.first }
        let list = place(c) == nil ? items : shown
        guard let at = place(c) ?? items.firstIndex(where: { $0 === c }) else { return shown.first }
        func fits(_ i: PhotoItem) -> Bool { place(i) != nil && (!i.isRejected || filter == .rejected) }
        let next = stride(from: at + d, to: d > 0 ? list.count : -1, by: d).lazy.map { list[$0] }.first { fits($0) && ($0.seriesID == nil || $0.seriesID != c.seriesID) }
        return next.map { n in series(of: n).first { $0.isBest && fits($0) } ?? n }
    }
    func goToSeries(_ d: Int) { if let n = nextSeries(d) { show(n.url) } }

    /// Marks the best shot of a series: the most stars, then open eyes, focus and expression. Rejected shots don't count.
    func chooseBest(_ s: [PhotoItem]) {
        let best = s.filter { !$0.isRejected }.max { ($0.mark, $0.check?.score ?? -9) < ($1.mark, $1.check?.score ?? -9) }
        for i in s where i.isBest != (i === best) { i.isBest = i === best }
    }

    // MARK: Best faces

    /// The photos the best faces would be taken from: the selected ones, or the similar shots of this moment.
    var facesFrom: [PhotoItem] {
        guard let c = current else { return [] }
        let list = selected.count > 1 ? items.filter { selected.contains($0.id) } : series(of: c).filter { !$0.isRejected || $0 === c }
        guard list.count > GroupShot.most else { return list }
        let good = Set(list.sorted { ($0 === c ? 9 : $0.mark, $0.check?.score ?? -9) > ($1 === c ? 9 : $1.mark, $1.check?.score ?? -9) }.prefix(GroupShot.most).map(\.id))
        return list.filter { good.contains($0.id) }
    }
    func startBestFaces() {
        guard faces == nil, duel == nil, hasPhoto else { return }
        let list = facesFrom
        guard list.count > 1 else { say("Select two or more photos of the same people, taken one right after the other. Then everybody can get their best face."); return }
        flush()
        let top = list.map(\.mark).max() ?? 0, starred = list.indices.filter { list[$0].mark == top }
        faces = BestFaces(list, favourite: top > 0 && starred.count == 1 ? starred[0] : nil)
    }

    // MARK: Two at a time

    func startDuel() {
        guard duel == nil, let c = current else { return }
        var list = selected.count > 1 ? items.filter { selected.contains($0.id) } : series(of: c).filter { !$0.isRejected || $0 === c }
        if list.count < 2, let n = neighbour(1) ?? neighbour(-1) { list = [c, n] }
        guard list.count > 1 else { say("Open at least two photos to compare them."); return }
        // The current photo first, then the others in the order they were taken.
        let first = list.contains { $0 === c } ? c : list[0], rest = list.filter { $0 !== first }.map(\.url)
        picking = true
        duelZoomed = false; duelOffset = .zero; duelSteps = []
        duel = Duel(left: first.url, right: rest[0], waiting: Array(rest.dropFirst()), all: list.map(\.url))
        prepareDuel()
    }
    /// The better one stays where it is; the next shot takes the other place.
    func choose(left: Bool) {
        guard var d = duel, d.winner == nil else { return }
        duelSteps.append(d)
        if d.waiting.isEmpty { d.winner = left ? d.left : d.right }
        else if left { d.right = d.waiting.removeFirst() } else { d.left = d.waiting.removeFirst() }
        duel = d
        prepareDuel()
    }
    func chooseBoth() {
        guard var d = duel, d.winner == nil else { return }
        duelSteps.append(d)
        d.kept.append(d.right)
        if d.waiting.isEmpty { d.winner = d.left } else { d.right = d.waiting.removeFirst() }
        duel = d
        prepareDuel()
    }
    func undoDuel() { if let d = duelSteps.popLast() { duel = d; prepareDuel() } }
    /// Ends the comparison. The ones that lost can be rejected in one go.
    func endDuel(rejecting: Bool) {
        guard let d = duel else { return }
        let size = canvasSize
        canvasSize = size                               // photos are opened for the large view again
        duel = nil; duelSteps = []
        guard let w = d.winner, let winner = item(w) else { if let c = current { show(c.url) }; return }
        if currentID != w { show(w) }
        guard rejecting else { return }
        var marks: [URL: Int] = winner.isRejected ? [w: 0] : [:]
        for u in d.all where u != w && !d.kept.contains(u) { if item(u)?.mark == 0 { marks[u] = -1 } }
        change(marks)
        flash("Kept \(d.kept.count + 1), rejected \(marks.values.filter { $0 < 0 }.count)")
        if let next = nextSeries(1) { show(next.url) }
    }
    private func prepareDuel() {
        guard let d = duel else { return }
        loader.want(d.winner.map { [$0] } ?? [d.left, d.right] + d.waiting.prefix(2))
        loader.fully = duelZoomed ? d.waiting.first : nil
    }

    // MARK: Looking closely

    /// Where the main face is, as a fraction of the picture as it is shown. The middle if there is no face.
    func focus(of item: PhotoItem?, _ size: CGSize, _ g: Geometry) -> CGPoint {
        guard let f = item?.check?.faces.max(by: { $0.box.width < $1.box.width }) else { return CGPoint(x: 0.5, y: 0.5) }
        let p = Engine.shownPoint(CGPoint(x: f.box.midX, y: f.box.midY), size, g)
        return CGRect(x: 0, y: 0, width: 1, height: 1).contains(p) ? p : CGPoint(x: 0.5, y: 0.5)
    }
    /// 100 % with the main face in the middle, or back to the whole photo.
    func zoomToFace() {
        guard photo != nil else { return }
        if zoom != nil { setZoom(nil); loader.fully = nil } else { zoom = max(1, fitZoom * 1.5); centreOnFace(); loader.fully = neighbour(1)?.url }
    }
    func centreOnFace() {
        guard let photo, zoom != nil else { return }
        let f = focus(of: current, photo.size, displayed.geometry), r = imageRect
        pan = CGSize(width: (0.5 - f.x) * r.width, height: (0.5 - f.y) * r.height)
    }
}
