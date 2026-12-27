import SwiftUI
import PhoteryCore

extension AppModel {
    /// Shows this photo, and the other selected ones, as if taken through a wider aperture. Nil: as they were taken.
    func setAperture(_ n: Double?) {
        guard let photo, adj.lens?.aperture != n || selected.count > 1 else { return }
        let before = adj
        newUndoStep()
        if let n { if adj.lens == nil { adj.lens = Lens(aperture: n) } else { adj.lens?.aperture = n } } else { adj.lens = nil; pickingFocus = false }
        let new = adj.lens
        // Every photo has its own place in focus.
        spread(from: before) { a in guard var l = new else { a.lens = nil; return }; l.focus = a.lens?.focus; a.lens = l }
        findDistances(photo)
    }
    /// Makes sharp what was clicked, a place on the shown picture.
    func pickFocus(at p: CGPoint) {
        pickingFocus = false
        guard let photo, adj.lens != nil else { return }
        newUndoStep()
        adj.lens?.focus = Engine.photoPoint(p, photo.size, displayed.geometry)
        findDistances(photo)
    }
    func focusOnMain() { guard let photo else { return }; newUndoStep(); adj.lens?.focus = nil; findDistances(photo) }

    /// The first time this takes about a second, and shows that it does.
    private func findDistances(_ photo: Photo) {
        guard let l = adj.lens else { return }
        findingDepth = true
        Task {
            let place = await Task.detached(priority: .userInitiated) { photo.sharpPlace(l) }.value
            findingDepth = false
            guard self.photo === photo, adj.lens?.focus == l.focus else { return }
            guard let place else { say("Photery couldn't work out the distances in this photo."); return }
            focusMark = place
            markTask?.cancel()
            markTask = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { focusMark = nil } }
        }
    }
    /// From the masks, where the background blur used to be.
    func openLens() {
        UserDefaults.standard.set(true, forKey: "section.Lens blur")
        use(.edit)
        if adj.lens == nil { setAperture(1.4) }
        scrollTo = "Lens blur"
    }
}

struct LensPanel: View {
    @Bindable var model: AppModel
    private var own: Double? { model.photo?.aperture }
    private func name(_ n: Double) -> String { "ƒ/" + String(format: "%g", (n * 100).rounded() / 100) }
    private func value(_ p: WritableKeyPath<Lens, Double>) -> Binding<Double> { Binding(get: { model.adj.lens?[keyPath: p] ?? 0 }, set: { model.adj.lens?[keyPath: p] = $0 }) }

    var body: some View {
        PanelSection("Lens blur", open: false, changed: model.adj.lens != nil, reset: { model.setAperture(nil) }) {
            let stops = Lens.stops.filter { n in n < (own.map { model.photo?.hasSmallSensor == true ? 100 : $0 * 0.93 } ?? 100) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                stop(nil, "As taken")
                ForEach(stops.reversed(), id: \.self) { stop($0, name($0)) }
            }
            if model.adj.lens == nil {
                Text(stops.isEmpty ? "This photo was already taken wide open." : "As if taken with a wide-open lens: the person stays sharp, and everything else gets softer the further away it is.")
                    .font(.system(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    Text("Sharp").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    Spacer()
                    if model.findingDepth { ProgressView().controlSize(.small) }
                    if model.adj.lens?.focus != nil { Button("Main person") { model.focusOnMain() }.buttonStyle(SmallButton()) }
                    Button { model.pickingFocus.toggle() } label: { Label(model.pickingFocus ? "Click what should be sharp" : "Choose", systemImage: "viewfinder") }
                        .buttonStyle(SmallButton(prominent: model.pickingFocus)).help("Then click a person or a thing in the photo")
                }.padding(.top, 4)
                ValueSlider(title: "Amount", value: value(\.strength), range: 25...300, rest: 100, signed: false).help("100 is what a real lens would do")
                ValueSlider(title: "Lights", value: value(\.lights), range: 0...100, rest: 50, signed: false).help("How brightly lamps shine when they become discs")
                Toggle("Keep people sharp", isOn: Binding(get: { model.adj.lens?.people ?? true }, set: { model.newUndoStep(); model.adj.lens?.people = $0 })).toggleStyle(.checkbox).font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading).help("Switched off, hands and ears in front of the face or behind it get soft too, as with a real lens")
            }
        }.id("Lens blur")
    }
    private func stop(_ n: Double?, _ title: String) -> some View {
        let on = model.adj.lens?.aperture == n
        return Button { model.setAperture(n) } label: {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                if n == nil, let own { Text(name(own)).font(.system(size: 10)).foregroundStyle(on ? .white.opacity(0.8) : Theme.dim) }
            }
            .frame(maxWidth: .infinity).frame(height: 36).foregroundStyle(on ? .white : Theme.text)
            .background(on ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(n == nil ? "The photo without added blur" : "As if taken at \(title)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Shows for a moment where the focus is.
struct FocusMark: View {
    let model: AppModel
    var body: some View {
        if let p = model.focusMark, let photo = model.photo {
            let q = model.onCanvas(p, photo)
            Image(systemName: "viewfinder").font(.system(size: 46, weight: .ultraLight)).foregroundStyle(.yellow).shadow(color: .black.opacity(0.6), radius: 1.5)
                .position(q).allowsHitTesting(false).transition(.opacity).accessibilityHidden(true)
        }
    }
}
