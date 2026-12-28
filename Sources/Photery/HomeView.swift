import AppKit
import SwiftUI
import PhoteryCore

/// What can be begun on the home screen.
enum HomeJob: String, CaseIterable, Identifiable {
    case edit, sort, pick, card
    case finish, faces, gallery, album, instagram, id, print, match
    static let large: [HomeJob] = [.edit, .sort, .pick, .card], small: [[HomeJob]] = [[.finish, .faces, .gallery, .album], [.instagram, .id, .print, .match]]
    var id: String { rawValue }

    var title: String {
        switch self {
        case .edit: "Edit Photos"; case .sort: "Sort a Folder"; case .pick: "Pick the Best Shots"; case .card: "Import from Memory Card"
        case .finish: "Finish a Whole Shoot"; case .faces: "Best Faces"; case .gallery: "Gallery for the Couple"; case .album: "Album Pages"
        case .instagram: "Instagram"; case .id: "ID and Passport Photos"; case .print: "Print"; case .match: "Match a Photo's Look"
        }
    }
    var line: String {
        switch self {
        case .edit: "Light, colours, looks, retouching and crop. Your originals are never changed."
        case .sort: "Moves blurred photos, RAW files, pictures and videos into folders of their own. You see everything first, and can undo it."
        case .pick: "Go through a shoot with stars and rejects. Closed eyes, soft faces and similar shots are pointed out."
        case .card: "Copies photos into a folder for each day and checks every copy. The card isn't changed."
        case .finish: "Light, noise, horizons and skin, photo by photo"
        case .faces: "A group photo in which everybody looks good"
        case .gallery: "They choose their favourites on the phone"
        case .album: "Laid out for you, ready to print"
        case .instagram: "Posts, carousels and stories in the right size"
        case .id: "The right size, several on one sheet"
        case .print: "With a preview of how it will look on your paper"
        case .match: "Takes over the colours of a picture you like"
        }
    }
    var button: String { switch self { case .edit: "Open Photos…"; case .sort: "Choose Folder…"; case .pick: "Choose a Shoot…"; default: "Import…" } }
    var symbol: String {
        switch self {
        case .edit: "slider.horizontal.3"; case .sort: "folder"; case .pick: "star"; case .card: "sdcard"
        case .finish: "wand.and.stars"; case .faces: "person.2.crop.square.stack"; case .gallery: "heart"; case .album: "book"
        case .instagram: "square.grid.3x3"; case .id: "person.crop.rectangle"; case .print: "printer"; case .match: "eyedropper"
        }
    }
    /// Works on a single photo.
    var takesOne: Bool { [.id, .print, .match].contains(self) }
    /// What stands above the list of files.
    var question: String {
        switch self {
        case .sort: "Choose the folder to sort. You will see everything before a file is moved."
        case .pick: "Choose the folder of the shoot, or some photos"
        case .finish: "Choose the photos to finish, or their folder"
        case .faces: "Choose two or more photos of the same people, taken one right after the other"
        case .gallery: "Choose the photos the couple should see, or their folder"
        case .album: "Choose the photos for the album, or their folder"
        case .instagram: "Choose the photos for the post"
        case .id: "Choose a photo with one face"
        case .print: "Choose the photo to print"
        case .match: "Choose the photo that should get the look. The picture you like comes next."
        case .edit, .card: "Choose photos, or a folder of photos"
        }
    }
}

extension AppModel {
    func goHome() {
        guard !home else { return }
        flush()
        // The photo on screen stands for its folder from now on.
        if let c = current?.url, let n = recent.firstIndex(where: { r in r.names?.contains(c.lastPathComponent) ?? true && c.path.hasPrefix(r.folder + "/") }) { recent[n].cover = c.path }
        pickingWhite = false; pickingFocus = false; home = true
    }
    func leaveHome() { if !items.isEmpty { home = false } }

    /// From a tile. Asks for the photos, unless some were dropped on it.
    func begin(_ job: HomeJob, with urls: [URL]? = nil) {
        switch job {
        case .card: showImport = true
        case .sort:
            if let urls {
                guard let f = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) else { say("Drop the whole folder here, not the photos in it."); return }
                startSort(f)
            } else {
                let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.message = job.question; p.prompt = "Choose"; p.directoryURL = current?.url.deletingLastPathComponent()
                if p.runModal() == .OK, let u = p.url { startSort(u) }
            }
        default:
            if let urls { open(job.takesOne ? Array(urls.prefix(1)) : urls, instead: true, then: job); return }
            let p = NSOpenPanel(); p.allowsMultipleSelection = !job.takesOne; p.canChooseDirectories = !job.takesOne; p.allowedContentTypes = Photo.contentTypes; p.message = job.question
            if p.runModal() == .OK { open(p.urls, instead: true, then: job) }
        }
    }
    enum OpenPhotos { case all, asChosen }
    /// Begins a job with the photos that are open. `all`: they were opened for it just now, so every one of them is meant.
    func begin(_ job: HomeJob, withOpenPhotosAs which: OpenPhotos) async {
        if job == .sort { startSort(current?.url.deletingLastPathComponent()); return }
        home = false
        if job == .pick { if items.count > 1 { picking = true } else { say("Open at least two photos to pick from.") }; return }
        // Everything else needs the photo itself.
        let first = currentID, t = Date()
        while isOpening, currentID == first, Date().timeIntervalSince(t) < 30 { try? await Task.sleep(for: .milliseconds(15)) }
        guard photo != nil, currentID == first, !home else { return }
        switch job {
        case .finish: if which == .all || selected.count < 2 { selectAll() }; showFinish = true
        case .faces: if which == .all { selectAll() }; startBestFaces()
        case .gallery: startGallery()
        case .album: startAlbum()
        case .instagram: if which == .all { selectAll() }; startInstagram()
        case .id: showID = true
        case .print: showPrint = true
        case .match: chooseMatch()
        case .edit, .sort, .pick, .card: break
        }
    }
    /// Which of the open photos a job would take, in words. Nil if there are none for it.
    func offer(_ job: HomeJob) -> String? {
        guard let c = current else { return nil }
        let one = "“\(c.url.lastPathComponent)”", some = selected.count > 1 ? "The \(selected.count.formatted()) selected photos" : nil
        func all(_ n: Int) -> String? { n > 1 ? "The \(n.formatted()) open photos" : nil }
        switch job {
        case .edit, .card: return nil
        case .sort: return "“\(c.url.deletingLastPathComponent().lastPathComponent)”, the folder of the open photo"
        case .pick: return all(items.count)
        case .finish: return some ?? all(items.count) ?? one
        case .gallery, .album: return some ?? all(shown.count { !$0.isRejected })
        case .faces: return some ?? { let n = facesFrom.count; return n > 1 ? "\(n) similar shots of \(one)" : nil }()
        case .instagram: return some ?? one
        case .id, .print, .match: return one
        }
    }
}

struct HomeView: View {
    @Bindable var model: AppModel
    @AppStorage("startsAtHome") private var starts = true
    @State private var again: [Recent] = []
    private let gap: CGFloat = 14

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("What would you like to do?").font(.system(size: 24, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text("Click a tile, or drop photos or a folder on it.").font(.system(size: 13)).foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 20)
                    if !model.items.isEmpty { ContinueButton(model: model) }
                }.frame(minHeight: 60).padding(.bottom, 20)
                row(HomeJob.large) { LargeTile(model: model, job: $0) }
                heading("More for your photos")
                VStack(spacing: 10) { ForEach(HomeJob.small, id: \.self) { jobs in row(jobs) { SmallTile(model: model, job: $0) } } }
                if !again.isEmpty {
                    heading("Open again")
                    HStack(alignment: .top, spacing: gap) { ForEach(again) { AgainTile(model: model, recent: $0) }; ForEach(again.count..<4, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity).frame(height: 1).accessibilityHidden(true) } }
                }
                Toggle("Show this screen when Photery starts", isOn: $starts).toggleStyle(.checkbox).font(.system(size: 11.5)).foregroundStyle(Theme.dim).padding(.top, 26)
            }
            .frame(maxWidth: 1200).padding(.horizontal, 36).padding(.top, 46).padding(.bottom, 24).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .task(id: "\(model.recent.hashValue) \(model.items.count) \(model.currentID?.path ?? "")") {
            // What is open already stands above. A disk may be slow, or not there at all.
            let list = model.recent.filter { model.item(URL(fileURLWithPath: $0.cover)) == nil }
            again = await Task.detached { Array(list.lazy.filter { r in r.urls.contains { FileManager.default.fileExists(atPath: $0.path) } }.prefix(4)) }.value
        }
    }
    /// Four of a kind, equally wide and equally high.
    private func row(_ jobs: [HomeJob], @ViewBuilder _ tile: @escaping (HomeJob) -> some View) -> some View {
        HStack(alignment: .top, spacing: gap) { ForEach(jobs) { tile($0).frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity) } }.fixedSize(horizontal: false, vertical: true)
    }
    private func heading(_ t: String) -> some View { Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim).padding(.top, 26).padding(.bottom, 10).accessibilityAddTraits(.isHeader) }
}

// MARK: - Tiles

/// Reacts to the pointer and to photos dropped on it. If photos are open already, it asks which ones are meant.
private struct Tile<Content: View>: View {
    let model: AppModel, job: HomeJob
    var marked = false
    @ViewBuilder let content: (Bool) -> Content
    @State private var over = false
    @State private var dropping = false
    @State private var asking = false
    /// There is a gallery whose couple may have answered.
    @State private var answers = false

    var body: some View {
        Button {
            answers = job == .gallery && !Storage.galleries().isEmpty
            if model.offer(job) == nil, !answers { model.begin(job) } else { asking = true }
        } label: {
            content(over || dropping || asking).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(over || asking ? Color(white: 0.195) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(dropping || marked ? Theme.accent : over || asking ? Color(white: 0.36) : Color(white: 0.225), lineWidth: dropping ? 2.5 : 1) }
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .accessibilityLabel(job.title).accessibilityHint(job.line)
        .onDrop(of: job == .card ? [] : [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers { if let u = await RootView.url(p) { urls.append(u) } }
                if !urls.isEmpty { model.begin(job, with: urls) }
            }
            return true
        }
        .popover(isPresented: $asking, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                if let o = model.offer(job) { choice(o, job == .sort ? "folder" : job.takesOne ? "photo" : "photo.on.rectangle") { Task { await model.begin(job, withOpenPhotosAs: .asChosen) } } }
                choice(model.items.isEmpty ? "Choose Photos…" : job == .sort ? "Choose Another Folder…" : job.takesOne ? "Choose Another Photo…" : "Choose Other Photos…", "ellipsis") { model.begin(job) }
                if answers { choice("Their Favourites, from a Copied Message", "heart") { model.readFavourites() } }
            }.padding(8).frame(minWidth: 230)
        }
    }
    private func choice(_ t: String, _ symbol: String, _ go: @escaping () -> Void) -> some View {
        // The question has to be gone before a window opens.
        ChoiceRow(title: t, symbol: symbol) { asking = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: go) }
    }
}
private struct ChoiceRow: View {
    let title: String, symbol: String, go: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: go) {
            HStack(spacing: 9) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 20); Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle); Spacer(minLength: 0) }
                .padding(.horizontal, 9).frame(maxWidth: 380).frame(height: 32).background(over ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(over ? .white : Theme.text).contentShape(Rectangle())
        }.buttonStyle(.plain).focusEffectDisabled().onHover { over = $0 }
    }
}

private struct LargeTile: View {
    let model: AppModel, job: HomeJob
    var body: some View {
        let card = job == .card ? model.card : nil
        Tile(model: model, job: job, marked: card != nil) { lit in
            VStack(alignment: .leading, spacing: 0) {
                JobPicture(job: job).frame(maxWidth: .infinity).frame(height: 116).background(Color(white: 0.105)).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                Text(job.title).font(.system(size: 15.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85).padding(.top, 14)
                Text(card.map { "“\(MemoryCard.name($0))” is in the Mac. Its photos are copied into a folder for each day, and every copy is checked." } ?? job.line)
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                Spacer(minLength: 14)
                Text(job.button).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 13).frame(height: 29)
                    .foregroundStyle(lit || job == .edit || card != nil ? .white : Theme.text).background(lit || job == .edit || card != nil ? Theme.accent : Color(white: 0.25), in: RoundedRectangle(cornerRadius: 7))
            }.padding(12)
        }
    }
}
private struct SmallTile: View {
    let model: AppModel, job: HomeJob
    var body: some View {
        Tile(model: model, job: job) { lit in
            HStack(spacing: 11) {
                Image(systemName: job.symbol).font(.system(size: 16)).foregroundStyle(lit ? Theme.accent : Theme.text).frame(width: 36, height: 36).background(Color(white: 0.105), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    Text(job.line).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(10).frame(maxHeight: .infinity, alignment: .leading)
        }
    }
}

/// Back to the photos that are open, with the Return key as well.
private struct ContinueButton: View {
    let model: AppModel
    @State private var over = false
    var body: some View {
        Button { model.leaveHome() } label: {
            HStack(spacing: 12) {
                Color(white: 0.2).overlay { if let t = model.current?.thumb { Image(nsImage: t).resizable().interpolation(.high).aspectRatio(contentMode: .fill) } }.frame(width: 62, height: 44).clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue").font(.system(size: 13.5, weight: .semibold))
                    Text("\(model.items.count.formatted()) photo\(model.items.count == 1 ? "" : "s") from “\(model.current?.url.deletingLastPathComponent().lastPathComponent ?? "")”").font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).frame(maxWidth: 230, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(over ? Theme.accent : Theme.dim)
            }
            .padding(.leading, 8).padding(.trailing, 14).frame(height: 60)
            .background(over ? Color(white: 0.195) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(over ? Color(white: 0.36) : Color(white: 0.225), lineWidth: 1) }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.keyboardShortcut(.defaultAction).help("Back to your photos (Return)")
            .onAppear { if let c = model.current { model.cellAppeared(c) } }.onChange(of: model.currentID) { if let c = model.current { model.cellAppeared(c) } }
    }
}

private struct AgainTile: View {
    let model: AppModel, recent: Recent
    @State private var picture: CGImage?
    @State private var over = false
    var body: some View {
        Button { model.open(recent.urls, instead: true) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color(white: 0.2).overlay { if let picture { Image(decorative: picture, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill) } }.frame(height: 124).clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(over ? Color(white: 0.55) : Color(white: 0.225), lineWidth: 1) }
                Text(recent.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).padding(.top, 8)
                Text(recent.line).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).padding(.top, 1)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.help((recent.folder as NSString).abbreviatingWithTildeInPath)
            .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: recent.folder)]) }; Button("Remove from This List") { model.recent.removeAll { $0.id == recent.id } } }
            .task(id: recent.cover) {
                let r = recent, catalog = Storage.catalog
                picture = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                    // If that photo is gone, the next one stands in for it.
                    let u = URL(fileURLWithPath: r.cover), at = FileManager.default.fileExists(atPath: u.path) ? u : r.urls.lazy.flatMap { r.names == nil ? Photo.inside($0) : [$0] }.first { FileManager.default.fileExists(atPath: $0.path) }
                    guard let at else { return nil }
                    // With the edits it has, as in the filmstrip.
                    let edited = (catalog.keys(for: [at])[at] ?? Photo.fingerprint(at)).flatMap { Storage.readPicture(Storage.thumbFile($0)) }
                    return edited ?? Photo.preview(at, side: 520)
                }.value
            }
    }
}

// MARK: - Pictures

/// What a job does, at a glance. Drawn here, so it needs no picture files.
private struct JobPicture: View {
    let job: HomeJob
    var body: some View {
        switch job {
        case .edit:
            GeometryReader { g in
                Scenery(.evening)
                Scenery(.evening).saturation(0.18).contrast(0.72).brightness(-0.08).mask(alignment: .leading) { Rectangle().frame(width: g.size.width / 2) }
                Rectangle().fill(.white).frame(width: 2).position(x: g.size.width / 2, y: g.size.height / 2)
                Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Color(white: 0.2)).frame(width: 24, height: 24).background(.white, in: Circle()).position(x: g.size.width / 2, y: g.size.height / 2)
            }
        case .sort:
            HStack(spacing: 0) {
                folder("Blurred", .noon, blur: 2.4); folder("RAW", .evening); folder("Photos", .forest); folder("Videos", .night, film: true)
            }.padding(.horizontal, 5)
        case .pick:
            HStack(spacing: 7) {
                shot(.noon, 0); shot(.evening, 5); shot(.forest, 3)
            }.padding(.horizontal, 8)
        default:
            HStack(spacing: 12) {
                Image(systemName: "sdcard.fill").font(.system(size: 42)).foregroundStyle(Color(white: 0.55))
                Image(systemName: "arrow.right").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.accent)
                HStack(spacing: 6) { day("Sat", .evening); day("Sun", .forest) }
            }
        }
    }
    private func folder(_ name: String, _ s: Scenery.Kind, blur: CGFloat = 0, film: Bool = false) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                ZStack { Scenery(s).blur(radius: blur); if film { Image(systemName: "play.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.95)).offset(y: -4) } }
                    .frame(width: 33, height: 33).clipShape(RoundedRectangle(cornerRadius: 3)).overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.85), lineWidth: 1.5) }.offset(y: -20)
                FolderFront().fill(LinearGradient(colors: blur > 0 ? [Theme.accent, Theme.accent.opacity(0.75)] : [Color(white: 0.66), Color(white: 0.5)], startPoint: .top, endPoint: .bottom)).frame(width: 42, height: 28)
            }.frame(height: 58, alignment: .bottom)
            Text(name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
        }.frame(maxWidth: .infinity)
    }
    private func shot(_ s: Scenery.Kind, _ stars: Int) -> some View {
        VStack(spacing: 8) {
            Scenery(s).opacity(stars == 0 ? 0.35 : 1).overlay { if stars == 0 { Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(0.9)) } }
                .aspectRatio(1.35, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 4)).overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(stars == 5 ? Theme.accent : .clear, lineWidth: 2) }
            HStack(spacing: 1.5) { ForEach(0..<5, id: \.self) { n in Image(systemName: "star.fill").font(.system(size: 7.5)).foregroundStyle(n < stars ? (stars == 5 ? Theme.accent : Color(white: 0.8)) : Color(white: 0.28)) } }
        }.frame(maxWidth: .infinity)
    }
    private func day(_ name: String, _ s: Scenery.Kind) -> some View { folder(name, s).frame(width: 46) }
}
/// The front of a folder, with its tab.
private struct FolderFront: Shape {
    func path(in r: CGRect) -> Path {
        let t = r.height * 0.17, c: CGFloat = 3.5
        var p = Path(); p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY + t, width: r.width, height: r.height - t), cornerSize: CGSize(width: c, height: c))
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY, width: r.width * 0.42, height: t * 2.4), cornerSize: CGSize(width: c, height: c))
        return p
    }
}
/// A little landscape.
private struct Scenery: View {
    enum Kind { case evening, noon, forest, night }
    let kind: Kind
    init(_ k: Kind) { kind = k }
    private var inks: (sky: [Color], far: Color, near: Color, sun: Color) {
        func c(_ h: UInt32) -> Color { Color(red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }
        switch kind {
        case .evening: return ([c(0x4B5B9B), c(0xE9896A), c(0xFFD08A)], c(0x8A4F78), c(0x3B2B52), c(0xFFF3CF))
        case .noon: return ([c(0x5FA8DC), c(0xCFE8F4)], c(0x7FA7A6), c(0x4C7F6B), c(0xFFFFFF))
        case .forest: return ([c(0xA8CFC4), c(0xF1EBCB)], c(0x6B9A6C), c(0x2F5B45), c(0xFFFBE2))
        case .night: return ([c(0x141B3C), c(0x46508A)], c(0x2A325F), c(0x10152E), c(0xF4F1DD))
        }
    }
    var body: some View {
        Canvas { ctx, s in
            let i = inks, w = s.width, h = s.height
            ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .linearGradient(Gradient(colors: i.sky), startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.72)))
            // The moon stands on the other side, where no play button is.
            let r = h * (kind == .night ? 0.06 : 0.09), at = kind == .night ? CGPoint(x: w * 0.22, y: h * 0.2) : CGPoint(x: w * 0.70, y: h * 0.40)
            ctx.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)), with: .color(i.sun))
            func hills(_ y: CGFloat, _ up: CGFloat, _ shift: CGFloat, _ c: Color) {
                var p = Path(); p.move(to: CGPoint(x: 0, y: h))
                for n in 0...40 { let t = CGFloat(n) / 40; p.addLine(to: CGPoint(x: w * t, y: h * (y - up * (sin(t * 5.2 + shift) * 0.6 + sin(t * 11 + shift * 2) * 0.4)))) }
                p.addLine(to: CGPoint(x: w, y: h)); p.closeSubpath(); ctx.fill(p, with: .color(c))
            }
            hills(0.62, 0.10, 0.4, i.far); hills(0.80, 0.09, 2.6, i.near)
        }
    }
}
