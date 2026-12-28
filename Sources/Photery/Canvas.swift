import SwiftUI
import MetalKit
import PhoteryCore

/// Draws the photo with Metal. Only redraws when something changed.
struct CanvasView: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> PhotoView { PhotoView(model: model) }
    func updateNSView(_ v: PhotoView, context: Context) { v.needsDisplay = true }
}

final class PhotoView: MTKView {
    let model: AppModel
    private var dragOrigin: (CGPoint, CGSize)?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero, device: Engine.shared.gpu.device)
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = .rgba16Float
        colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        model.redrawCanvas = { [weak self] in self?.needsDisplay = true }
        model.takeKeys = { [weak self] in if let w = self?.window, w.firstResponder is NSText { w.makeFirstResponder(self) } }
        setAccessibilityLabel("Photo")
    }
    required init(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Start with the photo in focus, so single-key shortcuts work and no button looks selected.
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateSize() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); updateSize() }
    private func updateSize() {
        let b = window?.backingScaleFactor ?? 2, s = bounds.size
        guard s != model.canvasSize || b != model.backing else { return }
        // Not during a layout pass: SwiftUI is reading these values.
        DispatchQueue.main.async { [self] in model.canvasSize = s; model.backing = b; needsDisplay = true }
    }

    override func draw(_ dirty: NSRect) {
        guard let drawable = currentDrawable else {
            // All buffers are on their way to the screen. Without another try, the newest edit would stay invisible.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.needsDisplay = true }
            return
        }
        let t0 = CACurrentMediaTime()
        guard let photo = model.photo, bounds.width > 1 else { clear(drawable); return }
        do {
            let pass = try paint(photo, on: drawable.texture)
            pass.buffer.present(drawable)
            pass.buffer.commit()
            if ProcessInfo.processInfo.environment["PHOTERY_TIMING"] != nil {
                pass.buffer.waitUntilCompleted()
                print(String(format: "frame %.1f ms", (CACurrentMediaTime() - t0) * 1000), pass.buffer.error.map { "\($0)" } ?? ""); fflush(stdout)
            }
        } catch { model.say(error.localizedDescription) }
    }
    private func paint(_ photo: Photo, on texture: MTLTexture) throws -> Pass {
        let b = window?.backingScaleFactor ?? model.backing, a = model.displayed, r = model.imageRect
        var rect = CGRect(x: (r.minX * b).rounded(), y: (r.minY * b).rounded(), width: (r.width * b).rounded(), height: (r.height * b).rounded())
        let need = r.width * b / Engine.croppedSize(photo.size, a.geometry).width          // screen pixels per photo pixel
        let copy = photo.copy(for: need, exact: model.zoom == nil || model.tool == .crop)
        if copy == nil { model.needFull() }
        let base = copy ?? photo.screen, level = Engine.croppedSize(base.size, a.geometry)
        // Rounding can differ by a pixel. Matching the copy exactly avoids a pointless resize.
        if abs(level.width - rect.width) < 2 && abs(level.height - rect.height) < 2 { rect.size = level }
        // The preview uses the export colour space, so deep reds look here as they will in the file.
        let pass = try Engine.shared.present(photo, a, base: base, rect: rect, on: texture, space: model.export.space, clipping: model.showClipping, grey: 0.115, showMask: model.tool == .retouch && model.showMask && !model.showBefore,
                                             overlay: model.tool == .masks && model.showMaskArea && !model.showBefore ? model.selectedMask : nil,
                                             before: model.splitX.map { x in var o = Adjustments(); o.geometry = a.geometry; return (o, x * b) })
        if !photo.isPrepared(a) { model.needMasks() }
        return pass
    }
    /// What the canvas shows, as a picture. For checks while the screen is locked.
    func picture() -> CGImage? {
        let b = window?.backingScaleFactor ?? 2, w = Int(bounds.width * b), h = Int(bounds.height * b), d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(w, 1), height: max(h, 1), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        guard let photo = model.photo, let t = device?.makeTexture(descriptor: d), let pass = try? paint(photo, on: t), (try? pass.finish()) != nil else { return nil }
        var v = [Float16](repeating: 0, count: w * h * 4)
        t.getBytes(&v, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let px = v.map { UInt8(min(max(Float($0), 0), 1) * 255 + 0.5) }
        return CGDataProvider(data: Data(px) as CFData).flatMap { CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent) }
    }
    private func clear(_ d: CAMetalDrawable) {
        let r = MTLRenderPassDescriptor()
        r.colorAttachments[0].texture = d.texture; r.colorAttachments[0].loadAction = .clear
        r.colorAttachments[0].clearColor = MTLClearColor(red: 0.115, green: 0.115, blue: 0.115, alpha: 1)
        guard let c = Engine.shared.gpu.queue.makeCommandBuffer(), let e = c.makeRenderCommandEncoder(descriptor: r) else { return }
        e.endEncoding(); c.present(d); c.commit()
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) {
            model.setZoom((model.zoom ?? model.fitZoom) * exp(e.scrollingDeltaY * 0.01), around: point(e))
        } else if model.zoom != nil {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            pan(to: CGSize(width: model.pan.width + e.scrollingDeltaX * k, height: model.pan.height + e.scrollingDeltaY * k))
        }
    }
    override func magnify(with e: NSEvent) {
        model.setZoom((model.zoom ?? model.fitZoom) * (1 + e.magnification), around: point(e))
    }
    /// Keeps the stored position inside the reachable area, so reversing direction responds at once.
    private func pan(to p: CGSize) {
        let r = model.imageRect, c = model.canvasSize
        let mx = max(0, (r.width - c.width) / 2 + 20), my = max(0, (r.height - c.height) / 2 + 20)
        model.pan = CGSize(width: min(max(p.width, -mx), mx), height: min(max(p.height, -my), my))
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); model.arrows = .both
        let p = point(e)
        if model.pickingWhite {
            let r = model.imageRect
            if r.contains(p) { model.pickWhite(at: CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)) }
            return
        }
        if model.pickingFocus {
            let r = model.imageRect
            if r.contains(p) { model.pickFocus(at: CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)) }
            return
        }
        if model.shapes, !model.showBefore, !spaceDown { model.shapeDown(p); return }
        if model.paints, !model.showBefore, !spaceDown { model.brushDown(p, erase: e.modifierFlags.contains(.option)); return }
        if e.clickCount == 2 { model.toggleZoom(at: p); return }
        if model.tool == .text { model.selectedText = nil }
        dragOrigin = (p, model.pan)
    }
    override func mouseDragged(with e: NSEvent) {
        if model.shapes, dragOrigin == nil { model.shapeMove(point(e)); return }
        if model.paints, dragOrigin == nil { model.brushMove(point(e)); return }
        guard let (start, origin) = dragOrigin, model.zoom != nil else { return }
        let p = point(e)
        pan(to: CGSize(width: origin.width + p.x - start.x, height: origin.height + p.y - start.y))
    }
    override func mouseUp(with e: NSEvent) {
        if model.shapes, dragOrigin == nil { model.shapeUp() } else if model.paints, dragOrigin == nil { model.brushUp() }
        dragOrigin = nil
    }
    /// Holding Space moves the photo instead of painting.
    private var spaceDown: Bool { CGEventSource.keyState(.combinedSessionState, key: 49) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { if model.paints { model.brushAt = point(e) } }
    override func mouseExited(with e: NSEvent) { model.brushAt = nil }
    override func resetCursorRects() {
        if model.pickingWhite || model.pickingFocus { addCursorRect(bounds, cursor: .crosshair) }
    }
}

// MARK: - Crop handles

struct CropOverlay: View {
    @Bindable var model: AppModel
    @State private var start: CGRect?

    var body: some View {
        let frame = model.imageRect
        let c = model.adj.geometry.crop
        let r = CGRect(x: frame.minX + c.minX * frame.width, y: frame.minY + c.minY * frame.height, width: c.width * frame.width, height: c.height * frame.height)
        ZStack(alignment: .topLeading) {
            Path { p in p.addRect(frame); p.addRect(r) }.fill(.black.opacity(0.6), style: FillStyle(eoFill: true)).allowsHitTesting(false)
            Path { p in
                for i in 1..<3 {
                    let f = CGFloat(i) / 3
                    p.move(to: CGPoint(x: r.minX + r.width * f, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width * f, y: r.maxY))
                    p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * f)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * f))
                }
            }.stroke(.white.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false)
            Rectangle().stroke(.white, lineWidth: 1).frame(width: r.width, height: r.height)
                .contentShape(Rectangle()).offset(x: r.minX, y: r.minY)
                .gesture(drag(frame) { s, d in
                    CGRect(x: min(max(s.minX + d.width, 0), 1 - s.width), y: min(max(s.minY + d.height, 0), 1 - s.height), width: s.width, height: s.height)
                })
            ForEach(0..<8, id: \.self) { i in
                let h = [(0, 0), (0.5, 0), (1, 0), (1, 0.5), (1, 1), (0.5, 1), (0, 1), (0, 0.5)][i]
                let corner = i % 2 == 0
                RoundedRectangle(cornerRadius: 2).fill(.white)
                    .frame(width: corner ? 12 : (h.1 == 0.5 ? 5 : 24), height: corner ? 12 : (h.1 == 0.5 ? 24 : 5))
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .frame(width: 30, height: 30).contentShape(Rectangle())
                    .offset(x: r.minX + r.width * h.0 - 15, y: r.minY + r.height * h.1 - 15)
                    .gesture(drag(frame) { s, d in resize(s, d, h.0, h.1, frame) })
            }
        }
    }
    private func drag(_ frame: CGRect, _ f: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in
            if start == nil { start = model.adj.geometry.crop; model.newUndoStep() }
            model.adj.geometry.crop = f(start!, CGSize(width: d.translation.width / frame.width, height: d.translation.height / frame.height))
        }.onEnded { _ in start = nil }
    }
    private func resize(_ s: CGRect, _ d: CGSize, _ hx: CGFloat, _ hy: CGFloat, _ frame: CGRect) -> CGRect {
        let least: CGFloat = 0.04
        var x0 = s.minX, x1 = s.maxX, y0 = s.minY, y1 = s.maxY
        if hx == 0 { x0 = min(max(x0 + d.width, 0), x1 - least) }
        if hx == 1 { x1 = max(min(x1 + d.width, 1), x0 + least) }
        if hy == 0 { y0 = min(max(y0 + d.height, 0), y1 - least) }
        if hy == 1 { y1 = max(min(y1 + d.height, 1), y0 + least) }
        guard let aspect = model.cropAspect else { return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }
        // Keep the shape, anchored on the side or corner opposite the handle.
        let a = CGFloat(aspect) * frame.height / frame.width            // in fractions of the photo
        var w = x1 - x0, h = y1 - y0
        if hy == 0.5 { h = w / a } else if hx == 0.5 { w = h * a } else if w / h > a { h = w / a } else { w = h * a }
        let ax = hx == 0 ? s.maxX : (hx == 1 ? s.minX : s.midX), ay = hy == 0 ? s.maxY : (hy == 1 ? s.minY : s.midY)
        let roomX = hx == 0 ? ax : (hx == 1 ? 1 - ax : 2 * min(ax, 1 - ax)), roomY = hy == 0 ? ay : (hy == 1 ? 1 - ay : 2 * min(ay, 1 - ay))
        let k = min(1, roomX / w, roomY / h)
        w *= k; h *= k
        return CGRect(x: hx == 0 ? ax - w : (hx == 1 ? ax : ax - w / 2), y: hy == 0 ? ay - h : (hy == 1 ? ay : ay - h / 2), width: w, height: h)
    }
}

// MARK: - Text handles

struct TextOverlay: View {
    @Bindable var model: AppModel
    @State private var start: TextLayer?
    @State private var guides: (x: Bool, y: Bool) = (false, false)

    var body: some View {
        let frame = model.imageRect
        ZStack(alignment: .topLeading) {
            if guides.x { Theme.accent.frame(width: 1, height: frame.height).offset(x: frame.midX, y: frame.minY) }
            if guides.y { Theme.accent.frame(width: frame.width, height: 1).offset(x: frame.minX, y: frame.midY) }
            ForEach(model.adj.texts) { t in
                let box = TextRenderer.boxSize(t, canvas: frame.size)
                let w = max(box.width, 16) + 20, h = max(box.height, 12) + 20
                let on = model.selectedText == t.id
                ZStack(alignment: .bottomTrailing) {
                    Rectangle().stroke(on ? .white : .white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: on ? [] : [4, 4]))
                        .contentShape(Rectangle())
                        .gesture(move(t, frame))
                        .onTapGesture { model.selectedText = t.id }
                    if on {
                        Circle().fill(.white).frame(width: 11, height: 11).shadow(radius: 2)
                            .frame(width: 26, height: 26).contentShape(Rectangle()).offset(x: 13, y: 13)
                            .gesture(scale(t, frame)).help("Drag to resize")
                    }
                }
                .frame(width: w, height: h)
                .rotationEffect(.degrees(t.rotation))
                .offset(x: frame.minX + t.x * frame.width - w / 2, y: frame.minY + t.y * frame.height - h / 2)
                .accessibilityLabel("Text: \(t.text)")
            }
        }
    }
    private func update(_ id: UUID, _ f: (inout TextLayer) -> Void) {
        guard let i = model.adj.texts.firstIndex(where: { $0.id == id }) else { return }
        var t = model.adj.texts[i]; f(&t); model.adj.texts[i] = t
    }
    private func move(_ t: TextLayer, _ frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { d in
            if start?.id != t.id { start = t; model.selectedText = t.id; model.newUndoStep() }
            var x = start!.x + d.translation.width / frame.width, y = start!.y + d.translation.height / frame.height
            let sx = abs(x - 0.5) * frame.width < 6, sy = abs(y - 0.5) * frame.height < 6
            if sx { x = 0.5 }
            if sy { y = 0.5 }
            guides = (sx, sy)
            update(t.id) { $0.x = min(max(x, 0), 1); $0.y = min(max(y, 0), 1) }
        }.onEnded { _ in start = nil; guides = (false, false) }
    }
    private func scale(_ t: TextLayer, _ frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in
            if start?.id != t.id { start = t; model.newUndoStep() }
            let box = TextRenderer.boxSize(start!, canvas: frame.size)
            let a = -start!.rotation * .pi / 180
            let along = d.translation.width * cos(a) - d.translation.height * sin(a), down = d.translation.width * sin(a) + d.translation.height * cos(a)
            let k = max((box.width + 2 * along) / max(box.width, 1), (box.height + 2 * down) / max(box.height, 1))
            update(t.id) { $0.size = min(max(start!.size * k, 0.01), 0.8) }
        }.onEnded { _ in start = nil }
    }
}

// MARK: - Brush

struct BrushOverlay: View {
    let model: AppModel
    var body: some View {
        ZStack(alignment: .topLeading) {
            let heals = model.tool == .heal, erases = heals ? model.optionDown : model.tool == .masks ? model.maskErases : model.brush == .erase
            if heals {
                // What is being painted, and what is still being worked out.
                let waiting = (model.filling ? model.adj.retouch.removals.filter { !(model.photo?.isHealed($0, model.adj) ?? true) } : []) + [model.draft].compactMap { $0 }
                Canvas { g, _ in
                    guard let photo = model.photo else { return }
                    g.opacity = 0.5
                    g.drawLayer { g in
                        for r in waiting { for s in r.strokes {
                            var p = Path()
                            for i in stride(from: 0, to: s.points.count - 1, by: 2) { let q = model.onCanvas(CGPoint(x: Double(s.points[i]), y: Double(s.points[i + 1])), photo); if i == 0 { p.move(to: q); p.addLine(to: CGPoint(x: q.x + 0.01, y: q.y)) } else { p.addLine(to: q) } }
                            g.stroke(p, with: .color(Theme.accent), style: StrokeStyle(lineWidth: model.onScreen(Double(s.radius)) * 2, lineCap: .round, lineJoin: .round))
                        } }
                    }
                }
                // While Option is held: everything that can be brought back.
                if model.optionDown {
                    ForEach(model.adj.retouch.spots) { s in
                        let c = model.place(of: s), r = max(model.onScreen(Double(s.radius)), 8)
                        Circle().stroke(.white.opacity(0.8), lineWidth: 1.5).frame(width: r * 2, height: r * 2).offset(x: c.x - r, y: c.y - r)
                    }
                    ForEach(model.adj.retouch.removals) { r in
                        let c = model.place(of: r)
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white).frame(width: 20, height: 20)
                            .background(.black.opacity(0.55), in: Circle()).overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1)).offset(x: c.x - 10, y: c.y - 10)
                    }
                }
            }
            if let p = model.brushAt {
                let r = heals ? model.healSize : max(model.onScreen(model.brushSize), 2)
                // White with a dark edge, so it shows on any skin and any background.
                Circle().stroke(.black.opacity(0.5), lineWidth: 3).overlay(Circle().stroke(.white, style: StrokeStyle(lineWidth: 1.2, dash: erases ? [4, 3] : [])))
                    .frame(width: r * 2, height: r * 2).offset(x: p.x - r, y: p.y - r)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - Gradient handles

struct GradientOverlay: View {
    let model: AppModel
    @State private var start: [Double]?

    var body: some View {
        if let photo = model.photo, let i = model.maskIndex, model.adj.masks[i].shape.count >= 4 {
            let m = model.adj.masks[i], s = m.shape
            ZStack(alignment: .topLeading) {
                if m.kind == .linear { linear(s, photo) } else if s.count >= 5 { oval(s, photo) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    private func linear(_ s: [Double], _ photo: Photo) -> some View {
        let a = model.onCanvas(CGPoint(x: s[0], y: s[1]), photo), b = model.onCanvas(CGPoint(x: s[2], y: s[3]), photo), m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let d = max(hypot(b.x - a.x, b.y - a.y), 1), n = CGPoint(x: -(b.y - a.y) / d * 2600, y: (b.x - a.x) / d * 2600)
        func line(_ p: CGPoint) -> Path { var q = Path(); q.move(to: CGPoint(x: p.x - n.x, y: p.y - n.y)); q.addLine(to: CGPoint(x: p.x + n.x, y: p.y + n.y)); return q }
        return ZStack(alignment: .topLeading) {
            Group {
                line(a).stroke(.white.opacity(0.9), lineWidth: 1); line(b).stroke(.white.opacity(0.45), lineWidth: 1)
                line(m).stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
            }.shadow(color: .black.opacity(0.6), radius: 1).allowsHitTesting(false)
            dot(a, "Full effect") { old, p in [p.x, p.y, old[2], old[3]] }
            dot(b, "End of the effect") { old, p in [old[0], old[1], p.x, p.y] }
            dot(m, "Move", small: true) { old, p in let x = p.x - (old[0] + old[2]) / 2, y = p.y - (old[1] + old[3]) / 2; return [old[0] + x, old[1] + y, old[2] + x, old[3] + y] }
        }
    }
    private func oval(_ s: [Double], _ photo: Photo) -> some View {
        let long = max(photo.size.width, photo.size.height), c = cos(s[4]), n = sin(s[4])
        /// A place on the oval, or `k` times as far out.
        func at(_ t: Double, _ k: Double = 1, _ more: Double = 0) -> CGPoint {
            let x = (s[2] * k + more) * cos(t), y = (s[3] * k + more) * sin(t)
            return model.onCanvas(CGPoint(x: s[0] + (x * c - y * n) * long / photo.size.width, y: s[1] + (x * n + y * c) * long / photo.size.height), photo)
        }
        func ring(_ k: Double) -> Path { var p = Path(); p.addLines((0...72).map { at(Double($0) / 36 * .pi, k) }); p.closeSubpath(); return p }
        /// From the middle to this point, in shares of the longer side, along the oval's own axes.
        func own(_ p: CGPoint, _ o: [Double]) -> CGPoint { let x = (p.x - o[0]) * photo.size.width / long, y = (p.y - o[1]) * photo.size.height / long; return CGPoint(x: x * c + y * n, y: -x * n + y * c) }
        let out = 26 / max(model.onScreen(1), 1), soft = s.count > 5 ? s[5] : 0.5
        return ZStack(alignment: .topLeading) {
            Group {
                ring(1).stroke(.white.opacity(0.9), lineWidth: 1)
                if soft < 0.98 { ring(1 - soft).stroke(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 5])) }
                Path { p in p.move(to: at(0)); p.addLine(to: at(0, 1, out)) }.stroke(.white.opacity(0.6), lineWidth: 1)
            }.shadow(color: .black.opacity(0.6), radius: 1).allowsHitTesting(false)
            ForEach(0..<4, id: \.self) { k in
                dot(at(Double(k) * .pi / 2), k % 2 == 0 ? "Width" : "Height", small: true) { o, p in var r = o; r[k % 2 == 0 ? 2 : 3] = max(abs(k % 2 == 0 ? own(p, o).x : own(p, o).y), 0.005); return r }
            }
            dot(at(0, 1, out), "Turn", small: true) { o, p in var r = o; r[4] = atan2((p.y - o[1]) * photo.size.height, (p.x - o[0]) * photo.size.width); return r }
            dot(model.onCanvas(CGPoint(x: s[0], y: s[1]), photo), "Move") { o, p in var r = o; r[0] = p.x; r[1] = p.y; return r }
        }
    }
    /// `change` gets the shape as it was when the drag began, and the photo position under the mouse.
    private func dot(_ p: CGPoint, _ name: String, small: Bool = false, _ change: @escaping ([Double], CGPoint) -> [Double]) -> some View {
        let r: CGFloat = small ? 4.5 : 6.5
        return Circle().fill(.white).frame(width: r * 2, height: r * 2).shadow(color: .black.opacity(0.7), radius: 2)
            .frame(width: 26, height: 26).contentShape(Circle()).offset(x: p.x - 13, y: p.y - 13)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("stage")).onChanged { d in
                guard let i = model.maskIndex else { return }
                if start == nil { start = model.adj.masks[i].shape; model.newUndoStep() }
                if let s = start, let q = model.onPhoto(d.location) { model.setShape(change(s, q)) }
            }.onEnded { _ in start = nil; model.newUndoStep() })
            .help(name).accessibilityLabel(name)
    }
}

// MARK: - Before and after

/// The line between the original on the left and the edited photo on the right.
struct SplitOverlay: View {
    @Bindable var model: AppModel
    var body: some View {
        GeometryReader { g in
            if let f = model.splitAt {
                let x = f * g.size.width
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(.white).frame(width: 1.5, height: g.size.height).offset(x: x - 0.75).shadow(color: .black.opacity(0.6), radius: 2).allowsHitTesting(false)
                    tag("Before").frame(width: 80, alignment: .trailing).offset(x: x - 90, y: 12).allowsHitTesting(false)
                    tag("After").offset(x: x + 10, y: 12).allowsHitTesting(false)
                    Image(systemName: "arrow.left.and.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.black).frame(width: 28, height: 28).background(.white, in: Circle()).shadow(color: .black.opacity(0.5), radius: 3)
                        .frame(width: 44, height: 44).contentShape(Rectangle()).offset(x: x - 22, y: g.size.height / 2 - 22)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("stage")).onChanged { d in model.splitAt = min(max(d.location.x / g.size.width, 0.02), 0.98) })
                        .help("Drag to compare. Press Y to close").accessibilityLabel("Line between before and after")
                }
            }
        }
    }
    private func tag(_ t: String) -> some View { Text(t).font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.white) }
}
