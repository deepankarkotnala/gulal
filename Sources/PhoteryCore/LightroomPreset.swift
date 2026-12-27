import Foundation
import CoreGraphics
import CoreImage
import Compression
import ImageIO
import simd

/// What was still different between Photery's version of a preset and Lightroom's own rendering of it.
public struct LightroomCorrection: Codable, Equatable, Sendable {
    /// 16 brightness steps × (lightness, a, b), then 8 hues × 3 brightness zones × (lightness, colourfulness, hue).
    var levels: [Float], zones: [Float]
}

/// A preset made in Lightroom, Lightroom mobile or Camera Raw, with its settings exactly as saved.
public struct LightroomPreset: Codable, Identifiable, Equatable, Sendable {
    public var id = "lr-\(UUID().uuidString)"
    public var name: String
    public var group: String
    public var values: [String: Double] = [:]
    /// Overall, red, green, blue.
    public var curves: [[CurvePoint]] = Array(repeating: ToneCurves.straight, count: 4)
    public var correction: LightroomCorrection?
    /// Average difference from Lightroom's own rendering (CIE ΔE 2000), when the file contained one.
    public var difference: Double?
    /// The Adobe profile the preset builds on, when it has one.
    public var profile: String?
    /// The colour table of that profile, when the file contains it.
    public var table: ProfileTable?
    /// Things in the preset that Photery can't apply.
    public var missing: [String] = []

    public init(name: String, group: String) { self.name = name; self.group = group }

    public var isBlackAndWhite: Bool { values["ConvertToGrayscale"] == 1 }

    /// True when two files hold the same preset, for example the desktop and the phone version in one pack.
    func sameSettings(as o: LightroomPreset) -> Bool {
        let ignore: Set<String> = ["Texture", "Sharpness", "SharpenRadius", "SharpenEdgeMasking", "SharpenDetail", "LuminanceSmoothing", "ColorNoiseReduction", "GrainAmount", "GrainSize",
                                   "Temperature", "Tint", "IncrementalTemperature", "IncrementalTint", "PostCropVignetteMidpoint", "PostCropVignetteFeather",
                                   "SplitToningShadowHue", "SplitToningHighlightHue", "ColorGradeMidtoneHue", "ColorGradeGlobalHue", "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit"]
        guard profile == o.profile else { return false }
        for k in Set(values.keys).union(o.values.keys).subtracting(ignore) where abs((values[k] ?? 0) - (o.values[k] ?? 0)) > 0.011 { return false }
        for (a, b) in zip(curves, o.curves) {
            let f = LightroomStage.spline(a), g = LightroomStage.spline(b)
            for x in [0.0, 0.2, 0.4, 0.6, 0.8, 1] where abs(f(x) - g(x)) > 0.012 { return false }
        }
        return true
    }

    /// Settings that other parts of Photery already handle: texture, sharpening, noise, grain, vignette and RAW white balance.
    func merged(into a: Adjustments, strength: Double, photo: Photo) -> Adjustments {
        var r = a
        func v(_ k: String) -> Double { (values[k] ?? 0) * strength }
        r.texture = min(max(a.texture + v("Texture"), -100), 100)
        r.sharpenAmount = min(a.sharpenAmount + v("Sharpness") * 0.55, 150)
        if a.sharpenAmount == 0, v("Sharpness") > 0 {
            r.sharpenRadius = min(max(values["SharpenRadius"] ?? 1, 0.5), 3)
            r.sharpenMasking = values["SharpenEdgeMasking"] ?? 0
        }
        r.noiseLuminance = min(a.noiseLuminance + v("LuminanceSmoothing") * 0.7, 100)
        r.noiseColor = min(a.noiseColor + v("ColorNoiseReduction") * 0.8, 100)
        if v("GrainAmount") > 0 {
            if a.grain == 0 { r.grainSize = min((values["GrainSize"] ?? 25) * 1.2, 100) }
            r.grain = min(a.grain + v("GrainAmount"), 100)
        }
        if v("PostCropVignetteAmount") != 0 {
            if a.vignette == 0 { r.vignetteMidpoint = values["PostCropVignetteMidpoint"] ?? 50; r.vignetteFeather = values["PostCropVignetteFeather"] ?? 50 }
            r.vignette = min(max(a.vignette + v("PostCropVignetteAmount"), -100), 100)
        }
        // Presets made on RAW photos hold a colour temperature in kelvin. It only means something for RAW photos.
        if let shot = photo.asShot, let k = values["Temperature"], k > 1500 {
            r.temperature = min(max(a.temperature + (1e6 / shot.kelvin - 1e6 / k) / 85 * 100 * strength, -140), 140)
            r.tint = min(max(a.tint + ((values["Tint"] ?? shot.tint) - shot.tint) * 1.5 * strength, -150), 150)
        }
        return r
    }
    /// The settings used by the colour stage, without the JPEG white balance when the RAW one was used.
    func forPhoto(_ photo: Photo) -> LightroomPreset {
        guard photo.asShot != nil, (values["Temperature"] ?? 0) > 1500 else { return self }
        var p = self
        p.values["IncrementalTemperature"] = nil; p.values["IncrementalTint"] = nil
        return p
    }

    // MARK: Reading

    static let bands = LightroomStage.bands
    /// Settings that change the picture and that Photery applies.
    static let known: Set<String> = {
        var k: Set<String> = ["IncrementalTemperature", "IncrementalTint", "Temperature", "Tint", "ShadowTint", "RedHue", "RedSaturation", "GreenHue", "GreenSaturation", "BlueHue", "BlueSaturation",
            "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012", "Texture", "Clarity2012", "Dehaze", "Vibrance", "Saturation",
            "ParametricShadows", "ParametricDarks", "ParametricLights", "ParametricHighlights", "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit",
            "SplitToningShadowHue", "SplitToningShadowSaturation", "SplitToningHighlightHue", "SplitToningHighlightSaturation", "SplitToningBalance",
            "ColorGradeMidtoneHue", "ColorGradeMidtoneSat", "ColorGradeGlobalHue", "ColorGradeGlobalSat", "ColorGradeShadowLum", "ColorGradeMidtoneLum", "ColorGradeHighlightLum", "ColorGradeGlobalLum",
            "PostCropVignetteAmount", "PostCropVignetteMidpoint", "PostCropVignetteFeather", "GrainAmount", "GrainSize",
            "Sharpness", "SharpenRadius", "SharpenEdgeMasking", "LuminanceSmoothing", "ColorNoiseReduction", "ConvertToGrayscale"]
        for b in bands { for p in ["HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment", "GrayMixer"] { k.insert(p + b) } }
        return k
    }()

    /// Builds a preset from raw key–value pairs, whichever file they came from.
    init(name: String, group: String, settings s: [String: String], curves c: [String: [Double]]) throws {
        self.init(name: name, group: group)
        for (k, v) in s where Self.known.contains(k) {
            if v.lowercased() == "true" { values[k] = 1 } else if v.lowercased() == "false" { values[k] = 0 }
            else if let d = Double(v.trimmingCharacters(in: CharacterSet(charactersIn: "+ "))), d.isFinite { values[k] = min(max(d, -50000), 50000) }
        }
        // Newer files call shadow and highlight colour grading by both names.
        for (new, old) in [("ColorGradeShadowHue", "SplitToningShadowHue"), ("ColorGradeShadowSat", "SplitToningShadowSaturation"), ("ColorGradeHighlightHue", "SplitToningHighlightHue"), ("ColorGradeHighlightSat", "SplitToningHighlightSaturation")] {
            if values[old] == nil, let v = s[new].flatMap(Double.init) { values[old] = v }
        }
        if s["ConvertToGrayscale"] == nil, s["Treatment"]?.lowercased().contains("black") ?? false { values["ConvertToGrayscale"] = 1 }

        // Presets from before 2012 use the old sliders. Translate them the way Lightroom's own update does, roughly.
        let old = { (k: String) in s[k].flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "+ "))) } }
        if values["Exposure2012"] == nil, values["Contrast2012"] == nil, ["Exposure", "Contrast", "Brightness", "FillLight", "HighlightRecovery", "Shadows"].contains(where: { old($0) != nil }) {
            values["Exposure2012"] = (old("Exposure") ?? 0) + ((old("Brightness") ?? 50) - 50) / 100
            values["Contrast2012"] = min(max((old("Contrast") ?? 25) - 25, -100), 100)
            values["Highlights2012"] = -(old("HighlightRecovery") ?? 0)
            values["Shadows2012"] = old("FillLight") ?? 0
            values["Blacks2012"] = min(max(-((old("Shadows") ?? 5) - 5) * 2, -100), 0)
            values["Clarity2012"] = old("Clarity") ?? 0
            missing.append("It was made for a Lightroom version from before 2012, so its light settings are translated.")
        }
        let legacy = c["ToneCurvePV2012"] == nil
        for (i, k) in ["", "Red", "Green", "Blue"].enumerated() {
            guard let n = c["ToneCurvePV2012" + k] ?? (legacy ? c["ToneCurve" + k] : nil), n.count >= 4, n.count % 2 == 0 else { continue }
            let p = stride(from: 0, to: n.count, by: 2).map { CurvePoint(min(max(n[$0] / 255, 0), 1), min(max(n[$0 + 1] / 255, 0), 1)) }
            curves[i] = p
        }
        if ["MaskGroupBasedCorrections", "GradientBasedCorrections", "CircularGradientBasedCorrections", "PaintBasedCorrections"].contains(where: { s["has" + $0] != nil }) {
            missing.append("Its masks (edits to only part of the photo) aren't applied.")
        }
        if s["ToggleStyleAmount"] != nil || s["LensBlur"] != nil { missing.append("Its lens blur isn't applied.") }
        guard values.contains(where: { $0.value != 0 }) || curves.contains(where: { $0 != ToneCurves.straight }) || profile != nil else { return }
    }
    var isEmpty: Bool { !values.contains { $0.value != 0 && !$0.key.hasSuffix("Split") && !$0.key.hasPrefix("Sharpen") } && curves.allSatisfy { $0 == ToneCurves.straight } && profile == nil }
}

// MARK: - Files

public enum LightroomReader {
    public static let extensions = ["xmp", "lrtemplate", "dng", "zip"]

    public struct Result: Sendable {
        public var presets: [LightroomPreset] = []
        public var problems: [String] = []
        /// Files that repeat a preset already found in the same import.
        public var repeats = 0
        /// Difference from Lightroom's rendering before and after the correction, by preset id.
        public var scores: [String: (before: Double, after: Double)] = [:]
    }

    /// Reads presets from files, folders and zip archives. `progress` gets the number done and the total.
    public static func read(_ urls: [URL], engine: Engine = .shared, progress: @Sendable (Int, Int) -> Void = { _, _ in }) -> Result {
        var out = Result(), files: [(URL, String)] = [], temporary: [URL] = []
        defer { temporary.forEach { try? FileManager.default.removeItem(at: $0) } }
        func collect(_ u: URL, _ group: String) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder), !u.lastPathComponent.hasPrefix("."), u.lastPathComponent != "__MACOSX" else { return }
            if isFolder.boolValue {
                let inside = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                for i in inside.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) { collect(i, tidy(u.lastPathComponent)) }
            } else if u.pathExtension.lowercased() == "zip" {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photery-\(UUID().uuidString)")
                temporary.append(dir)
                // ditto refuses paths that would leave the folder, so a hostile archive can't write elsewhere.
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", u.path, dir.path]; p.standardError = FileHandle.nullDevice
                if (try? p.run()) != nil { p.waitUntilExit() }
                if p.terminationStatus == 0 { collect(dir, tidy(u.deletingPathExtension().lastPathComponent)) } else { out.problems.append("\(u.lastPathComponent): this archive couldn't be opened.") }
            } else if ["xmp", "lrtemplate", "dng"].contains(u.pathExtension.lowercased()) { files.append((u, group)) }
        }
        for u in urls { collect(u, "Lightroom presets") }
        files = files.map { ($0.0, $0.1.hasPrefix("photery-") ? "Lightroom presets" : $0.1) }
        // Files with Lightroom's own rendering first: when a pack has several versions of a preset, those are the most accurate.
        files.sort { ($0.0.pathExtension.lowercased() == "dng" ? 0 : 1) < ($1.0.pathExtension.lowercased() == "dng" ? 0 : 1) }
        for (n, f) in files.enumerated() {
            progress(n, files.count)
            autoreleasepool {
                do {
                    var score: (before: Double, after: Double)?
                    let p = try one(f.0, group: f.1, engine: engine, score: &score)
                    out.scores[p.id] = score
                    if out.presets.contains(where: { $0.sameSettings(as: p) }) { out.repeats += 1 } else { out.presets.append(p) }
                } catch { out.problems.append("\(f.0.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        progress(files.count, files.count)
        out.presets.sort { ($0.group, $0.name).0 == ($1.group, $1.name).0 ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.group.localizedStandardCompare($1.group) == .orderedAscending }
        return out
    }

    /// "Marc Tutorial Presets-20261105T112232Z-1-001" → "Marc Tutorial Presets"
    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: #"-\d{8}T\d{6}Z(-\d+)*$"#, with: "", options: .regularExpression).replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func one(_ url: URL, group: String, engine: Engine, score: inout (before: Double, after: Double)?) throws -> LightroomPreset {
        let data = try Data(contentsOf: url), name = tidy(url.deletingPathExtension().lastPathComponent)
        switch url.pathExtension.lowercased() {
        case "dng":
            let d = try DNGFile(data)
            guard let x = d.xmp else { throw LUTError("this DNG has no Lightroom settings in it.") }
            var p = try xmp(x, name: name, group: group, trustName: false)
            guard !p.isEmpty else { throw LUTError("this DNG has no Lightroom edits in it.") }
            if let preview = d.preview, d.isRendered { score = try? LightroomCalibration.run(&p, file: d, dng: url, preview: preview, crop: d.crop(x), engine: engine) }
            if p.correction == nil, let f = p.profile, p.table == nil { p.missing.insert("It uses the Adobe profile “\(f)”, which only Lightroom has. The rest is applied.", at: 0) }
            return p
        case "lrtemplate":
            guard let t = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw LUTError("this file can't be read.") }
            let p = try template(t, name: name, group: group)
            guard !p.isEmpty else { throw LUTError("this preset doesn't change anything Photery can apply.") }
            return p
        default:
            guard let t = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw LUTError("this file can't be read.") }
            var p = try xmp(t, name: name, group: group, trustName: true)
            guard !p.isEmpty else { throw LUTError("this preset doesn't change anything Photery can apply.") }
            if let f = p.profile, p.table == nil { p.missing.insert("It uses the Adobe profile “\(f)”, which only Lightroom has. The rest is applied.", at: 0) }
            return p
        }
    }

    // MARK: XMP

    /// Collects camera-raw settings, whether written as attributes or as elements, and keeps those of a nested look apart.
    private final class Reader: NSObject, XMLParserDelegate {
        var main: [String: String] = [:], look: [String: String] = [:], curves: [String: [Double]] = [:], lookCurves: [String: [Double]] = [:], names: [String: String] = [:], tables: [String: String] = [:]
        private var path: [String] = [], text = ""
        private var inLook: Bool { path.contains("Look") }
        private func put(_ k: String, _ v: String) {
            if k.hasPrefix("Table_") { tables[String(k.dropFirst(6))] = v } else if inLook { look[k] = look[k] ?? v } else { main[k] = main[k] ?? v }
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            let n = e.split(separator: ":").last.map(String.init) ?? e
            path.append(n); text = ""
            for (k, v) in a where k.hasPrefix("crs:") { put(String(k.dropFirst(4)), v) }
            if n.hasSuffix("BasedCorrections") { main["has" + n] = "1" }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            let n = path.removeLast(), t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            if n == "li" {
                guard let owner = path.last(where: { !["Seq", "Alt", "Bag", "Description"].contains($0) }) else { return }
                if owner.hasPrefix("ToneCurve") {
                    let v = t.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    if v.count == 2 { if inLook { lookCurves[owner, default: []] += v } else { curves[owner, default: []] += v } }
                } else if !t.isEmpty, !inLook { names[owner] = names[owner] ?? t }
            } else if e.hasPrefix("crs:"), !t.isEmpty { put(n, t) }
        }
    }

    static func xmp(_ text: String, name: String, group: String, trustName: Bool) throws -> LightroomPreset {
        let r = Reader()
        // Only the packet itself: DNG files pad it with blanks and a processing instruction.
        guard let a = text.range(of: "<x:xmpmeta") ?? text.range(of: "<rdf:RDF"), let b = text.range(of: "</x:xmpmeta>") ?? text.range(of: "</rdf:RDF>"), a.lowerBound < b.upperBound else { throw LUTError("this isn't a Lightroom preset.") }
        let parser = XMLParser(data: Data(text[a.lowerBound..<b.upperBound].utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = r
        guard parser.parse() else { throw LUTError("this preset file is damaged.") }
        let title = trustName ? r.names["Name"] : nil
        var p = try LightroomPreset(name: title ?? name, group: trustName ? (r.names["Group"] ?? group) : group, settings: r.main, curves: r.curves)
        // A creative profile, and how strongly it is used.
        if let n = r.look["Name"] ?? (r.main["PresetType"] == "Look" ? title : nil), !n.isEmpty, !n.hasPrefix("Adobe ") { p.profile = n }
        let isProfile = r.main["PresetType"] == "Look"
        if let key = r.look["RGBTable"] ?? (isProfile ? r.main["RGBTable"] : nil), let raw = r.tables[key], let t = ProfileTable(encoded: raw) {
            p.table = t
            p.table?.amount = min(max((r.look["Amount"].flatMap(Double.init) ?? 1) * (Double((isProfile ? r.main : r.look)["RGBTableAmount"] ?? "") ?? 1), 0), 2)
        }
        if let c = r.lookCurves["ToneCurvePV2012"], c.count >= 4, p.table != nil, p.curves[0] == ToneCurves.straight {
            p.curves[0] = stride(from: 0, to: c.count - 1, by: 2).map { CurvePoint(c[$0] / 255, c[$0 + 1] / 255) }
        }
        return p
    }

    // MARK: Old Lightroom templates (Lua tables)

    static func template(_ text: String, name: String, group: String) throws -> LightroomPreset {
        guard text.contains("settings") else { throw LUTError("this isn't a Lightroom develop preset.") }
        var values: [String: String] = [:], curves: [String: [Double]] = [:], depth = 0
        let s = Array(text.utf8)
        var i = 0, start = 0
        // Only settings at the top level count; tables nested deeper belong to masks.
        if let r = text.range(of: #"settings\s*=\s*\{"#, options: .regularExpression) { start = text.utf8.distance(from: text.startIndex, to: r.upperBound) }
        i = start; depth = 1
        func skip() { while i < s.count, s[i] == 32 || s[i] == 9 || s[i] == 10 || s[i] == 13 || s[i] == 44 { i += 1 } }
        func word(_ stop: (UInt8) -> Bool) -> String { let a = i; while i < s.count, !stop(s[i]) { i += 1 }; return String(decoding: s[a..<i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        while i < s.count, depth > 0 {
            skip()
            guard i < s.count else { break }
            if s[i] == 125 { depth -= 1; i += 1; continue }
            if s[i] == 123 { depth += 1; i += 1; continue }
            let key = word { $0 == 61 || $0 == 125 || $0 == 123 || $0 == 44 || $0 == 10 }
            skip()
            guard i < s.count, s[i] == 61 else { continue }
            i += 1; skip()
            guard i < s.count else { break }
            if s[i] == 123 {
                let a = i; var d = 0
                repeat { if s[i] == 123 { d += 1 } else if s[i] == 125 { d -= 1 }; i += 1 } while i < s.count && d > 0
                let inside = String(decoding: s[a..<i], as: UTF8.self)
                if depth == 1, key.hasPrefix("ToneCurve") { curves[key] = inside.trimmingCharacters(in: CharacterSet(charactersIn: "{} \n\t")).split(whereSeparator: { ",\n\t ".contains($0) }).compactMap { Double($0) } }
                // Lightroom writes empty masks into every template; only count ones that do something.
                if depth == 1, key.hasSuffix("BasedCorrections"), inside.range(of: #"Local\w+ = -?(0\.0*[1-9]|[1-9])"#, options: .regularExpression) != nil { values["has" + key] = "1" }
            } else if s[i] == 34 { i += 1; let v = word { $0 == 34 }; i += 1; if depth == 1 { values[key] = v } }
            else { let v = word { $0 == 44 || $0 == 10 || $0 == 125 }; if depth == 1 { values[key] = v } }
        }
        let title = text.range(of: #"(?<=title = ")[^"]+"#, options: .regularExpression).map { String(text[$0]) }
        return try LightroomPreset(name: title ?? name, group: group, settings: values, curves: curves)
    }
}

// MARK: - DNG

/// The few parts of a DNG that matter here: its settings, Lightroom's preview, and what kind of photo it holds.
struct DNGFile {
    var xmp: String?
    var preview: Data?
    var isRendered = false      // the photo inside is an ordinary picture, not sensor data
    var isWide = false          // stored in ProPhoto
    /// Turns the stored colours into linear sRGB.
    var toSRGB = matrix_identity_double3x3
    /// The photo itself, when it is stored as JPEG tiles. macOS's RAW reader gets some of these wrong.
    private(set) var tiles: (width: Int, height: Int, tileWidth: Int, tileHeight: Int, parts: [Range<Int>], curve: [Float])?
    private let data: Data

    init(_ d: Data) throws {
        let b = [UInt8](d)
        data = d
        guard b.count > 16, (b[0] == 73 && b[1] == 73) || (b[0] == 77 && b[1] == 77) else { throw LUTError("this isn't a DNG file.") }
        let little = b[0] == 73
        func u(_ o: Int, _ n: Int) -> Int {
            guard o >= 0, o + n <= b.count else { return 0 }
            var v = 0
            for i in 0..<n { v |= Int(b[little ? o + i : o + n - 1 - i]) << (8 * i) }
            return v
        }
        var todo = [u(4, 4)], first = true, best = 0, seen = Set<Int>()
        while let off = todo.popLast(), seen.count < 64 {
            guard off > 0, off + 2 < b.count, seen.insert(off).inserted else { continue }
            var tags: [Int: (type: Int, count: Int, at: Int)] = [:]
            let n = u(off, 2)
            for k in 0..<n {
                let p = off + 2 + 12 * k, type = u(p + 2, 2), count = u(p + 4, 4)
                let size = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 10: 8, 13: 4][type] ?? 1
                guard count < b.count else { continue }
                tags[u(p, 2)] = (type, count, size * count <= 4 ? p + 8 : u(p + 8, 4))
            }
            func value(_ t: Int, _ i: Int = 0) -> Int? { tags[t].flatMap { i < $0.count ? u($0.at + i * ($0.type == 3 ? 2 : 4), $0.type == 3 ? 2 : 4) : nil } }
            if let s = tags[330] { for i in 0..<min(s.count, 32) { todo.append(u(s.at + i * 4, 4)) } }
            if first {
                if let x = tags[700], x.at + x.count <= b.count { xmp = String(decoding: b[x.at..<(x.at + x.count)], as: UTF8.self) }
                if let p = tags[50936], p.at + p.count <= b.count { isRendered = String(decoding: b[p.at..<(p.at + p.count)], as: UTF8.self).hasPrefix("Embedded") }
                // The first number of the colour matrix tells sRGB (3.13) from ProPhoto (1.35).
                if let m = tags[50721], u(m.at + 4, 4) != 0 { isWide = Double(Int32(truncatingIfNeeded: u(m.at, 4))) / Double(u(m.at + 4, 4)) < 2 }
                if let m = tags[50721], m.count == 9 {
                    let v = (0..<9).map { i -> Double in Double(Int32(truncatingIfNeeded: u(m.at + i * 8, 4))) / Double(max(u(m.at + i * 8 + 4, 4), 1)) }
                    let c = ColorMath.M3(rows: [[v[0], v[1], v[2]], [v[3], v[4], v[5]], [v[6], v[7], v[8]]])
                    if abs(c.determinant) > 1e-4 {
                        let k = LightroomStage.srgbD50.inverse * c.inverse, d = k - matrix_identity_double3x3
                        toSRGB = max(simd_length(d.columns.0), simd_length(d.columns.1), simd_length(d.columns.2)) < 0.008 ? matrix_identity_double3x3 : k
                    }
                }
                first = false
            }
            if (value(254) ?? 0) == 0, value(262) == 34892, value(259) == 34892, let w = value(256), let h = value(257), w > 0, h > 0, w <= 16384, h <= 16384 {
                let tw = value(322) ?? w, th = value(323) ?? value(278) ?? h, at = tags[324] != nil ? 324 : 273, len = tags[325] != nil ? 325 : 279
                var parts: [Range<Int>] = []
                for i in 0..<min(tags[at]?.count ?? 0, 4096) { if let o = value(at, i), let c = value(len, i), o + c <= b.count { parts.append(o..<(o + c)) } }
                let white = Float(max(value(50717) ?? 65535, 1))
                let curve = (0..<256).map { i -> Float in tags[50712].map { $0.count >= 256 } ?? false ? Float(value(50712, i) ?? 0) / white : Float(i) / 255 }
                if tw > 0, th > 0, parts.count == ((w + tw - 1) / tw) * ((h + th - 1) / th) { tiles = (w, h, tw, th, parts, curve) }
            }
            if value(254) == 1, value(262) == 6, value(259) == 7, let o = value(273), let c = value(279), let w = value(256), w > best, o + c <= b.count { best = w; preview = d.subdata(in: o..<(o + c)) }
        }
    }

    /// The untouched photo from JPEG tiles, in Photery's linear working space.
    func plainImage(_ space: CGColorSpace) -> CIImage? {
        guard let t = tiles else { return nil }
        var px = [UInt8](repeating: 0, count: t.width * t.height * 4)
        let rgb = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &px, width: t.width, height: t.height, bitsPerComponent: 8, bytesPerRow: t.width * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        let across = (t.width + t.tileWidth - 1) / t.tileWidth
        for (i, r) in t.parts.enumerated() {
            // The numbers must arrive unchanged, so the tile is treated as having no colour space of its own.
            guard let s = CGImageSourceCreateWithData(data.subdata(in: r) as CFData, nil), let raw = CGImageSourceCreateImageAtIndex(s, 0, nil), let img = raw.copy(colorSpace: rgb) else { return nil }
            ctx.draw(img, in: CGRect(x: (i % across) * t.tileWidth, y: t.height - (i / across) * t.tileHeight - img.height, width: img.width, height: img.height))
        }
        let m = ColorMath.srgbToWork * toSRGB
        let f = simd_float3x3(columns: (SIMD3<Float>(m.columns.0), SIMD3<Float>(m.columns.1), SIMD3<Float>(m.columns.2)))
        var out = [Float](repeating: 1, count: px.count)
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = f * SIMD3(t.curve[Int(px[i])], t.curve[Int(px[i + 1])], t.curve[Int(px[i + 2])])
            out[i] = c.x; out[i + 1] = c.y; out[i + 2] = c.z
        }
        return CIImage(bitmapData: out.withUnsafeBytes { Data($0) }, bytesPerRow: t.width * 16, size: CGSize(width: t.width, height: t.height), format: .RGBAf, colorSpace: space)
    }

    /// The crop Lightroom applied to the preview, in fractions, or nil when the photo was also rotated.
    func crop(_ x: String) -> CGRect? {
        func v(_ k: String) -> Double? { x.range(of: "(?<=crs:\(k)=\")[^\"]+", options: .regularExpression).flatMap { Double(x[$0]) } }
        guard x.contains("crs:HasCrop=\"True\"") else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        guard abs(v("CropAngle") ?? 0) < 0.01, let l = v("CropLeft"), let r = v("CropRight"), let t = v("CropTop"), let b = v("CropBottom"), r > l, b > t else { return nil }
        return CGRect(x: max(l, 0), y: max(t, 0), width: min(r, 1) - max(l, 0), height: min(b, 1) - max(t, 0))
    }
}

// MARK: - Profile tables

/// A colour table stored inside a preset or profile, in the format published with Adobe's DNG SDK.
public struct ProfileTable: Codable, Equatable, Sendable {
    var size: Int
    var values: [UInt16]        // red slowest, blue fastest
    var primaries: Int          // 0 sRGB, 1 Adobe RGB, 2 ProPhoto, 3 Display P3, 4 Rec. 2020
    var gamma: Int              // 0 linear, 1 sRGB, 2 1.8, 3 2.2, 4 Rec. 2020
    public var amount = 1.0

    private static let digits: [UInt8: UInt32] = Dictionary(uniqueKeysWithValues: Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz.-:+=^!/*?`'|()[]{}@%$#".utf8).enumerated().map { ($1, UInt32($0)) })

    /// Returns nil unless every check passes, so a wrong guess about the format can never produce wrong colour.
    init?(encoded: String) {
        var bytes: [UInt8] = [], value: UInt32 = 0, place: UInt32 = 1, phase = 0
        for c in encoded.utf8 {
            guard let d = Self.digits[c] else { continue }
            value = value &+ d &* place; place = place &* 85; phase += 1
            if phase == 5 { for k in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(k)))) }; value = 0; place = 1; phase = 0 }
        }
        if phase > 1 { for k in 0..<(phase - 1) { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(k)))) } }
        guard bytes.count > 10 else { return nil }
        let full = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard full > 16, full < 20_000_000, bytes[4] & 0x0F == 8 else { return nil }       // zlib header
        var out = [UInt8](repeating: 0, count: full)
        let got = bytes[6...].withUnsafeBufferPointer { compression_decode_buffer(&out, full, $0.baseAddress!, $0.count, nil, COMPRESSION_ZLIB) }
        guard got == full else { return nil }
        func u32(_ i: Int) -> Int { Int(out[i]) | Int(out[i + 1]) << 8 | Int(out[i + 2]) << 16 | Int(out[i + 3]) << 24 }
        guard u32(0) == 1, u32(4) == 1, u32(8) == 3 else { return nil }                      // an RGB table, version 1, three-dimensional
        let n = u32(12), count = n * n * n * 3
        guard n >= 2, n <= 65, full >= 16 + count * 2 + 12 else { return nil }
        var v = [UInt16](repeating: 0, count: count)
        let nop = (0..<n).map { UInt16(($0 * 0xFFFF + (n >> 1)) / (n - 1)) }
        for r in 0..<n { for g in 0..<n { for b in 0..<n { for (c, i) in [r, g, b].enumerated() {
            let k = ((r * n + g) * n + b) * 3 + c
            v[k] = (UInt16(out[16 + k * 2]) | UInt16(out[17 + k * 2]) << 8) &+ nop[i]
        } } } }
        let end = 16 + count * 2
        size = n; values = v; primaries = u32(end); gamma = u32(end + 4)
        guard (0...4).contains(primaries), (0...4).contains(gamma) else { return nil }
    }

    /// The same table for Photery's working space.
    func lut(size m: Int = 33) -> LUT3D {
        let n = size
        var d = [Float](repeating: 0, count: n * n * n * 3)
        for r in 0..<n { for g in 0..<n { for b in 0..<n { for c in 0..<3 { d[(r + (g + b * n) * n) * 3 + c] = Float(values[((r * n + g) * n + b) * 3 + c]) / 65535 } } } }
        let table = LUT3D(size: n, data: d), xyz = [ColorMath.srgbToXYZ, ColorMath.adobeToXYZ, ColorMath.proPhotoToXYZ, ColorMath.p3ToXYZ, ColorMath.rec2020ToXYZ][primaries]
        let to = xyz.inverse * ColorMath.rec2020ToXYZ, from = to.inverse, g = gamma, amount = amount
        @Sendable func curve(_ x: Double, _ inverse: Bool) -> Double {
            let x = min(max(x, 0), 1)
            switch g {
            case 0: return x
            case 2: return pow(x, inverse ? 1.8 : 1 / 1.8)
            case 3: return pow(x, inverse ? 2.2 : 1 / 2.2)
            case 4: return inverse ? (x < 0.08145 ? x / 4.5 : pow((x + 0.0993) / 1.0993, 1 / 0.45)) : (x < 0.0181 ? 4.5 * x : 1.0993 * pow(x, 0.45) - 0.0993)
            default: return inverse ? ColorMath.decode(x) : ColorMath.encode(x)
            }
        }
        return LUT3D(size: m) { e in
            let c = to * ColorMath.decode(e), i = SIMD3(curve(c.x, false), curve(c.y, false), curve(c.z, false)), o = table.sample(i)
            let r = i + (o - i) * amount
            return ColorMath.encode(simd_clamp(from * SIMD3(curve(r.x, true), curve(r.y, true), curve(r.z, true)), .zero, .one))
        }
    }
}
