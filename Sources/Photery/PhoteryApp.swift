import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PhoteryCore

@main
struct PhoteryApp: App {
    /// Has to happen before anything reads edits or settings, so it stands first.
    private let tookOver: Void = OldName.takeOver()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        Fonts.register()
        SceneAnalysis.modelURL = Bundle.main.url(forResource: "Scene", withExtension: "mlmodelc", subdirectory: "Models")
        DepthFinder.modelURL = Bundle.main.url(forResource: "Depth", withExtension: "mlmodelc", subdirectory: "Models")
        Cleaner.modelURL = Bundle.main.url(forResource: "Denoise", withExtension: "mlmodelc", subdirectory: "Models")
    }

    var body: some Scene {
        Window("Photery", id: "main") {
            RootView(model: model)
                .frame(minWidth: 1000, minHeight: 620)
                .preferredColorScheme(.dark)
                .onAppear {
                    delegate.start(model)
                    if let p = OldName.problem { OldName.problem = nil; model.say("Your edits and ratings from Gulal couldn't be taken over: \(p) They are safe where they were. Photery tries again the next time it starts.") }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { MenuCommands(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var waiting: [URL] = []

    @MainActor func start(_ m: AppModel) {
        guard model == nil else { return }
        model = m
        // Started with a photo from Finder: straight to it.
        if waiting.isEmpty { m.restoreSession() } else { m.home = false; m.open(waiting); waiting = [] }
        installKeys(m)
        Automation.run(m)
    }
    func application(_ app: NSApplication, open urls: [URL]) {
        if let model { MainActor.assumeIsolated { model.open(urls, instead: model.home) } } else { waiting += urls }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    /// Changes to other photos are written to the end first, and an export isn't cut off without a question.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if let (done, all) = model?.exportProgress, all > 1 {
                let a = NSAlert(); a.messageText = "Photery is still exporting"
                a.informativeText = "\(done) of \(all) photos are finished. If you quit now, the rest won't be exported."
                a.addButton(withTitle: "Keep Exporting"); a.addButton(withTitle: "Quit")
                guard a.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            }
            guard let rest = model?.finishWriting() else { return .terminateNow }
            app.windows.forEach { $0.orderOut(nil) }
            Task { await rest.value; app.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
    }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { model?.finish() } }

    /// Single-key shortcuts, ignored while typing.
    @MainActor private func installKeys(_ m: AppModel) {
        func typing(_ e: NSEvent) -> Bool { (e.window ?? NSApp.keyWindow)?.firstResponder is NSText }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { e in
            if e.type == .flagsChanged { let o = e.modifierFlags.contains(.option); if m.optionDown != o { m.optionDown = o }; return e }
            if e.type == .keyDown, e.charactersIgnoringModifiers == "a", e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command, !typing(e), e.window?.attachedSheet == nil, e.window?.sheetParent == nil {
                if !m.home { m.selectAll() }; return nil
            }
            if e.type == .keyDown, let j = m.sortJob, j.large != nil, e.window?.sheetParent != nil, !typing(e), e.modifierFlags.intersection([.command, .option, .control]).isEmpty, j.key(e.keyCode, e.charactersIgnoringModifiers?.lowercased()) { return nil }
            guard e.window?.attachedSheet == nil, e.window?.sheetParent == nil else { return e }
            // The photo behind the home screen can't be seen, so no key may change it.
            if m.home {
                if e.type == .keyDown, e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control]).isEmpty, !m.items.isEmpty { m.leaveHome(); return nil }
                return e
            }
            // From the search field, too, the arrows go through what was found.
            if e.type == .keyDown, m.searchingLooks, typing(e), e.keyCode == 125 || e.keyCode == 126, !m.picking { m.stepLook(e.keyCode == 125 ? 1 : -1); return nil }
            guard !typing(e), e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
            let down = e.type == .keyDown, key = e.charactersIgnoringModifiers?.lowercased()
            if m.duel != nil {
                guard down else { return nil }
                let done = m.duel?.winner != nil
                switch e.keyCode {
                case 123 where !done: m.choose(left: true)
                case 124 where !done: m.choose(left: false)
                case 49 where !done: m.chooseBoth()
                case 36, 76: if done { m.endDuel(rejecting: true) }
                case 53: m.endDuel(rejecting: false)
                default: if key == "z", !done { m.duelZoomed.toggle(); m.duelOffset = .zero } else if key == "c" { m.endDuel(rejecting: false) }
                }
                return nil
            }
            if m.wall != nil {
                guard down else { return nil }
                switch e.keyCode {
                case 53: m.wall = nil
                case 124, 125: m.turnWall(1)
                case 123, 126: m.turnWall(-1)
                default: if let n = key.flatMap(Int.init), n > 0 { m.chooseFromWall(n - 1) } else if key == "l" { m.wall = nil }
                }
                return nil
            }
            if down, !m.items.isEmpty, !e.isARepeat {
                switch key {
                case "0", "1", "2", "3", "4", "5": m.mark(Int(key!)!); return nil
                case "x": m.reject(); return nil
                case "c": m.startDuel(); return nil
                case "g": m.startBestFaces(); return nil
                case "p" where m.items.count > 1: m.picking = true; return nil
                case "k" where m.picking: m.keepOnlyThis(); return nil
                default: break
                }
            }
            if down, m.picking {
                switch e.keyCode {
                case 126: m.goToSeries(-1); return nil
                case 125: m.goToSeries(1); return nil
                case 51: m.reject(); return nil
                case 53: if m.zoom == nil, m.choice.isMarked { m.deselect() } else { m.setZoom(nil) }; return nil
                default: if key == "z" { m.zoomToFace(); return nil }
                }
            }
            switch key {
            case "\\": if !e.isARepeat { m.showBefore = down }
            case "z" where down: m.toggleZoom(at: m.paints ? m.brushAt : nil)
            case "e" where down: m.use(.edit)
            case "r" where down: m.use(m.tool == .crop ? .edit : .crop)
            case "t" where down: m.use(.text)
            case "b" where down: m.use(m.tool == .retouch ? .edit : .retouch)
            case "h" where down: m.use(m.tool == .heal ? .edit : .heal)
            case "m" where down: m.use(m.tool == .masks ? .edit : .masks)
            case "o" where down && m.tool == .retouch: m.showMask.toggle()
            case "o" where down && m.tool == .masks: m.showMaskArea.toggle()
            case "[" where down && m.paints: m.resizeBrush(1 / 1.15)
            case "]" where down && m.paints: m.resizeBrush(1.15)
            case "j" where down: m.showClipping.toggle()
            case "y" where down: if !m.picking, m.tool != .crop, m.photo != nil { m.toggleSplit() }
            case "w" where down: m.use(.edit); m.pickingWhite.toggle()
            case "f" where down: if !e.isARepeat { m.starCurrent() }
            case "l" where down: m.toggleWall()
            default:
                guard down else { return e }
                switch e.keyCode {
                case 123, 124, 125, 126:
                    // They go through what was clicked last, the photos or the looks.
                    let sideways = e.keyCode < 125, d = e.keyCode == 124 || e.keyCode == 125 ? 1 : -1
                    if sideways, e.modifierFlags.contains(.shift) { m.stretch(d) }
                    else if m.recipe != nil { if sideways { m.step(d, repeated: e.isARepeat) } else { m.stepFilm(d) } }
                    else if m.picking || m.arrows == .photos || sideways && m.arrows == .both { m.step(d, repeated: e.isARepeat) }
                    else { m.stepLook(d) }
                case 53 where m.pickingFocus: m.pickingFocus = false
                case 53 where m.pickingWhite: m.pickingWhite = false
                case 53 where m.recipe != nil: m.closeRecipe(saving: false)
                case 53 where m.splitAt != nil: m.splitAt = nil
                case 53 where m.tool != .edit: m.tool = .edit
                case 53 where m.choice.isMarked: m.deselect()
                case 51 where m.tool == .masks && m.selectedMask != nil: m.removeMask(m.selectedMask!)
                case 51 where m.tool == .text && m.selectedText != nil:
                    m.newUndoStep(); m.adj.texts.removeAll { $0.id == m.selectedText }; m.selectedText = nil
                case 51, 117: if !m.items.isEmpty { DispatchQueue.main.async { m.trashSelected() } }
                default: return e
                }
            }
            return nil
        }
    }
}

struct MenuCommands: Commands {
    @Bindable var model: AppModel
    private var typing: Bool { NSApp.keyWindow?.firstResponder is NSText }
    /// While another window lies over the photo, undo must not change the photo behind it.
    private var covered: Bool { model.home && !model.canPutBack || NSApp.keyWindow?.sheetParent != nil || NSApp.mainWindow?.attachedSheet != nil }
    /// Nothing to work on that one could see.
    private var off: Bool { !model.hasPhoto || model.home }
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Home") { model.goHome() }.keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model.home)
            Divider()
            Button("Open Photos…") { model.home ? model.begin(.edit) : model.chooseFiles() }.keyboardShortcut("o")
            Button("Import Presets and LUTs…") { model.chooseLooks() }.keyboardShortcut("i")
            Button("Match a Photo's Look…") { model.chooseMatch() }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(off)
            Divider()
            Button("Import from Memory Card…") { model.showImport = true }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Sort a Folder…") { model.home ? model.begin(.sort) : model.startSort() }.keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Button("Export…") { model.showExport = true }.keyboardShortcut("e").disabled(off)
            if AppModel.printery != nil { Button("Open in Printery") { model.openInPrintery() }.keyboardShortcut("p", modifiers: [.command, .option]).disabled(off) }
            Button("Instagram…") { model.startInstagram() }.keyboardShortcut("i", modifiers: [.command, .option]).disabled(off)
            Button("Gallery for the Couple…") { model.startGallery() }.keyboardShortcut("g", modifiers: [.command, .option]).disabled(off)
            Button("Favourites from a Copied Message…") { model.readFavourites() }
            if AppModel.collagery != nil { Button("Open in Collagery") { model.openInCollagery() }.disabled(off) }
            Button("Album Pages…") { model.startAlbum() }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(off)
            Button("ID and Passport Photos…") { model.showID = true }.disabled(off)
            Divider()
            Button("Remove from Filmstrip") { if !typing, !covered { model.removeSelected() } }.keyboardShortcut(.delete, modifiers: [.command, .option]).disabled(model.items.isEmpty || model.home)
            // In a text field, ⌘⌫ belongs to the typing.
            Button("Move to Trash…") { if typing { NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil) } else if !covered { model.trashSelected() } }.keyboardShortcut(.delete).disabled(model.items.isEmpty || model.home)
        }
        CommandGroup(replacing: .printItem) { Button("Print…") { model.showPrint = true }.keyboardShortcut("p").disabled(off) }
        CommandGroup(replacing: .undoRedo) {
            // While a text field is active, undo belongs to the typing in it.
            Button("Undo") { if typing { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else if !covered { model.undo() } }.keyboardShortcut("z")
            Button("Redo") { if typing { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else if !covered { model.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Photo") {
            Button("Auto Light") { model.auto() }.keyboardShortcut("u").disabled(model.home)
            Button("Copy Edits") { model.copyStyle() }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.home)
            Button("Paste Edits to Selected Photos") { model.pasteStyle() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(model.clipboard == nil || model.home)
            Button("Save Preset…") { model.askPresetName = true }.disabled(model.home)
            Divider()
            Button("Select All Photos") { model.selectAll() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(model.home)
            Button("Copy This Photo's Edits to the Selection") { model.syncSelection() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.selected.count < 2 || model.home)
            Button("Match Light and Skin of the Selection to This Photo") { model.matchSelection() }.keyboardShortcut("m", modifiers: [.command, .option]).disabled(model.selected.count < 2 || model.matching != nil || model.home)
            Divider()
            Button("Finish Selected Photos…") { model.showFinish = true }.keyboardShortcut("f", modifiers: [.command, .option]).disabled(off || model.finishing != nil)
            Button("Looks Side by Side  (L)") { model.toggleWall() }.disabled(off)
            Divider()
            Button("Straighten Automatically") { model.straighten() }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(off)
            Button("New Black-and-White Version") { model.addVersion(.mono) }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(off)
            Button("Fujifilm Recipe…") { model.startRecipe() }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.home)
            Divider()
            Button("Reset All Edits") { model.resetAll() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.home)
        }
        CommandMenu("Pick") {
            Button(model.picking ? "Back to Editing  (E)" : "Pick the Best Shots  (P)") { model.picking.toggle() }.disabled(model.items.count < 2 || model.home)
            Button("Compare Side by Side  (C)") { model.startDuel() }.disabled(model.items.count < 2 || model.home)
            Button("Best Faces for a Group Photo…  (G)") { model.startBestFaces() }.disabled(model.items.count < 2 || model.home)
            Divider()
            Group {
                ForEach((1..<6).reversed(), id: \.self) { n in Button("\(String(repeating: "★", count: n))  (\(n))") { model.mark(n) } }
                Button("No Rating  (0)") { model.mark(0) }
                Button("Reject  (X)") { model.reject() }
                Button("Keep This, Reject the Similar Ones  (K)") { model.keepOnlyThis() }
                Button("Move Rejected Photos to the Trash…") { model.trashRejected() }
            }.disabled(model.home)
            Divider()
            Toggle("Go to the Next Photo After Rating", isOn: $model.movesOn)
            if !model.isChecking { Button("Check for Closed Eyes, Focus and Similar Shots") { model.checkPhotos() } } else { Button("Stop Checking") { model.stopChecking() } }
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom to Fit") { model.setZoom(nil) }.keyboardShortcut("0")
            Button("Zoom to 100%") { model.setZoom(1) }.keyboardShortcut("1")
            Button("Zoom In") { model.setZoom((model.zoom ?? model.fitZoom) * 1.4) }.keyboardShortcut("+")
            Button("Zoom Out") { model.setZoom((model.zoom ?? model.fitZoom) / 1.4) }.keyboardShortcut("-")
            Toggle("Show Clipping", isOn: $model.showClipping)
            Divider()
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    @State private var presetName = ""
    @State private var dropping = false

    var body: some View {
        ZStack {
            // Stays as it is behind the home screen, so that coming back takes no time.
            workspace.allowsHitTesting(!model.home).accessibilityHidden(model.home)
            if model.home {
                HomeView(model: model).overlay(alignment: .bottomTrailing) { FinishProgress(model: model).padding(14) }.overlay(alignment: .bottom) { notes.padding(.bottom, 16) }
            }
        }
        .background(Theme.panel).foregroundStyle(Theme.text)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $model.showExport) { ExportSheet(model: model).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(isPresented: $model.showFinish) { FinishSheet(model: model).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(isPresented: $model.showImport) { ImportSheet(model: model).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(isPresented: $model.showID) { IDPhotoSheet(model: model).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(item: $model.sortJob) { SortSheet(model: model, job: $0).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(item: $model.albumJob) { AlbumSheet(model: model, job: $0).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(item: $model.galleryJob) { GallerySheet(model: model, job: $0).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(item: $model.post) { InstagramSheet(model: model, post: $0).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(item: $model.faces) { BestFacesSheet(model: model, job: $0).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .sheet(isPresented: $model.showPrint) { PrintSheet(model: model).preferredColorScheme(.dark).presentationBackground(Theme.panel) }
        .alert("Save preset", isPresented: $model.askPresetName) {
            TextField("Name", text: $presetName)
            Button("Save") { let n = presetName.trimmingCharacters(in: .whitespaces); if !n.isEmpty { model.library.addPreset(n, model.adj); model.showMine(open: "My presets"); model.say("Saved “\(n)” under Mine.") }; presetName = "" }
            Button("Cancel", role: .cancel) { presetName = "" }
        } message: { Text("Keeps the look and every slider. Masks and face smoothing find the sky, faces and people again in each photo. The crop, text and brushwork aren't included.") }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers { if let u = await Self.url(p) { urls.append(u) } }
                model.open(urls, instead: model.home)
            }
            return true
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 3).padding(4).allowsHitTesting(false) } }
    }
    private var workspace: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 0) {
                if !model.picking {
                    LooksPanel(model: model).frame(width: 236).simultaneousGesture(TapGesture().onEnded { model.arrows = .looks })
                    Theme.line.frame(width: 1)
                }
                stage
                if !model.picking {
                    Theme.line.frame(width: 1)
                    rightPanel.frame(width: 292)
                }
            }
            if model.items.count > 1 { Theme.line.frame(height: 1); PhotoBar(model: model); Filmstrip(model: model) }
        }
    }

    static func url(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) } }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Spacer().frame(width: 74)                 // window buttons
            Button { model.goHome() } label: { Label("Home", systemImage: "house") }.buttonStyle(SmallButton()).help("Sort a folder, pick, import, and everything else one can begin (⇧⌘H)")
            Button("Open…") { model.chooseFiles() }.buttonStyle(SmallButton()).help("Adds photos to those that are open (⌘O)")
            VStack(alignment: .leading, spacing: 0) {
                if let c = model.current { Text(c.url.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle) }
                if let s = model.photo?.summary, !s.isEmpty { Text(s).font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(1) }
            }.padding(.leading, 6).frame(maxWidth: 275, alignment: .leading)
            Spacer()
            Group {
                IconButton(symbol: "arrow.uturn.backward", help: "Undo (⌘Z)") { model.undo() }.disabled(!model.undoReady)
                IconButton(symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") { model.redo() }.disabled(!model.redoReady)
                Group {
                IconButton(symbol: "photo", help: "Show the original (hold \\)", active: model.showBefore) { model.showBefore.toggle() }
                IconButton(symbol: "square.split.2x1", help: "Before and after side by side (Y)", active: model.splitAt != nil) { model.toggleSplit() }.disabled(model.picking || model.tool == .crop)
                IconButton(symbol: "exclamationmark.triangle", help: "Show lost highlights in red and lost shadows in blue (J)", active: model.showClipping) { model.showClipping.toggle() }
                Button { model.toggleZoom() } label: {
                    Text(model.photo == nil ? "–" : "\(Int(((model.zoom ?? model.fitZoom) * 100).rounded()))%").monospacedDigit().frame(minWidth: 34)
                }.buttonStyle(SmallButton()).help("Switch between fit and 100% (Z)").disabled(model.tool == .crop)
                HStack(spacing: 1) {
                    Button("Print…") { model.showPrint = true }.buttonStyle(SmallButton())
                    Menu {
                        if AppModel.printery != nil { Button("Open in Printery") { model.openInPrintery() } }
                        Button("Album Pages…") { model.startAlbum() }
                        Button("ID and Passport Photos…") { model.showID = true }
                    } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 18, height: 26).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6)).fixedSize().help("More ways to print").accessibilityLabel("More ways to print")
                }.padding(.leading, 6)
                HStack(spacing: 1) {
                    Button(model.choice.isMarked ? "Export \(model.selected.count)…" : "Export…") { model.showExport = true }.buttonStyle(SmallButton(prominent: true))
                    Menu {
                        Button("Instagram…") { model.startInstagram() }
                        Button("Gallery for the Couple…") { model.startGallery() }
                        if AppModel.collagery != nil { Button("Open in Collagery") { model.openInCollagery() } }
                    } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 18, height: 26).background(Theme.accent, in: RoundedRectangle(cornerRadius: 6)).fixedSize().help("More ways to share").accessibilityLabel("More ways to share")
                }
                }.disabled(model.duel != nil)
            }.disabled(!model.hasPhoto)
        }
        .padding(.trailing, 12).frame(height: 40)
        .overlay { if model.items.count > 1 { WorkspaceSwitch(model: model) } }
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private var stage: some View {
        ZStack(alignment: .topLeading) {
            CanvasView(model: model).opacity(model.duel == nil ? 1 : 0)
            if let d = model.duel { DuelView(model: model, duel: d).background(Theme.canvas) }
            if model.photo != nil && model.tool == .crop { CropOverlay(model: model) }
            if model.focusMark != nil { FocusMark(model: model) }
            if model.photo != nil && model.paints && !model.showBefore { BrushOverlay(model: model) }
            if model.photo != nil && model.tool == .masks && !model.showBefore && model.maskIndex.map({ model.adj.masks[$0].kind.isGradient }) == true { GradientOverlay(model: model) }
            if model.splitX != nil { SplitOverlay(model: model) }
            if let w = model.wall { LookWallView(model: model, wall: w).background(Theme.canvas) }
            if model.photo != nil && model.tool == .text && !model.showBefore { TextOverlay(model: model) }
        }
        .coordinateSpace(.named("stage"))
        .clipped()
        .overlay(alignment: .top) { CardBanner(model: model) }
        .overlay(alignment: .bottomTrailing) { FinishProgress(model: model).padding(14) }
        .overlay { if model.isLoading { ProgressView().controlSize(.regular) } }
        .overlay(alignment: .bottom) { if !model.home { notes.padding(.bottom, model.duel == nil ? 16 : 64) } }          // above the buttons for comparing
    }
    private var notes: some View {
            VStack(spacing: 8) {
                if model.showBefore { note("Original") }
                if let p = model.exportProgress { note("Exporting \(min(p.done + 1, p.total)) of \(p.total)…") }
                if let p = model.importProgress { note("Reading presets… \(p.done) of \(p.total)") }
                if let k = model.findingMask { note(k == .sky ? "Finding the sky… The very first time takes a few seconds." : "Finding \(k == .face ? "faces" : k == .skin ? "skin" : "people")…") }
                if model.filling { note("Filling the gap…") }
                if model.findingSky { note("Looking for the sky…") }
                if model.cleaning { note("Removing noise… The very first time takes a few seconds.") }
                if let p = model.matching { note("Matching light and skin… \(p.done) of \(p.total)") }
                if let m = model.message { note(m) }
            }.allowsHitTesting(false)
    }
    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5)).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color(white: 0.08).opacity(0.92), in: RoundedRectangle(cornerRadius: 8)).frame(maxWidth: 460)
    }

    private var rightPanel: some View {
        VStack(spacing: 0) {
            HistogramView(data: model.histogram).frame(height: 84).background(Color(white: 0.11)).padding(.horizontal, 14).padding(.top, 10)
            Segments(options: Tool.allCases.map { ($0, $0.rawValue) }, selection: $model.tool, tight: true).padding(.horizontal, 14).padding(.vertical, 10)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            Group {
                switch model.tool {
                case .edit: EditPanel(model: model)
                case .crop: CropPanel(model: model)
                case .heal: HealPanel(model: model)
                case .retouch: RetouchPanel(model: model)
                case .masks: MaskPanel(model: model)
                case .text: TextPanel(model: model)
                }
            }.disabled(model.photo == nil).opacity(model.photo == nil ? 0.45 : 1).frame(maxHeight: .infinity, alignment: .top)
        }.background(Theme.panel)
    }
}

/// Photery was called Gulal until version 1.1.
private enum OldName {
    nonisolated(unsafe) static var problem: String?
    static func takeOver() {
        let env = ProcessInfo.processInfo.environment, support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let real = Bundle.main.bundleIdentifier == "io.github.deepankarkotnala.photery"
        // Copies for testing have their own data and take over nothing, unless they are told to.
        if let old = env["PHOTERY_OLD_DATA"].map({ URL(fileURLWithPath: $0) }) ?? (real && env["PHOTERY_DATA"] == nil ? support.appendingPathComponent("Gulal") : nil) {
            do { try TakeOver.files(from: old, to: Storage.root) } catch { problem = error.localizedDescription }
        }
        if let old = env["PHOTERY_OLD_SETTINGS"] ?? (real ? "local.gulal.editor" : nil), let id = Bundle.main.bundleIdentifier { TakeOver.settings(from: old, into: .standard, named: id) }
    }
}

/// Lets a script drive the app for checks: PHOTERY_SCRIPT="wait 2;look sindoor;tool text;shot /tmp/a.png;quit".
/// Does nothing unless that variable is set.
enum Automation {
    @MainActor private static func albumState(_ j: AlbumJob, _ t: Date) {
        print(String(format: "ALBUM %.1f s", Date().timeIntervalSince(t)), j.album.pictures.count, "photos on", j.album.pages.count, "pages:", j.album.pages.map { $0.isTitle ? "T" : "\($0.photos.count)" }.joined(separator: " "), "left out", j.similar); fflush(stdout)
    }
    @MainActor private static func faceState(_ m: AppModel) {
        defer { fflush(stdout) }
        guard let f = m.faces else { print("FACES none", m.message ?? "-"); return }
        // o: eyes open, x: closed, -: not found; !: doesn't fit, ~: fits fairly well, ?: not known yet
        let rows = f.people.map { p in "\(p.id):" + p.looks.enumerated().map { n, l -> String in
            guard let l else { return "-" }
            let fit = f.matches[SIMD2(p.id, n)]
            return (l.closed ? "x" : "o") + (n == f.main ? "" : fit == nil ? "?" : fit == .no ? "!" : fit == .close ? "~" : "")
        }.joined() }
        print("FACES", f.shots.count, "photos, main", f.main, "people", rows.joined(separator: " "), "choice", f.choice.sorted { $0.key < $1.key }.map { "\($0.key)<\($0.value)" }, f.status.text, f.problem ?? "")
    }
    @MainActor private static func sortState(_ m: AppModel) async {
        defer { fflush(stdout) }
        guard let j = m.sortJob else { print("SORT none"); return }
        let t = Date()
        while j.isReading || j.isLooking { try? await Task.sleep(for: .milliseconds(30)) }
        print(String(format: "SORT %.2f s", Date().timeIntervalSince(t)), j.items.count, "files, rest", j.rest, "| " + j.faults.map { "\(j.places.folder($0)) \(j.counts[$0] ?? 0)" }.joined(separator: ", ") + " | " + j.groups.map { "\($0.folder ?? "stays") \($0.items.count)" }.joined(separator: ", "), "| blurred", (j.pages[.blurred] ?? []).prefix(12).map { i in i.url.lastPathComponent + String(format: " %.2f", j.looks[i.shot]?.width ?? 99) }, "nearly", j.nearly.prefix(5).map { i in i.url.lastPathComponent + String(format: " %.2f", j.looks[i.shot]?.width ?? 99) }, "small", j.small.count, "last", j.last?.log.moves.count ?? 0, "typing", NSApp.windows.first { $0.sheetParent != nil }?.firstResponder is NSText, j.problem ?? "")
    }
    @MainActor static func run(_ m: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["PHOTERY_SCRIPT"] else { return }
        // Behind every other window, so that a check doesn't disturb anybody at the Mac.
        // macOS drops the first click on a window in the background, so there it wouldn't come through.
        if env["PHOTERY_BEHIND"] != nil, let m = class_getInstanceMethod(NSView.self, #selector(NSView.acceptsFirstMouse(for:))) {
            let yes: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }; method_setImplementation(m, imp_implementationWithBlock(yes))
        }
        if env["PHOTERY_BEHIND"] != nil { for w in NSApp.windows { w.level = .init(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1); w.orderBack(nil) } }
        Task { @MainActor in
            for step in script.split(separator: ";") {
                let p = step.split(separator: " ", maxSplits: 1).map(String.init), arg = p.count > 1 ? p[1] : ""
                switch p[0] {
                case "open": m.open(arg.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
                case "home": if arg == "off" { m.leaveHome() } else { m.goHome() }
                case "drop-at":              // x,y and files with | between them: lets them go over that place
                    let q = arg.split(separator: " ", maxSplits: 1).map(String.init), n = q[0].split(separator: ",").compactMap { Double($0) }
                    guard q.count > 1, let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let c = w.contentView else { break }
                    let d = FakeDrag(q[1].split(separator: "|").map { URL(fileURLWithPath: String($0)) }, CGPoint(x: n[0], y: w.frame.height - n[1]), w)
                    // SwiftUI lays an invisible view of its own over each place that takes files. The frontmost one gets them.
                    func target(_ v: NSView) -> NSView? { v.subviews.reversed().lazy.compactMap(target).first ?? (!v.isHidden && !v.registeredDraggedTypes.isEmpty && v.bounds.contains(v.convert(d.draggingLocation, from: nil)) ? v : nil) }
                    let v = target(c)
                    let into = v?.draggingEntered(d).rawValue ?? 0; try? await Task.sleep(for: .milliseconds(120)); _ = v?.draggingUpdated(d); try? await Task.sleep(for: .milliseconds(250))
                    if let f = midDrag { midDrag = nil; shoot(f) }
                    let ready = v?.prepareForDragOperation(d) ?? false, done = ready && v?.performDragOperation(d) == true; v?.concludeDragOperation(d); v?.draggingEnded(d)
                    print("DROPPED", into, ready, done); fflush(stdout)
                case "close-all": m.showFinish = false; m.showImport = false; m.showID = false; m.showPrint = false; m.showExport = false; m.sortJob = nil; m.albumJob = nil; m.galleryJob = nil; m.post = nil; m.faces = nil; try? await Task.sleep(for: .milliseconds(500))
                case "asked": if let w = popover { print("ASKED", Int(w.frame.width), Int(w.frame.height)); if !arg.isEmpty { shoot(arg, of: w) } } else { print("ASKED nothing") }; fflush(stdout)
                case "answer-asked": if let w = popover { let n = arg.split(separator: ",").compactMap { Double($0) }; await mouse(CGPoint(x: n[0], y: n[1]), nil, clicks: 1, in: w) } else { print("NOTHING ASKED"); fflush(stdout) }
                case "scroll-at":            // what the wheel with ⌘ would turn at this place
                    let n = arg.split(separator: ",").compactMap { Double($0) }
                    if let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let c = w.contentView, let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0) {
                        let v = c.hitTest(c.superview?.convert(CGPoint(x: n[0], y: w.frame.height - n[1]), from: nil) ?? .zero), was = m.zoom
                        e.flags = .maskCommand; if let q = NSEvent(cgEvent: e) { v?.scrollWheel(with: q) }
                        print("SCROLL", v.map { String(describing: type(of: $0)).prefix(40) } ?? "nothing", "zoom", was ?? 0, "then", m.zoom ?? 0); fflush(stdout)
                    }
                case "home-is": print("HOME", m.home ? "yes" : "no", m.items.count, "open, chosen", m.selected.count, m.current?.url.lastPathComponent ?? "-", m.picking ? "picking" : "", "| again:", m.recent.map { "\($0.title), \($0.line)" }.joined(separator: "; "), "| offers:", HomeJob.allCases.compactMap { j in m.offer(j).map { "\(j.rawValue): \($0)" } }.joined(separator: "; ")); fflush(stdout)
                case "begin": let q = arg.split(separator: " ", maxSplits: 1).map(String.init); if let j = HomeJob(rawValue: q[0]) { if q.count > 1 { m.begin(j, with: q[1].split(separator: "|").map { URL(fileURLWithPath: String($0)) }) } else { await m.begin(j, withOpenPhotosAs: .asChosen) } }
                case "sheets": print("SHEETS", ["finish": m.showFinish, "import": m.showImport, "id": m.showID, "print": m.showPrint, "sort": m.sortJob != nil, "album": m.albumJob != nil, "gallery": m.galleryJob != nil, "instagram": m.post != nil, "faces": m.faces != nil].filter(\.value).keys.sorted().joined(separator: " "), "| chosen", m.selected.count, "|", m.message ?? "-"); fflush(stdout)
                case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "look": m.newUndoStep(); m.adj.look = LookSelection(id: m.library.luts.first { $0.name == arg }?.id ?? arg)
                case "tool": m.tool = Tool(rawValue: arg) ?? .edit
                case "json":
                    var j = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(m.adj)) as! [String: Any]
                    j.merge((try? JSONSerialization.jsonObject(with: Data(arg.utf8)) as? [String: Any]) ?? [:]) { $1 }
                    m.newUndoStep()
                    m.adj = try! JSONDecoder().decode(Adjustments.self, from: JSONSerialization.data(withJSONObject: j))
                case "template": let t = TextTemplate.all.first { $0.id == arg }!.make(); m.adj.texts += t; m.selectedText = t.first?.id
                case "zoom": m.setZoom(Double(arg).map { CGFloat($0) })
                case "export": m.showExport = true
                case "print": m.showPrint = true
                case "close": m.showExport = false; m.showPrint = false
                case "undo": m.undo()
                case "redo": m.redo()
                case "next": m.step(1)
                case "select-all": m.selectAll()
                case "pick": m.picking = arg != "off"
                case "rate": m.mark(Int(arg) ?? 0)
                case "reject": m.reject()
                case "keep": m.keepOnlyThis()
                case "series": m.goToSeries(Int(arg) ?? 1)
                case "goto": if let i = m.items.first(where: { $0.url.lastPathComponent.contains(arg) }) { m.show(i.url); while m.photo?.url != i.url { try? await Task.sleep(for: .milliseconds(5)) } }
                case "filter": m.setFilter([ "all": .all, "kept": .kept, "rejected": .rejected, "best": .best, "blinking": .blinking, "soft": .soft, "unrated": .unrated ][arg] ?? .stars(Int(arg) ?? 1))
                case "check":
                    let t = Date()
                    m.checkPhotos()
                    while m.isChecking { try? await Task.sleep(for: .milliseconds(50)) }
                    print(String(format: "CHECK %d photos in %.1f s", m.items.filter { $0.check != nil }.count, Date().timeIntervalSince(t))); fflush(stdout)
                case "compare": m.startDuel()
                case "instagram": m.startInstagram(); while let p = m.post, p.problem == nil, !p.isReady { try? await Task.sleep(for: .milliseconds(20)) }; if let p = m.post { print("POST", p.entries.count, "photos,", p.slides.count, "slides", p.slides.shape.rawValue, p.slides.ground.rawValue, "place", p.entries.map { String(format: "%.2f %.2f x%.2f", $0.place.x, $0.place.y, $0.place.zoom) }, "faces", p.entries.map(\.faces.count), "crossed", p.crossed, "most", p.most); fflush(stdout) }
                case "post":                // shape, number of slides, ground, margin
                    let w = arg.split(separator: ",").map(String.init); if let p = m.post { var s = p.slides; s.shape = Slides.Shape(rawValue: w[0]) ?? s.shape; if w.count > 1 { s.count = Int(w[1]) ?? 1 }; if w.count > 2 { s.ground = Slides.Ground(rawValue: w[2]) ?? .fill }; if w.count > 3 { s.margin = Double(w[3]) ?? 0 }; p.slides = s; print("POST", p.slides.count, "crossed", p.crossed, p.entries.first.map { "\($0.place)" } ?? ""); fflush(stdout) }
                case "post-write": let t = Date(); if let p = m.post { let r = await p.write(to: URL(fileURLWithPath: arg)); m.post = nil; print(String(format: "WRITTEN in %.1f s", Date().timeIntervalSince(t)), (try? r.get().map(\.lastPathComponent)) ?? "\(r)"); fflush(stdout) }
                case "gallery": m.startGallery(); while let j = m.galleryJob, j.shown == 0 { try? await Task.sleep(for: .milliseconds(30)) }; print("GALLERY", m.galleryJob?.count ?? 0, "photos", m.message ?? "-"); fflush(stdout)
                case "gallery-names": let n = arg.split(separator: "|").map(String.init); m.galleryJob?.gallery.title = n[0]; if n.count > 1 { m.galleryJob?.gallery.line = n[1] }
                case "gallery-make": let t = Date(); await m.galleryJob?.make(); while let j = m.galleryJob, j.address == nil, j.note == nil { try? await Task.sleep(for: .milliseconds(30)) }; print(String(format: "MADE in %.1f s", Date().timeIntervalSince(t)), m.galleryJob?.address?.absoluteString ?? "-", m.galleryJob?.note ?? ""); fflush(stdout)
                case "gallery-read": m.galleryJob?.read(arg.replacingOccurrences(of: "\\n", with: "\n")); print("READ", m.galleryJob?.gallery.favourites ?? [], m.galleryJob?.note ?? "-"); fflush(stdout)
                case "gallery-hearts": print("HEARTS", m.galleryJob?.gallery.hearts ?? [:]); fflush(stdout)
                case "gallery-take": if let g = m.galleryJob?.gallery { m.galleryJob = nil; m.take(g, stars: true); print("TAKEN", m.selected.map(\.lastPathComponent).sorted(), "stars", m.items.filter { $0.mark == 5 }.count, m.message ?? "-"); fflush(stdout) }
                case "album": let t = Date(); m.startAlbum(); if let j = m.albumJob { print(String(format: "ALBUM laid out in %.2f s", Date().timeIntervalSince(t))); while j.loaded < j.album.pictures.count { try? await Task.sleep(for: .milliseconds(30)) }; albumState(j, t) } else { print("ALBUM none", m.message ?? "-") }; fflush(stdout)
                case "album-set":           // for example title=A & B;paper=12 × 36 in, folded;amount=many;ground=ivory (with | between them)
                    if let j = m.albumJob { for kv in arg.split(separator: "|") { let w = kv.split(separator: "=", maxSplits: 1).map(String.init); j.set { a in switch w[0] { case "title": a.title = w[1]; case "line": a.line = w[1]; case "font": a.font = w[1]; case "paper": a.paper = Album.Paper.all.first { $0.name == w[1] } ?? a.paper; case "amount": a.amount = Album.Amount(rawValue: w[1]) ?? a.amount; case "ground": a.ground = Album.Ground(rawValue: w[1]) ?? a.ground; case "margin": a.margin = Double(w[1]) ?? 12; case "gap": a.gap = Double(w[1]) ?? 3; case "heading": let h = w[1].split(separator: ",", maxSplits: 1).map(String.init); a.pages[Int(h[0])!].heading = h[1]; default: break } } }; albumState(j, Date()) }
                case "album-page": if let j = m.albumJob, let n = Int(arg) { j.selected = j.album.pages[n].id }
                case "album-write": let t = Date(); if let j = m.albumJob { let w = arg.split(separator: "|").map(String.init), r = await j.write(w[0] == "pdf" ? .pdf : .pages, to: URL(fileURLWithPath: w[1]), name: "Album"); print(String(format: "PAGES in %.1f s", Date().timeIntervalSince(t)), (try? r.get().map(\.lastPathComponent)) ?? "\(r)"); fflush(stdout) }
                case "faces": m.startBestFaces(); while let f = m.faces, f.problem == nil, f.group == nil || f.isSearching || f.isDrawing { try? await Task.sleep(for: .milliseconds(20)) }; faceState(m)
                case "faces-main": if let f = m.faces { await f.use(main: Int(arg) ?? 0); while f.isDrawing { try? await Task.sleep(for: .milliseconds(20)) } }; faceState(m)
                case "faces-choose": let n = arg.split(separator: ",").compactMap { Int($0) }; m.faces?.choose(n[0], from: n[1]); while m.faces?.isDrawing == true { try? await Task.sleep(for: .milliseconds(20)) }; faceState(m)
                case "faces-look": m.faces?.look(at: Int(arg)); while m.faces?.isDrawing == true { try? await Task.sleep(for: .milliseconds(20)) }
                case "faces-save": let t = Date(); if let f = m.faces, await f.save(m) { m.faces = nil }; print(String(format: "SAVED in %.1f s", Date().timeIntervalSince(t)), m.message ?? "-", m.current?.url.lastPathComponent ?? "-", "stars", m.current?.mark ?? 0, "place", (m.current.flatMap(m.place) ?? -1) + 1, "of", m.items.count); fflush(stdout)
                case "sort": m.startSort(arg.isEmpty ? nil : URL(fileURLWithPath: arg)); await sortState(m)
                case "sort-start": m.startSort(URL(fileURLWithPath: arg))
                case "sort-set":            // for example strictness=70|splits=1|raw.on=0|blurred.folder=Bad ones
                    if let j = m.sortJob {
                        for kv in arg.split(separator: "|") {
                            let w = kv.split(separator: "=", maxSplits: 1).map(String.init), v = w.count > 1 ? w[1] : "", on = v == "1"
                            func rule(_ r: inout SortPlan.Rule) { if w[0].hasSuffix(".on") { r.on = on } else { r.folder = v } }
                            var p = j.plan
                            switch w[0].split(separator: ".")[0] {
                            case "strictness": p.strictness = Double(v) ?? 50
                            case "splits": p.splits = on
                            case "apart": p.blurredByType = on
                            case "subfolders": p.subfolders = on
                            case "copies": p.copies = on
                            case "blurred": rule(&p.blurred)
                            case "faces": rule(&p.faces)
                            case "eyes": rule(&p.eyes)
                            case "raw": rule(&p.raw)
                            case "pictures": rule(&p.pictures)
                            case "videos": rule(&p.videos)
                            default: print("unknown rule", w[0])
                            }
                            j.plan = p
                        }
                        // Reading the folder again starts a little later.
                        try? await Task.sleep(for: .seconds(0.7))
                    }
                    await sortState(m)
                case "sort-show": if let j = m.sortJob { if arg == "close" || arg == "whole" { j.closeUp = arg == "close" } else { j.shown = arg == "Blurred" ? SortJob.page(.blurred) : arg == "Eyes" ? SortJob.page(.eyes) : arg == "Faces" ? SortJob.page(.face) : arg == "stays" ? "" : arg } }
                case "sort-flip": if let j = m.sortJob { for n in arg.split(separator: "|") { if let i = j.items.first(where: { $0.url.lastPathComponent == n }) { j.flip(i) } else { print("no", n) } } }; await sortState(m)
                case "sort-run": let t = Date(); await m.sortJob?.sort(m); if let r = m.sortJob?.report { print(String(format: "SORTED in %.2f s:", Date().timeIntervalSince(t)), r.done, "into", r.folders.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }, "failed", r.failed.map { "\($0.name): \($0.why)" }, "strip", m.items.map { $0.url.path.replacingOccurrences(of: m.sortJob?.folder?.path ?? "-", with: "") }.prefix(8), "now", m.current?.url.lastPathComponent ?? "-") } else { print("SORTED nothing", m.sortJob?.problem ?? "-") }; fflush(stdout)
                case "sort-undo": let t = Date(); await m.sortJob?.undo(m); print(String(format: "UNDONE in %.2f s", Date().timeIntervalSince(t)), "strip", m.items.map { $0.url.path.replacingOccurrences(of: m.sortJob?.folder?.path ?? "-", with: "") }.prefix(8)); await sortState(m)
                case "sort-sharp": if let l = m.sortJob?.sharp { let f = m.sortJob?.folder; m.sortJob = nil; m.open(l, instead: m.home, from: f); try? await Task.sleep(for: .seconds(1)); print("SHARP", l.count, "open", m.items.count, m.current?.url.lastPathComponent ?? "-"); fflush(stdout) }
                case "sort-large": if let j = m.sortJob { if arg == "off" { j.large = nil } else if let n = Int(arg) { j.turn(n) } else if let i = j.items.first(where: { $0.url.lastPathComponent == arg }) { j.enlarge(i) }; print("LARGE", j.large.map { "\($0.list[$0.at].url.lastPathComponent) \($0.at + 1) of \($0.list.count)" } ?? "none"); fflush(stdout) }
                case "sort-scroll":         // points down, and in how many seconds
                    @MainActor func find(_ v: NSView) -> [NSScrollView] { if let s = v as? NSScrollView { return [s] }; return v.subviews.flatMap(find) }
                    let n = arg.split(separator: ",").compactMap { Double($0) }
                    if let v = NSApp.windows.first(where: { $0.sheetParent != nil })?.contentView.map(find)?.filter({ $0.convert($0.bounds, to: nil).minX < 100 }).max(by: { $0.bounds.height < $1.bounds.height }) {
                        let steps = max(Int(n[1] * 60), 1), from = v.contentView.bounds.origin.y
                        for i in 1...steps { v.contentView.scroll(to: CGPoint(x: 0, y: from + n[0] * Double(i) / Double(steps))); v.reflectScrolledClipView(v.contentView); try? await Task.sleep(for: .milliseconds(16)) }
                        print("SCROLLED to", Int(v.contentView.bounds.origin.y), "of", Int(v.documentView?.frame.height ?? 0)); fflush(stdout)
                    }
                case "sort-close": m.sortJob = nil
                case "forget": m.removeSelected(); print("FORGOTTEN, left", m.items.count); fflush(stdout)
                case "select-first": m.selected = Set(m.shown.prefix(Int(arg) ?? 2).map(\.id))
                case "menu": print("MENU", m.filterMenu().items.map { $0.isSeparatorItem ? "|" : "\($0.title)\($0.badge.map { " [\($0.stringValue ?? "\($0.itemCount)")]" } ?? "")\($0.isEnabled ? "" : " off")\($0.state == .on ? " ✓" : "")" }.joined(separator: "; ")); fflush(stdout)
                case "better": if arg == "both" { m.chooseBoth() } else { m.choose(left: arg == "left") }
                case "end": m.endDuel(rejecting: arg == "reject")
                case "closer": if m.duel != nil { m.duelZoomed.toggle() } else { m.zoomToFace() }
                case "hold":         // what holding the arrow key does: a step every so many milliseconds
                    let n = arg.split(separator: ",").compactMap { Int($0) }, t = Date()
                    var seen = 0, last = m.photo?.url
                    for _ in 0..<n[0] { m.step(1, repeated: true); try? await Task.sleep(for: .milliseconds(n[1])); if m.photo?.url != last { seen += 1; last = m.photo?.url } }
                    let arrived = Date()
                    while m.photo?.url != m.currentID { try? await Task.sleep(for: .milliseconds(2)) }
                    print(String(format: "HOLD %d steps in %.2f s, %d shown on the way, last one after %.0f ms", n[0], arrived.timeIntervalSince(t), seen, Date().timeIntervalSince(arrived) * 1000)); fflush(stdout)
                case "picks":
                    let c = m.current
                    print("PICKS", c?.url.lastPathComponent ?? "-", "mark", c?.mark ?? 0, "series", c?.seriesID.map { "\((c?.seriesPlace ?? 0) + 1)/\(c?.seriesCount ?? 0) of \($0)" } ?? "-", "best", c?.isBest ?? false, "| shown", m.shown.count, "of", m.items.count, "rejected", m.count(.rejected), "best", m.count(.best), "closed", m.count(.blinking), "soft", m.count(.soft), "rated", m.count(.stars(1)), "selected", m.selected.count,
                          "undo", m.undoReady, m.redoReady, "duel", m.duel.map { "\($0.left.lastPathComponent) \($0.right.lastPathComponent) waiting \($0.waiting.count) kept \($0.kept.count) winner \($0.winner?.lastPathComponent ?? "-")" } ?? "-", "thumbs", m.items.filter { $0.thumb != nil }.count, "msg", m.message ?? "-"); fflush(stdout)
                case "split": m.splitAt = Double(arg).map { CGFloat($0) }
                case "noise": if arg == "auto" { m.autoNoise() } else { let n = arg.split(separator: ",").compactMap { Double($0) }; m.newUndoStep(); m.adj.noiseLuminance = n[0]; m.adj.noiseColor = n[1] }; let t = Date(); try? await Task.sleep(for: .milliseconds(60)); while m.cleaning { try? await Task.sleep(for: .milliseconds(10)) }; print(String(format: "NOISE %.0f %.0f after %.2f s", m.adj.noiseLuminance, m.adj.noiseColor, Date().timeIntervalSince(t)), "known", m.photo?.knowsNoise ?? false, "msg", m.message ?? "-"); fflush(stdout)
                case "straighten": m.straighten(); while m.straightening { try? await Task.sleep(for: .milliseconds(20)) }; print("STRAIGHT", m.adj.geometry.straighten, m.adj.geometry.vertical, "msg", m.message ?? "-"); fflush(stdout)
                case "version": m.addVersion(arg == "mono" ? .mono : arg == "blank" ? .blank : .same)
                case "show-version": m.showVersion(Int(arg) ?? 0)
                case "drop-version": m.dropVersion(Int(arg) ?? 0)
                case "versions": print("VERSIONS", m.versions.names, "active", m.versions.active, "mono", m.adj.mono.map(\.rawValue) ?? "-", "exp", m.adj.exposure, "badge", m.current?.versions ?? 0, "edited", m.current?.isEdited ?? false, "undo", m.canUndo); fflush(stdout)
                case "match-set": let t = Date(); m.matchSelection(); while m.matching != nil { try? await Task.sleep(for: .milliseconds(20)) }; print(String(format: "MATCHED in %.1f s:", Date().timeIntervalSince(t)), m.message ?? "-"); for i in m.items { let e = i.key.flatMap(Storage.loadEdits); print("  ", i.url.lastPathComponent, e?.exposure ?? 0, e?.temperature ?? 0, e?.tint ?? 0, e?.look?.id ?? "-") }; fflush(stdout)
                case "recipe": if let r = FujiRecipe.readyMade.first(where: { $0.name == arg }) { m.chooseLook(r.selection) }
                case "edit-recipe": if let r = FujiRecipe.read(arg.replacingOccurrences(of: "/", with: "\n")) { m.edit(r) } else { m.edit(FujiRecipe()) }
                case "close-recipe": m.closeRecipe(saving: arg == "save")
                case "wheel", "swipe":       // over the film menu of the recipe: lines of a mouse wheel, or pixels on a trackpad
                    guard let c = filmMenu() else { print("no scroll place"); break }
                    if let e = CGEvent(scrollWheelEvent2Source: nil, units: p[0] == "wheel" ? .line : .pixel, wheelCount: 1, wheel1: Int32(arg) ?? 0, wheel2: 0, wheel3: 0), let n = NSEvent(cgEvent: e) { c.scrollWheel(with: n) }
                    print("FILM", m.recipe?.film.name ?? "-", "look", m.adj.look?.id ?? "-"); fflush(stdout)
                case "film-menu":           // goes through the open list without opening it: the numbers, then "esc" or "pick"
                    guard let b = filmMenu(), let d = b.menu?.delegate else { print("no film menu"); break }
                    d.menuWillOpen?(b.menu!)
                    for w in arg.split(separator: ",") {
                        if let i = Int(w) { d.menu?(b.menu!, willHighlight: b.item(at: i)); b.selectItem(at: i) } else { d.menuDidClose?(b.menu!); if w == "pick" { b.sendAction(b.action, to: b.target) }; try? await Task.sleep(for: .milliseconds(150)) }
                        // Only what also runs while a list is open.
                        runLikeAnOpenMenu()
                        print("FILM", w, m.recipe?.film.name ?? "-", "on the photo:", m.adj.look.map { m.library.name(for: $0) } ?? "-"); fflush(stdout)
                    }
                case "repeat":              // an arrow key held down for so many repeats, 30 a second as macOS sends them
                    guard let w = NSApp.windows.first(where: \.isVisible) else { break }
                    let n = Int(arg) ?? 30, t = Date()
                    for _ in 0..<abs(n) {
                        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: n > 0 ? 125 : 126) { NSApp.postEvent(e, atStart: false) }
                        try? await Task.sleep(for: .milliseconds(33))
                    }
                    print(String(format: "HELD %d in %.2f s", n, Date().timeIntervalSince(t))); fflush(stdout)
                case "order": let s = m.lookSections; print("GROUPS", s.map(\.title).joined(separator: ", ")); for g in s where g.title == "Favourites" || g.title == arg { print("  ", g.title, g.entries.map(\.name).prefix(8)) }; fflush(stdout)
                case "star": m.starCurrent()
                case "tab": m.lookTab = LookTab(rawValue: arg) ?? .people
                case "hide": if let e = m.allLookSections.lazy.flatMap(\.entries).first(where: { $0.name == arg }) { m.hideLook(e) }
                case "show-hidden": m.showHidden()
                case "suited": let t = Date(); m.showSuited(); while m.suitedLooks.isEmpty, Date().timeIntervalSince(t) < 8 { try? await Task.sleep(for: .milliseconds(5)) }; print(String(format: "SUITED after %.2f s:", Date().timeIntervalSince(t)), m.wallLooks(LookWall(group: AppModel.suited)).prefix(6).map(\.name).joined(separator: ", "), "| learned from", m.taste.choices.count); fflush(stdout)
                case "wall": if let n = Int(arg) { m.chooseFromWall(n - 1) } else if arg == "next" { m.turnWall(1) } else if arg == "back" { m.turnWall(-1) } else { m.toggleWall() }; print("WALL", m.wall.map { "\($0.group) \($0.page + 1): " + m.wallLooks($0).dropFirst($0.page * 6).prefix(6).map(\.name).joined(separator: ", ") } ?? "closed"); fflush(stdout)
                case "sheet": m.showFinish = arg == "finish"; m.showImport = arg == "import"; m.showID = arg == "id"
                case "printery": m.openInPrintery(); while m.exportProgress != nil { try? await Task.sleep(for: .milliseconds(30)) }; try? await Task.sleep(for: .seconds(1.5)); print("MESSAGE", m.message ?? "-"); fflush(stdout)
                case "card": m.card = URL(fileURLWithPath: arg)
                case "lens": m.setAperture(Double(arg)); while m.findingDepth { try? await Task.sleep(for: .milliseconds(20)) }
                case "lens-from-masks": m.openLens(); while m.findingDepth { try? await Task.sleep(for: .milliseconds(20)) }
                case "focus-at": let n = arg.split(separator: ",").compactMap { Double($0) }; m.pickFocus(at: CGPoint(x: n[0], y: n[1])); while m.findingDepth { try? await Task.sleep(for: .milliseconds(20)) }
                case "sweep-lens": for i in 0..<40 { m.adj.lens?.strength = 60 + Double(i) * 4; try? await Task.sleep(for: .milliseconds(25)) }
                case "sky": m.chooseSky(arg == "none" ? nil : arg == "own" ? m.library.skies.last?.id : arg); while m.findingSky { try? await Task.sleep(for: .milliseconds(30)) }
                case "add-sky": m.add(skies: [URL(fileURLWithPath: arg)]); while m.findingSky { try? await Task.sleep(for: .milliseconds(30)) }; print("SKIES", m.library.skies.map(\.name)); fflush(stdout)
                case "pimples": m.setPimples(arg != "off")
                case "finish":              // the parts to do, for example light,noise,look
                    var p = FinishPlan(); let w = arg.split(separator: ",").map(String.init); p.light = w.contains("light"); p.noise = w.contains("noise"); p.straighten = w.contains("straight"); p.skin = w.contains("skin"); p.pimples = w.contains("pimples"); p.circles = w.contains("circles") ? 50 : 0
                    m.finish(p, sameLook: w.contains("look"))
                case "finished":
                    let t = ProcessInfo.processInfo.systemUptime
                    while m.finishing != nil { try? await Task.sleep(for: .milliseconds(20)) }
                    print(String(format: "FINISHED after %.1f s:", ProcessInfo.processInfo.systemUptime - t), m.message ?? "-"); fflush(stdout)
                case "msg": print("MESSAGE", m.message ?? "-"); fflush(stdout)
                case "search": m.lookSearch = arg
                case "focus": print("FOCUS", NSApp.windows.first(where: \.isVisible)?.firstResponder.map { "\(type(of: $0))" } ?? "-", "searching", m.searchingLooks, "found", m.lookRows.map(\.pair.count).reduce(0, +)); fflush(stdout)
                case "open-film-menu":      // really opens the list and presses these keys in it
                    guard let b = filmMenu() else { print("no film menu"); break }
                    var keys = arg.split(separator: ",").map(String.init)
                    let t = Timer(timeInterval: 0.3, repeats: true) { t in
                        MainActor.assumeIsolated {
                            print("MENU on", b.menu?.highlightedItem?.title ?? "-", "| film", m.recipe?.film.name ?? "-", "| on the photo:", m.adj.look.map { m.library.name(for: $0) } ?? "-"); fflush(stdout)
                            guard !keys.isEmpty else { t.invalidate(); b.menu?.cancelTracking(); return }
                            let code: UInt16 = ["down": 125, "up": 126, "esc": 53, "return": 36][keys.removeFirst()] ?? 53
                            for k in [NSEvent.EventType.keyDown, .keyUp] {
                                if let e = NSEvent.keyEvent(with: k, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: b.window?.windowNumber ?? 0, context: nil, characters: code == 36 ? "\r" : code == 53 ? "\u{1b}" : String(UnicodeScalar(code == 125 ? 0xF701 : 0xF700)!), charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
                            }
                        }
                    }
                    RunLoop.main.add(t, forMode: .common)
                    RunLoop.main.perform { b.performClick(nil); print("MENU closed"); fflush(stdout) }
                    try? await Task.sleep(for: .seconds(0.3 * Double(keys.count + 3)))
                case "looked": print("LOOKED", m.adj.look.map { m.library.name(for: $0) } ?? "none", "|", m.lookCursor ?? "-", "| grain", m.adj.grain, m.adj.grainSize, "clarity", m.adj.clarity, "sharp", m.adj.sharpenAmount, "undo", m.canUndo); fflush(stdout)
                case "recipes": print("RECIPES", m.library.recipes.map { "\($0.recipe.name) \($0.recipe.id)" }, "look", m.adj.look?.id ?? "-", "grain", m.adj.grain); fflush(stdout)
                case "filled":       // waits until everything painted over is gone
                    let t = Date(); try? await Task.sleep(for: .milliseconds(30))
                    while let ph = m.photo, !ph.hasRemoved(m.adj.retouch) || m.filling { try? await Task.sleep(for: .milliseconds(10)) }
                    print(String(format: "FILLED %d in %.2f s", m.adj.retouch.removals.count, Date().timeIntervalSince(t)), m.message ?? "-"); fflush(stdout)
                case "export-json":
                    var j = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(m.export)) as! [String: Any]
                    j.merge((try? JSONSerialization.jsonObject(with: Data(arg.utf8)) as? [String: Any]) ?? [:]) { $1 }
                    if let e = try? JSONDecoder().decode(ExportSettings.self, from: JSONSerialization.data(withJSONObject: j)) { m.export = e }
                case "scroll", "scroll-looks":       // moves the right panel, or the list of looks: "scroll 400"
                    @MainActor func find(_ v: NSView) -> [NSScrollView] { if let s = v as? NSScrollView { return [s] }; return v.subviews.flatMap(find) }
                    if let w = NSApp.windows.first(where: \.isVisible), let c = w.contentView, let v = find(c).filter({ let x = $0.convert($0.bounds, to: nil).minX; return (p[0] == "scroll" ? x > w.frame.width - 320 : x < 100) && $0.bounds.height > 200 }).first { v.contentView.scroll(to: CGPoint(x: 0, y: min(Double(arg) ?? 0, max((v.documentView?.frame.height ?? 0) - v.contentView.bounds.height, 0)))); v.reflectScrolledClipView(v.contentView) }
                case "copy": m.copyStyle()
                case "paste": m.pasteStyle()
                case "auto": m.auto()
                case "import": m.importLooks(arg.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
                case "match": m.match(URL(fileURLWithPath: arg))
                case "choose": m.chooseLook(LookSelection(listed: m.library.lightroom.first { $0.name == arg }?.id ?? arg))
                case "mask": m.tool = .masks; m.addMask(Mask.Kind(rawValue: arg) ?? .sky); while m.findingMask != nil { try? await Task.sleep(for: .milliseconds(50)) }
                case "suggest": m.suggestMask(); try? await Task.sleep(for: .milliseconds(400))
                case "face": m.toggleFace(Int(arg) ?? 0)
                case "smooth-faces": m.smoothFaces(arg != "off"); while m.findingFaces { try? await Task.sleep(for: .milliseconds(50)) }
                case "skin": for kv in arg.split(separator: ",") { let p = kv.split(separator: "="); m.setSkin(p[0] == "smoothing" ? \.smoothing : p[0] == "texture" ? \.texture : \.evenness, Double(p[1]) ?? 0) }
                case "skins": print("SKIN", m.adj.retouch.faces, m.adj.retouch.smoothing, m.adj.retouch.texture, m.adj.retouch.evenness, "found", m.facesFound ?? -1, "msg", m.message ?? "-"); for i in m.items { let r = i.key.flatMap(Storage.loadEdits)?.retouch; print("  ", i.url.lastPathComponent, r.map { "\($0.faces) \($0.smoothing) \($0.texture) \($0.evenness) strokes \($0.strokes.count)" } ?? "-") }
                case "sync": m.syncSelection()
                case "masks": print("MASKS", m.adj.masks.map { "\($0.kind.rawValue) ev \($0.exposure) faces \($0.faces.map { $0.sorted() } ?? []) strokes \($0.strokes.count)" }, "area", m.showMaskArea, "faces", m.facePictures.count, "msg", m.message ?? "-"); fflush(stdout)
                case "brush": m.brush = BrushMode(rawValue: arg) ?? .smooth
                case "brush-size": m.brushSize = Double(arg) ?? 0.02
                case "heal-size": m.healSize = Double(arg) ?? 16
                case "option": m.optionDown = arg == "on"
                case "heals": print("HEALS", m.adj.retouch.removals.map { "\($0.strokes.count) strokes" }, "settled", m.photo?.isSettled(m.adj) ?? false, "filling", m.filling, "msg", m.message ?? "-"); fflush(stdout)
                case "edits": for i in m.items { print("EDIT", i.url.lastPathComponent, i.isEdited, i.key.flatMap(Storage.loadEdits)?.look?.id.prefix(8) ?? "-", i.key.flatMap(Storage.loadEdits)?.masks.map { "\($0.kind.rawValue)\($0.exposure)" }.joined(separator: "+") ?? "") }; fflush(stdout)
                case "run-export": m.runExport(to: URL(fileURLWithPath: arg))
                case "crop":
                    let n = arg.split(separator: ",").compactMap { Double($0) }
                    m.newUndoStep(); m.adj.geometry.crop = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]); m.adj.geometry.straighten = n[4]
                case "print-file":
                    guard let ph = m.photo else { break }
                    do { let (cg, inches) = try PrintLayout.render(ph, m.adj, paper: Paper.all[0], border: 0.15, fill: true, matte: false, dpi: 720); try PrintLayout.write(cg, inches: inches, to: URL(fileURLWithPath: arg)); print("PRINT", cg.width, cg.height) }
                    catch { print("PRINT failed", error) }
                case "paint":                 // with the mouse over places in the photo, as fractions: "paint 0.35,0.23 0.37,0.24"
                    guard let photo = m.photo, let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let c = canvas(in: w) else { break }
                    let at = arg.split(separator: " ").map { q in let k = q.split(separator: ",").compactMap { Double($0) }, p = c.convert(m.onCanvas(CGPoint(x: k[0], y: k[1]), photo), to: nil); return CGPoint(x: p.x, y: w.frame.height - p.y) }
                    await stroke(at)
                    let t = Date()
                    while m.filling || m.photo.map({ !$0.hasRemoved(m.adj.retouch) }) ?? false || Date().timeIntervalSince(t) < 0.03 { try? await Task.sleep(for: .milliseconds(5)); if Date().timeIntervalSince(t) > 20 { break } }
                    print(String(format: "PAINTED, done after %.0f ms", Date().timeIntervalSince(t) * 1000)); fflush(stdout)
                case "drag", "click", "double":       // window points, top-left origin
                    let n = arg.split(separator: ",").compactMap { Double($0) }
                    await mouse(CGPoint(x: n[0], y: n[1]), n.count > 2 ? CGPoint(x: n[2], y: n[3]) : nil, clicks: p[0] == "double" ? 2 : 1)
                case "shift-click", "cmd-click": let n = arg.split(separator: ",").compactMap { Double($0) }; await mouse(CGPoint(x: n[0], y: n[1]), nil, clicks: 1, holding: p[0] == "cmd-click" ? .command : .shift)
                case "choice": print("CHOICE", m.selected.map { $0.deletingPathExtension().lastPathComponent }.sorted().joined(separator: " "), m.choice.isMarked ? "| marked" : "| not marked", m.choice.ticked ? "ticked" : "", "| open", m.current?.url.deletingPathExtension().lastPathComponent ?? "-", "of", m.items.count, "| look", m.adj.look?.id ?? "-", "| arrows", m.arrows, "| undo", m.undoReady, m.canPutBack ? "puts back" : "", "|", m.message ?? "-"); fflush(stdout)
                case "strip": print("STRIP", m.items.map { $0.url.deletingPathExtension().lastPathComponent + ($0.isEdited ? "*" : "") + ($0.mark != 0 ? "\($0.mark)" : "") }.joined(separator: " ")); fflush(stdout)
                case "deselect": m.deselect()
                case "trash": m.trashSelected()
                case "will-answer":          // the next questions get this button, counted from the first, without a window; a second word is a file for its picture
                    let q = arg.split(separator: " ", maxSplits: 1).map(String.init), n = Int(q[0]) ?? 1
                    AppModel.answer = { a in
                        print("QUESTION", a.messageText, "|", a.informativeText.replacingOccurrences(of: "\n", with: " "), "|", a.buttons.map(\.title)); fflush(stdout)
                        if q.count > 1 { a.layout(); if let v = a.window.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: q[1])) } }
                        return .init(rawValue: 999 + n)
                    }
                case "key":
                    guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { break }
                    let w = main.attachedSheet ?? main
                    for t in [NSEvent.EventType.keyDown, .keyUp] {
                        let codes: [String: UInt16] = ["left": 123, "right": 124, "down": 125, "up": 126, "esc": 53, "return": 36, "space": 49, "delete": 51]
                        let held: NSEvent.ModifierFlags = arg.hasPrefix("shift-") ? .shift : [], arg = arg.replacingOccurrences(of: "shift-", with: "")
                        if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                                    characters: codes[arg] == nil ? arg : "", charactersIgnoringModifiers: codes[arg] == nil ? arg : "", isARepeat: false, keyCode: codes[arg] ?? 0) { if w === main || m.sortJob?.large != nil && arg != "esc" { NSApp.postEvent(e, atStart: false) } else if t != .keyDown || !w.performKeyEquivalent(with: e) { w.sendEvent(e) } }
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                case "menu-at", "right-menu-at":    // opens the menu there for a moment, prints it and chooses a line of it: "menu-at 211,60,Fujifilm Recipe…"
                    let n = arg.split(separator: ",", maxSplits: 2).map(String.init), left = p[0] == "menu-at"
                    guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { break }
                    let seen = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
                        MainActor.assumeIsolated {
                            guard let menu = note.object as? NSMenu else { return }
                            let t = Timer(timeInterval: 0.12, repeats: false) { _ in
                                MainActor.assumeIsolated {
                                    print("MENU", menu.items.map { $0.isSeparatorItem ? "|" : $0.title + ($0.isEnabled ? "" : " (off)") }); fflush(stdout)
                                    menu.cancelTracking()
                                    if n.count > 2, let i = menu.items.firstIndex(where: { $0.title == n[2] }) { menu.performActionForItem(at: i) }
                                }
                            }
                            RunLoop.main.add(t, forMode: .common)
                        }
                    }
                    if let e = NSEvent.mouseEvent(with: left ? .leftMouseDown : .rightMouseDown, location: CGPoint(x: Double(n[0]) ?? 0, y: w.frame.height - (Double(n[1]) ?? 0)), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .seconds(1))
                    NotificationCenter.default.removeObserver(seen)
                case "direct": direct = arg == "on"
                case "mid-drag": midDrag = arg      // the next drag stops for a picture before the button is let go
                case "front": NSApp.activate(ignoringOtherApps: true); NSApp.windows.first(where: \.isVisible)?.makeKeyAndOrderFront(nil); print("KEY", NSApp.isActive, NSApp.keyWindow != nil)
                case "values": print("VALUES", arg, "| exp", m.adj.exposure, "contrast", m.adj.contrast, "look", m.adj.look?.id ?? "-", "tool", m.tool.rawValue, "zoom", m.zoom ?? -1, "pan", m.pan, "crop", m.adj.geometry.crop, "text", m.adj.texts.first.map { "\($0.x) \($0.y) \($0.size)" } ?? "-", "photo", m.current?.url.lastPathComponent ?? "-", "curve", m.adj.curve.master.count, "wheel", m.adj.grading.shadows.amount); fflush(stdout)
                case "sweep": for i in 0..<30 { m.adj.exposure = Double(i) / 30; try? await Task.sleep(for: .milliseconds(30)) }
                case "state": print("STATE", m.current?.url.lastPathComponent ?? "-", "items", m.items.count, "zoom", m.zoom ?? -1, "exp", m.adj.exposure, "look", m.adj.look?.id ?? "-", "texts", m.adj.texts.count, "undo", m.canUndo, "luts", m.library.luts.map(\.name), "presets", m.library.lightroom.count, "strokes", m.adj.retouch.strokes.count, "spots", m.adj.retouch.spots.count, "msg", m.message ?? "-"); fflush(stdout)
                case "window": if let w = NSApp.windows.first(where: \.isVisible) { print("WINDOW", w.windowNumber, w.frame.width, w.frame.height); fflush(stdout) }
                case "size": let n = arg.split(separator: "x").compactMap { Double($0) }; NSApp.windows.first(where: \.isVisible)?.setFrame(CGRect(x: 0, y: 40, width: n[0], height: n[1]), display: true)
                case "shot": shoot(arg)
                case "seen": print("SEEN", NSApp.windows.first(where: \.isVisible)?.occlusionState.contains(.visible) == true ? "yes" : "no, other windows cover it"); fflush(stdout)
                case "flip":          // steps through photos one by one and times each until it is on screen
                    var ms: [Double] = []
                    for _ in 0..<(Int(arg) ?? 10) {
                        let t = Date(), from = m.currentID
                        m.step(1)
                        while m.currentID == from || m.photo?.url != m.currentID { try? await Task.sleep(for: .milliseconds(2)); if Date().timeIntervalSince(t) > 5 { break } }
                        ms.append(Date().timeIntervalSince(t) * 1000)
                    }
                    ms.sort(); print(String(format: "FLIP %d photos: middle %.0f ms, slowest %.0f ms", ms.count, ms[ms.count / 2], ms.last ?? 0)); fflush(stdout)
                case "pulse": Pulse.shared.report(arg)
                case "scarce": m.memoryChanged(scarce: true, critical: arg == "critical")
                case "memory":       // what macOS counts for Photery now, and the most since the last time
                    var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
                    print(String(format: "MEMORY %@%@: %.0f MB now, %.0f MB at most since the start", arg, env["MallocLargeCache"] == "0" ? "" : " (large blocks are kept!)", Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)); fflush(stdout)
                case "quit": NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)     // not from inside a task, as with ⌘Q
                case "menu-quit": if let m = NSApp.mainMenu?.items.first?.submenu, let i = m.items.lastIndex(where: { $0.keyEquivalent == "q" }) { print("menu", m.items[i].title); fflush(stdout); RunLoop.main.perform { MainActor.assumeIsolated { NSApp.mainMenu?.items.first?.submenu?.performActionForItem(at: i) } } }
                case "close-window": NSApp.windows.first(where: \.isVisible)?.perform(#selector(NSWindow.performClose(_:)), with: nil, afterDelay: 0)
                case "answer":              // the next question is answered with this button, counted from the right
                    let n = Int(arg) ?? 1, t = Timer(timeInterval: 0.2, repeats: true) { t in
                        MainActor.assumeIsolated { if let w = NSApp.modalWindow { print("QUESTION", (w.contentView.map(texts) ?? []).joined(separator: " | ")); fflush(stdout); NSApp.stopModal(withCode: .init(rawValue: 999 + n)); t.invalidate() } }
                    }
                    RunLoop.main.add(t, forMode: .common)
                case "thumbs": print("THUMBS", m.items.prefix(6).map { i in i.thumb?.cgImage(forProposedRect: nil, context: nil, hints: nil).map { String(format: "%.0f", colourful($0)) } ?? "-" }.joined(separator: " ")); fflush(stdout)
                case "unwritten": print("UNWRITTEN", m.openChanges); fflush(stdout)
                default: print("unknown step", p[0])
                }
            }
        }
    }

    /// Notices when the window would freeze: how long the main thread was too busy to answer.
    @MainActor private final class Pulse {
        static let shared = Pulse()
        private var last = CACurrentMediaTime(), gaps: [Double] = [], timer: DispatchSourceTimer?
        func report(_ name: String) {
            if timer == nil {
                let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
                t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .nanoseconds(0))
                t.setEventHandler { [self] in MainActor.assumeIsolated { let n = CACurrentMediaTime(); gaps.append((n - last) * 1000); last = n } }
                t.resume(); timer = t
            } else {
                var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
                let long = gaps.filter { $0 > 34 }.sorted(by: >)
                print(String(format: "PULSE %@: longest freeze %.0f ms, %d longer than two frames, memory %.0f MB", name, gaps.max() ?? 0, long.count, Double(info.phys_footprint) / 1_048_576), long.prefix(6).map { Int($0) }); fflush(stdout)
            }
            gaps = []; last = CACurrentMediaTime()
        }
    }

    @MainActor private static func texts(_ v: NSView) -> [String] { [(v as? NSTextField)?.stringValue ?? (v as? NSButton)?.title].compactMap { $0 }.filter { !$0.isEmpty } + v.subviews.flatMap(texts) }
    /// 0 for black and white.
    private static func colourful(_ c: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: 40 * 40 * 4)
        CGContext(data: &px, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(c, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        return Double((0..<1600).reduce(0) { $0 + Int(px[$1 * 4..<$1 * 4 + 3].max()!) - Int(px[$1 * 4..<$1 * 4 + 3].min()!) }) / 1600
    }
    @MainActor private static func runLikeAnOpenMenu() { RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.05)) }
    @MainActor private static func filmMenu() -> LiveMenu.Menu? {
        func find(_ v: NSView) -> LiveMenu.Menu? { v as? LiveMenu.Menu ?? v.subviews.lazy.compactMap(find).first }
        return NSApp.windows.first(where: \.isVisible)?.contentView.flatMap(find)
    }
    @MainActor private static func canvas(in w: NSWindow) -> PhotoView? { func find(_ v: NSView) -> PhotoView? { v as? PhotoView ?? v.subviews.lazy.compactMap(find).first }; return w.contentView.flatMap(find) }
    /// The mouse pressed at the first place, moved along all others, and let go.
    @MainActor private static func stroke(_ p: [CGPoint]) async {
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let a = p.first else { return }
        serial += 1
        func send(_ t: NSEvent.EventType, _ q: CGPoint) async {
            if let e = NSEvent.mouseEvent(with: t, location: CGPoint(x: q.x, y: w.frame.height - q.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: serial, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            try? await Task.sleep(for: .milliseconds(12))
        }
        await send(.leftMouseDown, a)
        for (n, q) in p.enumerated().dropFirst() { let b = p[n - 1]; for i in 1...5 { let f = CGFloat(i) / 5; await send(.leftMouseDragged, CGPoint(x: b.x + (q.x - b.x) * f, y: b.y + (q.y - b.y) * f)) } }
        if let s = midDrag { midDrag = nil; try? await Task.sleep(for: .milliseconds(300)); shoot(s); try? await Task.sleep(for: .milliseconds(120)); shoot(s) }
        await send(.leftMouseUp, p.last!)
        try? await Task.sleep(for: .milliseconds(20))
    }
    @MainActor private static var serial = 1000
    @MainActor private static var direct = false, midDrag: String?
    /// The little window that hangs on a button.
    @MainActor private static var popover: NSWindow? { NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
    @MainActor private static func mouse(_ a: CGPoint, _ b: CGPoint?, clicks: Int, in other: NSWindow? = nil, holding flags: NSEvent.ModifierFlags = []) async {
        guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
        let w = other ?? main.attachedSheet ?? main, h = w.frame.height
        func send(_ t: NSEvent.EventType, _ q: CGPoint, _ n: Int) async {
            serial += t == .leftMouseDown ? 1 : 0
            if let e = NSEvent.mouseEvent(with: t, location: CGPoint(x: q.x, y: h - q.y), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                          eventNumber: serial, clickCount: n, pressure: t == .leftMouseUp ? 0 : 1) {
                if direct { w.sendEvent(e) } else { NSApp.postEvent(e, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        for n in 1...clicks {
            await send(.leftMouseDown, a, n)
            if let b { for i in 1...8 { let f = CGFloat(i) / 8; await send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), n) } }
            if let p = midDrag { midDrag = nil; try? await Task.sleep(for: .milliseconds(350)); shoot(p); try? await Task.sleep(for: .milliseconds(120)); shoot(p) }
            await send(.leftMouseUp, b ?? a, n)
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    /// While the screen is locked, macOS shows no windows. The window then draws itself, with the photo put in its place.
    @MainActor private static func draw(_ w: NSWindow, _ path: String) {
        func canvas(_ v: NSView) -> PhotoView? { v as? PhotoView ?? v.subviews.lazy.compactMap(canvas).first }
        guard let v = w.contentView else { return }
        var copy: NSImageView?
        if let c = canvas(v), let cg = c.picture() { let i = NSImageView(frame: c.bounds); i.image = NSImage(cgImage: cg, size: c.bounds.size); i.imageScaling = .scaleAxesIndependently; c.addSubview(i); copy = i }
        v.layoutSubtreeIfNeeded(); v.displayIfNeeded()
        if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        copy?.removeFromSuperview()
    }

    /// Saves a picture of Photery's own window (or the sheet on it).
    @MainActor private static func shoot(_ path: String, of other: NSWindow? = nil) {
        typealias Make = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }),
              let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let window = other ?? main.attachedSheet ?? main
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 || (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] != nil { draw(window, path); return }
        guard let cg = unsafeBitCast(f, to: Make.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue(),
              let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { print("no picture"); return }
        CGImageDestinationAddImage(d, cg, nil)
        CGImageDestinationFinalize(d)
        print("shot", cg.width, cg.height); fflush(stdout)
    }
}

/// Files on their way to a window, for checks without a mouse.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("photery.check")), draggingLocation: NSPoint, draggingDestinationWindow: NSWindow?, files: [URL]
    init(_ files: [URL], _ at: CGPoint, _ w: NSWindow) { self.files = files; draggingLocation = at; draggingDestinationWindow = w; draggingPasteboard.clearContents(); draggingPasteboard.writeObjects(files.map { $0 as NSURL }) }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 7 }
    var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to p: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop: ObjCBool = false; for (i, u) in files.enumerated() where !stop.boolValue { block(NSDraggingItem(pasteboardWriter: u as NSURL), i, &stop) }
    }
}
