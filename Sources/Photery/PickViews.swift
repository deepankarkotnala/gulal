import SwiftUI
import MetalKit
import PhoteryCore

extension Theme {
    static let warn = Color(red: 0.98, green: 0.74, blue: 0.30)
    static let good = Color(red: 0.45, green: 0.83, blue: 0.52)
}

/// Pick the best shots, or edit them.
struct WorkspaceSwitch: View {
    @Bindable var model: AppModel
    var body: some View {
        Segments(options: [(true, "Pick"), (false, "Edit")], selection: $model.picking).frame(width: 150)
            .help("Pick: choose the best shots, with the photo large (P). Edit: colours, masks, retouching, crop and text (E)")
    }
}

/// Five stars to click. Clicking the last lit one again takes the rating away.
struct StarsView: View {
    let mark: Int
    var size: CGFloat = 14
    let set: (Int) -> Void
    @State private var over = 0
    var body: some View {
        HStack(spacing: 0) {
            ForEach(1..<6, id: \.self) { n in
                let on = n <= (over > 0 ? over : max(mark, 0))
                Image(systemName: on ? "star.fill" : "star").font(.system(size: size)).foregroundStyle(on ? Theme.text : Theme.dim)
                    .frame(width: size + 7, height: size + 12).contentShape(Rectangle())
                    .onHover { over = $0 ? n : (over == n ? 0 : over) }
                    .onTapGesture { set(mark == n ? 0 : n); over = 0 }
            }
        }
        .help("Rate with the keys 1 to 5; 0 takes the rating away")
        .accessibilityElement().accessibilityLabel("Rating").accessibilityValue(mark > 0 ? "\(mark) stars" : mark < 0 ? "Rejected" : "None")
        .accessibilityAdjustableAction { set(min(max(max(mark, 0) + ($0 == .increment ? 1 : -1), 0), 5)) }
    }
}

/// What the check found, in a few words.
struct Findings: View {
    let item: PhotoItem
    var body: some View {
        HStack(spacing: 6) {
            if let c = item.check {
                if c.blinking > 0 { tag("eye.slash", c.faces.count > 1 ? "Eyes closed: \(c.blinking) of \(c.faces.count)" : "Eyes closed", Theme.warn) }
                if c.isSoft { tag("camera.metering.none", c.faces.isEmpty ? "Not in focus" : "Face not in focus", Theme.warn) }
            }
        }
    }
    private func tag(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)); Text(text) }
            .font(.system(size: 11.5)).foregroundStyle(color).fixedSize()
    }
}

/// A button that also shows the key that does the same.
struct KeyButton: View {
    let title: String, key: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                Text(key).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(prominent ? .white.opacity(0.8) : Theme.dim)
                    .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 16).background(.black.opacity(prominent ? 0.18 : 0.25), in: RoundedRectangle(cornerRadius: 3.5))
            }
        }.buttonStyle(SmallButton(prominent: prominent)).fixedSize()
    }
}

/// The row above the filmstrip. Says what is shown and selected, and holds everything for rating.
struct PhotoBar: View {
    @Bindable var model: AppModel
    @State private var showKeys = false
    var body: some View {
        let n = model.selected.count
        HStack(spacing: 10) {
            Button { model.filterMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } label: {
                HStack(spacing: 5) { Image(systemName: "line.3.horizontal.decrease"); Text(model.filter == .all ? "Show" : model.filter.title) }.foregroundStyle(model.filter == .all ? Theme.text : Theme.accent)
            }.buttonStyle(SmallButton()).fixedSize().help("Choose which photos the filmstrip shows")
            status
            Spacer(minLength: 8)
            if model.duel == nil {
                if model.picking { if let c = model.current { pickTools(c) } }
                else if model.spreads { Text("Looks and presets you click go on all \(n).").foregroundStyle(Theme.dim).lineLimit(1) }
                else if n > 1 { Text("The photo you see isn't selected, so edits go on it alone.").foregroundStyle(Theme.dim).lineLimit(1) }
                else if let c = model.current { StarsView(mark: c.mark, size: 12) { model.mark($0) } }
            }
            Spacer(minLength: 8)
            actions(n)
        }
        .font(.system(size: 11.5)).padding(.horizontal, 12).frame(height: model.picking ? 42 : 30)
        .background(model.choice.isMarked && !model.picking ? Color(white: 0.21) : .clear)
    }

    @ViewBuilder private var status: some View {
        let total = model.items.count, n = model.selected.count
        if model.choice.isMarked {
            Text("\(n.formatted()) selected").fontWeight(.semibold).monospacedDigit().fixedSize()
            Button { model.trashSelected() } label: { HStack(spacing: 5) { Image(systemName: "trash").font(.system(size: 11)); Text("Delete…") } }.buttonStyle(SmallButton()).fixedSize().help("Moves the selected photos to the Trash. You are asked first, and ⌘Z puts them back (\(model.picking ? "⌘⌫" : "⌫"))")
            Button("Deselect") { model.deselect() }.buttonStyle(.plain).foregroundStyle(Theme.text).underline().fixedSize().help("Esc")
        } else if model.filter != .all {
            Text("\(model.shown.count) of \(total)").foregroundStyle(Theme.dim).fixedSize()
            Button("Show All") { model.setFilter(.all) }.buttonStyle(.plain).foregroundStyle(Theme.text).underline().fixedSize()
            if model.filter == .rejected, !model.shown.isEmpty { Button { model.askToTrash(model.shown) } label: { HStack(spacing: 5) { Image(systemName: "trash").font(.system(size: 11)); Text("Delete All…") } }.buttonStyle(SmallButton()).fixedSize().help("Moves the rejected photos to the Trash. You are asked first, and ⌘Z puts them back") }
        } else { Text("\(total) photos").foregroundStyle(Theme.dim).fixedSize() }
        if model.isChecking { CheckProgress(model: model) } else if model.picking, model.canCheck {
            Button("Check Photos") { model.checkPhotos() }.buttonStyle(SmallButton()).fixedSize().help("Finds closed eyes, missed focus and similar shots. Works in the background")
        }
    }

    private func pickTools(_ c: PhotoItem) -> some View {
        HStack(spacing: 10) {
            Button { model.reject() } label: {
                HStack(spacing: 5) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)); Text(c.isRejected ? "Rejected" : "Reject") }.foregroundStyle(c.isRejected ? .white : Theme.text)
            }.buttonStyle(SmallButton(prominent: c.isRejected)).fixedSize().help("Reject this photo (X). The file isn't touched")
            StarsView(mark: c.mark) { model.mark($0) }
            if c.seriesID != nil {
                HStack(spacing: 5) {
                    if c.isBest { Text("Best").foregroundStyle(Theme.good).fontWeight(.semibold) }
                    Text(c.isBest ? "of \(c.seriesCount) similar" : "\(c.seriesPlace + 1) of \(c.seriesCount) similar").foregroundStyle(Theme.dim)
                }.fixedSize().help("Shots of the same moment. ↑ and ↓ go to the previous and next series")
            }
            Findings(item: c)
        }
    }

    @ViewBuilder private func actions(_ n: Int) -> some View {
        if model.duel != nil { EmptyView() }
        else if model.picking {
            let c = model.current, others = c.map { i in model.series(of: i).filter { $0 !== i && $0.mark == 0 }.count } ?? 0
            KeyButton(title: n > 1 ? "Compare \(n)" : "Compare", key: "C") { model.startDuel() }.help("Two shots side by side. Keep the better one until one is left")
            if model.facesFrom.count > 1, n > 1 || (c?.check?.faces.count ?? 0) > 1 { KeyButton(title: "Best Faces", key: "G") { model.startBestFaces() }.help("Takes everybody from the shot in which they look best, and puts them into one photo") }
            if others > 0 { KeyButton(title: "Keep This, Reject \(others)", key: "K") { model.keepOnlyThis() }.help("Rejects the other similar shots that have no stars, and goes on to the next series") }
            IconButton(symbol: "keyboard", help: "Keys for picking", active: showKeys) { showKeys.toggle() }.popover(isPresented: $showKeys, arrowEdge: .top) { PickKeys(model: model) }
        } else if n > 1 {
            action("Finish…") { model.showFinish = true }.disabled(model.finishing != nil).help("Light, noise, straightening and faces for all selected photos, each measured by itself")
            if n <= GroupShot.most { action("Best Faces…") { model.startBestFaces() }.help("For several shots of the same group: takes everybody from the one in which they look best (G)") }
            action("Match Light & Skin to This") { model.matchSelection() }.disabled(model.matching != nil).help("Gives the selected photos this photo's edits, then evens out brightness and skin colour photo by photo")
            action("Copy Edits to All \(n)") { model.syncSelection() }.help("Gives the selected photos exactly this photo's edits")
        } else {
            action("Select All") { model.selectAll() }.help("Select every photo shown (⌘A), then click a look to put it on all of them. Rejected photos are left out")
        }
    }
    private func action(_ t: String, _ f: @escaping () -> Void) -> some View { Button(t, action: f).buttonStyle(.plain).foregroundStyle(Theme.text).padding(.horizontal, 8).frame(height: 21).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5)).fixedSize() }
}

/// On its own, so that only this is drawn again for every photo that is done.
struct CheckProgress: View {
    let model: AppModel
    var body: some View {
        ProgressView(value: Double(model.checkDone), total: Double(max(model.checkTotal, 1))).frame(width: 70)
        Text("Checking \(model.checkDone) of \(model.checkTotal)").monospacedDigit().foregroundStyle(Theme.dim).fixedSize()
        Button("Stop") { model.stopChecking() }.buttonStyle(.plain).foregroundStyle(Theme.text).underline().help("Photery looks for closed eyes, missed focus and similar shots. You can go on working meanwhile")
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private var run: () -> Void = {}
    convenience init(_ title: String, on: Bool = false, _ f: @escaping () -> Void) {
        self.init(title: title, action: #selector(go), keyEquivalent: "")
        run = f; target = self; state = on ? .on : .off
    }
    @objc private func go() { run() }
}

/// All keys for picking in one place.
struct PickKeys: View {
    @Bindable var model: AppModel
    private let keys = [("← →", "Previous, next photo"), ("↑ ↓", "Previous, next series"), ("1 – 5", "Stars; 0 takes them away"), ("X", "Reject; again to take back"), ("K", "Keep this, reject the similar ones"),
                        ("C", "Compare two at a time"), ("G", "Best faces of a group"), ("Z", "Zoom to the face and back"), ("⌘Z", "Take back a rating"), ("⌘⌫", "Move to the Trash"), ("E", "Edit this photo")]
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(keys, id: \.0) { k in HStack(spacing: 12) { Text(k.0).fontWeight(.semibold).frame(width: 44, alignment: .leading); Text(k.1).foregroundStyle(Theme.dim) } }
            Theme.line.frame(height: 1).padding(.vertical, 3)
            Toggle("Go to the next photo after rating", isOn: $model.movesOn).toggleStyle(.checkbox)
        }
        .font(.system(size: 12)).padding(14).frame(width: 280, alignment: .leading).background(Theme.panel).foregroundStyle(Theme.text).preferredColorScheme(.dark)
    }
}

// MARK: - Filmstrip

struct Filmstrip: View {
    let model: AppModel
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(model.shown) { item in
                        // A button, because a click on one also counts while Photery isn't the front window.
                        Button { model.takeKeys(); model.arrows = .photos; model.click(item, modifiers: Self.keys) } label: { FilmCell(item: item, current: item.id == model.currentID, selected: model.choice.marks(item.id), lit: model.arrows != .looks) }
                            .buttonStyle(StillButton()).focusEffectDisabled()
                            .overlay(alignment: .topLeading) { TickBox(on: model.choice.marks(item.id), name: item.url.lastPathComponent) { model.takeKeys(); model.arrows = .photos; model.tick(item, range: Self.keys.contains(.shift)) } }
                            .onAppear { model.cellAppeared(item) }
                            .onChange(of: ObjectIdentifier(item)) { model.cellAppeared(item) }
                            .onDisappear { model.cellDisappeared(item) }
                            .contextMenu {
                                Menu("Rating") {
                                    ForEach((1..<6).reversed(), id: \.self) { n in Button(String(repeating: "★", count: n)) { model.mark(n, targets(item)) } }
                                    Button("None") { model.mark(0, targets(item)) }
                                }
                                Button(item.isRejected ? "Take Back" : "Reject") { model.mark(item.isRejected ? 0 : -1, targets(item)) }
                                Divider()
                                if item.id == model.currentID { Button("New Black-and-White Version") { model.addVersion(.mono) } }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                Button("Remove from Filmstrip") { if !model.selected.contains(item.id) { model.selected = [item.id] }; model.removeSelected() }
                                Button("Move to Trash…") { model.askToTrash(targets(item)) }
                            }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 8)
            }
            .frame(height: 84)
            .onChange(of: model.currentID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: model.filter) { if let id = model.currentID { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: model.stretched) { _, id in if let id { proxy.scrollTo(id) } }
            .overlay { if model.shown.isEmpty { Text("No photo matches “\(model.filter.title)”.").font(.system(size: 12)).foregroundStyle(Theme.dim) } }
        }
        // From here on, the arrow keys go through the photos.
        .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { model.takeKeys(); model.arrows = .photos })
    }
    /// The keys that were held during the click itself.
    private static var keys: NSEvent.ModifierFlags { if let e = NSApp.currentEvent, [.leftMouseUp, .leftMouseDown].contains(e.type) { e.modifierFlags } else { NSEvent.modifierFlags } }
    private func targets(_ i: PhotoItem) -> [PhotoItem] { model.selected.contains(i.id) && model.selected.count > 1 ? model.items.filter { model.selected.contains($0.id) } : [i] }
}

struct FilmCell: View {
    let item: PhotoItem
    let current: Bool, selected: Bool
    /// The arrow keys go through the photos, not through the looks.
    var lit = true
    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                if let t = item.thumb { Image(nsImage: t).resizable().frame(width: shape(t).width, height: shape(t).height).offset(shape(t).move).frame(width: 84, height: 66).clipped() } else { Color(white: 0.22).frame(width: 84, height: 66) }
                if item.isRejected { Color.black.opacity(0.6); Image(systemName: "xmark").font(.system(size: 20, weight: .bold)).foregroundStyle(.white.opacity(0.85)) }
                marks
            }
            .frame(width: 84, height: 66).clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(current && lit ? Theme.accent : .white, lineWidth: current ? 2.5 : (selected ? 2 : 0)))
            .opacity(current || selected ? 1 : 0.8)
            // Similar shots share a line; it goes on under the gap to the next one.
            ZStack(alignment: .leading) {
                if item.seriesID != nil { Rectangle().fill(item.isBest ? Theme.good : Color(white: 0.42)).frame(width: item.seriesPlace + 1 < item.seriesCount ? 90 : 84, height: item.isBest ? 3 : 2) }
            }.frame(width: 84, height: 3, alignment: .leading)
        }
        .contentShape(Rectangle()).help(help)
        .accessibilityElement(children: .ignore).accessibilityLabel(help).accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
    }
    /// Fills the cell, and moves the picture so that faces aren't cut off.
    private func shape(_ t: NSImage) -> (width: CGFloat, height: CGFloat, move: CGSize) {
        let w = max(t.size.width, 1), h = max(t.size.height, 1), k = max(84 / w, 66 / h), size = CGSize(width: w * k, height: h * k)
        // In a cropped or turned photo the face is somewhere else.
        guard let c = item.check, !c.faces.isEmpty, abs(Float(w / h) / max(c.shape, 0.01) - 1) < 0.02 else { return (size.width, size.height, .zero) }
        let f = c.faces
        let all = f.dropFirst().reduce(f[0].box) { $0.union($1.box) }
        func move(_ centre: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat { min(max((0.5 - centre) * size, (room - size) / 2), (size - room) / 2) }
        return (size.width, size.height, CGSize(width: move(all.midX, size.width, 84), height: move(all.midY, size.height, 66)))
    }
    private var marks: some View {
        VStack {
            HStack(spacing: 3) {
                Spacer()
                if item.versions > 1 { sign("square.on.square", Color(white: 0.92)) }
                if (item.check?.blinking ?? 0) > 0 { sign("eye.slash") }
                if item.check?.isSoft ?? false { sign("camera.metering.none") }
            }
            Spacer()
            HStack(alignment: .bottom) {
                if item.mark > 0 { Text(String(repeating: "★", count: item.mark)).font(.system(size: 9)).foregroundStyle(.white).padding(.horizontal, 3).frame(height: 12).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3)) }
                Spacer()
                if item.isEdited { Circle().fill(.white).frame(width: 6, height: 6).shadow(color: .black, radius: 2) }
            }
        }.padding(5)
    }
    private func sign(_ s: String, _ c: Color = Theme.warn) -> some View { Image(systemName: s).font(.system(size: 9, weight: .bold)).foregroundStyle(.black).frame(width: 16, height: 14).background(c, in: RoundedRectangle(cornerRadius: 3)) }
    private var help: String {
        var t = [item.url.lastPathComponent]
        if item.isRejected { t.append("Rejected") } else if item.mark > 0 { t.append("\(item.mark) stars") }
        if item.isBest { t.append("Best of \(item.seriesCount) similar shots") }
        if (item.check?.blinking ?? 0) > 0 { t.append("Eyes closed") }
        if item.check?.isSoft ?? false { t.append("Not in focus") }
        if item.isEdited { t.append("Edited") }
        if item.versions > 1 { t.append("\(item.versions) versions") }
        return t.joined(separator: ", ")
    }
}

/// Doesn't change while it is pressed.
struct StillButton: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label } }

/// The checkbox in the corner of a picture.
struct TickBox: View {
    let on: Bool, name: String, action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 4).fill(on ? Theme.accent : .black.opacity(over ? 0.6 : 0.35))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(on || over ? 1 : 0.75), lineWidth: 1.2) }
                .overlay { if on || over { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .black)).foregroundStyle(.white.opacity(on ? 1 : 0.55)) } }
                .frame(width: 16, height: 16).shadow(color: .black.opacity(0.45), radius: 1.5)
                .padding(.leading, 4).padding(.top, 4).padding(.trailing, 8).padding(.bottom, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled().onHover { over = $0 }
        .help("Select. With ⇧, everything from the last one on").accessibilityLabel("Select \(name)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Two photos side by side

struct DuelView: View {
    let model: AppModel
    let duel: Duel
    var body: some View {
        if let w = duel.winner { result(w) } else {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Text("Which one is better?").font(.system(size: 13, weight: .semibold))
                    Text("\(duel.round) of \(duel.all.count - 1)").monospacedDigit().foregroundStyle(Theme.dim)
                    Spacer()
                    KeyButton(title: "Both Are Good", key: "Space") { model.chooseBoth() }.help("Puts the right one aside and keeps it")
                    KeyButton(title: model.duelZoomed ? "Whole Photo" : "Zoom to Faces", key: "Z") { model.duelZoomed.toggle(); model.duelOffset = .zero }
                    KeyButton(title: "Stop", key: "esc") { model.endDuel(rejecting: false) }
                }.font(.system(size: 12)).padding(.horizontal, 14).frame(height: 42)
                HStack(spacing: 2) { side(duel.left, true); side(duel.right, false) }
            }
        }
    }
    @ViewBuilder private func side(_ url: URL, _ left: Bool) -> some View {
        if let i = model.item(url) {
            VStack(spacing: 0) {
                DuelPane(model: model, url: url, zoomed: model.duelZoomed, offset: model.duelOffset).clipped()
                HStack(spacing: 10) {
                    if !left { keep(left) }
                    if left { Spacer(minLength: 0) }
                    Text(url.lastPathComponent).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                    if i.isBest { Text("Best").foregroundStyle(Theme.good).fontWeight(.semibold).help("Photery's suggestion: open eyes, focus and expression") }
                    if i.mark > 0 { Text(String(repeating: "★", count: i.mark)) }
                    Findings(item: i)
                    if left { keep(left) } else { Spacer(minLength: 0) }
                }.font(.system(size: 11.5)).padding(.horizontal, 12).frame(height: 44)
            }
        }
    }
    private func keep(_ left: Bool) -> some View { KeyButton(title: "Keep This One", key: left ? "←" : "→", prominent: true) { model.choose(left: left) } }

    private func result(_ w: URL) -> some View {
        let lost = duel.all.filter { u in u != w && !duel.kept.contains(u) && model.item(u)?.mark == 0 }.count
        return VStack(spacing: 0) {
            DuelPane(model: model, url: w, zoomed: false, offset: .zero).clipped()
            HStack(spacing: 12) {
                Text(duel.kept.isEmpty ? "You chose \(w.deletingPathExtension().lastPathComponent) out of \(duel.all.count)." : "You kept \(duel.kept.count + 1) out of \(duel.all.count).").font(.system(size: 13, weight: .semibold))
                if lost > 0 { KeyButton(title: lost == 1 ? "Reject the Other" : "Reject the Other \(lost)", key: "↩", prominent: true) { model.endDuel(rejecting: true) }.help("They stay in the folder and can be taken back with ⌘Z") }
                KeyButton(title: lost > 0 ? "Leave Them" : "Done", key: "esc") { model.endDuel(rejecting: false) }
            }.frame(height: 52)
        }
    }
}

/// One of the two photos, with its edits, drawn by the same engine as the main view.
struct DuelPane: NSViewRepresentable {
    let model: AppModel
    let url: URL, zoomed: Bool, offset: CGSize
    func makeNSView(context: Context) -> DuelCanvas { DuelCanvas(model: model) }
    func updateNSView(_ v: DuelCanvas, context: Context) { v.show(url); v.needsDisplay = true }
}

final class DuelCanvas: MTKView {
    private let model: AppModel
    private var url: URL?, photo: Photo?, adj = Adjustments(), item: PhotoItem?
    private var drag: (CGPoint, CGSize)?, moved = false, preparing = false, loadingFull = false

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero, device: Engine.shared.gpu.device)
        framebufferOnly = false; isPaused = true; enableSetNeedsDisplay = true
        colorPixelFormat = .rgba16Float; colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        setAccessibilityLabel("Photo to compare")
    }
    required init(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        let b = window?.backingScaleFactor ?? 2
        model.loader.room = CGSize(width: (s.width - 24) * b, height: (s.height - 16) * b)
        needsDisplay = true
    }

    func show(_ u: URL) {
        guard u != url else { return }
        url = u
        photo?.releaseFull()
        item = model.item(u)
        adj = item?.id == model.currentID ? model.adj : item?.key.flatMap(Storage.loadEdits) ?? Adjustments()
        Task {
            let p = try? await model.loader.photo(u, then: model.duel.map { $0.waiting.prefix(2) + [$0.left, $0.right] } ?? [])
            guard url == u else { return }
            photo = p
            needsDisplay = true
        }
    }

    /// The photo's frame in points. Zoomed in, the face is in the middle; both panes are moved together.
    private func frame(_ p: Photo) -> CGRect {
        let s = Engine.croppedSize(p.size, adj.geometry), b = window?.backingScaleFactor ?? 2
        guard model.duelZoomed else {
            let k = min((bounds.width - 24) / s.width, (bounds.height - 16) / s.height)
            return CGRect(x: (bounds.width - s.width * k) / 2, y: (bounds.height - s.height * k) / 2, width: s.width * k, height: s.height * k)
        }
        let w = s.width / b, h = s.height / b, f = model.focus(of: item, p.size, adj.geometry), u = unit(p)
        func place(_ size: CGFloat, _ room: CGFloat, _ centre: CGFloat) -> CGFloat { size <= room ? (room - size) / 2 : min(max(room / 2 - centre * size, room - size), 0) }
        return CGRect(x: place(w, bounds.width, f.x + model.duelOffset.width * u / w), y: place(h, bounds.height, f.y + model.duelOffset.height * u / h), width: w, height: h)
    }
    /// Points per face width, or a tenth of the photo when nobody is in it.
    private func unit(_ p: Photo) -> CGFloat { CGFloat(item?.check?.faces.map(\.box.width).max() ?? 0.1) * p.size.width / (window?.backingScaleFactor ?? 2) }

    override func draw(_ dirty: NSRect) {
        guard bounds.width > 1 else { return }
        guard let drawable = currentDrawable else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.needsDisplay = true }; return }
        guard let photo else { return }
        let b = window?.backingScaleFactor ?? 2, r = frame(photo)
        var rect = CGRect(x: (r.minX * b).rounded(), y: (r.minY * b).rounded(), width: (r.width * b).rounded(), height: (r.height * b).rounded())
        let copy = photo.copy(for: r.width * b / Engine.croppedSize(photo.size, adj.geometry).width, exact: !model.duelZoomed)
        if copy == nil { loadFull(photo) }
        let base = copy ?? photo.screen, level = Engine.croppedSize(base.size, adj.geometry)
        if abs(level.width - rect.width) < 2 && abs(level.height - rect.height) < 2 { rect.size = level }
        do {
            let pass = try Engine.shared.present(photo, adj, base: base, rect: rect, on: drawable.texture, space: model.export.space, clipping: false, grey: 0.115)
            if !photo.isPrepared(adj) { prepare(photo) }
            pass.buffer.present(drawable)
            pass.buffer.commit()
        } catch { model.say(error.localizedDescription) }
    }
    private func loadFull(_ p: Photo) {
        guard !loadingFull else { return }
        loadingFull = true
        Task { let r = await Task.detached(priority: .userInitiated) { Result { _ = try p.full() } }.value; loadingFull = false; if case .success = r { needsDisplay = true } }
    }
    private func prepare(_ p: Photo) {
        guard !preparing else { return }
        preparing = true
        let a = adj
        Task { await Task.detached(priority: .userInitiated) { p.prepare(a) }.value; preparing = false; needsDisplay = true }
    }

    // A click looks closer at that spot in both photos, another click goes back; dragging moves both.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { drag = (convert(e.locationInWindow, from: nil), model.duelOffset); moved = false }
    override func mouseDragged(with e: NSEvent) {
        guard let (start, from) = drag, model.duelZoomed, let photo else { return }
        let p = convert(e.locationInWindow, from: nil), u = unit(photo)
        if hypot(p.x - start.x, p.y - start.y) > 3 { moved = true }
        if moved { model.duelOffset = CGSize(width: from.width - (p.x - start.x) / u, height: from.height - (p.y - start.y) / u) }
    }
    override func mouseUp(with e: NSEvent) {
        defer { drag = nil }
        guard !moved, let photo, model.duel?.winner == nil else { return }
        if model.duelZoomed { model.duelZoomed = false; model.duelOffset = .zero; return }
        let p = convert(e.locationInWindow, from: nil), r = frame(photo), f = model.focus(of: item, photo.size, adj.geometry), s = Engine.croppedSize(photo.size, adj.geometry), b = window?.backingScaleFactor ?? 2, u = unit(photo)
        model.duelOffset = CGSize(width: ((p.x - r.minX) / r.width - f.x) * s.width / b / u, height: ((p.y - r.minY) / r.height - f.y) * s.height / b / u)
        model.duelZoomed = true
    }
    override func scrollWheel(with e: NSEvent) {
        guard model.duelZoomed, let photo else { return }
        let u = unit(photo), k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        model.duelOffset = CGSize(width: model.duelOffset.width - e.scrollingDeltaX * k / u, height: model.duelOffset.height - e.scrollingDeltaY * k / u)
    }
    override func magnify(with e: NSEvent) {
        if e.magnification > 0.02, !model.duelZoomed { model.duelZoomed = true } else if e.magnification < -0.02, model.duelZoomed { model.duelZoomed = false; model.duelOffset = .zero }
    }
}
