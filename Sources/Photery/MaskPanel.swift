import SwiftUI
import PhoteryCore

struct MaskPanel: View {
    @Bindable var model: AppModel

    private struct Choice: Identifiable { let id: String, kind: Mask.Kind, symbol: String, help: String; var blur = 0.0 }
    private static let kinds = [
        Choice(id: "Sky", kind: .sky, symbol: "cloud.sun", help: "The sky, around trees, roofs and wires"), Choice(id: "Face", kind: .face, symbol: "face.smiling", help: "Faces, without hair and neck"), Choice(id: "Skin", kind: .skin, symbol: "hand.raised", help: "All visible skin"),
        Choice(id: "People", kind: .person, symbol: "person", help: "Whole people, with hair and clothes"), Choice(id: "Background", kind: .background, symbol: "person.and.background.dotted", help: "Everything except people"), Choice(id: "Blur behind", kind: .background, symbol: "camera.aperture", help: "As if taken with a wide-open lens. Opens Lens blur in the Edit tab", blur: 45),
        Choice(id: "Gradient", kind: .linear, symbol: "square.tophalf.filled", help: "Fades across the photo, for example to darken a sky"), Choice(id: "Circle", kind: .radial, symbol: "circle.dashed", help: "A soft oval, for example to brighten a face or darken what is around it"), Choice(id: "Brush", kind: .brush, symbol: "paintbrush.pointed", help: "An area you paint yourself")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add a mask").font(.system(size: 12.5, weight: .semibold))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(Self.kinds) { k in
                            Button { if k.blur > 0 { model.openLens() } else { model.addMask(k.kind) } } label: {
                                VStack(spacing: 4) {
                                    if model.findingMask == k.kind, k.blur == 0 { ProgressView().controlSize(.small).frame(height: 17) } else { Image(systemName: k.symbol).font(.system(size: 14)).frame(height: 17) }
                                    Text(k.id).font(.system(size: 11)).lineLimit(1)
                                }.frame(maxWidth: .infinity).frame(height: 48).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(model.findingMask != nil).help(k.help).accessibilityLabel("Add \(k.id) mask")
                        }
                    }
                }
                if model.adj.masks.isEmpty {
                    Text("A mask changes only part of the photo. Photery finds the sky and faces by itself, on this Mac. When you copy edits to other photos, it finds their sky and faces too.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 4) { ForEach(model.adj.masks) { row($0) } }
                }
                if let i = model.maskIndex { editor(model.adj.masks[i].id) }
            }.padding(14)
        }
    }

    private func binding(_ id: UUID) -> Binding<Mask> {
        // The mask can disappear (undo, delete) while its controls are still on screen.
        Binding(get: { model.adj.masks.first { $0.id == id } ?? Mask(.brush) }, set: { v in
            guard let k = model.adj.masks.firstIndex(where: { $0.id == id }) else { return }
            var v = v
            if v.sliders != model.adj.masks[k].sliders { v.automatic = false }
            model.adj.masks[k] = v
        })
    }

    private func row(_ m: Mask) -> some View {
        let same = model.adj.masks.filter { $0.kind == m.kind }, n = same.firstIndex { $0.id == m.id }.map { $0 + 1 } ?? 1
        let on = model.selectedMask == m.id
        return HStack(spacing: 2) {
            IconButton(symbol: m.isOn ? "eye" : "eye.slash", help: m.isOn ? "Turn this mask off" : "Turn this mask on") { model.newUndoStep(); binding(m.id).wrappedValue.isOn.toggle() }
            Button { model.selectedMask = on ? nil : m.id } label: {
                Text((m.inverted ? "Not " : "") + m.kind.title + (same.count > 1 ? " \(n)" : "")).font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(m.isOn ? Theme.text : Theme.dim).frame(maxWidth: .infinity, alignment: .leading).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            IconButton(symbol: "trash", help: "Delete this mask") { model.removeMask(m.id) }
        }.background(on ? Color(white: 0.32) : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder private func editor(_ id: UUID) -> some View {
        let m = binding(id)
        let pictures = Array(model.facePictures.enumerated())
        if m.wrappedValue.kind == .face, pictures.count > 1 {
            HStack(spacing: 8) {
                ForEach(pictures, id: \.offset) { n, picture in
                    let chosen = m.wrappedValue.faces?.contains(n) ?? true
                    Button { model.toggleFace(n) } label: {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(Circle())
                            .overlay(Circle().strokeBorder(chosen ? Theme.accent : .clear, lineWidth: 2)).opacity(chosen ? 1 : 0.45)
                    }.buttonStyle(.plain).help(chosen ? "Leave this face out" : "Include this face").accessibilityLabel("Face \(n + 1)").accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
        HStack(spacing: 14) {
            Toggle("Show area (O)", isOn: $model.showMaskArea)
            Toggle("Invert", isOn: Binding(get: { m.wrappedValue.inverted }, set: { model.newUndoStep(); m.wrappedValue.inverted = $0; model.showMaskArea = true }))
        }.toggleStyle(.checkbox).font(.system(size: 12))

        if m.wrappedValue.kind.isGradient {
            VStack(alignment: .leading, spacing: 9) {
                Text(m.wrappedValue.kind == .linear ? "Drag across the photo, from where the effect is full to where it ends. Move the two dots to adjust it." : "Drag on the photo from the middle outwards. Move the dots to change its shape, and the outer one to turn it.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                if m.wrappedValue.kind == .radial, m.wrappedValue.shape.count > 5 {
                    ValueSlider(title: "Soft edge", value: Binding(get: { m.wrappedValue.shape[5] * 100 }, set: { m.wrappedValue.shape[5] = $0 / 100 }), range: 2...100, rest: 50, signed: false)
                }
                Toggle("Correct it with a brush", isOn: $model.paintsShape).toggleStyle(.checkbox).font(.system(size: 12))
            }
        }
        if !m.wrappedValue.kind.isGradient || model.paintsShape { VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Correct the area").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if !m.wrappedValue.strokes.isEmpty { Button("Clear") { model.newUndoStep(); m.wrappedValue.strokes = [] }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.dim) }
            }
            Segments(options: [(false, "Add"), (true, "Erase")], selection: $model.maskErases)
            ValueSlider(title: "Brush size", value: Binding(get: { model.brushSize * 1000 }, set: { model.brushSize = $0 / 1000 }), range: 2...150, rest: 20, signed: false)
            Text("Paint on the photo. Holding Option switches between adding and erasing.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        } }
        Theme.line.frame(height: 1)
        VStack(spacing: 9) {
            HStack {
                Text("Change this area").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button("Auto") { model.suggestMask() }.buttonStyle(SmallButton()).help("Set a sensible starting point for this area. Copied to other photos, each one gets its own.")
                Button("Reset") { model.newUndoStep(); var n = Mask(m.wrappedValue.kind); let o = m.wrappedValue; n.id = o.id; n.isOn = o.isOn; n.inverted = o.inverted; n.faces = o.faces; n.strokes = o.strokes; n.shape = o.shape; m.wrappedValue = n }.buttonStyle(SmallButton())
            }
            ValueSlider(title: "Exposure", value: m.exposure, range: -4...4, decimals: 2)
            ValueSlider(title: "Contrast", value: m.contrast)
            ValueSlider(title: "Highlights", value: m.highlights)
            ValueSlider(title: "Shadows", value: m.shadows)
            ValueSlider(title: "Temperature", value: m.temperature, track: [Color(red: 0.25, green: 0.45, blue: 0.85), Color(white: 0.6), Color(red: 0.95, green: 0.72, blue: 0.2)])
            ValueSlider(title: "Tint", value: m.tint, track: [Color(red: 0.3, green: 0.7, blue: 0.35), Color(white: 0.6), Color(red: 0.8, green: 0.3, blue: 0.7)])
            ValueSlider(title: "Saturation", value: m.saturation)
            ValueSlider(title: "Clarity", value: m.clarity)
            ValueSlider(title: "Dehaze", value: m.dehaze)
            ValueSlider(title: "Blur", value: m.blur, range: 0...100).help("Out of focus, as if taken with a wide lens")
            ValueSlider(title: "Mask strength", value: m.amount, range: 0...100, rest: 100, signed: false)
        }
    }
}
