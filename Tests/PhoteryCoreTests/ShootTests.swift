import XCTest
import CoreGraphics
import ImageIO
import simd
@testable import PhoteryCore

/// New skies, blemishes, finishing a shoot, ID photos and memory cards. Every picture is drawn here.
final class ShootTests: XCTestCase {
    let core = CoreTests(), masks = MaskTests()
    override func setUpWithError() throws { try core.setUpWithError() }
    override func tearDown() { core.tearDown() }
    private func photo(_ w: Int, _ h: Int, _ name: String = "p.png", _ f: (Int, Int) -> SIMD3<Double>) throws -> Photo { try Photo(url: core.write(masks.picture(w, h, f), name)) }
    private func at(_ v: [Float], _ w: Int, _ x: Int, _ y: Int) -> SIMD3<Float> { let i = (y * w + x) * 4; return SIMD3(v[i], v[i + 1], v[i + 2]) }
    private func far(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = abs(a - b); return max(d.x, d.y, d.z) }

    // MARK: Sky

    /// A white sky over dark hills, with an edge that is `soft` pixels wide, and a mask that is right up to that edge.
    private func hills(soft: Double) throws -> Photo {
        let w = 900, h = 600, white = SIMD3(1.0, 1.0, 1.0), hill = SIMD3(0.16, 0.24, 0.14)
        func share(_ y: Double) -> Double { min(max((300 - y) / soft + 0.5, 0), 1) }
        // Light mixes in proportion, not display values.
        let p = try photo(w, h) { _, y in ColorMath.encode(ColorMath.decode(white) * share(Double(y)) + ColorMath.decode(hill) * (1 - share(Double(y)))) }
        let s = try XCTUnwrap(p.scene())
        let m = (0..<(s.width * s.height)).map { i -> Float in Double(i / s.width) / Double(s.height) * 600 < 300 - soft / 2 ? 1 : 0 }
        p.masksReady["sky-"] = .some(try s.upload(s.follow(m, radius: 4, epsilon: 4e-4))); p._skyInfo = s.skyShape(m)
        return p
    }
    func testANewSkyMeetsTheGroundWithoutALine() throws {
        for soft in [3.0, 12.0, 30.0, 70.0] {
            let p = try hills(soft: soft), w = 900
            var a = Adjustments(); a.sky = Sky(id: "plain-blue"); a.sky?.light = 0
            let before = try core.values(p, Adjustments(), .srgb), v = try core.values(p, a, .srgb)
            XCTAssertGreaterThan(at(v, w, 450, 40).z, at(v, w, 450, 40).x + 0.2, "blue above")
            for y in [360, 450, 590] { XCTAssertLessThan(far(at(v, w, 450, y), at(before, w, 450, y)), 0.004, "the ground stays") }
            // On the way from the sky to the ground it never gets lighter than the sky or darker than the ground.
            let top = at(v, w, 450, Int(300 - soft / 2) - 12), ground = at(v, w, 450, 350)
            for y in (Int(300 - soft / 2) - 10)...(Int(300 + soft / 2) + 10) { for c in 0..<3 {
                XCTAssertLessThan(at(v, w, 450, y)[c], max(top[c], ground[c]) + 0.035, "pale line at \(y), \(soft)"); XCTAssertGreaterThan(at(v, w, 450, y)[c], min(top[c], ground[c]) - 0.02, "dark line at \(y), \(soft)")
            } }
        }
    }
    func testSkySettingsDoWhatTheySay() throws {
        let p = try hills(soft: 4), w = 900
        func shown(_ f: (inout Sky) -> Void) throws -> [Float] { var a = Adjustments(), s = Sky(id: "plain-gold"); s.light = 0; f(&s); a.sky = s; return try core.values(p, a, .srgb) }
        let plain = try core.values(p, Adjustments(), .srgb), gold = try shown { _ in }
        XCTAssertLessThan(far(at(try shown { $0.strength = 0 }, w, 450, 100), at(plain, w, 450, 100)), 0.004)
        let half = at(try shown { $0.strength = 50 }, w, 450, 100)
        XCTAssertGreaterThan(half.z, at(gold, w, 450, 100).z); XCTAssertLessThan(half.z, at(plain, w, 450, 100).z)
        XCTAssertGreaterThan(at(try shown { $0.brightness = 40 }, w, 450, 60).x, at(gold, w, 450, 60).x + 0.04)
        // Warm light on the ground.
        let lit = at(try shown { $0.light = 100 }, w, 450, 500), dry = at(gold, w, 450, 500)
        XCTAssertGreaterThan(lit.x / lit.z, dry.x / dry.z + 0.05)
        // The preview on screen, a zoomed part and the whole picture agree.
        var a = Adjustments(); a.sky = Sky(id: "plain-dusk")
        let one = try Pass(Engine.shared.gpu), part = try Engine.shared.render(one, p, a, base: p.full(), region: CGRect(x: 200, y: 200, width: 300, height: 200)).picture, u = try Engine.shared.floats(one, part.tex)
        let two = try Pass(Engine.shared.gpu), whole = try Engine.shared.render(two, p, a, base: p.full()).picture, v = try Engine.shared.floats(two, whole.tex)
        for (x, y) in [(220, 210), (350, 299), (480, 390)] {
            let i = ((y - Int(part.region.minY)) * part.tex.width + x - Int(part.region.minX)) * 4, k = (y * whole.tex.width + x) * 4
            for c in 0..<3 { XCTAssertEqual(u[i + c], v[k + c], accuracy: 0.004) }
        }
        // Saved, and read again; a deleted sky leaves the photo as it was.
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)), a)
        a.sky = Sky(id: "sky-that-was-deleted")
        XCTAssertLessThan(far(at(try core.values(p, a, .srgb), w, 450, 100), at(plain, w, 450, 100)), 0.004)
        XCTAssertTrue(p.isPrepared(a), "nothing to wait for")
    }

    // MARK: Blemishes

    func testOnlyRedBumpsOnEvenSkinArePimples() {
        let w = 420, h = 460, size: Float = 400
        var L = [Float](repeating: 0.66, count: w * h), a = [Float](repeating: 0.040, count: w * h), on = [Float](repeating: 1, count: w * h)
        // Light from the side, as on a real face, and a little texture.
        for y in 0..<h { for x in 0..<w { L[y * w + x] += Float(x) * 0.00012 + ((x * 7 + y * 13) % 5 == 0 ? 0.006 : 0) } }
        func dot(_ x: Int, _ y: Int, _ r: Float, dark: Float, red: Float) {
            for j in -14...14 { for i in -14...14 { let f = exp(-Float(i * i + j * j) / (r * r)); L[(y + j) * w + x + i] -= dark * f; a[(y + j) * w + x + i] += red * f } }
        }
        dot(90, 250, 6, dark: 0.05, red: 0.035); dot(300, 260, 4.5, dark: 0.04, red: 0.04); dot(330, 330, 7, dark: 0.03, red: 0.03)
        dot(140, 320, 5, dark: 0.22, red: 0.02)          // a mole
        dot(200, 90, 4, dark: 0.10, red: 0.09)           // a bindi
        for y in 60..<300 { L[y * w + 250] -= 0.1; a[y * w + 250] += 0.05 }     // a stray hair or a scar
        for y in 380..<h { for x in 0..<w { on[y * w + x] = 0; a[y * w + x] = 0.12 } }     // a red dress
        let found = PhoteryCore.SceneAnalysis.bumps(L, a, on, w, h, size: size) { x, y in abs(x - 200) < 68 && y < 210 }
        for (x, y) in [(90, 250), (300, 260), (330, 330)] { XCTAssertTrue(found.contains { hypot(Double($0.x - x), Double($0.y - y)) < 4 }, "missed the one at \(x), \(y)") }
        XCTAssertEqual(found.count, 3, "\(found)")
    }
    func testFaceSwitchesAreSavedAndCopied() throws {
        var a = Adjustments(); a.retouch.circles = 60; a.retouch.pimples = true
        XCTAssertFalse(a.retouch.isEmpty)
        let b = try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(b, a)
        let c = Adjustments().copyingStyle(from: a)
        XCTAssertEqual(c.retouch.circles, 60); XCTAssertTrue(c.retouch.pimples)
        // Nobody in the picture: nothing changes, and nothing is waited for.
        let p = try photo(500, 300) { x, y in SIMD3(Double(x) / 500, 0.4, Double(y) / 300) }
        XCTAssertEqual(try core.values(p, a, .srgb), try core.values(p, Adjustments(), .srgb)); XCTAssertTrue(p.isPrepared(a))
    }

    // MARK: Finishing

    func testFinishingLeavesHandmadeEditsAlone() throws {
        let dark = try photo(900, 600) { x, y in SIMD3(repeating: 0.05 + 0.2 * Double(x) / 900 + 0.03 * Double((y / 50) % 2)) }
        var plan = FinishPlan(); plan.skin = true; plan.pimples = true
        let (a, done) = Finisher.finish(dark, Adjustments(), plan)
        XCTAssertGreaterThan(a.exposure, 0.1); XCTAssertTrue(done.contains(.light)); XCTAssertFalse(done.contains(.faces), "nobody is there"); XCTAssertFalse(a.retouch.faces)
        var mine = Adjustments(); mine.exposure = -0.4; mine.noiseLuminance = 20; mine.geometry.crop = CGRect(x: 0.1, y: 0, width: 0.8, height: 1); mine.look = LookSelection(id: "petal")
        XCTAssertEqual(Finisher.finish(dark, mine, plan).edits, mine)
        XCTAssertEqual(Finisher.finish(dark, Adjustments(), { var p = FinishPlan(); p.light = false; p.noise = false; p.straighten = false; return p }()).edits, Adjustments())
    }
    func testNoiseIsFoundFromAFewPieces() throws {
        let model = StudioTests.models.appendingPathComponent("Denoise.mlmodelc")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: model.path), "no network yet")
        Cleaner.modelURL = model
        var s: UInt64 = 77
        func noise() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s >> 11) / Double(1 << 53) - 0.5 }
        func scene(_ x: Int, _ y: Int) -> SIMD3<Double> { SIMD3(0.35 + 0.2 * Double(x) / 1500, 0.4, 0.45 - 0.15 * Double(y) / 1100) }
        let clean = try photo(1500, 1100, "clean.png", scene), dirty = try photo(1500, 1100, "dirty.png") { x, y in scene(x, y) + SIMD3(noise(), noise(), noise()) * 0.16 }
        let a = try XCTUnwrap(clean.sampledNoiseReduction()), b = try XCTUnwrap(dirty.sampledNoiseReduction()), c = try XCTUnwrap(dirty.suggestedNoiseReduction())
        XCTAssertLessThan(a.light, 10); XCTAssertGreaterThan(b.light, 40)
        XCTAssertLessThan(abs(b.light - c.light), 16, "the pieces say the same as the whole photo")
    }

    // MARK: ID photos

    func testIDSheetsAreFullAndInsideThePaper() throws {
        for f in IDFormat.all {
            XCTAssertLessThan(f.head.upperBound, f.height, f.name); XCTAssertGreaterThan(f.head.lowerBound, f.height * 0.45, f.name)
            if let e = f.eyes { XCTAssertLessThan(e.upperBound, f.height * 0.72) }
            if let p = f.pixels { XCTAssertEqual(p.width / p.height, f.width / f.height, accuracy: 0.002, "same shape for uploading") }
            for p in IDPhoto.Paper.all {
                let l = IDPhoto.layout(f, p), sheet = CGRect(origin: .zero, size: l.paper)
                XCTAssertGreaterThanOrEqual(l.places.count, 2, "\(f.name) on \(p.name)")
                for (i, r) in l.places.enumerated() { XCTAssertTrue(sheet.insetBy(dx: 2.9, dy: 2.9).contains(r)); XCTAssertFalse(l.places[..<i].contains { $0.insetBy(dx: 0.01, dy: 0.01).intersects(r) }) }
            }
        }
        XCTAssertEqual(IDPhoto.layout(IDFormat.all[0], IDPhoto.Paper.all[0]).places.count, 8, "eight on 4 × 6")
    }
    func testIDFilesHaveTheirSizeAndStayUnderTheLimit() throws {
        let f = IDFormat.all[0], cg = masks.picture(630, 810) { x, y in SIMD3(Double((x * 31 + y * 17) % 97) / 97, Double((x * 13 + y * 41) % 89) / 89, 0.5) }
        let u = core.dir.appendingPathComponent("id.jpg")
        try IDPhoto.write(cg, to: u, dpi: 457.2, maxKB: 250)
        XCTAssertLessThanOrEqual(try Data(contentsOf: u).count, 250_000)
        let s = try XCTUnwrap(CGImageSourceCreateWithURL(u as CFURL, nil)), q = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [String: Any])
        XCTAssertEqual(q["PixelWidth"] as? Int, 630); XCTAssertEqual(try XCTUnwrap(q["DPIWidth"] as? Double), 457, accuracy: 1)
        let sheet = try XCTUnwrap(IDPhoto.sheet(cg, f, IDPhoto.Paper.all[0], dpi: 300))
        XCTAssertEqual([sheet.width, sheet.height].sorted(), [1200, 1800])
    }
    func testNoFaceIsSaid() throws {
        let r = IDPhoto.place(try photo(600, 800) { x, y in SIMD3(0.8, 0.8, Double((x / 40 + y / 40) % 2)) }, IDFormat.all[0])
        XCTAssertNil(r.geometry); XCTAssertEqual(r.checks.map(\.state), [.bad])
    }

    // MARK: Memory cards

    private func card() throws -> URL {
        let c = core.dir.appendingPathComponent("card"), fm = FileManager.default
        for d in ["DCIM/100CAM", "DCIM/101CAM", "PRIVATE/M4ROOT/CLIP", "PRIVATE/M4ROOT/THMBNL", "PRIVATE/M4ROOT/SUB"] { try fm.createDirectory(at: c.appendingPathComponent(d), withIntermediateDirectories: true) }
        func file(_ p: String, _ n: Int, _ seed: UInt8, _ day: String) throws {
            let u = c.appendingPathComponent(p); try Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: u)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; try fm.setAttributes([.modificationDate: f.date(from: day)!], ofItemAtPath: u.path)
        }
        try file("DCIM/100CAM/A1.JPG", 1_500_000, 1, "2026-03-07 10:00"); try file("DCIM/101CAM/A1.JPG", 1_500_000, 2, "2026-03-07 11:00"); try file("DCIM/101CAM/A2.JPG", 40_000, 3, "2026-03-08 09:00")
        try file("PRIVATE/M4ROOT/CLIP/C1.MP4", 6_000_000, 4, "2026-03-08 10:00"); try file("PRIVATE/M4ROOT/THMBNL/C1T.JPG", 900, 5, "2026-03-08 10:00"); try file("PRIVATE/M4ROOT/SUB/C1S.MP4", 900, 6, "2026-03-08 10:00"); try file("DCIM/100CAM/._A1.JPG", 900, 7, "2026-03-07 10:00")
        return c
    }
    func testACardIsCopiedTwiceAndCompared() throws {
        let c = try card(), files = MemoryCard.files(on: c)
        XCTAssertEqual(files.map(\.url.lastPathComponent), ["A1.JPG", "A1.JPG", "A2.JPG", "C1.MP4"], "no hidden files and no previews")
        var p = CardCopy.Plan(folder: core.dir.appendingPathComponent("one")); p.second = core.dir.appendingPathComponent("two"); p.event = "Asha/Ravi"
        XCTAssertNil(CardCopy.problem(files, p))
        var last = CardCopy.Progress()
        let r = CardCopy().run(files, p) { last = $0 }
        XCTAssertEqual(r.copied, 4); XCTAssertTrue(r.failed.isEmpty, "\(r.failed)"); XCTAssertEqual(last.done, 4); XCTAssertEqual(last.bytes, last.all)
        // Two photos of the same day have the same name: both are kept.
        XCTAssertEqual(r.photos.map { $0.pathComponents.suffix(2).joined(separator: "/") }, ["2026-03-07 Asha-Ravi/A1.JPG", "2026-03-07 Asha-Ravi/A1-2.JPG", "2026-03-08 Asha-Ravi/A2.JPG"])
        for (f, u) in zip(files, r.photos) {
            XCTAssertEqual(try Data(contentsOf: f.url), try Data(contentsOf: u)); XCTAssertEqual(try Data(contentsOf: u), try Data(contentsOf: p.second!.appendingPathComponent(u.pathComponents.suffix(2).joined(separator: "/"))))
            XCTAssertEqual(try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date).timeIntervalSince(f.date), 0, accuracy: 2, "the time of the camera stays")
        }
        let again = CardCopy().run(files, p) { _ in }
        XCTAssertEqual(again.copied, 0); XCTAssertEqual(again.already, 4); XCTAssertEqual(again.photos, r.photos)
        let all = FileManager.default.enumerator(at: core.dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        XCTAssertFalse(all.contains { $0.pathExtension == "part" }, "nothing half finished is left")
        p.videos = false; p.folder = core.dir.appendingPathComponent("three"); p.second = nil
        XCTAssertEqual(CardCopy().run(files, p) { _ in }.copied, 3)
    }
    func testProblemsWhileCopyingAreReported() throws {
        let c = try card(), files = MemoryCard.files(on: c), fm = FileManager.default
        // The folder for the second copy can't be written to: the first copy is made all the same.
        var p = CardCopy.Plan(folder: core.dir.appendingPathComponent("a")); let locked = core.dir.appendingPathComponent("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true); try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path); defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        p.second = locked
        let r = CardCopy().run(files, p) { _ in }
        XCTAssertEqual(r.copied, 4); XCTAssertEqual(r.failed.count, 4); XCTAssertTrue(r.failed.allSatisfy { $0.why.hasPrefix("second copy") })
        // A photo that disappears from the card, and stopping in the middle.
        try fm.removeItem(at: files[1].url)
        let q = CardCopy().run(files, CardCopy.Plan(folder: core.dir.appendingPathComponent("b"))) { _ in }
        XCTAssertEqual(q.copied, 3); XCTAssertEqual(q.failed.map(\.name), ["A1.JPG"])
        let job = CardCopy()
        let s = job.run(files.filter { $0 != files[1] }, CardCopy.Plan(folder: core.dir.appendingPathComponent("c"))) { if $0.done == 1 { job.stop() } }
        XCTAssertTrue(s.stopped); XCTAssertEqual(s.copied, 1)
        p.second = p.folder; XCTAssertNotNil(CardCopy.problem(files, p))
    }
}
