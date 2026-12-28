import SwiftUI
import AppKit

/// Neutral greys only around the photo: a tinted interface would skew how you judge colour.
enum Theme {
    static let canvas = Color(white: 0.115)
    static let panel = Color(white: 0.155)
    static let raised = Color(white: 0.215)
    static let line = Color(white: 0.25)
    static let text = Color(white: 0.90)
    static let dim = Color(white: 0.63)
    static let accent = Color(red: 0.93, green: 0.29, blue: 0.48)
}

/// A slider that fills from its resting point, with a value you can type and a double-click reset.
struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var rest: Double = 0
    var decimals = 0
    var track: [Color]? = nil
    var signed = true

    @State private var editing = false
    @State private var draft = ""
    @State private var dragStart: Double?
    @FocusState private var focused: Bool

    private var label: String {
        let v = decimals == 0 ? String(Int(value.rounded())) : String(format: "%.\(decimals)f", value)
        return signed && range.lowerBound < 0 && value > 0 ? "+\(v)" : v
    }
    private func clean(_ v: Double) -> Double {
        let p = pow(10, Double(decimals)), r = (min(max(v, range.lowerBound), range.upperBound) * p).rounded() / p
        return r == 0 ? 0 : r
    }
    private func fraction(_ v: Double) -> CGFloat { CGFloat((v - range.lowerBound) / (range.upperBound - range.lowerBound)) }

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(value == rest ? Theme.dim : Theme.text)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { value = rest }
                    .help("Double-click to reset")
                Spacer()
                if editing {
                    TextField("", text: $draft).textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 52)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { editing = false }
                        .onChange(of: focused) { _, f in if !f && editing { commit() } }
                } else {
                    Text(label).monospacedDigit().foregroundStyle(value == rest ? Theme.dim : Theme.text)
                        .frame(minWidth: 36, alignment: .trailing).contentShape(Rectangle())
                        .onTapGesture { draft = label.replacingOccurrences(of: "+", with: ""); editing = true; focused = true }
                        .help("Click to type a value")
                }
            }
            GeometryReader { g in
                let w = g.size.width, x = fraction(value) * w, r = fraction(rest) * w
                ZStack(alignment: .leading) {
                    if let track {
                        Capsule().fill(LinearGradient(colors: track, startPoint: .leading, endPoint: .trailing)).frame(height: 4)
                    } else {
                        Capsule().fill(Color(white: 0.31)).frame(height: 3)
                        Capsule().fill(Color(white: 0.78)).frame(width: abs(x - r), height: 3).offset(x: min(x, r))
                    }
                    Circle().fill(Color(white: 0.93)).frame(width: 13, height: 13)
                        .overlay(Circle().stroke(.black.opacity(0.45), lineWidth: 1))
                        .offset(x: x - 6.5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    if dragStart == nil {
                        // Clicking the knob drags it from where it is; clicking the track jumps there.
                        dragStart = abs(d.startLocation.x - x) < 11 ? value : clean(range.lowerBound + d.startLocation.x / w * (range.upperBound - range.lowerBound))
                    }
                    let slow = NSEvent.modifierFlags.contains(.shift) ? 0.2 : 1.0
                    let next = clean(dragStart! + d.translation.width / w * (range.upperBound - range.lowerBound) * slow)
                    if next != value { value = next }
                }.onEnded { _ in dragStart = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = rest })
            }
            .frame(height: 16)
        }
        .font(.system(size: 11.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(label)
        .accessibilityAdjustableAction { d in
            let s = (range.upperBound - range.lowerBound) / 40
            value = clean(value + (d == .increment ? s : -s))
        }
    }
    private func commit() {
        if let v = Double(draft.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) { value = clean(v) }
        editing = false
    }
}

/// A titled, foldable group. Remembers whether it was open.
struct PanelSection<Content: View>: View {
    let title: String
    let changed: Bool
    let reset: () -> Void
    @ViewBuilder let content: () -> Content
    @AppStorage private var open: Bool

    init(_ title: String, open: Bool = true, changed: Bool, reset: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.changed = changed; self.reset = reset; self.content = content
        _open = AppStorage(wrappedValue: open, "section.\(title)")
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.dim)
                        Text(title).font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint(open ? "Folds this section" : "Opens this section")
                if changed {
                    Button("Reset", action: reset).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
            }
            .frame(height: 34)
            if open { VStack(spacing: 9) { content() }.padding(.bottom, 14) }
        }
        .padding(.horizontal, 14)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}

struct Segments<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    /// Longer words get more room, so that many fit.
    var tight = false
    var body: some View {
        HStack(spacing: tight ? 1 : 2) {
            ForEach(options, id: \.0) { o in
                Button { selection = o.0 } label: {
                    Text(o.1).font(.system(size: 11.5, weight: selection == o.0 ? .semibold : .regular)).lineLimit(1).fixedSize(horizontal: tight, vertical: false).padding(.horizontal, tight ? 3 : 0)
                        .frame(maxWidth: .infinity).frame(height: 24)
                        .foregroundStyle(selection == o.0 ? Theme.text : Theme.dim)
                        .background(selection == o.0 ? Color(white: 0.32) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == o.0 ? .isSelected : [])
            }
        }
        .padding(2).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SmallButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12, weight: prominent ? .semibold : .regular)).lineLimit(1)
            .padding(.horizontal, 10).frame(height: 26)
            .foregroundStyle(prominent ? .white : Theme.text)
            .background(prominent ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 6))
            .brightness(c.isPressed ? -0.08 : 0).opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

struct IconButton: View {
    let symbol: String, help: String
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 28, height: 26)
                .foregroundStyle(active ? Theme.accent : Theme.text).opacity(enabled ? 1 : 0.35)
                .background(active ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

/// A dropdown that shows every choice at once: while its list is open and the pointer or the arrow keys go through it, and when one scrolls over it.
struct LiveMenu: NSViewRepresentable {
    let name: String, titles: [String], chosen: Int
    let step: (Int) -> Void, show: (Int) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> Menu {
        let b = Menu(frame: .zero, pullsDown: false)
        b.font = .systemFont(ofSize: 12)
        b.addItems(withTitles: titles); b.setAccessibilityLabel(name)
        b.target = context.coordinator; b.action = #selector(Coordinator.pick)
        b.menu?.delegate = context.coordinator
        b.setContentHuggingPriority(.init(1), for: .horizontal)
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return b
    }
    func updateNSView(_ b: Menu, context: Context) {
        context.coordinator.menu = self; b.step = step
        if context.coordinator.before == nil { b.selectItem(at: chosen) }
    }

    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var menu: LiveMenu
        /// What was chosen when the list opened.
        var before: Int?
        init(_ m: LiveMenu) { menu = m }
        func menuWillOpen(_ m: NSMenu) { before = menu.chosen }
        func menu(_ m: NSMenu, willHighlight i: NSMenuItem?) { if before != nil, let i { menu.show(m.index(of: i)) } }
        func menuDidClose(_ m: NSMenu) {
            // A choice is reported right after this. Only without one, the earlier film comes back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in if let b = before { before = nil; menu.show(b) } }
        }
        @objc func pick(_ b: NSPopUpButton) { before = nil; menu.show(b.indexOfSelectedItem) }
    }

    final class Menu: NSPopUpButton {
        var step: (Int) -> Void = { _ in }
        private var rest: CGFloat = 0
        /// One step for every notch of the wheel, or every finger's width on the trackpad.
        override func scrollWheel(with e: NSEvent) {
            if e.phase == .began { rest = 0 }
            // Without the coasting after a swipe, or it would run past what one was looking for.
            guard e.momentumPhase.isEmpty, abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX), e.scrollingDeltaY != 0 else { return }
            guard e.hasPreciseScrollingDeltas else { step(e.scrollingDeltaY < 0 ? 1 : -1); return }
            rest += e.scrollingDeltaY
            while abs(rest) >= 22 { let d = rest < 0 ? 1 : -1; step(d); rest += CGFloat(d) * 22 }
        }
    }
}
