import SwiftUI
import PhoteryCore

struct LooksPanel: View {
    @Bindable var model: AppModel
    @State private var renaming: String?
    @State private var newName = ""
    @State private var details: LightroomPreset?
    @State private var noting: LookEntry?
    @State private var newNote = ""
    @FocusState private var searching: Bool
    @State private var dragger = LookDragger()

    private var library: Library { model.library }

    var body: some View { if model.recipe != nil { RecipeEditor(model: model) } else { looks } }
    private var looks: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Looks").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                IconButton(symbol: "square.grid.3x2", help: "Six looks side by side (L)", active: model.wall != nil) { model.toggleWall() }.disabled(model.photo == nil)
                Button("Import…") { model.chooseLooks() }.buttonStyle(SmallButton())
                    .help("Lightroom presets (.xmp, .lrtemplate, .dng), LUTs (.cube, .3dl), .zip packs or whole folders")
            }
            .padding(.horizontal, 12).frame(height: 40)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                TextField("Search looks", text: $model.lookSearch).textFieldStyle(.plain).font(.system(size: 12))
                    .focused($searching).onChange(of: searching) { _, on in model.searchingLooks = on }
                    .onSubmit { searching = false }.onExitCommand { model.lookSearch = ""; searching = false }
                if !model.lookSearch.isEmpty { Button { model.lookSearch = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.dim) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }
            .padding(.horizontal, 8).frame(height: 26).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 12).padding(.bottom, 8)
            ScrollViewReader { proxy in ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let none = model.adj.look == nil
                    Button { if !none || model.selected.count > 1 { model.chooseLook(nil) } } label: {
                        HStack { Text("No look"); Spacer(); if none { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) } }
                            .font(.system(size: 12, weight: none ? .semibold : .regular)).padding(.horizontal, 9).frame(height: 27)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(none ? .isSelected : []).padding(.bottom, 2)
                    Button { model.chooseMatch() } label: {
                        HStack { Text("Match a photo…"); Spacer(); Image(systemName: "photo.on.rectangle").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                            .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 27).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.photo == nil).padding(.bottom, 4)
                        .help("Choose any picture whose colours you like, such as a saved post, and Photery builds a look from it")
                    Button { model.startRecipe() } label: {
                        HStack { Text("Fujifilm recipe…"); Spacer(); Image(systemName: "film").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                            .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 27).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.bottom, 4)
                        .help("Write a recipe with the settings of a Fujifilm camera, or copy one from a web page first and it is filled in for you")

                    ForEach(model.lookRows) { row($0) }
                }.padding(.horizontal, 12).padding(.bottom, 14)
                    .background(ScrollAnchor { dragger.anchor = $0 })
                    .simultaneousGesture(DragGesture(minimumDistance: 7, coordinateSpace: .named("looks")).onChanged { dragger.changed($0, model) }.onEnded { _ in dragger.ended(model) })
            }
            .coordinateSpace(.named("looks")).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dragger.height = $0 }
            .overlay { GroupSorter(model: model, dragger: dragger) }.overlay(alignment: .topLeading) { DraggedLook(model: model, dragger: dragger) }.clipped()
            // Stepping with the arrow keys keeps the chosen look in view.
            .onChange(of: model.lookCursor) { _, c in
                if let r = model.lookRows.first(where: { r in r.pair.contains { r.section.key($0) == c } }) { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(r.id) } }
            } }
            if let look = model.adj.look {
                ValueSlider(title: "\(library.name(for: look)) strength", value: Binding(get: { model.adj.look?.strength ?? 100 }, set: { model.setLookStrength($0) }), range: 0...100, rest: 100, signed: false)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
        }
        .background(Theme.panel)
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let id = renaming, !newName.isEmpty { if var l = library.luts.first(where: { $0.id == id }) { l.name = newName; library.update(l) } else if let p = library.presets.first(where: { $0.look == id }) { library.renamePreset(p, newName) } else { library.rename(id, newName) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Note on “\(noting?.name ?? "")”", isPresented: Binding(get: { noting != nil }, set: { if !$0 { noting = nil } })) {
            TextField("For example: good for haldi", text: $newNote)
            Button("Save") { if let e = noting { let n = newNote.trimmingCharacters(in: .whitespacesAndNewlines); library.notes[e.unique] = n.isEmpty ? nil : n }; noting = nil }
            Button("Cancel", role: .cancel) { noting = nil }
        } message: { Text("It appears when you point at the look, and the search finds it.") }
        .alert(details?.name ?? "", isPresented: Binding(get: { details != nil }, set: { if !$0 { details = nil } })) { Button("OK") { details = nil } } message: {
            if let p = details { Text(about(p)) }
        }
    }

    private func about(_ p: LightroomPreset) -> String {
        var t: [String] = []
        if let d = p.difference { t.append("This file contained Lightroom's own rendering, so Photery matched itself to it. The average difference is \(String(format: "%.1f", d)); about 1 is only just visible side by side.") }
        else { t.append("This file holds slider values only. The result has the same character as in Lightroom but isn't identical. If the same preset comes as a DNG file, import that for a closer match.") }
        return (t + p.missing).joined(separator: "\n\n")
    }

    @ViewBuilder private func row(_ r: LookRow) -> some View {
        if r.pair.isEmpty { title(r.section) } else {
            HStack(alignment: .top, spacing: 8) {
                ForEach(r.pair, id: \.unique) { e in
                    LookTile(model: model, dragger: dragger, entry: e, section: r.section).contextMenu { menu(e) }.frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("looks")) } action: { dragger.tiles[r.section.key(e)] = $0 }
                        .onDisappear { dragger.tiles[r.section.key(e)] = nil }
                }
                if r.pair.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }.padding(.bottom, 8)
        }
    }
    /// The title of a group. A click folds or unfolds it, and Photery remembers that.
    private func title(_ s: LookSection) -> some View {
        let open = model.looksOpen(s.title, s.startsOpen), stars = s.title == LookSection.favourites, moving = dragger.dragged != nil
        return VStack(alignment: .leading, spacing: 2) {
            Button { if !dragger.justDragged { model.openLooks(s.title, !open) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    if stars { Image(systemName: "star.fill").font(.system(size: 9)) }
                    Text(s.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(s.entries.count)").font(.system(size: 10.5)).monospacedDigit()
                }.foregroundStyle(stars && moving && dragger.toFavourites ? Theme.accent : Theme.dim).frame(height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).help(stars ? "Looks with a star. They also stay in their groups." : "Click to fold or unfold, drag to move the whole group")
            if stars, s.entries.isEmpty {
                Text("Point at a look and click its star to keep it here, or press F.").font(.system(size: 11)).foregroundStyle(dragger.toFavourites ? Theme.accent : Theme.dim)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 14).padding(.bottom, 6)
            }
        }
        .padding(.bottom, 4)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("looks")) } action: { dragger.titles[s.title] = $0 }
        .onDisappear { dragger.titles[s.title] = nil }
    }

    @ViewBuilder private func menu(_ e: LookEntry) -> some View {
        if let r = e.recipe {
            if let o = e.own { Button("Change Recipe…") { model.edit(r, id: o.id) } } else { Button("Change and Save as My Recipe…") { model.edit(r) } }
        }
        if model.items.count > 1, e.preset == nil { Button("Apply to All \(model.items.count) Photos") { model.chooseLookForAll(e.selection) } }
        Button(library.favourites.contains(e.unique) ? "Remove from Favourites" : "Add to Favourites") { model.star(e) }
        Button("Note…") { newNote = e.note; noting = e }
        Divider()
        if let p = e.preset {
            Button("Rename…") { newName = p.name; renaming = p.look }
            Button("Delete Preset", role: .destructive) { library.removePreset(p) }
        } else if let r = e.recipe {
            Button("Save as .cube File…") { model.saveRecipeAsCube(r) }
            if let o = e.own { Button("Delete Recipe", role: .destructive) { library.remove(o) } }
        } else if let l = library.luts.first(where: { $0.id == e.id }) {
            Picker("Made For", selection: Binding(get: { l.space }, set: { s in var n = l; n.space = s; library.update(n); model.redraw(); model.refreshLookThumbs(delay: 0) })) {
                ForEach(LUTSpace.allCases.filter { $0 != .wide }, id: \.self) { Text($0.title).tag($0) }
            }
            Button("Rename…") { newName = l.name; renaming = l.id }
            Button("Move to Trash", role: .destructive) { if model.adj.look?.id == l.id { model.adj.look = nil }; library.remove(l) }
        } else if let p = library.lightroom.first(where: { $0.id == e.id }) {
            Button("About This Preset…") { details = p }
            Button("Save as .cube File…") { model.savePresetAsCube(p) }
            Button("Rename…") { newName = p.name; renaming = p.id }
            Button("Delete Preset", role: .destructive) { if model.adj.look?.id == p.id { model.adj.look = nil }; library.remove([p.id]) }
            Button("Delete All of “\(p.group)”", role: .destructive) {
                let ids = Set(library.lightroom.filter { $0.group == p.group }.map(\.id))
                if let l = model.adj.look?.id, ids.contains(l) { model.adj.look = nil }
                library.remove(ids)
            }
        } else if let l = BuiltInLook.all.first(where: { $0.id == e.id }) { Button("Save as .cube File…") { model.saveLookAsCube(l) } }
    }
}

/// The settings of a Fujifilm camera. The photo shows every change at once.
struct RecipeEditor: View {
    @Bindable var model: AppModel
    private var r: FujiRecipe { model.recipe ?? FujiRecipe() }
    private func value<V>(_ p: WritableKeyPath<FujiRecipe, V>) -> Binding<V> { Binding(get: { r[keyPath: p] }, set: { var n = r; n[keyPath: p] = $0; model.tryRecipe(n) }) }
    private func strength(_ title: String, _ p: WritableKeyPath<FujiRecipe, FujiRecipe.Strength>) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.dim); Segments(options: FujiRecipe.Strength.allCases.map { ($0, $0.name) }, selection: value(p)) }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Fujifilm recipe").font(.system(size: 12.5, weight: .semibold)); Spacer() }.padding(.horizontal, 12).frame(height: 40)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Name", text: value(\.name)).textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 8).frame(height: 27).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 6))
                    Button("Paste a Recipe") {
                        if let s = NSPasteboard.general.string(forType: .string), var n = FujiRecipe.read(s) { if r.name != "My recipe" { n.name = r.name }; model.tryRecipe(n); model.flash("Recipe read") }
                        else { model.say("There is no recipe on the clipboard. Copy the text of one from a web page first. It has to name a film simulation, such as Classic Chrome.") }
                    }.buttonStyle(SmallButton()).help("Copy the settings from a web page, then click here")
                    HStack { Text("Film").font(.system(size: 12)); LiveMenu(name: "Film", titles: FilmSimulation.allCases.map(\.name), chosen: FilmSimulation.allCases.firstIndex(of: r.film) ?? 0, step: model.stepFilm) { model.tryFilm(FilmSimulation.allCases[$0]) } }
                        .help("Scroll here, or press ↑ and ↓, to go through the films")
                    VStack(alignment: .leading, spacing: 5) { Text("Dynamic range").font(.system(size: 11.5)).foregroundStyle(Theme.dim); Segments(options: [(100, "100"), (200, "200"), (400, "400")], selection: value(\.dynamicRange)) }
                    ValueSlider(title: "Highlights", value: value(\.highlight), range: -2...4, decimals: 1).help("As on the camera: plus is harder and brighter, minus is softer")
                    ValueSlider(title: "Shadows", value: value(\.shadow), range: -2...4, decimals: 1).help("As on the camera: plus is harder and darker, minus is softer")
                    if !r.film.isMono {
                        ValueSlider(title: "Colour", value: value(\.color), range: -4...4)
                        strength("Colour chrome", \.chrome); strength("Colour chrome blue", \.chromeBlue)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("White balance").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                        Segments(options: [(false, "As in the photo"), (true, "Kelvin")], selection: Binding(get: { r.kelvin != nil }, set: { var n = r; n.kelvin = $0 ? 5500 : nil; model.tryRecipe(n) }))
                    }
                    if r.kelvin != nil { ValueSlider(title: "Kelvin", value: Binding(get: { r.kelvin ?? 5500 }, set: { var n = r; n.kelvin = ($0 / 50).rounded() * 50; model.tryRecipe(n) }), range: 2500...10000, rest: 5500, signed: false) }
                    ValueSlider(title: "Red shift", value: value(\.red), range: -9...9)
                    ValueSlider(title: "Blue shift", value: value(\.blue), range: -9...9)
                    strength("Grain", \.grain)
                    if r.grain != .off { Toggle("Large grain", isOn: value(\.largeGrain)).toggleStyle(.checkbox).font(.system(size: 12)) }
                    ValueSlider(title: "Clarity", value: value(\.clarity), range: -5...5)
                    ValueSlider(title: "Sharpness", value: value(\.sharpness), range: -4...4)
                }.padding(.horizontal, 12).padding(.bottom, 14)
            }
            HStack {
                Button("Cancel") { model.closeRecipe(saving: false) }.buttonStyle(SmallButton())
                Spacer()
                Button("Save") { model.closeRecipe(saving: true) }.buttonStyle(SmallButton(prominent: true)).disabled(r.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(12).overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }.background(Theme.panel)
    }
}
