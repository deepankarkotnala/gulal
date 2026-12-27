import Foundation
import CoreImage
import Metal
import ImageIO
import PhoteryCore

// Runs Photery's engine without the app.
//   photery-cli render <photo> <out.jpg|heic|png|tif> [--look id] [--strength n] [--lut file] [--long px] [--set name=value ...]
//   photery-cli looks
//   photery-cli export-luts <folder>

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("Usage: photery-cli render|looks|export-luts") }
args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

// The scene model sits beside the project when this tool is run from it.
SceneAnalysis.modelURL = [ProcessInfo.processInfo.environment["PHOTERY_MODEL"].map { URL(fileURLWithPath: $0) }, URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../../../Resources/Models/Scene.mlmodelc").standardizedFileURL,
                          URL(fileURLWithPath: "Resources/Models/Scene.mlmodelc")].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }

DepthFinder.modelURL = SceneAnalysis.modelURL?.deletingLastPathComponent().appendingPathComponent("Depth.mlmodelc")
Cleaner.modelURL = [ProcessInfo.processInfo.environment["PHOTERY_CLEANER"].map { URL(fileURLWithPath: $0) }, SceneAnalysis.modelURL?.deletingLastPathComponent().appendingPathComponent("Denoise.mlmodelc")].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }

func save(_ i: CGImage?, _ u: URL) { if let i, let d = CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil) { CGImageDestinationAddImage(d, i, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary); CGImageDestinationFinalize(d) } }

switch command {
case "masks":
    // Every automatic mask, drawn in red over each photo.
    guard let folder = args.last, args.count > 1 else { fail("Usage: photery-cli masks <photos...> <folder>") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
    for path in args.dropLast() {
        let photo = try Photo(url: URL(fileURLWithPath: path)), name = photo.url.deletingPathExtension().lastPathComponent
        var line = name
        for k in Mask.Kind.allCases where k != .brush && !k.isGradient {
            let t = Date(), m = Mask(k), found = photo.finds(m)
            line += String(format: "  %@ %@ %.0fms", k.rawValue, found ? "yes" : "no", Date().timeIntervalSince(t) * 1000)
            guard found else { continue }
            line += String(format: " (Auto %+.2f)", photo.suggestion(for: m).exposure)
            var a = Adjustments(); a.masks = [m]
            save(Engine.shared.thumbnail(photo, a, longSide: 1000, text: false, overlay: m.id), URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(k.rawValue).jpg"))
        }
        let t = Date(), n = photo.facesToSmooth()
        line += String(format: "  smoothing %.0fms", Date().timeIntervalSince(t) * 1000)
        if n > 0 {
            var a = Adjustments(); a.retouch.faces = true
            save(Engine.shared.thumbnail(photo, a, longSide: 2400, text: false, showMask: true), URL(fileURLWithPath: folder).appendingPathComponent("\(name)-smoothing.jpg"))
        }
        print(line, " faces:", photo.scene()?.faces.count ?? 0, "smoothed:", n)
    }
case "match-set":
    // Matches photos to the first one, for judging how even a set becomes.
    guard args.count > 2 else { fail("Usage: photery-cli match-set <reference> <photos...> <folder>") }
    let folder = URL(fileURLWithPath: args.removeLast())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let first = try Photo(url: URL(fileURLWithPath: args.removeFirst())); var edits = Adjustments(); edits.exposure = 0.3; edits.temperature = 12; edits.contrast = 15; edits.look = LookSelection(id: "fx-classicChrome", strength: 60)
    guard let r = SetMatcher.Reference(first, edits) else { fail("no reference") }
    save(Engine.shared.thumbnail(first, edits, longSide: 900, text: false), folder.appendingPathComponent("0.jpg"))
    for (n, path) in args.enumerated() {
        let photo = try Photo(url: URL(fileURLWithPath: path)); var a = edits
        if ProcessInfo.processInfo.environment["WRONG"] != nil { a.exposure += [-0.8, 0.7, -0.5, 0.6][n % 4]; a.temperature += [30, -30, -25, 25][n % 4]; a.tint += [-12, 14, 10, -10][n % 4] }
        let t = Date(), (m, how) = SetMatcher.match(photo, a, to: r)
        print(photo.url.lastPathComponent, how, String(format: "exposure %.2f → %.2f, temperature %.0f → %.0f, tint %.0f → %.0f (%.0f ms)", a.exposure, m.exposure, a.temperature, m.temperature, a.tint, m.tint, Date().timeIntervalSince(t) * 1000))
        save(Engine.shared.thumbnail(photo, a, longSide: 900, text: false), folder.appendingPathComponent("\(n + 1)a.jpg")); save(Engine.shared.thumbnail(photo, m, longSide: 900, text: false), folder.appendingPathComponent("\(n + 1)b.jpg"))
    }
case "idphoto":
    // Passport photos: what an office would say, the picture and a sheet of copies.
    let white = args.contains("--white"); args.removeAll { $0 == "--white" }
    guard args.count > 2, let f = IDFormat.all.first(where: { $0.id == args[0] }), let folder = args.last else { fail("Usage: photery-cli idphoto <\(IDFormat.all.map(\.id).joined(separator: "|"))> <photos...> <folder> [--white]") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
    for path in args.dropFirst().dropLast() {
        let photo = try Photo(url: URL(fileURLWithPath: path)), name = photo.url.deletingPathExtension().lastPathComponent, (g, checks) = IDPhoto.place(photo, f)
        print(name, g.map { String(format: "turned %.1f°, crop %.3f %.3f %.3f %.3f", $0.straighten, $0.crop.minX, $0.crop.minY, $0.crop.width, $0.crop.height) } ?? "-")
        for c in checks { print("  ", ["✓", "!", "✗"][c.state == .good ? 0 : c.state == .warning ? 1 : 2], c.text) }
        guard let g else { continue }
        let cg = try IDPhoto.picture(photo, Adjustments(), f, g, size: f.pixels ?? IDPhoto.size(f, dpi: 600), white: white)
        try IDPhoto.write(cg, to: URL(fileURLWithPath: "\(folder)/\(name)-\(f.id).jpg"), dpi: Double(cg.height) / (f.height / 25.4), maxKB: f.pixels == nil ? nil : 250)
        if let s = IDPhoto.sheet(cg, f, IDPhoto.Paper.all[0]) { try IDPhoto.write(s, to: URL(fileURLWithPath: "\(folder)/\(name)-\(f.id)-sheet.jpg"), dpi: 600) }
    }
case "card":
    // Copies a memory card, or any folder that looks like one.
    guard args.count > 1 else { fail("Usage: photery-cli card <card> <folder> [second folder] [event]") }
    var plan = CardCopy.Plan(folder: URL(fileURLWithPath: args[1])); if args.count > 2 { plan.second = URL(fileURLWithPath: args[2]) }; if args.count > 3 { plan.event = args[3] }
    let files = MemoryCard.files(on: URL(fileURLWithPath: args[0])), t0 = ProcessInfo.processInfo.systemUptime
    print(files.filter(\.isPhoto).count, "photos,", files.filter { !$0.isPhoto }.count, "videos", CardCopy.problem(files, plan) ?? "")
    let report = CardCopy().run(files, plan) { _ in }, took = ProcessInfo.processInfo.systemUptime - t0
    print("copied", report.copied, "already there", report.already, "failed", report.failed.map { "\($0.name): \($0.why)" }, String(format: "%.2f s, %.0f MB/s", took, Double(files.reduce(0) { $0 + $1.size }) / 1e6 / max(took, 0.001)))
case "finish":
    // What finishing a shoot would do to each photo, and how long it takes.
    guard !args.isEmpty else { fail("Usage: photery-cli finish <photos...>") }
    var plan = FinishPlan(); plan.skin = true
    // A clock that stands still while the Mac sleeps.
    func now() -> Double { ProcessInfo.processInfo.systemUptime }
    let started = now()
    for path in args {
        let t = now(), photo = try Photo(url: URL(fileURLWithPath: path)), opened = (now() - t), (a, done) = Finisher.finish(photo, Adjustments(), plan)
        print(photo.url.lastPathComponent, "ISO", photo.iso ?? 0, String(format: "open %.2f s, all %.2f s |", opened, (now() - t)), "exposure", a.exposure, "highlights", a.highlights, "shadows", a.shadows,
              String(format: "| turn %.2f lean %.0f | noise %.0f %.0f |", a.geometry.straighten, a.geometry.vertical, a.noiseLuminance, a.noiseColor), done.rawValue)
        if args.count < 5 { let s = photo.suggestedNoiseReduction() ?? (-1, -1); print("   the whole photo says noise", s.0, s.1) }
    }
    print(String(format: "%.2f s per photo", (now() - started) / Double(args.count)))
case "faces":
    // Dark circles and pimples: the photo, the same without them, and a picture with circles around what was found.
    guard let folder = args.last, args.count > 1 else { fail("Usage: photery-cli faces <photos...> <folder>") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
    for path in args.dropLast() {
        let photo = try Photo(url: URL(fileURLWithPath: path)), name = photo.url.deletingPathExtension().lastPathComponent, t = Date()
        var a = Adjustments(); a.retouch.circles = 80; a.retouch.pimples = true
        photo.prepare(a)
        let found = photo.pimples(wait: true).spots
        print(name, "\(photo.scene()?.faces.count ?? 0) faces, \(found.count) pimples,", String(format: "%.0f ms", Date().timeIntervalSince(t) * 1000))
        let s = ExportSettings()
        try Exporter().export(photo, Adjustments(), s, to: URL(fileURLWithPath: "\(folder)/\(name)-0.jpg")); try Exporter().export(photo, a, s, to: URL(fileURLWithPath: "\(folder)/\(name)-1.jpg"))
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name)-0.jpg") as CFURL, nil), let g = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let c = CGContext(data: nil, width: g.width, height: g.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
        c.draw(g, in: CGRect(x: 0, y: 0, width: g.width, height: g.height)); c.setStrokeColor(CGColor(red: 0, green: 1, blue: 0.4, alpha: 1)); c.setLineWidth(3)
        let long = Double(max(g.width, g.height))
        for p in found { let r = Double(p.radius) * long + 4; c.strokeEllipse(in: CGRect(x: Double(p.x) * Double(g.width) - r, y: Double(g.height) * (1 - Double(p.y)) - r, width: r * 2, height: r * 2)) }
        if let m = c.makeImage(), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name)-2.jpg") as CFURL, "public.jpeg" as CFString, 1, nil) { CGImageDestinationAddImage(d, m, nil); CGImageDestinationFinalize(d) }
        // The largest faces close up: before, after, what was found.
        for (n, f) in (photo.scene()?.faces ?? []).map(\.box).sorted(by: { $0.width > $1.width }).prefix(2).enumerated() {
            let w = f.width * 1.5 * Double(g.width), r = CGRect(x: f.midX * Double(g.width) - w / 2, y: f.midY * Double(g.height) - w * 0.62, width: w, height: w * 1.15).integral
            let S = 640, H = Int(Double(S) * 1.15), three = (0..<3).compactMap { k in CGImageSourceCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name)-\(k).jpg") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil)?.cropping(to: r) } }
            guard let t = CGContext(data: nil, width: S * 3, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            t.interpolationQuality = .high
            for (k, i) in three.enumerated() { t.draw(i, in: CGRect(x: k * S, y: 0, width: S - 4, height: H)) }
            if let m = t.makeImage(), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name)-face\(n).jpg") as CFURL, "public.jpeg" as CFString, 1, nil) { CGImageDestinationAddImage(d, m, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary); CGImageDestinationFinalize(d) }
        }
    }
case "noise":
    // How long the network needs for each photo, and the photo before, with the simple filter and with the network.
    guard let folder = args.last, args.count > 1 else { fail("Usage: photery-cli noise <photos...> <folder>") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
    let net = Cleaner.modelURL, png = args.contains("--png")
    args.removeAll { $0 == "--png" }
    for path in args.dropLast() {
        let photo = try Photo(url: URL(fileURLWithPath: path)), name = photo.url.deletingPathExtension().lastPathComponent
        _ = try photo.full()
        var a = Adjustments(); a.noiseLuminance = 100; a.noiseColor = 100
        let t = Date()
        photo.prepare(a, noise: true)
        let used = Date().timeIntervalSince(t), auto = photo.suggestedNoiseReduction() ?? (-1, -1)
        print(name, Int(photo.size.width), "x", Int(photo.size.height), photo.summary, String(format: "%.2f s, Auto %.0f / %.0f", used, auto.0, auto.1))
        var s = ExportSettings(); if png { s.format = .png }
        let to = URL(fileURLWithPath: folder), e = s.format.fileExtension
        try Exporter().export(photo, Adjustments(), s, to: to.appendingPathComponent("\(name)-0.\(e)")); try Exporter().export(photo, a, s, to: to.appendingPathComponent("\(name)-2.\(e)"))
        Cleaner.modelURL = nil
        let plain = try Photo(url: photo.url); a.noiseLuminance = 60
        try Exporter().export(plain, a, s, to: to.appendingPathComponent("\(name)-1.\(e)"))
        Cleaner.modelURL = net
    }
case "papers":
    // The paper profiles on this Mac.
    let t = Date(), all = PaperProfile.installed()
    for p in all { print(p.printer.isEmpty ? "-" : p.printer, "|", p.paper, p.isMatte ? "(matte)" : "") }
    print(all.count, String(format: "profiles in %.0f ms", Date().timeIntervalSince(t) * 1000))
case "paper":
    // How a photo looks on a paper: photery-cli paper <photo> <part of the paper's name> <out.jpg> [--look id]
    var a = Adjustments(); if let l = option("--look") { a.look = LookSelection(id: l) }
    guard args.count == 3, let type = (PaperProfile.installed() + [.glossy, .matte]).first(where: { ($0.printer + " " + $0.paper + " " + $0.id).localizedCaseInsensitiveContains(args[1]) }),
          let cg = Engine.shared.thumbnail(try Photo(url: URL(fileURLWithPath: args[0])), a, longSide: 1200, text: false) else { fail("Usage: photery-cli paper <photo> <paper> <out.jpg>") }
    let t = Date()
    guard let q = Proof.picture(cg, on: type), let m = Proof.picture(cg, on: type, marking: true, paper: false) else { fail("This profile can't be used.") }
    let w = Proof.white(of: type)
    print(type.printer, type.paper, String(format: "lost %.1f %%, paper white %.3f %.3f %.3f, %.0f ms", q.lost * 100, w.x, w.y, w.z, Date().timeIntervalSince(t) * 1000))
    save(q.picture, URL(fileURLWithPath: args[2])); save(m.picture, URL(fileURLWithPath: args[2].replacingOccurrences(of: ".jpg", with: "-marked.jpg"))); save(cg, URL(fileURLWithPath: args[2].replacingOccurrences(of: ".jpg", with: "-screen.jpg")))
case "straighten":
    // How far each photo has to be turned and leant, and a picture of the result.
    guard let folder = args.last, args.count > 1 else { fail("Usage: photery-cli straighten <photos...> <folder>") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
    for path in args.dropLast() {
        let photo = try Photo(url: URL(fileURLWithPath: path)), name = photo.url.deletingPathExtension().lastPathComponent
        _ = photo.scene()
        let t = Date(), g = Straightener.find(photo, Geometry())
        print(name, g.map { String(format: "turn %.2f°, lean %.1f", $0.straighten, $0.vertical) } ?? "no clear lines", String(format: "(%.0f ms)", Date().timeIntervalSince(t) * 1000))
        for (n, q) in [Geometry(), g ?? Geometry()].enumerated() { var a = Adjustments(); a.geometry = q; save(Engine.shared.thumbnail(photo, a, longSide: 1000, text: false), URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(n).jpg")) }
    }
case "check":
    // What Photery sees in a folder of photos when it helps to pick the best shots.
    guard let folder = args.first else { fail("Usage: photery-cli check <folder> [<results.json>]") }
    let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []).filter(Photo.isPhoto).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    final class Results: @unchecked Sendable { let lock = NSLock(); var all: [ShotCheck?]; init(_ n: Int) { all = Array(repeating: nil, count: n) }; func set(_ i: Int, _ c: ShotCheck?) { lock.lock(); all[i] = c; lock.unlock() } }
    let r = Results(files.count), t = Date(), q = OperationQueue()
    q.maxConcurrentOperationCount = option("--at-once").flatMap(Int.init) ?? 4; q.qualityOfService = .utility
    for (i, f) in files.enumerated() { q.addOperation { autoreleasepool { r.set(i, ShotCheck.examine(f)?.check) } } }
    q.waitUntilAllOperationsAreFinished()
    let took = Date().timeIntervalSince(t), series = Series.find(r.all), inSeries = series.reduce(0) { $0 + $1.count }
    print(String(format: "%d photos in %.1f s (%.0f per second)", files.count, took, Double(files.count) / took))
    print("closed eyes: \(r.all.filter { ($0?.blinking ?? 0) > 0 }.count), not in focus: \(r.all.filter { $0?.isSoft ?? false }.count), unreadable: \(r.all.filter { $0 == nil }.count)")
    print("\(series.count) series of similar shots with \(inSeries) photos; the best of each and the single shots make \(files.count - inSeries + series.count)")
    if args.count > 1 {
        let shots = files.enumerated().map { i, f -> [String: Any] in
            let c = r.all[i]
            return ["name": f.lastPathComponent, "soft": c?.isSoft ?? false, "score": Double(c?.score ?? 0), "sharpest": Double(c?.sharpest ?? -1),
                    "faces": c?.faces.map { ["x": $0.box.minX, "y": $0.box.minY, "w": $0.box.width, "h": $0.box.height, "open": Double($0.openness ?? -1), "yaw": Double($0.yaw), "pitch": Double($0.pitch), "blur": Double($0.blur ?? -1), "quality": Double($0.quality), "blinks": $0.blinks] } ?? []]
        }
        try JSONSerialization.data(withJSONObject: ["shots": shots, "series": series]).write(to: URL(fileURLWithPath: args[1]))
    }
case "looks":
    for l in BuiltInLook.all { print("\(l.id)\t\(l.group)\t\(l.name) — \(l.note)") }
case "export-luts":
    guard let folder = args.first else { fail("Which folder?") }
    let dir = URL(fileURLWithPath: folder)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for l in BuiltInLook.all {
        try l.makeSRGBLUT().writeCube(to: dir.appendingPathComponent("\(l.name).cube"), title: l.name)
    }
    print("Saved \(BuiltInLook.all.count) LUTs")
case "lightroom":
    // Reads Lightroom presets and reports how close each comes to Lightroom's own rendering, where the file has one.
    let t = Date(), r = LightroomReader.read(args.map { URL(fileURLWithPath: $0) })
    var before: [Double] = [], after: [Double] = []
    for p in r.presets {
        let s = r.scores[p.id]
        if let s { before.append(s.before); after.append(s.after) }
        print("\(p.group) / \(p.name)".padding(toLength: 62, withPad: " ", startingAt: 0), s.map { String(format: "%5.2f -> %.2f", $0.before, $0.after) } ?? "  settings only", p.profile.map { "[\($0)]" } ?? "", p.missing.joined(separator: " "))
    }
    for p in r.problems { print("PROBLEM", p) }
    print(String(format: "%d presets, %d repeats, %d problems, %.1f s. Difference from Lightroom: %.2f from the settings, %.2f after correction (%d files with a rendering)", r.presets.count, r.repeats, r.problems.count,
                 Date().timeIntervalSince(t), before.reduce(0, +) / Double(max(before.count, 1)), after.reduce(0, +) / Double(max(after.count, 1)), after.count))
case "proof":
    // Every look on one photo, small, for judging them side by side.
    guard args.count == 2 else { fail("Usage: photery-cli proof <photo> <folder>") }
    let dir = URL(fileURLWithPath: args[1])
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let photo = try Photo(url: URL(fileURLWithPath: args[0]))
    var s = ExportSettings(); s.size = .longSide(700)
    try Exporter().export(photo, Adjustments(), s, to: dir.appendingPathComponent("00 original.jpg"))
    for (i, l) in BuiltInLook.all.enumerated() {
        var a = Adjustments(); a.look = LookSelection(id: l.id)
        try Exporter().export(photo, a, s, to: dir.appendingPathComponent(String(format: "%02d ", i + 1) + "\(l.name).jpg"))
    }
case "preset-proof":
    // photery-cli preset-proof <photo> <folder> <preset files...>
    guard args.count > 2 else { fail("Usage: photery-cli preset-proof <photo> <folder> <preset files>") }
    let photo = try Photo(url: URL(fileURLWithPath: args[0])), dir = URL(fileURLWithPath: args[1])
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let found = LightroomReader.read(args.dropFirst(2).map { URL(fileURLWithPath: $0) }).presets
    let table = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
    Engine.shared.presetProvider = { table[$0] }
    var s = ExportSettings(); s.size = .longSide(700)
    try Exporter().export(photo, Adjustments(), s, to: dir.appendingPathComponent("00 original.jpg"))
    for (i, p) in found.enumerated() {
        var a = Adjustments(); a.look = LookSelection(id: p.id)
        try Exporter().export(photo, a, s, to: dir.appendingPathComponent(String(format: "%02d ", i + 1) + "\(p.name).jpg"))
    }
case "match":
    guard args.count == 3 else { fail("Usage: photery-cli match <photo> <reference picture> <out.jpg>") }
    let photo = try Photo(url: URL(fileURLWithPath: args[0])), lut = try LookMatcher.match(photo, Adjustments(), to: URL(fileURLWithPath: args[1]))
    Engine.shared.lutProvider = { _ in (lut, .srgb) }
    var a = Adjustments(); a.look = LookSelection(id: "match")
    var s = ExportSettings(); s.size = .longSide(900)
    try Exporter().export(photo, a, s, to: URL(fileURLWithPath: args[2]))
case "bench":
    // Time per frame at screen size, adding one group of adjustments at a time.
    guard let path = args.first else { fail("Which photo?") }
    let photo = try Photo(url: URL(fileURLWithPath: path)), e = Engine.shared
    let fit = 1740 / max(photo.size.width, photo.size.height), size = CGSize(width: (photo.size.width * fit).rounded(), height: (photo.size.height * fit).rounded())
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.width), height: Int(size.height), mipmapped: false)
    d.usage = [.shaderWrite, .shaderRead]; d.storageMode = .private
    let canvas = e.gpu.device.makeTexture(descriptor: d)!
    func time(_ name: String, _ a: Adjustments, zoomed: Bool = false, _ change: (inout Adjustments, Double) -> Void = { $0.exposure += $1 * 0.001 }) throws {
        let base = zoomed ? try photo.full() : photo.copy(for: size.width / photo.size.width, exact: true)!
        let rect = zoomed ? CGRect(x: -1500, y: -1000, width: photo.size.width, height: photo.size.height) : CGRect(origin: .zero, size: base.size)
        var ms: [Double] = []
        for i in 0..<16 {
            var b = a; change(&b, Double(i))
            let t = Date()
            try e.present(photo, b, base: base, rect: rect, on: canvas, space: .srgb, clipping: false, grey: 0.1).finish()
            if i > 3 { ms.append(Date().timeIntervalSince(t) * 1000) }
        }
        ms.sort()
        print(name.padding(toLength: 34, withPad: " ", startingAt: 0), String(format: "%.1f ms", ms[ms.count / 2]))
    }
    var a = Adjustments()
    try time("exposure only", a)
    a.contrast = 10; try time("+ tone curve", a)
    a.vibrance = 20; try time("+ colour", a)
    a.look = LookSelection(id: "mandap"); try time("+ look", a)
    a.shadows = 30; a.highlights = -30; a.clarity = 20; try time("+ highlights/shadows/clarity", a)
    a.texture = 20; try time("+ texture", a)
    a.sharpenAmount = 40; try time("+ sharpening", a)
    a.glow = 20; try time("+ glow", a)
    a.grain = 20; a.vignette = -20; try time("+ grain, vignette", a)
    a.noiseColor = 30; a.noiseLuminance = 30; try time("+ noise reduction", a)
    try time("all of it, zoomed to 100%", a, zoomed: true)
    var f = Adjustments(); f.retouch.faces = true
    let t0 = Date(), n = photo.facesToSmooth()
    print("\(n) faces found in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    try time("smooth every face", f); try time("smooth every face, zoomed to 100%", f, zoomed: true)
    var l = Adjustments(); l.lens = Lens(aperture: 1.4)
    let t1 = Date(); photo.prepare(l); print("distances found in \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
    try time("lens, moving another slider", l); try time("lens, moving its aperture", l) { $0.lens?.aperture = 1.2 + $1 * 0.05 }
    try time("the same, zoomed to 100%", l, zoomed: true) { $0.lens?.aperture = 1.2 + $1 * 0.05 }
case "open":
    // How fast photos open: one after the other, three at once, and at full size.
    let files = args.prefix(24).map { URL(fileURLWithPath: $0) }
    func ms(_ f: () -> Void) -> Double { let t = Date(); f(); return Date().timeIntervalSince(t) * 1000 }
    _ = try? Photo(url: files[0])
    let one = files.map { f in ms { _ = try? Photo(url: f) } }.sorted()
    let three = ms { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; for f in files { q.addOperation { _ = try? Photo(url: f) } }; q.waitUntilAllOperationsAreFinished() }
    let some = files.prefix(8).compactMap { try? Photo(url: $0) }, full = some.map { p in ms { _ = try? p.full() } }.sorted()
    print(String(format: "one at a time %.0f ms (slowest %.0f), three at once %.0f ms each, full size %.0f ms", one[one.count / 2], one.last!, three / Double(files.count), full[full.count / 2]))
case "render":
    var a = Adjustments()
    if let f = option("--lens") {
        a.lens = Lens(aperture: Double(f) ?? 1.4)
        if option("--people") == "off" { a.lens?.people = false }
        if let p = option("--focus")?.split(separator: ",").compactMap({ Double($0) }), p.count == 2 { a.lens?.focus = CGPoint(x: p[0], y: p[1]) }
    }
    if let file = option("--sky") {
        // One of the plain skies, or the sky of another photo.
        if Sky.plain.contains(where: { $0.id == file }) { a.sky = Sky(id: file) } else {
            let cut = try Engine.shared.cutSky(from: URL(fileURLWithPath: file)), to = FileManager.default.temporaryDirectory.appendingPathComponent("photery-sky-\(ProcessInfo.processInfo.processIdentifier).png")
            if let d = CGImageDestinationCreateWithURL(to as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, cut, nil); CGImageDestinationFinalize(d) }
            Engine.shared.skyProvider = { _ in to }; a.sky = Sky(id: "file"); print("sky", cut.width, "x", cut.height)
        }
    }
    if let look = option("--look") { a.look = LookSelection(id: look, strength: Double(option("--strength") ?? "") ?? 100) }
    if let file = option("--lut") {
        let lut = try LUT3D(contentsOf: URL(fileURLWithPath: file))
        let space = LUTSpace(rawValue: option("--lut-space") ?? "srgb") ?? .srgb
        Engine.shared.lutProvider = { _ in (lut, space) }
        a.look = LookSelection(id: "file")
    }
    var s = ExportSettings.fullQuality
    if let l = option("--long").flatMap(Int.init) { s.size = .longSide(l) }
    if let p = option("--space").flatMap(OutputSpace.init) { s.space = p }
    if let q = option("--quality").flatMap(Double.init) { s.quality = q }
    // Settings go through JSON so that every slider can be set by name.
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as! [String: Any]
    while let kv = option("--set") {
        let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
        guard p.count == 2, let v = Double(p[1]) else { fail("Use --set name=number") }
        json[p[0]] = v
    }
    if let t = option("--json") {
        json.merge(try JSONSerialization.jsonObject(with: Data(t.utf8)) as! [String: Any]) { $1 }
    }
    a = try JSONDecoder().decode(Adjustments.self, from: JSONSerialization.data(withJSONObject: json))
    let spots = option("--spots")        // x,y,radius;x,y,radius in fractions of the photo
    guard args.count == 2 else { fail("Usage: photery-cli render <photo> <out>") }
    let out = URL(fileURLWithPath: args[1])
    s.format = switch out.pathExtension.lowercased() { case "heic": .heic; case "png": .png; case "tif", "tiff": .tiff; default: .jpeg }
    let t0 = Date()
    let photo = try Photo(url: URL(fileURLWithPath: args[0]))
    let t1 = Date()
    if let spots {
        _ = try photo.full()
        for q in spots.split(separator: ";").map({ $0.split(separator: ",").compactMap { Double($0) } }) where q.count == 3 { a.retouch.spots.append(Engine.shared.spot(photo, x: q[0], y: q[1], radius: q[2])) }
    }
    try Exporter().export(photo, a, s, to: out)
    let size = Exporter.outputSize(photo.size, a, s)
    print(String(format: "%@  %dx%d  raw=%@  peak=%.2f  open %.2fs  export %.2fs", out.lastPathComponent, Int(size.width), Int(size.height),
                 photo.isRaw ? "yes" : "no", photo.peak, t1.timeIntervalSince(t0), Date().timeIntervalSince(t1)))
default:
    fail("Unknown command \(command)")
}
