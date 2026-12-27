import SwiftUI
import PhoteryCore

struct RetouchPanel: View {
    @Bindable var model: AppModel
    private var r: Retouch { model.adj.retouch }

    private func skin(_ p: WritableKeyPath<Retouch, Double>) -> Binding<Double> { Binding(get: { r[keyPath: p] }, set: { model.setSkin(p, $0) }) }
    private func face(_ p: WritableKeyPath<Retouch, Double>) -> Binding<Double> { Binding(get: { r[keyPath: p] }, set: { model.setFaces(p, $0) }) }
    private var facesNote: String {
        let others = model.selected.count - 1, also = others > 0 ? " Also changes the \(others == 1 ? "other selected photo" : "\(others) other selected photos")." : ""
        if r.faces, let n = model.facesFound { return (n == 0 ? "No face found in this photo." : n == 1 ? "1 face found." : "\(n) faces found.") + also }
        return "Finds each face by itself. Eyes, brows, lips, hair, beards and jewellery stay as they are." + also
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Smooth every face").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if model.findingFaces { ProgressView().controlSize(.small) }
                    Toggle("Smooth every face", isOn: Binding(get: { r.faces }, set: { model.smoothFaces($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
                }
                Text(facesNote).font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Group {
                    ValueSlider(title: "Smoothing", value: skin(\.smoothing), range: 0...100, rest: 60, signed: false)
                    ValueSlider(title: "Keep texture", value: skin(\.texture), range: 0...100, rest: 80, signed: false)
                    ValueSlider(title: "Even out redness", value: skin(\.evenness), range: 0...100, rest: 50, signed: false)
                }.disabled(!r.hasSkin).opacity(r.hasSkin ? 1 : 0.45)
                Text("These change the faces and everything you've painted.").font(.system(size: 11)).foregroundStyle(Theme.dim)
                ValueSlider(title: "Brighten eyes", value: face(\.eyes), range: 0...100).help("Clearer eyes on every face. 30 to 50 looks natural")
                ValueSlider(title: "Whiten teeth", value: face(\.teeth), range: 0...100).help("Less yellow and a little brighter, on every smile")
                ValueSlider(title: "Lighten dark circles", value: face(\.circles), range: 0...100).help("The skin under the eyes takes on the colour of the cheek. 40 to 70 looks natural")
                Toggle("Remove pimples on every face", isOn: Binding(get: { r.pimples }, set: { model.setPimples($0) })).toggleStyle(.checkbox).font(.system(size: 12)).help("Small red spots only. Moles, freckles, bindis and jewellery stay")
                Theme.line.frame(height: 1)
                Segments(options: BrushMode.allCases.map { ($0, $0.rawValue) }, selection: $model.brush)
                Text(["Paint over something to make it disappear, a little beyond its edges. For a person, a rough stroke is enough. Click the round arrow to bring it back.",
                      "Paint over skin to even it out. Pores stay sharp, and lips, eyes and hair are protected.",
                      "Click a spot, mole or stray hair to replace it with the skin beside it. Click its circle to bring it back.",
                      "Paint to take the smoothing away again, on faces too. Holding Option does the same with the Smooth brush."][BrushMode.allCases.firstIndex(of: model.brush)!])
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                if model.brush == .spot {
                    ValueSlider(title: "Spot size", value: Binding(get: { model.spotSize * 1000 }, set: { model.spotSize = $0 / 1000 }), range: 1...50, rest: 4, decimals: 1, signed: false)
                } else {
                    ValueSlider(title: "Brush size", value: Binding(get: { model.brushSize * 1000 }, set: { model.brushSize = $0 / 1000 }), range: 2...150, rest: 20, decimals: 0, signed: false)
                    if model.brush != .remove { ValueSlider(title: "Soft edge", value: $model.brushSoftness, range: 0...100, rest: 60, signed: false) }
                }
                if model.brush == .remove {
                    HStack {
                        Button("Bring Everything Back") { model.newUndoStep(); model.adj.retouch.removals = [] }.buttonStyle(SmallButton()).disabled(r.removals.isEmpty)
                        if model.filling { ProgressView().controlSize(.small) }
                    }
                } else { Toggle("Show smoothed skin (O)", isOn: $model.showMask).toggleStyle(.checkbox).font(.system(size: 12)) }
                if model.brush != .remove { HStack(spacing: 8) {
                    Button("Clear Painting") { model.newUndoStep(); model.adj.retouch.strokes = [] }.buttonStyle(SmallButton()).disabled(r.strokes.isEmpty)
                    Button("Clear Spots") { model.newUndoStep(); model.adj.retouch.spots = [] }.buttonStyle(SmallButton()).disabled(r.spots.isEmpty)
                } }
                Text("Zoom in with Z or a pinch. Hold Space and drag to move around. [ and ] change the brush size. Hold \\ to compare.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }.padding(14)
        }
    }
}
