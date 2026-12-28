import AppKit
import SwiftUI
import PhoteryCore

// What the panels can do, apart from the basics in AppModel.

extension AppModel {
    /// Where the line between before and after is on the canvas, in points. Nil when it isn't shown.
    var splitX: CGFloat? { showBefore || picking || tool == .crop || photo == nil ? nil : splitAt.map { $0 * canvasSize.width } }

    // MARK: Removing things

    /// The healing brush as a share of the photo's longer side, at the size it is shown now.
    var healRadius: Double { min(max(healSize / max(Double(onScreen(1)), 1), 0.0004), 0.2) }
    /// Loads what the first click needs, so that it is as quick as the others.
    func readyToHeal() {
        guard let photo else { return }
        Task.detached(priority: .utility) { photo.readyToHeal() }
    }
    /// Which healed place is under the pointer.
    func healed(at p: CGPoint) -> Retouch.Removal? {
        guard let photo else { return nil }
        return adj.retouch.removals.last { r in r.strokes.contains { s in
            let q = stride(from: 0, to: s.points.count - 1, by: 2).map { onCanvas(CGPoint(x: Double(s.points[$0]), y: Double(s.points[$0 + 1])), photo) }, r = max(onScreen(Double(s.radius)), 8)
            return q.contains { hypot($0.x - p.x, $0.y - p.y) < r }
        } }
    }
    func bringBack(at p: CGPoint) {
        if let hit = healed(at: p) { newUndoStep(); adj.retouch.removals.removeAll { $0.id == hit.id }; return }
        // From before there was a healing brush.
        if let hit = adj.retouch.spots.last(where: { let c = place(of: $0); return hypot(c.x - p.x, c.y - p.y) < max(onScreen(Double($0.radius)), 8) }) { newUndoStep(); adj.retouch.spots.removeAll { $0.id == hit.id } }
    }
    /// After the sky, the lens or a mask was changed, healed places are worked out again as soon as the slider rests.
    func settleSoon() {
        settling?.cancel()
        guard let photo, !photo.isSettled(adj), photo.hasRemoved(adj.retouch) else { return }
        settling = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, self.photo === photo else { return }
            let a = adj
            await Task.detached(priority: .userInitiated) { photo.settle(a) }.value
            guard self.photo === photo else { return }
            redraw(); refreshStats(delay: 0)
            if zoom == nil { Task.detached(priority: .utility) { photo.releaseFull(noise: false) } }
            if a != adj { settleSoon() }
        }
    }

    /// Takes in what was just painted. Painting over an earlier place again adds to that one.
    func remove(_ d: Retouch.Removal) {
        guard let photo else { return }
        let size = photo.size, long = max(size.width, size.height)
        func dots(_ r: Retouch.Removal) -> [(CGPoint, CGFloat)] { r.strokes.flatMap { s in stride(from: 0, to: s.points.count - 1, by: 2).map { (CGPoint(x: CGFloat(s.points[$0]) * size.width, y: CGFloat(s.points[$0 + 1]) * size.height), CGFloat(s.radius) * long) } } }
        let new = dots(d)
        // Again means: over the same place. Two pimples side by side stay apart, even if the brush touches both.
        func touches(_ r: Retouch.Removal) -> Bool {
            let old = dots(r)
            func inside(_ a: [(CGPoint, CGFloat)], _ b: [(CGPoint, CGFloat)]) -> Bool { a.lazy.filter { p in b.contains { q in hypot(p.0.x - q.0.x, p.0.y - q.0.y) < q.1 } }.count * 2 >= a.count }
            return inside(new, old) || inside(old, new)
        }
        newUndoStep()
        var r = adj.retouch
        var joined = d
        if let k = r.removals.firstIndex(where: touches) {
            joined = r.removals[k]; joined.strokes += d.strokes
            // It may now reach others as well.
            for o in r.removals where o.id != joined.id && touches(o) { joined.strokes += o.strokes; r.removals.removeAll { $0.id == o.id } }
            r.removals.removeAll { $0.id == joined.id }
        }
        r.removals.append(joined)
        adj.retouch = r
    }
    /// The middle of what was painted, on the canvas, for its mark.
    func place(of r: Retouch.Removal) -> CGPoint {
        guard let photo else { return .zero }
        var box = CGRect.null
        for s in r.strokes { for i in stride(from: 0, to: s.points.count - 1, by: 2) { box = box.union(CGRect(x: CGFloat(s.points[i]), y: CGFloat(s.points[i + 1]), width: 0, height: 0)) } }
        return onCanvas(CGPoint(x: box.midX, y: box.midY), photo)
    }
    func onCanvas(_ p: CGPoint, _ photo: Photo) -> CGPoint {
        let q = Engine.shownPoint(p, photo.size, displayed.geometry), r = imageRect
        return CGPoint(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height)
    }
    /// The slow work for the current edits is done.
    func prepared(_ a: Adjustments, _ photo: Photo, _ faces: Int?) {
        if let faces { facesFound = faces }
        filling = false; cleaning = false
        tidyLater()
        if a.sky != nil || !a.masks.isEmpty { refreshStats(delay: 0); refreshLookThumbs(delay: 0) }
        // Zoomed out, the copy for the screen is enough.
        if zoom == nil { Task.detached(priority: .utility) { photo.releaseFull(noise: false) } }
        let failed = photo.failed(adj.retouch)
        if !failed.isEmpty {
            newUndoStep()
            adj.retouch.removals.removeAll { failed.contains($0.id) }
            say("There is too little around this to fill the gap. Try a smaller area.")
        }
    }

    // MARK: Faces

    /// Clearer eyes or whiter teeth on every face, in all selected photos.
    func setFaces(_ path: WritableKeyPath<Retouch, Double>, _ v: Double) {
        guard let photo, adj.retouch[keyPath: path] != v else { return }
        let first = adj.retouch.eyes == 0 && adj.retouch.teeth == 0 && adj.retouch.circles == 0
        adj.retouch[keyPath: path] = v
        spreadSoon { $0.retouch[keyPath: path] = v }
        guard first, facesFound == nil else { return }
        Task {
            let n = await Task.detached(priority: .userInitiated) { photo.scene()?.faces.count ?? 0 }.value
            if self.photo === photo, n == 0, !spreads { say("No face found in this photo.") }
        }
    }

    /// Takes pimples away from every face, in all selected photos.
    func setPimples(_ on: Bool) {
        guard let photo, adj.retouch.pimples != on else { return }
        let before = adj
        newUndoStep()
        adj.retouch.pimples = on
        spread(from: before) { $0.retouch.pimples = on }
        guard on else { return }
        Task {
            let n = await Task.detached(priority: .userInitiated) { photo.pimples(wait: true).spots.count }.value
            if self.photo === photo, adj.retouch.pimples { flash(n == 0 ? "No pimples found in this photo" : n == 1 ? "1 pimple removed" : "\(n) pimples removed") }
        }
    }

    // MARK: Noise

    /// Measures the noise of this photo and sets both sliders to match.
    func autoNoise() {
        guard let photo, !cleaning else { return }
        cleaning = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { photo.suggestedNoiseReduction() }.value
            cleaning = false
            guard self.photo === photo else { return }
            guard let r else { say("The noise in this photo couldn't be measured. Use the sliders instead."); return }
            newUndoStep()
            var a = adj
            a.noiseLuminance = r.light; a.noiseColor = r.colour
            adj = a
            if r.light == 0, r.colour == 0 { say("This photo has hardly any noise.") }
        }
    }

    // MARK: Straightening

    /// Turns and leans the photo so that walls stand upright and the horizon is level.
    func straighten() {
        guard let photo, !straightening else { return }
        straightening = true
        let g = adj.geometry
        Task {
            let r = await Task.detached(priority: .userInitiated) { Straightener.find(photo, g) }.value
            straightening = false
            guard self.photo === photo else { return }
            guard let r else { say("No clear upright or level lines found in this photo. Use the sliders instead."); return }
            var n = adj.geometry
            n.straighten = r.straighten; n.vertical = r.vertical
            guard n != adj.geometry else { flash("Already straight"); return }
            newUndoStep()
            adj.geometry = n
        }
    }
    func mirror() {
        newUndoStep()
        var g = adj.geometry
        g.flipped.toggle(); g.straighten = -g.straighten; g.horizontal = -g.horizontal
        g.crop.origin.x = 1 - g.crop.maxX
        adj.geometry = g
    }
    func turnUpsideDown() {
        newUndoStep()
        var g = adj.geometry
        // Upside down is a half turn and a mirror image.
        g.quarterTurns = (g.quarterTurns + 2) % 4; g.flipped.toggle(); g.straighten = -g.straighten; g.vertical = -g.vertical
        g.crop.origin.y = 1 - g.crop.maxY
        adj.geometry = g
    }

    // MARK: Gradients

    func shapeDown(_ p: CGPoint) {
        guard let i = maskIndex else { return }
        newUndoStep()
        shapeStart = (p, adj.masks[i].shape)
    }
    func shapeMove(_ p: CGPoint) {
        guard let photo, let i = maskIndex, let (start, old) = shapeStart, hypot(p.x - start.x, p.y - start.y) > 7, let a = onPhoto(start), let b = onPhoto(p) else { return }
        showMaskArea = true
        if adj.masks[i].kind == .linear { adj.masks[i].shape = [a.x, a.y, b.x, b.y] }
        else {
            let long = max(photo.size.width, photo.size.height)
            let dx = max(abs(b.x - a.x) * photo.size.width / long, 0.01), dy = max(abs(b.y - a.y) * photo.size.height / long, 0.01)
            adj.masks[i].shape = [a.x, a.y, dx, dy, 0, old.count > 5 ? old[5] : 0.5]
        }
    }
    func shapeUp() { shapeStart = nil; newUndoStep() }
    func setShape(_ s: [Double]) { if let i = maskIndex { showMaskArea = true; adj.masks[i].shape = s } }

    // MARK: Looks

    /// Once, after the first look: there is a quicker way.
    func tellAboutKeys() {
        guard !UserDefaults.standard.bool(forKey: "knowsLookKeys") else { return }
        UserDefaults.standard.set(true, forKey: "knowsLookKeys")
        say("The arrow keys go through the looks now. Click a photo below, and they go through your photos. Hold \\ to see the original.")
    }

    // MARK: Fujifilm recipes

    /// Opens the editor with the recipe on the clipboard, if there is one.
    func startRecipe() {
        if let s = NSPasteboard.general.string(forType: .string), let r = FujiRecipe.read(s) { edit(r); flash("Recipe read from the clipboard") }
        else if let id = adj.look?.id, let r = FujiRecipe(id: id) { edit(r) } else { edit(FujiRecipe()) }
    }
    func toggleSplit() { splitAt = splitAt == nil ? 0.5 : nil }

    /// The next film in the recipe that is open.
    func stepFilm(_ d: Int) {
        guard let r = recipe, let i = FilmSimulation.allCases.firstIndex(of: r.film), FilmSimulation.allCases.indices.contains(i + d) else { return }
        tryFilm(FilmSimulation.allCases[i + d])
    }
    func tryFilm(_ f: FilmSimulation) {
        guard var r = recipe, r.film != f else { return }
        // A name that only says which film it is follows the film.
        for end in ["", " recipe"] where r.name == r.film.name + end { r.name = f.name + end }
        r.film = f
        tryRecipe(r)
    }

    /// Opens the recipe editor. While it is open, the photo shows every change at once.
    func edit(_ r: FujiRecipe, id: UUID? = nil) {
        beforeRecipe = adj; recipeSource = id
        newUndoStep()
        recipe = r
        if photo != nil { adj = r.apply(to: adj) }
    }
    func tryRecipe(_ r: FujiRecipe) {
        guard recipe != nil else { return }
        recipe = r
        if photo != nil { adj = r.apply(to: beforeRecipe ?? adj) }
    }
    func closeRecipe(saving: Bool) {
        guard let r = recipe else { return }
        if saving {
            library.save(r, id: recipeSource)
            showMine(open: "My Fujifilm recipes")
            say("Saved “\(r.name)” under Mine.")
            if let b = beforeRecipe, photo != nil { spread(from: b) { $0 = r.apply(to: $0) } }
        } else if let b = beforeRecipe, photo != nil { newUndoStep(); adj = b }
        recipe = nil; beforeRecipe = nil; recipeSource = nil
        refreshLookThumbs(delay: 0)
    }

    // MARK: Matching a set

    /// Gives the other selected photos the edits of this one, and then evens out light and skin colour photo by photo.
    func matchSelection() {
        let others = items.filter { selected.contains($0.id) && $0.id != currentID }
        guard let photo, !others.isEmpty, matching == nil else { return }
        let style = adj, note = openStep(from: adj)
        matching = (0, others.count)
        inTurn { [self] in
            guard let r = await Task.detached(priority: .userInitiated, operation: { SetMatcher.Reference(photo, style) }).value else { matching = nil; say("This photo couldn't be measured."); return }
            var changed = 0, done = 0
            let jobs = others.map { ($0.url, $0.key) }
            // Three at a time: most of the time goes into opening the photos.
            for start in stride(from: 0, to: jobs.count, by: 3) where !closing {
                let part = Array(jobs[start..<min(start + 3, jobs.count)])
                let found = await withTaskGroup(of: (Int, String, Adjustments, Adjustments)?.self) { group in
                    for (n, (url, known)) in part.enumerated() {
                        group.addTask(priority: .userInitiated) {
                            guard let key = known ?? Photo.fingerprint(url), let p = try? Photo(url: url, quick: true) else { return nil }
                            let old = Storage.loadEdits(key) ?? Adjustments()
                            var a = old.copyingStyle(from: style)
                            a.masks = a.masks.map { $0.automatic ? p.suggestion(for: $0) : $0 }
                            return (n, key, old, SetMatcher.match(p, a, to: r).0)
                        }
                    }
                    var all: [(Int, String, Adjustments, Adjustments)] = []
                    for await v in group { if let v { all.append(v) } }
                    return all
                }
                for (n, key, old, new) in found {
                    let item = others[start + n]
                    if item.key == nil { item.key = key }
                    guard new != old else { continue }
                    note(item, key, old); put(new, on: item, key); changed += 1
                }
                done += part.count; matching = (done, others.count)
            }
            matching = nil
            tidyLater()
            say(changed == 0 ? "They already match." : "Matched \(changed) photo\(changed == 1 ? "" : "s") to this one. ⌘Z changes \(changed == 1 ? "it" : "them all") back.")
        }
    }

    // MARK: Versions

    enum Copy { case same, mono, blank }
    func addVersion(_ kind: Copy) {
        guard photo != nil, let item = current, item.key != nil else { return }
        var v = versions
        if v.names.count == 1, v.names[0] == "Version 1", adj.mono == nil, kind == .mono { v.names[0] = "Colour" }
        v.edits[v.active] = adj
        var a = kind == .blank ? Adjustments() : adj
        if kind == .mono { a.mono = MonoFilter.none; if a.contrast == 0 { a.contrast = 12 } }
        var name = kind == .mono ? "Black & white" : kind == .blank ? "Without edits" : "Version \(v.names.count + 1)", n = 2
        let base = name
        while v.names.contains(name) { name = "\(base) \(n)"; n += 1 }
        v.names.append(name); v.edits.append(nil); v.active = v.names.count - 1
        use(v, a)
    }
    func showVersion(_ n: Int) {
        guard versions.names.indices.contains(n), n != versions.active else { return }
        var v = versions
        v.edits[v.active] = adj
        let a = v.edits[n] ?? Adjustments()
        v.edits[n] = nil; v.active = n
        use(v, a)
    }
    func removeVersion(_ n: Int) {
        guard versions.names.count > 1, versions.names.indices.contains(n) else { return }
        let q = NSAlert()
        q.messageText = "Delete “\(versions.names[n])”?"
        q.informativeText = "Only this version's edits are deleted. The photo and the other versions stay."
        q.addButton(withTitle: "Delete"); q.addButton(withTitle: "Cancel")
        guard q.runModal() == .alertFirstButtonReturn else { return }
        dropVersion(n)
    }
    func dropVersion(_ n: Int) {
        var v = versions, a = adj
        if n == v.active { let to = n == 0 ? 1 : n - 1; a = v.edits[to] ?? Adjustments(); v.edits[to] = nil; v.active = to }
        v.names.remove(at: n); v.edits.remove(at: n)
        if v.active > n { v.active -= 1 }
        use(v, a)
    }
    func renameVersion(_ n: Int, _ name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, versions.names.indices.contains(n) else { return }
        versions.names[n] = t
        saveVersions()
    }
    private func use(_ v: Versions, _ a: Adjustments) {
        guard let item = current, let key = item.key else { return }
        flush()
        // Both files belong together: first the versions, then the edits of the active one.
        do { try Storage.saveVersions(v, key); try Storage.saveEdits(a, key) } catch { say("The version couldn't be saved: \(error.localizedDescription)"); return }
        versions = v
        item.versions = v.names.count
        selectedMask = nil; selectedText = nil
        forgetHistory()
        setQuietly(a)
        redraw(); refreshLookThumbs(delay: 0.1)
        if let photo {
            Task {
                let cg = await Task.detached(priority: .utility) { Engine.shared.thumbnail(photo, a, longSide: 260, text: true) }.value
                if let cg, versions == v { if a.isUntouched { setThumb(cg, item) } else { store(cg, for: item, key) } }
            }
        }
        refreshAfterVersion()
    }
    private func saveVersions() {
        guard let key = current?.key else { return }
        do { try Storage.saveVersions(versions, key) } catch { say("The version couldn't be saved: \(error.localizedDescription)") }
    }
}
