import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PhoteryCore

/// Photos for passports, visas and forms, cut to size, checked, and printed several to a sheet.
struct IDPhotoSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("idFormat") private var formatID = "india"
    @AppStorage("idPaper") private var paperID = "4x6"
    @AppStorage("idMaxKB") private var maxKB = 250
    @State private var white = false
    @State private var place: Geometry?
    @State private var checks: [IDPhoto.Check] = []
    @State private var preview: CGImage?
    @State private var looking = true
    @State private var working = false

    private var format: IDFormat { IDFormat.all.first { $0.id == formatID } ?? IDFormat.all[0] }
    private var paper: IDPhoto.Paper { IDPhoto.Paper.all.first { $0.id == paperID } ?? IDPhoto.Paper.all[0] }
    private var copies: Int { IDPhoto.layout(format, paper).places.count }
    /// Offices want a photo without looks and retouching. Light, white balance and noise only make it truer.
    private var edits: Adjustments {
        guard format.untouched else { return model.adj }
        let m = model.adj; var a = Adjustments()
        a.exposure = m.exposure; a.contrast = m.contrast; a.highlights = m.highlights; a.shadows = m.shadows; a.whites = m.whites; a.blacks = m.blacks
        a.temperature = m.temperature; a.tint = m.tint; a.noiseLuminance = m.noiseLuminance; a.noiseColor = m.noiseColor
        return a
    }

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            ZStack {
                Color(white: 0.11)
                if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(18) } else if looking { ProgressView().controlSize(.small) } else { Image(systemName: "person.crop.rectangle").font(.system(size: 40)).foregroundStyle(Theme.dim) }
            }.frame(width: 300, height: 390).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 12) {
                Text("ID and passport photos").font(.system(size: 15, weight: .semibold))
                Picker("For", selection: $formatID) { ForEach(IDFormat.all) { Text($0.name).tag($0.id) } }
                Text(format.rules).font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(checks) { c in
                        Label { Text(c.text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: ["checkmark.circle", "exclamationmark.circle", "xmark.circle"][c.state == .good ? 0 : c.state == .warning ? 1 : 2]).foregroundStyle(c.state == .good ? Theme.good : c.state == .warning ? Color.orange : Color.red) }
                    }
                }.font(.system(size: 12))
                Toggle("Put a white background behind", isOn: $white).toggleStyle(.checkbox).font(.system(size: 12.5))
                if white, format.untouched { Text("This office wants photos that weren't changed by software, so a new background can be refused. A white wall is the safe way.").font(.system(size: 11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0)
                HStack {
                    Text("For uploading").font(.system(size: 12.5)); Spacer()
                    Text("at most").foregroundStyle(Theme.dim).font(.system(size: 12))
                    TextField("", value: $maxKB, format: .number).textFieldStyle(.roundedBorder).frame(width: 58).multilineTextAlignment(.trailing)
                    Text("KB").foregroundStyle(Theme.dim).font(.system(size: 12))
                    Button("Save Photo…") { savePhoto() }
                }
                HStack {
                    Text("For printing").font(.system(size: 12.5)); Spacer()
                    Picker("", selection: $paperID) { ForEach(IDPhoto.Paper.all) { Text($0.name).tag($0.id) } }.labelsHidden().frame(width: 92)
                    Text("\(copies) photos").foregroundStyle(Theme.dim).font(.system(size: 12)).monospacedDigit()
                    Menu("Sheet") {
                        if AppModel.printery != nil { Button("Open in Printery") { sheet { hand($0) } } }
                        Button("Print…") { sheet { cg in dismiss(); let l = IDPhoto.layout(format, paper).paper; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { PrintLayout.run(cg, inches: CGSize(width: l.width / 25.4, height: l.height / 25.4), title: "ID photos") } } }
                        Button("Save Sheet…") { sheet { save($0, "\(name) sheet", dpi: 600, limit: nil) } }
                    }.fixedSize()
                }
                HStack { Text("The rules can change. Check them with the office.").font(.system(size: 11)).foregroundStyle(Theme.dim); Spacer(); if working { ProgressView().controlSize(.small) }; Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            }.disabled(working).frame(width: 400)
        }
        .padding(20).frame(height: 520)
        .onChange(of: formatID) { white = false }
        .task(id: formatID) {
            guard let p = model.photo else { return }
            looking = true; preview = nil; place = nil
            let f = format
            let r = await Task.detached(priority: .userInitiated) { IDPhoto.place(p, f) }.value
            guard !Task.isCancelled else { return }
            place = r.geometry; checks = r.checks; looking = false
            await draw()
        }
        .onChange(of: white) { Task { await draw() } }
    }
    private var name: String { "\(model.current?.url.deletingPathExtension().lastPathComponent ?? "Photo") \(format.id)" }

    private func draw() async {
        guard let p = model.photo, let g = place else { return }
        let f = format, a = edits, w = white, size = CGSize(width: (f.width / f.height * 720).rounded(), height: 720)
        let cg = await Task.detached(priority: .userInitiated) { try? IDPhoto.picture(p, a, f, g, size: size, white: w) }.value
        if place == g, white == w, format.id == f.id { preview = cg }
    }
    private func make(_ size: CGSize, _ done: @escaping (CGImage) -> Void) {
        guard let p = model.photo, let g = place else { return }
        let f = format, a = edits, w = white
        working = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try IDPhoto.picture(p, a, f, g, size: size, white: w) } }.value
            working = false
            switch r { case .success(let cg): done(cg); case .failure(let e): model.say(e.localizedDescription) }
        }
    }
    private func savePhoto() {
        let size = format.pixels ?? IDPhoto.size(format, dpi: 600), dpi = Double(size.height) / (format.height / 25.4)
        make(size) { save($0, name, dpi: dpi, limit: maxKB > 0 ? maxKB : nil) }
    }
    private func sheet(_ done: @escaping (CGImage) -> Void) { make(IDPhoto.size(format, dpi: 600)) { if let s = IDPhoto.sheet($0, format, paper) { done(s) } } }
    private func save(_ cg: CGImage, _ name: String, dpi: Double, limit: Int?) {
        let p = NSSavePanel(); p.nameFieldStringValue = "\(name).jpg"; p.allowedContentTypes = [.jpeg]
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try IDPhoto.write(cg, to: u, dpi: dpi, maxKB: limit); NSWorkspace.shared.activateFileViewerSelecting([u]) } catch { model.say(error.localizedDescription) }
    }
    private func hand(_ cg: CGImage) {
        do {
            try FileManager.default.createDirectory(at: AppModel.printeryFolder, withIntermediateDirectories: true)
            let u = AppModel.freeName("\(name) sheet \(paper.id)", "jpg", in: AppModel.printeryFolder)
            try IDPhoto.write(cg, to: u, dpi: 600)
            dismiss(); model.hand([u])
        } catch { model.say(error.localizedDescription) }
    }
}
