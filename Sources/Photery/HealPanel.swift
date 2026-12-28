import SwiftUI
import PhoteryCore

/// Click or paint, and it is gone.
struct HealPanel: View {
    @Bindable var model: AppModel
    private var r: Retouch { model.adj.retouch }

    var body: some View {
        let n = r.removals.count + r.spots.count
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Heal").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if model.filling { ProgressView().controlSize(.small) }
                }
                Text("Click a pimple or a spot, or paint over anything that should go. What belongs there stays: skin, hair, the edge of a face.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                ValueSlider(title: "Brush size", value: $model.healSize, range: 3...120, rest: 16, decimals: 0, signed: false)
                Text("The brush keeps its size on screen. Zoom in and it works more exactly: point at a place and press Z, or pinch.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Theme.line.frame(height: 1)
                HStack {
                    Text(n == 0 ? "Nothing healed yet" : n == 1 ? "1 place healed" : "\(n) places healed").font(.system(size: 12))
                    Spacer()
                    Button("Bring Everything Back") { model.newUndoStep(); var q = r; q.removals = []; q.spots = []; model.adj.retouch = q }.buttonStyle(SmallButton()).disabled(n == 0)
                }
                VStack(alignment: .leading, spacing: 9) {
                    tip("Something left?", "Paint over the same place again. The second time, everything you paint over goes.")
                    tip("A whole person", "Paint over them roughly. Shadows and things they hold have to be painted too.")
                    tip("Bring one back", "Hold Option and click the place. ⌘Z takes back the last one.")
                    tip("Pimples on every face", "One switch under Retouch does them all.")
                }
                Text("[ and ] change the brush size. Hold Space and drag to move the photo. Hold \\ to compare.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }.padding(14)
        }
    }
    private func tip(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .medium))
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}
