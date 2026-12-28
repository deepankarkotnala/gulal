import SwiftUI
import AppKit
import PhoteryCore

struct ExportSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var sizeMode = 0
    @State private var long = 3000
    @State private var paper = Paper.all[0]
    @State private var preview: CGImage?

    private var count: Int { max(1, model.selected.count) }
    private var versions: Int { model.items.reduce(0) { $0 + (model.selected.contains($1.id) ? $1.versions - 1 : 0) } }

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(spacing: 8) {
                ZStack {
                    Color(white: 0.11)
                    if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(14).shadow(color: .black.opacity(0.4), radius: 6, y: 2) }
                }.frame(width: 330, height: 400).clipShape(RoundedRectangle(cornerRadius: 6))
                if let p = model.photo {
                    let s = Exporter.outputSize(p.size, model.adj, model.export)
                    Text(count == 1 ? "\(Int(s.width)) × \(Int(s.height)) pixels" : "This photo: \(Int(s.width)) × \(Int(s.height)) pixels").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.dim)
                }
            }
            form.frame(width: 470)
        }
        .padding(20)
        .onAppear(perform: readSize)
        .onChange(of: sizeMode) { writeSize() }.onChange(of: long) { writeSize() }.onChange(of: paper) { writeSize() }
        .task(id: model.export) {
            guard let p = model.photo else { return }
            if preview != nil { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            let a = model.adj, s = model.export
            let made = await Task.detached(priority: .userInitiated) { Exporter().preview(p, a, s, longSide: 760) }.value
            if !Task.isCancelled, let made { preview = made }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(count == 1 ? "Export photo" : "Export \(count) photos").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 8) {
                preset("Full quality", .fullQuality)
                preset("Print", .printLab)
                Button("Instagram…") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { model.startInstagram() } }.buttonStyle(SmallButton()).help("Its shapes, one photo across several slides, and AirDrop to your iPhone")
                preset("Master for editing", .master)
            }
            ScrollView { fields }.frame(maxHeight: 500).scrollBounceBehavior(.basedOnSize)
            HStack {
                Text("Your original\(count == 1 ? " stays as it is" : "s stay as they are").").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…") { choose() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var fields: some View {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 11) {
                row("Format") { Picker("", selection: $model.export.format) { ForEach(ExportSettings.Format.allCases, id: \.self) { Text($0.title).tag($0) } } }
                if model.export.format.isLossy {
                    row("Quality") {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Slider(value: $model.export.quality, in: 50...100, step: 1); Text("\(Int(model.export.quality))").monospacedDigit().frame(width: 30) }
                            if model.export.format == .jpeg && model.export.quality < 100 {
                                Text("Use 100 for prints. Below that, JPEG halves the colour detail.").font(.system(size: 11)).foregroundStyle(Theme.dim)
                            }
                        }
                    }
                }
                row("Colour") {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: $model.export.space) { ForEach(OutputSpace.allCases, id: \.self) { Text($0.title).tag($0) } }
                        Text(["sRGB is right for photo labs, WhatsApp, Instagram and most printers.", "Richer reds and greens on iPhones and Macs. Many labs can't use it.", "For further editing, or labs that ask for it."][OutputSpace.allCases.firstIndex(of: model.export.space)!])
                            .font(.system(size: 11)).foregroundStyle(Theme.dim)
                    }
                }
                row("Size") {
                    HStack {
                        Picker("", selection: $sizeMode) { Text("Full size").tag(0); Text("Long side").tag(1); Text("Paper size").tag(2) }.fixedSize()
                        if sizeMode == 1 { TextField("", value: $long, format: .number.grouping(.never)).frame(width: 70); Text("pixels") }
                        if sizeMode == 2 { Picker("", selection: $paper) { ForEach(Paper.all) { Text($0.name).tag($0) } }.fixedSize(); Text("at"); Picker("", selection: $model.export.dpi) { ForEach([300, 360, 600, 720], id: \.self) { Text("\($0) dpi").tag($0) } }.fixedSize() }
                    }
                }
                row("Sharpening") { Picker("", selection: $model.export.sharpening) { ForEach(ExportSettings.Sharpening.allCases, id: \.self) { Text($0.title).tag($0) } } }
                row("Include") {
                    VStack(alignment: .leading, spacing: 6) {
                        // The form hides control labels, so these are written out.
                        HStack(spacing: 6) { Toggle("Camera details", isOn: $model.export.keepCameraInfo); Text("Camera details").onTapGesture { model.export.keepCameraInfo.toggle() } }
                        HStack(spacing: 6) { Toggle("Location", isOn: $model.export.keepLocation); Text("Location where the photo was taken").onTapGesture { model.export.keepLocation.toggle() } }
                    }
                }
                row("Watermark") { watermark }
                row("Border") { border }
                if versions > 0 {
                    row("Versions") { HStack(spacing: 6) { Toggle("All versions", isOn: $model.exportsVersions); Text("Export every version, not only the one shown").onTapGesture { model.exportsVersions.toggle() } } }
                }
            }.labelsHidden().toggleStyle(.checkbox).padding(.trailing, 8)
    }

    private var watermark: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) { Toggle("Watermark", isOn: $model.export.watermark.isOn); Text("Put a name or logo on every photo").onTapGesture { model.export.watermark.isOn.toggle() } }
            if model.export.watermark.isOn {
                HStack(spacing: 8) {
                    if let l = model.export.watermark.logo {
                        if let i = NSImage(contentsOfFile: l) { Image(nsImage: i).resizable().scaledToFit().frame(width: 60, height: 26).padding(3).background(Color(white: 0.4), in: RoundedRectangle(cornerRadius: 4)) }
                        Button("Other Logo…") { chooseLogo() }
                        Button("Use Text") { model.export.watermark.logo = nil }
                    } else {
                        TextField("Your name", text: $model.export.watermark.text).textFieldStyle(.roundedBorder).frame(width: 130)
                        Picker("", selection: $model.export.watermark.font) { ForEach(Fonts.curated, id: \.self) { Text($0.name).tag($0.id) } }.frame(width: 120)
                        Button("Logo…") { chooseLogo() }
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(19), spacing: 3), count: 3), spacing: 3) {
                        ForEach(0..<9, id: \.self) { n in
                            Button { model.export.watermark.place = n } label: { RoundedRectangle(cornerRadius: 3).fill(model.export.watermark.place == n ? Theme.accent : Color(white: 0.3)).frame(width: 19, height: 15) }.buttonStyle(.plain)
                                .accessibilityLabel(["Top left", "Top", "Top right", "Left", "Middle", "Right", "Bottom left", "Bottom", "Bottom right"][n]).accessibilityAddTraits(model.export.watermark.place == n ? .isSelected : [])
                        }
                    }.frame(width: 66)
                    VStack(spacing: 7) {
                        ValueSlider(title: "Size", value: $model.export.watermark.size, range: 0...100, rest: 25, signed: false)
                        ValueSlider(title: "Strength", value: $model.export.watermark.opacity, range: 5...100, rest: 70, signed: false)
                    }.frame(width: 190)
                    if model.export.watermark.logo == nil { Segments(options: [(false, "White"), (true, "Black")], selection: $model.export.watermark.isDark).frame(width: 104) }
                }
            }
        }
    }
    private var border: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) { Toggle("Border", isOn: $model.export.frame.isOn); Text("Put an even border around the photo").onTapGesture { model.export.frame.isOn.toggle() } }
            if model.export.frame.isOn {
                HStack(spacing: 10) {
                    Picker("", selection: $model.export.frame.shape) { ForEach(Frame.Shape.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
                    Segments(options: [(false, "White"), (true, "Black")], selection: $model.export.frame.isDark).frame(width: 104)
                }
                ValueSlider(title: "Width", value: $model.export.frame.width, range: 0...20, rest: 4, decimals: 1, signed: false).frame(width: 270)
            }
        }
    }
    private func chooseLogo() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .tiff, .image]
        p.message = "Choose your logo. A PNG with a transparent background works best"
        guard p.runModal() == .OK, let u = p.url else { return }
        // A copy, so that it still works when the original is moved.
        let folder = Storage.folder("Watermark"), copy = folder.appendingPathComponent("logo-\(UUID().uuidString.prefix(8)).\(u.pathExtension)")
        do {
            try FileManager.default.copyItem(at: u, to: copy)
            if let old = model.export.watermark.logo, old.hasPrefix(folder.path) { try? FileManager.default.removeItem(atPath: old) }
            model.export.watermark.logo = copy.path
        } catch { model.say(error.localizedDescription) }
    }

    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        GridRow { Text(t).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing); c().frame(maxWidth: .infinity, alignment: .leading) }.font(.system(size: 12.5))
    }
    private func preset(_ name: String, _ s: ExportSettings) -> some View {
        var same = model.export; same.keepCameraInfo = s.keepCameraInfo; same.keepLocation = s.keepLocation; same.watermark = s.watermark; same.frame = s.frame
        return Button(name) {
            var n = s; n.keepCameraInfo = model.export.keepCameraInfo; n.keepLocation = model.export.keepLocation; n.watermark = model.export.watermark; n.frame = model.export.frame
            model.export = n; readSize()
        }.buttonStyle(SmallButton(prominent: same == s))
    }
    private func readSize() {
        switch model.export.size {
        case .original: sizeMode = 0
        case .longSide(let n): long = n; sizeMode = 1
        case .paper(let w, let h): paper = Paper.all.first { $0.width == w && $0.height == h } ?? Paper.all[0]; sizeMode = 2
        }
    }
    private func writeSize() {
        let s: ExportSettings.Size = switch sizeMode { case 1: .longSide(min(max(long, 100), 30000)); case 2: .paper(width: paper.width, height: paper.height); default: .original }
        if model.export.size != s { model.export.size = s }
    }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = "Export Here"; p.message = "Choose a folder for the finished \(count == 1 ? "photo" : "photos")"
        guard p.runModal() == .OK, let u = p.url else { return }
        dismiss()
        model.runExport(to: u)
    }
}

struct Paper: Identifiable, Hashable {
    let name: String, width: Double, height: Double      // inches, portrait
    var id: String { name }
    static let all = [Paper(name: "4 × 6 in", width: 4, height: 6), Paper(name: "5 × 7 in", width: 5, height: 7), Paper(name: "8 × 10 in", width: 8, height: 10),
                      Paper(name: "A4", width: 8.268, height: 11.693), Paper(name: "A5", width: 5.827, height: 8.268), Paper(name: "A6", width: 4.134, height: 5.827),
                      Paper(name: "8 × 12 in", width: 8, height: 12), Paper(name: "12 × 18 in", width: 12, height: 18)]
}

struct PrintSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var paper = Paper.all[0]
    @State private var fill = true
    @State private var border = 0.0               // inches
    @State private var type = PaperProfile.glossy
    @State private var types: [PaperProfile] = []
    @State private var asOnPaper = true
    @State private var marking = false
    @State private var lost = 0.0
    @State private var white = Color.white
    @State private var brighten = 0.0
    @State private var preview: CGImage?
    @State private var working = false
    private struct Shown: Equatable { var brighten: Double, type: String, asOnPaper: Bool, marking: Bool }
    private var matte: Bool { type.isMatte }

    /// Photo resolution on paper, before any enlargement.
    private var dpi: Double {
        guard let p = model.photo else { return 0 }
        let s = Engine.croppedSize(p.size, model.adj.geometry), f = PrintLayout.place(s, paper: PrintLayout.oriented(paper, s), border: border, fill: fill)
        return s.width / f.width
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            ZStack {
                Color(white: 0.11)
                if let p = model.photo {
                    let s = Engine.croppedSize(p.size, model.adj.geometry), sheet = PrintLayout.oriented(paper, s)
                    let k = min(290 / sheet.width, 330 / sheet.height), f = PrintLayout.place(s, paper: sheet, border: border, fill: fill)
                    let inner = CGRect(origin: .zero, size: sheet).insetBy(dx: border, dy: border)
                    ZStack(alignment: .topLeading) {
                        white
                        if let preview {
                            Image(decorative: preview, scale: 1).resizable().frame(width: f.width * k + 1, height: f.height * k + 1)
                                .offset(x: (f.minX - inner.minX) * k - 0.5, y: (f.minY - inner.minY) * k - 0.5)
                                .frame(width: inner.width * k, height: inner.height * k, alignment: .topLeading).clipped()
                                .offset(x: inner.minX * k, y: inner.minY * k)
                        }
                    }.frame(width: sheet.width * k, height: sheet.height * k).shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                }
            }.frame(width: 340, height: 380).clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 15) {
                Text("Print").font(.system(size: 15, weight: .semibold))
                Picker("Paper", selection: $paper) { ForEach(Paper.all) { Text($0.name).tag($0) } }
                Segments(options: [(true, "Fill the paper"), (false, "Whole photo")], selection: $fill)
                ValueSlider(title: "White border (inches)", value: $border, range: 0...1, decimals: 2, signed: false)
                VStack(alignment: .leading, spacing: 7) {
                    Picker("Paper type", selection: $type) {
                        Text(PaperProfile.glossy.paper).tag(PaperProfile.glossy); Text(PaperProfile.matte.paper).tag(PaperProfile.matte)
                        ForEach(printers, id: \.self) { p in Section(p.isEmpty ? "Other profiles" : p) { ForEach(types.filter { $0.printer == p }) { Text($0.paper).tag($0) } } }
                    }.help("The papers of your printers come from their own drivers")
                    HStack(spacing: 14) {
                        Toggle("Show as on paper", isOn: $asOnPaper).help("Paper white is less bright than a screen, and ink isn't as black")
                        Toggle("Mark lost colours", isOn: $marking).help("Stripes on every colour that this paper can't show")
                    }.toggleStyle(.checkbox).font(.system(size: 12))
                    if !type.printer.isEmpty { Text("As the \(type.printer) prints on it.").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                    if lost > 0.01 { Text("About \(Int((lost * 100).rounded())) % of this photo has colours that this paper can only show weaker.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    ValueSlider(title: "Print brightness", value: $brighten, range: -50...50)
                    Text("Paper looks darker than a bright screen. If a test print is too dark, try +15.").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                Label(quality.0, systemImage: quality.1).font(.system(size: 12)).foregroundStyle(quality.2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Save File…") { save() }.help("A finished file at the exact paper size, for a photo lab or a printing app such as Printery")
                    Button("Print…") { send() }.keyboardShortcut(.defaultAction)
                }.disabled(working || model.photo == nil)
            }.frame(width: 290)
        }
        .padding(20).frame(height: 500)
        .task {
            types = await Task.detached { PaperProfile.installed() }.value
            if let last = UserDefaults.standard.string(forKey: "paperType"), let t = (types + [.glossy, .matte]).first(where: { $0.id == last }) { type = t }
        }
        .onChange(of: type) { UserDefaults.standard.set(type.id, forKey: "paperType") }
        .task(id: Shown(brighten: brighten, type: type.id, asOnPaper: asOnPaper, marking: marking)) {
            guard let p = model.photo else { return }
            let a = adjusted, type = type, proof = asOnPaper || marking, onPaper = asOnPaper, marking = marking
            let r = await Task.detached { () -> (CGImage?, Double, SIMD3<Double>) in
                guard let cg = Engine.shared.thumbnail(p, a, longSide: 900, text: true) else { return (nil, 0, .one) }
                guard proof, let q = Proof.picture(cg, on: type, marking: marking, paper: onPaper) else { return (cg, Proof.picture(cg, on: type)?.lost ?? 0, .one) }
                return (q.picture, q.lost, onPaper ? Proof.white(of: type) : .one)
            }.value
            guard !Task.isCancelled else { return }
            preview = r.0; lost = r.1; white = Color(.displayP3, red: r.2.x, green: r.2.y, blue: r.2.z)
        }
    }
    private var printers: [String] { Array(Set(types.map(\.printer))).sorted { a, b in a.isEmpty ? false : b.isEmpty ? true : a < b } }

    private var quality: (String, String, Color) {
        let d = Int(dpi)
        if d >= 240 { return ("\(d) dpi on paper: sharp up close.", "checkmark.circle", Color(red: 0.45, green: 0.8, blue: 0.5)) }
        if d >= 160 { return ("\(d) dpi on paper: good at arm's length.", "checkmark.circle", Theme.text) }
        return ("\(d) dpi on paper: this will look soft. Choose smaller paper or crop less.", "exclamationmark.triangle", Color(red: 1, green: 0.75, blue: 0.3))
    }
    private var adjusted: Adjustments { var a = model.adj; a.exposure += brighten / 100 * 1.2; return a }

    /// The full sheet, border included, at the printer's own resolution.
    private func sheet(_ done: @escaping (Result<(CGImage, CGSize), Error>) -> Void) {
        guard let photo = model.photo else { return }
        working = true
        let a = adjusted, paper = paper, border = border, fill = fill, matte = matte
        // Inkjets work at 360 or 720 dpi. Matching that avoids a second resize inside the driver.
        let out = dpi > 420 ? 720 : 360
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> Result<(CGImage, CGSize), Error> in
                Result { try PrintLayout.render(photo, a, paper: paper, border: border, fill: fill, matte: matte, dpi: out) }
            }.value
            working = false
            done(r)
        }
    }
    private func send() {
        sheet { r in
            switch r {
            case .failure(let e): model.say(e.localizedDescription)
            case .success(let (cg, inches)):
                dismiss()
                // Let the sheet close first; the print panel needs the window.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { PrintLayout.run(cg, inches: inches, title: model.current?.url.deletingPathExtension().lastPathComponent ?? "Photo") }
            }
        }
    }
    private func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(model.current?.url.deletingPathExtension().lastPathComponent ?? "Photo") \(paper.name.replacingOccurrences(of: " ", with: "")).jpg"
        p.allowedContentTypes = [.jpeg]
        guard p.runModal() == .OK, let url = p.url else { return }
        sheet { r in
            do {
                let (cg, inches) = try r.get()
                try PrintLayout.write(cg, inches: inches, to: url)
                dismiss()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { model.say(error.localizedDescription) }
        }
    }
}

enum PrintLayout {
    static func oriented(_ p: Paper, _ photo: CGSize) -> CGSize {
        photo.width > photo.height ? CGSize(width: p.height, height: p.width) : CGSize(width: p.width, height: p.height)
    }
    /// Where the photo goes on the sheet, in inches.
    static func place(_ photo: CGSize, paper: CGSize, border: Double, fill: Bool) -> CGRect {
        let room = CGRect(origin: .zero, size: paper).insetBy(dx: border, dy: border)
        let kx = room.width / photo.width, ky = room.height / photo.height, k = fill ? max(kx, ky) : min(kx, ky)
        let s = CGSize(width: photo.width * k, height: photo.height * k)
        return CGRect(x: room.midX - s.width / 2, y: room.midY - s.height / 2, width: s.width, height: s.height)
    }
    static func render(_ photo: Photo, _ a: Adjustments, paper: Paper, border: Double, fill: Bool, matte: Bool, dpi: Int) throws -> (CGImage, CGSize) {
        let s = Engine.croppedSize(photo.size, a.geometry), sheet = oriented(paper, s), f = place(s, paper: sheet, border: border, fill: fill), d = Double(dpi)
        let image = try Exporter().cgImage(photo, a, size: CGSize(width: (f.width * d).rounded(), height: (f.height * d).rounded()), space: .srgb, sharpening: matte ? .matte : .glossy, dpi: dpi)
        let w = Int((sheet.width * d).rounded()), h = Int((sheet.height * d).rounded())
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: OutputSpace.srgb.cgColorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .none                       // already at its final size
        c.clip(to: CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: (border * d).rounded(), dy: (border * d).rounded()))
        c.draw(image, in: CGRect(x: ((Double(w) - Double(image.width)) / 2).rounded(), y: ((Double(h) - Double(image.height)) / 2).rounded(), width: Double(image.width), height: Double(image.height)))
        guard let out = c.makeImage() else { throw CocoaError(.fileWriteOutOfSpace) }
        return (out, sheet)
    }
    static func write(_ cg: CGImage, inches: CGSize, to url: URL) throws {
        let dpi = Double(cg.width) / inches.width
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileWriteNoPermission) }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 1, kCGImagePropertyDPIWidth: dpi.rounded(), kCGImagePropertyDPIHeight: dpi.rounded()] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
    }

    @MainActor static func run(_ cg: CGImage, inches: CGSize, title: String) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.orientation = inches.width > inches.height ? .landscape : .portrait
        info.paperSize = CGSize(width: inches.width * 72, height: inches.height * 72)
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        info.horizontalPagination = .clip; info.verticalPagination = .clip
        info.isHorizontallyCentered = false; info.isVerticallyCentered = false
        let op = NSPrintOperation(view: SheetView(cg, info), printInfo: info)
        op.jobTitle = title
        op.printPanel.options = [.showsCopies, .showsPaperSize, .showsOrientation, .showsPreview]
        if let w = NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) { op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
    }

    /// Fills whatever paper is chosen in the system dialog, including the borderless sizes.
    private final class SheetView: NSView {
        let image: CGImage
        init(_ i: CGImage, _ info: NSPrintInfo) { image = i; super.init(frame: CGRect(origin: .zero, size: info.paperSize)) }
        required init?(coder: NSCoder) { fatalError() }
        override func knowsPageRange(_ r: NSRangePointer) -> Bool {
            if let s = NSPrintOperation.current?.printInfo.paperSize { setFrameSize(s) }
            r.pointee = NSRange(location: 1, length: 1)
            return true
        }
        override func rectForPage(_ page: Int) -> NSRect { bounds }
        override func draw(_ r: NSRect) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            c.interpolationQuality = .high
            let k = max(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
            let w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
            c.draw(image, in: CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h))
        }
    }
}
