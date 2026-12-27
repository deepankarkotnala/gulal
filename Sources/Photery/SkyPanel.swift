import AppKit
import SwiftUI
import PhoteryCore

/// A sky the user added, cut out of one of their own photos.
struct OwnSky: Codable, Identifiable, Equatable {
    var id = "sky-\(UUID().uuidString)"
    var name: String
}

extension Storage {
    static func skyFile(_ id: String) -> URL { Storage.folder("Skies").appendingPathComponent("\(id).jpg") }
    static func skyThumb(_ id: String) -> URL { Storage.folder("Skies").appendingPathComponent("\(id)-small.jpg") }
}

extension AppModel {
    /// Puts another sky on this photo, and on the other selected ones. Nil brings the old one back.
    func chooseSky(_ id: String?) {
        guard let photo, adj.sky?.id != id || selected.count > 1 else { return }
        let before = adj
        newUndoStep()
        if let id { if adj.sky == nil { adj.sky = Sky(id: id) } else { adj.sky?.id = id } } else { adj.sky = nil }
        let new = adj.sky
        spread(from: before) { $0.sky = new }
        guard new != nil, before.sky == nil else { return }
        findingSky = true
        Task {
            let found = await Task.detached(priority: .userInitiated) { photo.hasSky() }.value
            findingSky = false
            guard self.photo === photo, !found, adj.sky != nil else { return }
            say(selected.count > 1 ? "Photery finds no sky in this photo. The other selected photos are changed where there is one." : "Photery finds no sky in this photo.")
        }
    }
    func addSkies() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.allowedContentTypes = Photo.contentTypes; p.message = "Choose photos with a nice sky. Photery cuts out the part without roofs and trees."; p.prompt = "Add"
        guard p.runModal() == .OK else { return }
        add(skies: p.urls)
    }
    func add(skies urls: [URL]) {
        findingSky = true
        Task {
            var problems: [String] = [], last: String?
            for u in urls {
                let sky = OwnSky(name: u.deletingPathExtension().lastPathComponent)
                let r = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                    Result {
                        let cg = try Engine.shared.cutSky(from: u), full = Storage.skyFile(sky.id)
                        guard let d = CGImageDestinationCreateWithURL(full as CFURL, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
                        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.97] as CFDictionary)
                        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
                        if let s = CGImageSourceCreateWithURL(full as CFURL, nil), let t = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 200] as CFDictionary) { Storage.writePicture(t, Storage.skyThumb(sky.id)) }
                    }
                }.value
                switch r { case .success: library.skies.append(sky); last = sky.id; case .failure(let e): problems.append(e.localizedDescription) }
            }
            findingSky = false
            if let last { chooseSky(last) }
            if !problems.isEmpty { say(problems.prefix(3).joined(separator: "\n")) }
        }
    }
    func removeSky(_ s: OwnSky) {
        if adj.sky?.id == s.id { chooseSky(nil) }
        // To the Trash, so a mistake can be undone in Finder.
        try? FileManager.default.trashItem(at: Storage.skyFile(s.id), resultingItemURL: nil); try? FileManager.default.removeItem(at: Storage.skyThumb(s.id))
        library.skies.removeAll { $0.id == s.id }
        Engine.shared.forgetSky(s.id)
    }
}

struct SkyPanel: View {
    @Bindable var model: AppModel
    private func value(_ p: WritableKeyPath<Sky, Double>) -> Binding<Double> { Binding(get: { model.adj.sky?[keyPath: p] ?? 0 }, set: { model.adj.sky?[keyPath: p] = $0 }) }

    var body: some View {
        PanelSection("New sky", open: false, changed: model.adj.sky != nil, reset: { model.chooseSky(nil) }) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                tile(nil, "Own sky") { ZStack { Color(white: 0.22); Image(systemName: "circle.slash").font(.system(size: 14)).foregroundStyle(Theme.dim) } }
                ForEach(Sky.plain, id: \.id) { p in tile(p.id, p.name) { LinearGradient(colors: p.colours.map { Color(red: $0.x, green: $0.y, blue: $0.z) }, startPoint: .top, endPoint: .bottom) } }
                ForEach(model.library.skies) { s in
                    tile(s.id, s.name) { if let i = NSImage(contentsOf: Storage.skyThumb(s.id)) { Image(nsImage: i).resizable().scaledToFill() } else { Color(white: 0.22) } }
                        .contextMenu { Button("Move to Trash", role: .destructive) { model.removeSky(s) } }
                }
                Button { model.addSkies() } label: { ZStack { Theme.raised; if model.findingSky { ProgressView().controlSize(.small) } else { Image(systemName: "plus").font(.system(size: 14, weight: .medium)) } }.frame(height: 40).clipShape(RoundedRectangle(cornerRadius: 5)) }
                    .buttonStyle(.plain).help("Add the sky from one of your own photos").accessibilityLabel("Add a sky").disabled(model.findingSky)
            }
            if model.adj.sky == nil {
                Text("For photos whose sky is only white. Click + to add skies from your own photos.").font(.system(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            } else {
                ValueSlider(title: "Up or down", value: value(\.height)).padding(.top, 4)
                ValueSlider(title: "Size", value: value(\.size), range: 100...300, rest: 100, signed: false)
                ValueSlider(title: "Brightness of the sky", value: value(\.brightness))
                ValueSlider(title: "Light on the ground", value: value(\.light), range: 0...100, rest: 35, signed: false).help("How much of the sky's colour falls on people and buildings")
                ValueSlider(title: "Strength", value: value(\.strength), range: 0...100, rest: 100, signed: false)
                Toggle("Mirrored", isOn: Binding(get: { model.adj.sky?.mirrored ?? false }, set: { model.newUndoStep(); model.adj.sky?.mirrored = $0 })).toggleStyle(.checkbox).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func tile<V: View>(_ id: String?, _ name: String, @ViewBuilder _ v: () -> V) -> some View {
        let on = model.adj.sky?.id == id
        return Button { model.chooseSky(id) } label: { v().frame(height: 40).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: on ? 2 : 0)).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(id == nil ? "The sky of the photo itself" : name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
}
