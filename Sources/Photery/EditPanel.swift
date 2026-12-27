import SwiftUI
import PhoteryCore

struct EditPanel: View {
    @Bindable var model: AppModel
    @State private var mixerMode = 1
    private let d = Adjustments()

    private func changed(_ paths: [KeyPath<Adjustments, Double>]) -> Bool { paths.contains { model.adj[keyPath: $0] != d[keyPath: $0] } }
    private func reset(_ paths: [WritableKeyPath<Adjustments, Double>]) {
        model.newUndoStep()
        var a = model.adj
        for p in paths { a[keyPath: p] = d[keyPath: p] }
        model.adj = a
    }

    private static let light: [WritableKeyPath<Adjustments, Double>] = [\.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks]
    private static let color: [WritableKeyPath<Adjustments, Double>] = [\.temperature, \.tint, \.vibrance, \.saturation, \.skinTone]
    private static let presence: [WritableKeyPath<Adjustments, Double>] = [\.texture, \.clarity, \.dehaze]
    private static let detail: [WritableKeyPath<Adjustments, Double>] = [\.sharpenAmount, \.sharpenRadius, \.sharpenMasking, \.noiseLuminance, \.noiseColor, \.defringe]
    private static let effects: [WritableKeyPath<Adjustments, Double>] = [\.fade, \.glow, \.vignette, \.vignetteMidpoint, \.vignetteFeather, \.grain, \.grainSize]

    var body: some View {
        ScrollViewReader { reader in
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button("Auto") { model.auto() }.buttonStyle(SmallButton()).help("Balance the light automatically")
                    Button("Save Preset…") { model.askPresetName = true }.buttonStyle(SmallButton()).disabled(model.adj.isUntouched)
                    Spacer()
                    Button("Reset All") { model.resetAll() }.buttonStyle(SmallButton()).disabled(model.adj.isUntouched)
                }.padding(.horizontal, 14).padding(.top, 10)
                VersionRow(model: model).padding(.horizontal, 14).padding(.vertical, 10).overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

                PanelSection("Light", changed: changed(Self.light), reset: { reset(Self.light) }) {
                    ValueSlider(title: "Exposure", value: $model.adj.exposure, range: -5...5, decimals: 2)
                    ValueSlider(title: "Contrast", value: $model.adj.contrast)
                    ValueSlider(title: "Highlights", value: $model.adj.highlights)
                    ValueSlider(title: "Shadows", value: $model.adj.shadows)
                    ValueSlider(title: "Whites", value: $model.adj.whites)
                    ValueSlider(title: "Blacks", value: $model.adj.blacks)
                }
                PanelSection("Colour", changed: changed(Self.color) || model.adj.mono != nil, reset: { reset(Self.color); model.adj.mono = nil }) {
                    HStack {
                        Text("Black and white").font(.system(size: 11.5)).foregroundStyle(model.adj.mono == nil ? Theme.dim : Theme.text)
                        Spacer()
                        Toggle("Black and white", isOn: Binding(get: { model.adj.mono != nil }, set: { model.newUndoStep(); model.adj.mono = $0 ? MonoFilter.none : nil })).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Theme.accent)
                    }
                    if let f = model.adj.mono { filters(f) }
                    HStack {
                        Text("White balance").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                        Spacer()
                        Button { model.pickingWhite.toggle() } label: {
                            Label(model.pickingWhite ? "Click something grey" : "Picker", systemImage: "eyedropper")
                        }.buttonStyle(SmallButton(prominent: model.pickingWhite)).help("Click something that should be white or grey (W)")
                    }
                    ValueSlider(title: "Temperature", value: $model.adj.temperature, track: [Color(red: 0.25, green: 0.45, blue: 0.85), Color(white: 0.6), Color(red: 0.95, green: 0.72, blue: 0.2)])
                    ValueSlider(title: "Tint", value: $model.adj.tint, track: [Color(red: 0.3, green: 0.7, blue: 0.35), Color(white: 0.6), Color(red: 0.8, green: 0.3, blue: 0.7)])
                    if model.adj.mono == nil {
                        ValueSlider(title: "Vibrance", value: $model.adj.vibrance)
                        ValueSlider(title: "Saturation", value: $model.adj.saturation)
                        ValueSlider(title: "Skin tone", value: $model.adj.skinTone, track: [Color(red: 0.88, green: 0.52, blue: 0.50), Color(red: 0.85, green: 0.62, blue: 0.48), Color(red: 0.84, green: 0.70, blue: 0.40)])
                            .help("Moves only skin colours: towards pink on the left, towards gold on the right")
                    }
                }
                PanelSection("Presence", changed: changed(Self.presence), reset: { reset(Self.presence) }) {
                    ValueSlider(title: "Texture", value: $model.adj.texture)
                    ValueSlider(title: "Clarity", value: $model.adj.clarity)
                    ValueSlider(title: "Dehaze", value: $model.adj.dehaze)
                }
                PanelSection("Curve", open: false, changed: !model.adj.curve.isIdentity, reset: { model.newUndoStep(); model.adj.curve = ToneCurves() }) {
                    CurveEditor(curves: $model.adj.curve, histogram: model.histogram)
                }
                PanelSection("Colour mixer", open: false, changed: !model.adj.mixer.isIdentity, reset: { model.newUndoStep(); model.adj.mixer = ColorMixer() }) {
                    Segments(options: [(0, "Hue"), (1, "Saturation"), (2, "Brightness")], selection: $mixerMode)
                    ForEach(MixerBand.allCases, id: \.self) { b in
                        ValueSlider(title: b.name, value: mixer(b), track: mixerTrack(b))
                    }
                }
                PanelSection("Colour grading", open: false, changed: !model.adj.grading.isIdentity || model.adj.grading.balance != 0,
                             reset: { model.newUndoStep(); model.adj.grading = ColorGrading() }) {
                    HStack(alignment: .top, spacing: 10) {
                        GradeWheelView(title: "Shadows", wheel: $model.adj.grading.shadows)
                        GradeWheelView(title: "Midtones", wheel: $model.adj.grading.midtones)
                        GradeWheelView(title: "Highlights", wheel: $model.adj.grading.highlights)
                    }
                    ValueSlider(title: "Shadow brightness", value: $model.adj.grading.shadows.luminance)
                    ValueSlider(title: "Midtone brightness", value: $model.adj.grading.midtones.luminance)
                    ValueSlider(title: "Highlight brightness", value: $model.adj.grading.highlights.luminance)
                    ValueSlider(title: "Balance", value: $model.adj.grading.balance)
                }
                PanelSection("Detail", open: false, changed: changed(Self.detail), reset: { reset(Self.detail) }) {
                    ValueSlider(title: "Sharpening", value: $model.adj.sharpenAmount, range: 0...150)
                    ValueSlider(title: "Radius", value: $model.adj.sharpenRadius, range: 0.5...3, rest: 1, decimals: 1)
                    ValueSlider(title: "Protect smooth areas", value: $model.adj.sharpenMasking, range: 0...100, rest: 20)
                    HStack {
                        Text("Noise").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                        Spacer()
                        if model.cleaning { ProgressView().controlSize(.small) }
                        Button("Auto") { model.autoNoise() }.buttonStyle(SmallButton()).disabled(model.cleaning).help("Measures the noise of this photo and removes it. Fine detail stays")
                    }.padding(.top, 4)
                    ValueSlider(title: "Noise reduction", value: $model.adj.noiseLuminance, range: 0...100)
                    ValueSlider(title: "Colour noise reduction", value: $model.adj.noiseColor, range: 0...100)
                    ValueSlider(title: "Remove colour fringes", value: $model.adj.defringe, range: 0...100).help("Purple and green lines along bright edges, such as branches against the sky")
                    Text("Double-click the photo to judge these at 100%.").font(.system(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                }
                LensPanel(model: model)
                SkyPanel(model: model)
                PanelSection("Effects", open: false, changed: changed(Self.effects), reset: { reset(Self.effects) }) {
                    ValueSlider(title: "Fade", value: $model.adj.fade, range: 0...100).help("Lifts the blacks for a soft, matt film look")
                    ValueSlider(title: "Glow", value: $model.adj.glow, range: 0...100)
                    ValueSlider(title: "Vignette", value: $model.adj.vignette)
                    if model.adj.vignette != 0 {
                        ValueSlider(title: "Vignette midpoint", value: $model.adj.vignetteMidpoint, range: 0...100, rest: 50)
                        ValueSlider(title: "Vignette feather", value: $model.adj.vignetteFeather, range: 0...100, rest: 60)
                    }
                    ValueSlider(title: "Grain", value: $model.adj.grain, range: 0...100)
                    if model.adj.grain > 0 { ValueSlider(title: "Grain size", value: $model.adj.grainSize, range: 0...100, rest: 30) }
                }
            }
        }
        // Another part of the app wants to show one of the sections. It is open only a moment later.
        .onChange(of: model.scrollTo, initial: true) { _, to in
            guard let to else { return }
            Task { try? await Task.sleep(for: .milliseconds(80)); withAnimation { reader.scrollTo(to, anchor: .top) }; model.scrollTo = nil }
        }
        }
    }

    /// Coloured glass in front of black-and-white film.
    private func filters(_ now: MonoFilter) -> some View {
        HStack(spacing: 7) {
            Text("Filter").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
            Spacer()
            ForEach(MonoFilter.allCases, id: \.self) { f in
                let c: Color = switch f { case .none: Color(white: 0.55); case .yellow: Color(red: 0.95, green: 0.82, blue: 0.25); case .orange: Color(red: 0.95, green: 0.58, blue: 0.2); case .red: Color(red: 0.86, green: 0.24, blue: 0.2); case .green: Color(red: 0.36, green: 0.68, blue: 0.35); case .blue: Color(red: 0.3, green: 0.47, blue: 0.9) }
                Button { model.newUndoStep(); model.adj.mono = f } label: {
                    Circle().fill(c).frame(width: 18, height: 18).overlay(Circle().strokeBorder(.white, lineWidth: now == f ? 2 : 0)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(["No filter", "Yellow: slightly darker skies", "Orange: smooth skin, darker skies", "Red: bright skin, dramatic skies", "Green: brighter leaves, richer skin", "Blue: darker skin, misty distance"][MonoFilter.allCases.firstIndex(of: f)!]).accessibilityLabel(f.name).accessibilityAddTraits(now == f ? .isSelected : [])
            }
        }
    }
    private func mixer(_ b: MixerBand) -> Binding<Double> {
        let i = b.rawValue
        switch mixerMode {
        case 0: return $model.adj.mixer.hue[i]
        case 1: return $model.adj.mixer.saturation[i]
        default: return $model.adj.mixer.luminance[i]
        }
    }
    private func mixerTrack(_ b: MixerBand) -> [Color] {
        func c(_ h: Double, _ C: Double, _ L: Double) -> Color {
            let v = ColorMath.displayColor(lightness: L, chroma: C, hue: h)
            return Color(red: v.x, green: v.y, blue: v.z)
        }
        switch mixerMode {
        case 0: return [c(b.hue - 30, 0.13, 0.68), c(b.hue, 0.13, 0.68), c(b.hue + 30, 0.13, 0.68)]
        case 1: return [c(b.hue, 0, 0.62), c(b.hue, 0.08, 0.65), c(b.hue, 0.17, 0.68)]
        default: return [c(b.hue, 0.09, 0.35), c(b.hue, 0.13, 0.62), c(b.hue, 0.09, 0.88)]
        }
    }
}

// MARK: - Versions

/// Several sets of edits for the same photo, such as one in colour and one in black and white.
struct VersionRow: View {
    @Bindable var model: AppModel
    @State private var renaming: Int?
    @State private var name = ""
    var body: some View {
        let v = model.versions
        HStack(spacing: 6) {
            if v.names.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(Array(v.names.enumerated()), id: \.offset) { n, t in
                            Button(t) { model.showVersion(n) }.buttonStyle(.plain).font(.system(size: 11.5, weight: n == v.active ? .semibold : .regular)).lineLimit(1)
                                .foregroundStyle(n == v.active ? Theme.text : Theme.dim).padding(.horizontal, 9).frame(height: 24)
                                .background(n == v.active ? Color(white: 0.34) : Theme.raised, in: RoundedRectangle(cornerRadius: 5)).accessibilityAddTraits(n == v.active ? .isSelected : [])
                                .contextMenu { Button("Rename…") { name = t; renaming = n }; Button("Delete…", role: .destructive) { model.removeVersion(n) } }
                        }
                    }
                }.scrollIndicators(.never)
            } else { Text("Versions").font(.system(size: 11.5)).foregroundStyle(Theme.dim); Spacer() }
            Menu {
                Button("Copy of This Version") { model.addVersion(.same) }
                Button("Black-and-White Copy") { model.addVersion(.mono) }
                Button("Version Without Edits") { model.addVersion(.blank) }
            } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 28, height: 24).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
                .help("Keep another version of this photo's edits, for example one in black and white").accessibilityLabel("New version")
        }
        .frame(height: 24)
        .alert("Rename version", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") { if let n = renaming { model.renameVersion(n, name) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}

// MARK: - Histogram

struct HistogramView: View {
    let data: [[Float]]
    var body: some View {
        Canvas { g, s in
            guard data.count == 3 else { return }
            g.blendMode = .screen
            for (c, color) in zip(0..<3, [Color(red: 0.85, green: 0.22, blue: 0.2), Color(red: 0.2, green: 0.68, blue: 0.3), Color(red: 0.22, green: 0.4, blue: 0.95)]) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: s.height))
                for i in 0..<256 { p.addLine(to: CGPoint(x: CGFloat(i) / 255 * s.width, y: s.height - CGFloat(data[c][i]) * (s.height - 3))) }
                p.addLine(to: CGPoint(x: s.width, y: s.height)); p.closeSubpath()
                g.fill(p, with: .color(color))
            }
        }
        .accessibilityLabel("Histogram")
    }
}

// MARK: - Curve

struct CurveEditor: View {
    @Binding var curves: ToneCurves
    let histogram: [[Float]]
    @State private var channel = 0
    @State private var dragging: Int?

    private var path: WritableKeyPath<ToneCurves, [CurvePoint]> { [\.master, \.red, \.green, \.blue][channel] }
    private var color: Color { [Color(white: 0.92), Color(red: 1, green: 0.4, blue: 0.38), Color(red: 0.4, green: 0.85, blue: 0.45), Color(red: 0.45, green: 0.6, blue: 1)][channel] }

    var body: some View {
        VStack(spacing: 8) {
            Segments(options: [(0, "All"), (1, "Red"), (2, "Green"), (3, "Blue")], selection: $channel)
            GeometryReader { geo in
                let s = geo.size
                let points = curves[keyPath: path]
                ZStack {
                    HistogramView(data: histogram).opacity(0.22)
                    Path { p in
                        for i in 1..<4 {
                            let f = CGFloat(i) / 4
                            p.move(to: CGPoint(x: f * s.width, y: 0)); p.addLine(to: CGPoint(x: f * s.width, y: s.height))
                            p.move(to: CGPoint(x: 0, y: f * s.height)); p.addLine(to: CGPoint(x: s.width, y: f * s.height))
                        }
                    }.stroke(Color(white: 0.24), lineWidth: 1)
                    Path { p in
                        let c = MonotoneCurve(points)
                        for i in 0...100 {
                            let x = Double(i) / 100, q = CGPoint(x: x * s.width, y: (1 - c(x)) * s.height)
                            i == 0 ? p.move(to: q) : p.addLine(to: q)
                        }
                    }.stroke(color, lineWidth: 1.6)
                    ForEach(points.indices, id: \.self) { i in
                        Circle().fill(dragging == i ? Theme.accent : color).frame(width: 9, height: 9)
                            .position(x: points[i].x * s.width, y: (1 - points[i].y) * s.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    var pts = curves[keyPath: path]
                    let x = Double(d.location.x / s.width), y = min(max(1 - Double(d.location.y / s.height), 0), 1)
                    if dragging == nil {
                        if let hit = pts.indices.min(by: { dist(pts[$0], d.startLocation, s) < dist(pts[$1], d.startLocation, s) }), dist(pts[hit], d.startLocation, s) < 14 { dragging = hit }
                        else {
                            guard pts.count < 12 else { return }
                            let n = pts.firstIndex { $0.x > x } ?? pts.count
                            pts.insert(CurvePoint(min(max(x, 0), 1), y), at: n)
                            dragging = n
                        }
                    }
                    guard let i = dragging, pts.indices.contains(i) else { return }
                    let lo = i == 0 ? 0 : pts[i - 1].x + 0.015, hi = i == pts.count - 1 ? 1 : pts[i + 1].x - 0.015
                    guard lo <= hi else { return }
                    pts[i] = CurvePoint(min(max(x, lo), hi), y)
                    curves[keyPath: path] = pts
                }.onEnded { d in
                    // Dragging a point well outside the box removes it.
                    let out = d.location.x < -24 || d.location.y < -24 || d.location.x > s.width + 24 || d.location.y > s.height + 24
                    if out, let i = dragging, i > 0, i < curves[keyPath: path].count - 1 { curves[keyPath: path].remove(at: i) }
                    dragging = nil
                })
            }
            .aspectRatio(1, contentMode: .fit)
            .background(Color(white: 0.11))
            Text("Click to add a point. Drag a point out of the box to remove it.").font(.system(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func dist(_ p: CurvePoint, _ q: CGPoint, _ s: CGSize) -> CGFloat { hypot(p.x * s.width - q.x, (1 - p.y) * s.height - q.y) }
}

// MARK: - Colour wheel

struct GradeWheelView: View {
    let title: String
    @Binding var wheel: GradeWheel

    private static let colors: [Color] = (0...24).map { i in
        let v = ColorMath.displayColor(lightness: 0.70, chroma: 0.13, hue: Double(i) * 15)
        return Color(red: v.x, green: v.y, blue: v.z)
    }

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { g in
                let r = g.size.width / 2, h = wheel.hue * .pi / 180, k = wheel.amount / 100 * (r - 7)
                ZStack {
                    // Angles run anticlockwise like the colour maths, so the wheel is mirrored top to bottom.
                    Circle().fill(AngularGradient(colors: Self.colors, center: .center)).scaleEffect(y: -1)
                    Circle().fill(RadialGradient(colors: [Color(white: 0.42), Color(white: 0.42).opacity(0)], center: .center, startRadius: 0, endRadius: r))
                    Circle().fill(.white).frame(width: 11, height: 11).overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1))
                        .position(x: r + k * cos(h), y: r - k * sin(h))
                }
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let x = d.location.x - r, y = r - d.location.y
                    var a = atan2(y, x) * 180 / .pi
                    if a < 0 { a += 360 }
                    wheel.hue = a.rounded()
                    wheel.amount = min(100, (hypot(x, y) / (r - 7) * 100).rounded())
                })
                .simultaneousGesture(TapGesture(count: 2).onEnded { wheel.hue = 0; wheel.amount = 0 })
            }.aspectRatio(1, contentMode: .fit)
            Text(title).font(.system(size: 11)).foregroundStyle(wheel.amount == 0 ? Theme.dim : Theme.text)
        }
        .help("Drag to tint. Double-click to clear.")
        .accessibilityElement().accessibilityLabel("\(title) tint").accessibilityValue("Hue \(Int(wheel.hue)), amount \(Int(wheel.amount))")
    }
}
