import SwiftUI
import PhoteryCore

struct CropPanel: View {
    @Bindable var model: AppModel
    @State private var portrait = false

    private static let shapes: [(String, Double?)] = [("Free", nil), ("Original", 0), ("1 : 1", 1), ("4 : 5", 5.0 / 4), ("3 : 4", 4.0 / 3), ("4 × 6", 1.5), ("5 × 7", 1.4), ("8 × 10", 1.25), ("A4", 1.41421), ("16 : 9", 16.0 / 9)]
    @State private var shape = "Free"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Shape").font(.system(size: 12.5, weight: .semibold))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(Self.shapes, id: \.0) { s in
                            Button { shape = s.0; apply() } label: {
                                Text(s.0).font(.system(size: 11.5)).frame(maxWidth: .infinity).frame(height: 28)
                                    .background(shape == s.0 ? Color(white: 0.36) : Theme.raised, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(shape == s.0 ? .isSelected : [])
                        }
                    }
                    Segments(options: [(false, "Landscape"), (true, "Portrait")], selection: Binding(get: { portrait }, set: { portrait = $0; apply() }))
                        .disabled(["Free", "Original", "1 : 1"].contains(shape)).opacity(["Free", "Original", "1 : 1"].contains(shape) ? 0.4 : 1)
                }
                VStack(spacing: 9) {
                    HStack {
                        Text("Straighten").font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        if model.straightening { ProgressView().controlSize(.small) }
                        Button("Auto") { model.straighten() }.buttonStyle(SmallButton()).disabled(model.straightening).help("Turns the photo until walls stand upright and the horizon is level. Also corrects walls that lean")
                    }
                    ValueSlider(title: "Turn", value: $model.adj.geometry.straighten, range: -45...45, decimals: 1)
                    ValueSlider(title: "Leaning walls", value: $model.adj.geometry.vertical).help("For buildings that lean back or fall forward")
                    ValueSlider(title: "Sideways", value: $model.adj.geometry.horizontal).help("For walls photographed from the side")
                }
                HStack(spacing: 6) {
                    IconButton(symbol: "rotate.left", help: "Turn left") { turn(-1) }
                    IconButton(symbol: "rotate.right", help: "Turn right") { turn(1) }
                    IconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Mirror") { model.mirror() }
                    IconButton(symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip upside down") { model.turnUpsideDown() }
                    Spacer()
                    Button("Reset") { model.newUndoStep(); model.adj.geometry = Geometry(); shape = "Free"; model.cropAspect = nil }
                        .buttonStyle(SmallButton()).disabled(model.adj.geometry.isIdentity)
                }
                if let p = model.photo {
                    let s = Engine.croppedSize(p.size, model.adj.geometry)
                    let long = max(s.width, s.height) / 300, short = min(s.width, s.height) / 300
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(Int(s.width)) × \(Int(s.height)) pixels").font(.system(size: 12)).monospacedDigit()
                        Text("Prints sharply up to \(String(format: "%.0f × %.0f", floor(short), floor(long))) inches").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    }
                }
                Button("Done") { model.tool = .edit }.buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.return, modifiers: [])
            }.padding(14)
        }
        .onAppear {
            if let s = model.photo?.size { let t = Engine.turnedSize(s, model.adj.geometry); portrait = t.height > t.width }
            shape = "Free"; model.cropAspect = nil
        }
    }

    private func apply() {
        guard let photo = model.photo, let ratio = Self.shapes.first(where: { $0.0 == shape })?.1 else { model.cropAspect = nil; return }
        let t = Engine.turnedSize(photo.size, model.adj.geometry)
        let aspect = ratio == 0 ? t.width / t.height : (portrait ? 1 / ratio : ratio)
        model.cropAspect = aspect
        // The largest crop of this shape that fits, centred on the current one.
        let c = model.adj.geometry.crop, a = aspect * t.height / t.width
        let w = min(1, a), h = w / a
        let cx = min(max(c.midX, w / 2), 1 - w / 2), cy = min(max(c.midY, h / 2), 1 - h / 2)
        model.newUndoStep()
        model.adj.geometry.crop = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }
    private func turn(_ d: Int) {
        model.newUndoStep()
        var g = model.adj.geometry
        // The mirror is applied after turning, so a mirrored photo turns the other way underneath.
        g.quarterTurns = (g.quarterTurns + (g.flipped ? -d : d) + 4) % 4
        let c = g.crop
        // What was the top is now a side, and the correction for leaning walls goes with it.
        (g.vertical, g.horizontal) = d > 0 ? (g.horizontal, -g.vertical) : (-g.horizontal, g.vertical)
        g.crop = d > 0 ? CGRect(x: 1 - c.maxY, y: c.minX, width: c.height, height: c.width) : CGRect(x: c.minY, y: 1 - c.maxX, width: c.height, height: c.width)
        model.adj.geometry = g
        if let a = model.cropAspect { model.cropAspect = 1 / a; portrait.toggle() }
    }
}

// MARK: - Text

struct FontChoice: Hashable { let name: String; let id: String }

enum Fonts {
    static let serif = [FontChoice(name: "Cormorant", id: "CormorantGaramond-Medium"), FontChoice(name: "Cormorant Capitals", id: "CormorantSC-Medium"),
                        FontChoice(name: "Bodoni Moda", id: "BodoniModa-Regular"), FontChoice(name: "Didot", id: "Didot"),
                        FontChoice(name: "Italiana", id: "Italiana-Regular"), FontChoice(name: "Cinzel", id: "Cinzel-Regular"),
                        FontChoice(name: "Gilda Display", id: "GildaDisplay-Regular"), FontChoice(name: "Forum", id: "Forum-Regular"),
                        FontChoice(name: "Tenor Sans", id: "TenorSans-Regular"), FontChoice(name: "Optima", id: "Optima-Regular")]
    static let script = [FontChoice(name: "Mrs Saint Delafield", id: "MrsSaintDelafield-Regular"), FontChoice(name: "Pinyon Script", id: "PinyonScript"),
                         FontChoice(name: "Great Vibes", id: "GreatVibes-Regular"), FontChoice(name: "Snell Roundhand", id: "SnellRoundhand")]
    static let hindi = [FontChoice(name: "Tiro Devanagari", id: "TiroDevanagariHindi-Regular"), FontChoice(name: "Rozha One", id: "RozhaOne-Regular")]
    static let curated = serif + script + hindi

    static func name(_ id: String) -> String { curated.first { $0.id == id }?.name ?? NSFont(name: id, size: 12)?.displayName ?? id }

    /// Makes the bundled fonts available to Photery only; nothing is installed on the Mac.
    static func register() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        CTFontManagerRegisterFontURLs(files.filter { $0.pathExtension == "ttf" } as CFArray, .process, true, nil)
    }
}

struct TextTemplate: Identifiable {
    let id: String
    let make: () -> [TextLayer]

    static func layer(_ text: String, _ font: String, size: Double, x: Double = 0.5, y: Double = 0.8, tracking: Double = 0, _ f: (inout TextLayer) -> Void = { _ in }) -> TextLayer {
        var t = TextLayer(text: text, font: font)
        t.size = size; t.x = x; t.y = y; t.tracking = tracking
        f(&t)
        return t
    }
    static let all: [TextTemplate] = [
        .init(id: "Couple names") { [layer("AARAV\n&\nMEERA", "CormorantGaramond-Medium", size: 0.115) { $0.lineSpacing = 98; $0.joinerScale = 58 }] },
        .init(id: "Names, large and small") { [layer("MEERA", "Italiana-Regular", size: 0.13, y: 0.755, tracking: 60), layer("AARAV", "Italiana-Regular", size: 0.085, y: 0.85, tracking: 60)] },
        .init(id: "Names apart") { [layer("AARAV", "BodoniModa-Regular", size: 0.10, x: 0.22, y: 0.52), layer("MEERA", "BodoniModa-Regular", size: 0.10, x: 0.78, y: 0.62)] },
        .init(id: "Names in Hindi") { [layer("आरव\nसंग\nमीरा", "TiroDevanagariHindi-Regular", size: 0.10) { $0.lineSpacing = 150; $0.joinerScale = 45 }] },
        .init(id: "Script title") { [layer("Happily ever after", "PinyonScript", size: 0.11)] },
        .init(id: "Date") { [layer("24 DECEMBER 2026", "TenorSans-Regular", size: 0.028, y: 0.92, tracking: 260) { $0.shadow = 15 }] },
        .init(id: "Studio signature") { [layer("Your Studio", "MrsSaintDelafield-Regular", size: 0.06, x: 0.12, y: 0.95) { $0.opacity = 85; $0.shadow = 10 }] },
        .init(id: "Plain text") { [layer("Your text", "CormorantGaramond-Medium", size: 0.08, y: 0.5)] },
    ]
}

struct TextPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Menu {
                    ForEach(TextTemplate.all) { t in
                        Button(t.id) {
                            let made = t.make()
                            model.newUndoStep()
                            model.adj.texts += made
                            model.selectedText = made.first?.id
                        }
                    }
                } label: { Label("Add Text", systemImage: "plus") }
                    .menuStyle(.button).buttonStyle(SmallButton(prominent: true)).menuIndicator(.hidden).fixedSize()

                if model.adj.texts.isEmpty {
                    Text("Add couple names, a date or your studio signature. Drag text on the photo to place it.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 4) {
                    ForEach(model.adj.texts) { t in
                        HStack(spacing: 4) {
                            Button { model.selectedText = t.id } label: {
                                Text(t.text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 12)).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 27).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            IconButton(symbol: "trash", help: "Delete this text") {
                                model.newUndoStep()
                                model.adj.texts.removeAll { $0.id == t.id }
                                if model.selectedText == t.id { model.selectedText = nil }
                            }
                        }
                        .padding(.leading, 9)
                        .background(model.selectedText == t.id ? Color(white: 0.32) : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                if let i = model.adj.texts.firstIndex(where: { $0.id == model.selectedText }) { editor(i) }
            }.padding(14)
        }
    }

    @ViewBuilder private func editor(_ i: Int) -> some View {
        // Read through a safe binding: the layer can disappear (undo, delete) while this view is still up.
        let id = model.adj.texts[i].id
        let t = Binding<TextLayer>(
            get: { model.adj.texts.first { $0.id == id } ?? TextLayer(text: "", font: "Didot") },
            set: { v in if let k = model.adj.texts.firstIndex(where: { $0.id == id }) { model.adj.texts[k] = v } })
        VStack(alignment: .leading, spacing: 11) {
            TextEditor(text: t.text).font(.system(size: 13)).scrollContentBackground(.hidden).padding(6)
                .frame(height: 78).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 6)).accessibilityLabel("Text")
            Menu {
                Picker("Classic", selection: t.font) { ForEach(Fonts.serif, id: \.id) { Text($0.name).font(.custom($0.id, size: 14)).tag($0.id) } }.pickerStyle(.inline)
                Picker("Script", selection: t.font) { ForEach(Fonts.script, id: \.id) { Text($0.name).tag($0.id) } }.pickerStyle(.inline)
                Picker("Hindi", selection: t.font) { ForEach(Fonts.hindi, id: \.id) { Text($0.name).tag($0.id) } }.pickerStyle(.inline)
                Menu("All fonts on this Mac") {
                    ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { f in
                        Button(f) { if let n = NSFontManager.shared.availableMembers(ofFontFamily: f)?.first?.first as? String { t.wrappedValue.font = n } }
                    }
                }
            } label: {
                HStack { Text(Fonts.name(t.wrappedValue.font)); Spacer(); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)) }.frame(maxWidth: .infinity)
            }.menuStyle(.button).buttonStyle(SmallButton()).menuIndicator(.hidden).accessibilityLabel("Font")
            HStack(spacing: 8) {
                Segments(options: [(TextLayer.Alignment.left, "Left"), (.center, "Centre"), (.right, "Right")], selection: t.alignment)
                ColorPicker("Text colour", selection: Binding(
                    get: { let c = t.wrappedValue.color; return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1) },
                    set: { v in
                        if let c = v.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, c.count >= 3 {
                            t.wrappedValue.color = RGBAColor(c[0], c[1], c[2])
                        }
                    }), supportsOpacity: false).labelsHidden()
            }
            ValueSlider(title: "Size", value: Binding(get: { t.wrappedValue.size * 100 }, set: { t.wrappedValue.size = $0 / 100 }), range: 1...50, rest: 9, decimals: 1, signed: false)
            ValueSlider(title: "Letter spacing", value: t.tracking, range: -100...400)
            ValueSlider(title: "Line spacing", value: t.lineSpacing, range: 50...200, rest: 90, signed: false)
            if t.wrappedValue.text.contains("\n") {
                Toggle("Tuck “&” between names", isOn: t.tuckJoiner).font(.system(size: 11.5)).toggleStyle(.checkbox)
                if t.wrappedValue.tuckJoiner { ValueSlider(title: "“&” size", value: t.joinerScale, range: 20...150, rest: 70, signed: false) }
            }
            ValueSlider(title: "Rotation", value: t.rotation, range: -180...180)
            ValueSlider(title: "Opacity", value: t.opacity, range: 0...100, rest: 100, signed: false)
            ValueSlider(title: "Shadow", value: t.shadow, range: 0...100, rest: 25, signed: false)
        }
    }
}
