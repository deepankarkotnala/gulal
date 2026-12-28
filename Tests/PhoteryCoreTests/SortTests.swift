import XCTest
import CoreGraphics
import ImageIO
@testable import PhoteryCore

/// Sorting a folder: what is blurred, what goes where, and that nothing is ever lost or replaced.
final class SortTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws { dir = fm.temporaryDirectory.appendingPathComponent("photery-sort-\(UUID().uuidString)").resolvingSymlinksInPath(); try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: dir) }

    @discardableResult private func put(_ names: String..., text: String? = nil) throws -> [URL] {
        try names.map { n in
            let u = dir.appendingPathComponent(n)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((text ?? n).utf8).write(to: u); return u
        }
    }
    /// Every file below the folder, with what is in it.
    private func all() -> [String: String] {
        var out: [String: String] = [:]
        let base = dir.path + "/"
        for case let u as URL in fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])! where (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { out[String(u.resolvingSymlinksInPath().path.dropFirst(base.count))] = (try? String(contentsOf: u, encoding: .utf8)) ?? "?" }
        return out
    }
    private func folders() -> Set<String> { Set((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]))?.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }.map(\.lastPathComponent) ?? []) }
    /// Sorts as the app does. `blurred`: names without the ending.
    private func sort(_ plan: SortPlan = SortPlan(), blurred: Set<String> = [], log: URL? = nil) -> Sorter.Report {
        let items = FolderSort.scan(dir, subfolders: plan.subfolders, skipping: plan.names).items
        let list = items.compactMap { i -> (item: SortItem, folder: String)? in
            let look = SortLook(width: blurred.contains(i.url.deletingPathExtension().lastPathComponent) ? 3 : 0.3, spot: .zero)
            return plan.folder(for: i, look).map { (i, $0) }
        }
        return Sorter().run(list, in: dir, copies: plan.copies, log: log)
    }

    // MARK: Where things go

    func testEveryKindGetsItsFolder() throws {
        try put("a.ARW", "a.JPG", "b.jpeg", "c.HEIC", "d.png", "e.MP4", "f.mov", "list.txt", "song.mp3")
        let r = sort(blurred: ["b"])
        XCTAssertEqual(Set(all().keys), ["RAW/a.ARW", "Photos/a.JPG", "Blurred/b.jpeg", "Photos/c.HEIC", "Photos/d.png", "Videos/e.MP4", "Videos/f.mov", "list.txt", "song.mp3"])
        XCTAssertEqual(r.folders, ["RAW": 1, "Photos": 3, "Blurred": 1, "Videos": 2]); XCTAssertEqual(r.done, 7); XCTAssertTrue(r.failed.isEmpty)
        // Once more: there is nothing left to do.
        XCTAssertEqual(sort(blurred: ["b"]).done, 0)
    }
    func testEveryRuleCanBeChanged() throws {
        try put("a.ARW", "a.JPG", "b.HEIC", "c.PNG", "d.TIF", "e.MP4")
        var p = SortPlan(); p.raw.on = false; p.videos = .init(true, "Film: day 1"); p.splits = true; p.blurred.folder = "  Junk/not sharp "
        XCTAssertEqual(sort(p, blurred: ["b"]).done, 5)
        XCTAssertEqual(Set(all().keys), ["a.ARW", "JPEG/a.JPG", "Junk/not sharp/b.HEIC", "PNG/c.PNG", "TIFF/d.TIF", "Film- day 1/e.MP4"])
    }
    func testBlurredOnesCanBeKeptApartByType() throws {
        try put("a.ARW", "a.JPG", "b.JPG")
        var p = SortPlan(); p.blurredByType = true
        _ = sort(p, blurred: ["a"])
        XCTAssertEqual(Set(all().keys), ["Blurred/RAW/a.ARW", "Blurred/Photos/a.JPG", "Photos/b.JPG"])
    }
    func testAnEmptyOrDangerousNameIsReplaced() {
        for (n, want) in [("", "RAW"), ("  ", "RAW"), ("../..", "RAW"), ("..hidden", "hidden"), ("a/../b", "a/b"), ("/", "RAW"), ("x\u{0}y", "xy")] { XCTAssertEqual(SortPlan.clean(n, or: "RAW"), want, "“\(n)”") }
    }
    func testFacesAndEyesHaveRulesOfTheirOwn() throws {
        let i = SortItem(id: 0, url: dir.appendingPathComponent("a.JPG"), kind: .picture("JPEG"), others: [], shot: 0, size: 1)
        let soft = SortLook(width: 0.3, spot: .zero, faceIsSoft: true), shut = SortLook(width: 0.3, spot: .zero, blinks: true), both = SortLook(width: 4, spot: .zero, faceIsSoft: true, blinks: true)
        var p = SortPlan()
        // The hands are in focus and the face isn't: that can be on purpose, so nothing happens unless it is asked for.
        XCTAssertEqual(p.folder(for: i, soft), "Photos"); XCTAssertEqual(p.folder(for: i, shut), "Photos"); XCTAssertFalse(p.looksAtFaces)
        p.faces.on = true; p.eyes.on = true
        XCTAssertEqual(p.folder(for: i, soft), "Face not in focus"); XCTAssertEqual(p.folder(for: i, shut), "Eyes closed"); XCTAssertEqual(p.folder(for: i, both), "Blurred"); XCTAssertTrue(p.looksAtFaces)
        // The photographer has the last word.
        XCTAssertEqual(p.folder(for: i, both, judged: false), "Photos", "good, whatever was found out"); XCTAssertEqual(p.folder(for: i, SortLook(width: 0.2, spot: .zero), judged: true), "Blurred")
        // Not looked at yet, or it couldn't be opened: it is only sorted by its type.
        XCTAssertEqual(p.folder(for: i, nil), "Photos")
        // Nothing at all to be seen, as with the lens cap on.
        XCTAssertEqual(p.folder(for: i, SortLook(width: nil, spot: .zero)), "Blurred")
        p.blurred.on = false; XCTAssertEqual(p.folder(for: i, SortLook(width: 4, spot: .zero), judged: true), "Photos")
    }
    func testWhatCannotBeMovedIsNamedAndStays() throws {
        for n in ["a.jpg", "b.jpg", "c.jpg"] { try Data(n.utf8).write(to: dir.appendingPathComponent(n)) }
        let list = FolderSort.scan(dir).items.map { (item: $0, folder: "Photos") }, locked = dir.appendingPathComponent("b.jpg").path
        try fm.removeItem(at: dir.appendingPathComponent("a.jpg")); try fm.setAttributes([.immutable: true], ofItemAtPath: locked)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: locked) }
        let r = Sorter().run(list, in: dir, copies: false, log: nil)
        XCTAssertEqual(r.done, 1); XCTAssertEqual(r.failed.map(\.name), ["a.jpg", "b.jpg"]); XCTAssertEqual(r.failed[0].why, "It isn't there any more."); XCTAssertTrue(r.failed[1].why.hasPrefix("It is locked"))
        XCTAssertTrue(fm.fileExists(atPath: locked)); XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("Photos").path), ["c.jpg"])
    }
    func testFoldersThatLookSortedAreNamedAndCanBeSortedByThemselves() throws {
        for d in ["Photos", "Videos", "Trip"] { try fm.createDirectory(at: dir.appendingPathComponent(d), withIntermediateDirectories: true) }
        for n in ["Photos/a.jpg", "Videos/b.mp4", "Trip/c.jpg"] { try Data(n.utf8).write(to: dir.appendingPathComponent(n)) }
        let top = FolderSort.scan(dir, skipping: SortPlan().names); XCTAssertTrue(top.items.isEmpty); XCTAssertEqual(top.skipped.map(\.lastPathComponent), ["Photos", "Videos"])
        XCTAssertEqual(FolderSort.scan(dir, subfolders: true, skipping: SortPlan().names).items.map(\.url.lastPathComponent), ["c.jpg"])
        XCTAssertEqual(FolderSort.scan(top.skipped[0], skipping: SortPlan().names).items.count, 1, "the folder itself may have any name")
    }
    func testPhotosAreFoundAgainAfterTheirFolderWasSorted() throws {
        for n in ["a.jpg", "b.jpg", "c.jpg"] { try Data(n.utf8).write(to: dir.appendingPathComponent(n)) }
        func path(_ n: String) -> String { dir.appendingPathComponent(n).path }
        func sort(_ from: URL, _ to: String) throws -> Sorter.Log {
            let log = dir.appendingPathComponent(UUID().uuidString), list = FolderSort.scan(from).items.map { (item: $0, folder: to) }
            _ = Sorter().run(list, in: from, copies: false, log: log); defer { try? fm.removeItem(at: log) }
            return try JSONDecoder().decode(Sorter.Log.self, from: Data(contentsOf: log))
        }
        let first = try sort(dir, "Photos"), second = try sort(dir.appendingPathComponent("Photos"), "Best")
        let now = Sorter.follow([path("a.jpg"), path("b.jpg"), path("x.jpg")], through: [first, second])
        XCTAssertEqual(now.mapValues(\.path), [path("a.jpg"): path("Photos/Best/a.jpg"), path("b.jpg"): path("Photos/Best/b.jpg")])
        _ = Sorter.undo(second); XCTAssertEqual(Sorter.follow([path("a.jpg")], through: [first, second]).mapValues(\.path), [path("a.jpg"): path("Photos/a.jpg")])
        _ = Sorter.undo(first); XCTAssertEqual(Sorter.follow([path("a.jpg")], through: [first, second]), [:], "back in its place")
    }
    func testCopyingAgainMakesNoSecondCopies() throws {
        for n in ["a.jpg", "b.arw", "b.xmp", "c.mov"] { try Data(n.utf8).write(to: dir.appendingPathComponent(n)) }
        func list() -> [(item: SortItem, folder: String)] { FolderSort.scan(dir, skipping: SortPlan().names).items.map { ($0, SortPlan().folder(for: $0, nil)!) } }
        let first = Sorter().run(list(), in: dir, copies: true, log: nil); XCTAssertEqual(first.done, 3); XCTAssertEqual(first.kept, 0)
        try Data("new".utf8).write(to: dir.appendingPathComponent("d.jpg"))
        let again = Sorter().run(list(), in: dir, copies: true, log: nil); XCTAssertEqual(again.done, 1); XCTAssertEqual(again.kept, 3); XCTAssertEqual(again.moved.count, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("Photos").path).sorted(), ["a.jpg", "d.jpg"])
        // Another photo with the same name is a different matter.
        try Data("something else".utf8).write(to: dir.appendingPathComponent("a.jpg"))
        XCTAssertEqual(Sorter().run(list(), in: dir, copies: true, log: nil).done, 1); XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("Photos").path).sorted(), ["a-2.jpg", "a.jpg", "d.jpg"])
    }
    func testStrictnessGoesOneWayAndOldSettingsAreRead() throws {
        var p = SortPlan(), last: Float = 9
        for s in stride(from: 0.0, through: 100, by: 10) { p.strictness = s; XCTAssertLessThan(p.limit, last); last = p.limit }
        p.strictness = 0; XCTAssertEqual(p.limit, 2, accuracy: 0.01); p.strictness = 50; XCTAssertEqual(p.limit, Sharpness.blurred, accuracy: 0.001); p.strictness = 100; XCTAssertEqual(p.limit, 0.5, accuracy: 0.01)
        XCTAssertEqual(try JSONDecoder().decode(SortPlan.self, from: JSONEncoder().encode(p)), p)
        let old = try JSONDecoder().decode(SortPlan.self, from: Data(#"{"raw":{"on":false,"folder":"NEF"},"unknown":3}"#.utf8))
        XCTAssertEqual(old.raw, .init(false, "NEF")); XCTAssertEqual(old.videos, SortPlan().videos); XCTAssertEqual(old.strictness, 50)
    }

    // MARK: What belongs together

    func testSmallFilesGoWithTheirPhoto() throws {
        try put("a.ARW", "a.JPG", "a.xmp", "b.ARW", "b.ARW.xmp", "IMG_1.HEIC", "IMG_1.MOV", "IMG_1.AAE", "IMG_2.MOV", "C0001.MP4", "C0001M01.XML", "alone.xmp")
        _ = sort(blurred: ["b", "IMG_1"])
        XCTAssertEqual(Set(all().keys), ["RAW/a.ARW", "RAW/a.xmp", "Photos/a.JPG", "Blurred/b.ARW", "Blurred/b.ARW.xmp",
                                         // The film of a Live Photo stays with it; another film is a video.
                                         "Blurred/IMG_1.HEIC", "Blurred/IMG_1.MOV", "Blurred/IMG_1.AAE", "Videos/IMG_2.MOV", "Videos/C0001.MP4", "Videos/C0001M01.XML", "alone.xmp"])
    }
    func testRawAndJPEGOfOneShotAreJudgedOnce() throws {
        try put("a.ARW", "a.JPG", "B.nef", "b.jpg", "c.JPG")
        let s = FolderSort.scan(dir).items
        XCTAssertEqual(Set(s.map(\.shot)).count, 3); XCTAssertEqual(s.filter { $0.url.lastPathComponent.lowercased().hasPrefix("b.") }.map(\.shot).count, 2)
        XCTAssertEqual(Set(s.filter { $0.url.lastPathComponent.lowercased().hasPrefix("b.") }.map(\.shot)).count, 1)
    }

    // MARK: Nothing is lost

    func testNothingIsReplacedAndPairsKeepTheirName() throws {
        try put("a.ARW", "a.JPG", "a.xmp", "b.JPG", text: "new"); try put("Photos/a.JPG", "Photos/b.JPG", "Photos/b-2.JPG", text: "old")
        XCTAssertEqual(sort().done, 3)
        let f = all()
        XCTAssertEqual(f["Photos/a.JPG"], "old"); XCTAssertEqual(f["Photos/b.JPG"], "old"); XCTAssertEqual(f["Photos/b-2.JPG"], "old")
        // One of them had to get a number, so all of the shot got it.
        XCTAssertEqual(f["Photos/a-2.JPG"], "new"); XCTAssertEqual(f["RAW/a-2.ARW"], "new"); XCTAssertEqual(f["RAW/a-2.xmp"], "new"); XCTAssertEqual(f["Photos/b-3.JPG"], "new")
        XCTAssertEqual(f.count, 7)
    }
    func testTwoRulesMayShareAFolder() throws {
        try put("a.ARW", "a.JPG", "a.PNG")
        var p = SortPlan(); p.raw.folder = "All"; p.pictures.folder = "all"
        XCTAssertEqual(sort(p).done, 3); XCTAssertEqual(all().count, 3); XCTAssertEqual(folders().count, 1)
    }
    func testUndoPutsEverythingBack() throws {
        try put("a.ARW", "a.JPG", "a.xmp", "b.JPG", "c.MP4", "keep.txt", "RAW/older.ARW")
        let before = all(), log = dir.deletingLastPathComponent().appendingPathComponent("log-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: log) }
        XCTAssertEqual(sort(blurred: ["b"], log: log).done, 4); XCTAssertNotEqual(all(), before)
        let saved = try JSONDecoder().decode(Sorter.Log.self, from: Data(contentsOf: log)), r = Sorter.undo(saved)
        XCTAssertTrue(r.failed.isEmpty); XCTAssertEqual(all(), before)
        // Its own folders are gone, the one that was there before isn't.
        XCTAssertEqual(folders(), ["RAW"])
        XCTAssertEqual(Sorter.undo(saved).done, 0, "a second time there is nothing to do")
    }
    func testUndoAfterItWasCutShortAndWithSomethingInTheWay() throws {
        try put("a.JPG", "b.JPG", "c.JPG")
        let log = dir.deletingLastPathComponent().appendingPathComponent("log-\(UUID().uuidString).json"); defer { try? fm.removeItem(at: log) }
        _ = sort(log: log)
        // As if the power had failed before the last one was moved, and somebody has put another file there since.
        try fm.moveItem(at: dir.appendingPathComponent("Photos/c.JPG"), to: dir.appendingPathComponent("c.JPG")); try put("a.JPG", text: "another one")
        try put("Photos/mine.txt")
        let r = Sorter.undo(try JSONDecoder().decode(Sorter.Log.self, from: Data(contentsOf: log)))
        XCTAssertEqual(r.done, 1); XCTAssertEqual(r.failed.count, 1)
        XCTAssertEqual(all(), ["a.JPG": "another one", "Photos/a.JPG": "a.JPG", "b.JPG": "b.JPG", "c.JPG": "c.JPG", "Photos/mine.txt": "Photos/mine.txt"], "nothing is replaced, and a folder with something in it stays")
    }
    func testCopiesLeaveTheOriginals() throws {
        try put("a.ARW", "a.JPG")
        var p = SortPlan(); p.copies = true
        XCTAssertEqual(sort(p).done, 2)
        XCTAssertEqual(all(), ["a.ARW": "a.ARW", "a.JPG": "a.JPG", "RAW/a.ARW": "a.ARW", "Photos/a.JPG": "a.JPG"])
    }
    func testWhatCannotBeMovedStaysWhole() throws {
        try put("a.ARW", "a.xmp", "b.JPG"); try put("RAW", text: "a file where the folder should be")
        let r = sort()
        XCTAssertEqual(r.done, 1); XCTAssertEqual(r.failed.map(\.name), ["a.ARW"])
        XCTAssertEqual(Set(all().keys), ["a.ARW", "a.xmp", "RAW", "Photos/b.JPG"])
    }

    // MARK: Folders in the folder

    func testFoldersInsideAreLeftAloneOrSortedInThemselves() throws {
        try put("a.JPG", "day 1/b.ARW", "day 1/b.JPG", "day 2/evening/c.MP4", "Photos/old.JPG", ".hidden/d.JPG")
        _ = sort()
        XCTAssertEqual(Set(all().keys), ["Photos/a.JPG", "day 1/b.ARW", "day 1/b.JPG", "day 2/evening/c.MP4", "Photos/old.JPG", ".hidden/d.JPG"])
        var p = SortPlan(); p.subfolders = true
        for _ in 0..<2 {
            _ = sort(p)
            XCTAssertEqual(Set(all().keys), ["Photos/a.JPG", "day 1/RAW/b.ARW", "day 1/Photos/b.JPG", "day 2/evening/Videos/c.MP4", "Photos/old.JPG", ".hidden/d.JPG"])
        }
    }
    func testFoldersOfOtherAppsAreRefused() throws {
        let p = dir.appendingPathComponent("My.photoslibrary/originals"); try fm.createDirectory(at: p, withIntermediateDirectories: true)
        XCTAssertNotNil(FolderSort.problem(p)); XCTAssertNotNil(FolderSort.problem(URL(fileURLWithPath: "/"))); XCTAssertNotNil(FolderSort.problem(URL(fileURLWithPath: NSHomeDirectory()))); XCTAssertNotNil(FolderSort.problem(URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mail")))
        XCTAssertNil(FolderSort.problem(dir)); XCTAssertEqual(FolderSort.problem(dir.appendingPathComponent("nothing")), "This folder isn't there any more.")
        let locked = dir.appendingPathComponent("locked"); try fm.createDirectory(at: locked, withIntermediateDirectories: true); defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path); XCTAssertTrue(FolderSort.problem(locked)?.hasPrefix("Photery can't change") ?? false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path); XCTAssertTrue(FolderSort.problem(locked)?.hasPrefix("Photery may not look") ?? false)
    }

    // MARK: Sharpness

    /// Many small dark and light spots, sharp or blurred: `across` and `down` are how far it is smeared, in pixels.
    private func picture(across: Double = 0, down: Double = 0, noise: Double = 0, flat: Bool = false) -> CGImage {
        let w = 1500, h = 1000, tall = h
        var v = [Double](repeating: 128, count: w * h), seed: UInt64 = 11
        func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
        if !flat { for _ in 0..<700 { let x = r() * Double(w), y = r() * Double(h), a = 4 + r() * 16, b = 4 + r() * 16, c = 40 + r() * 180; for j in max(Int(y - b), 0)..<min(Int(y + b) + 1, h) { for i in max(Int(x - a), 0)..<min(Int(x + a) + 1, w) where pow((Double(i) - x) / a, 2) + pow((Double(j) - y) / b, 2) < 1 { v[j * w + i] = c } } } }
        func smear(_ n: Int, _ step: Int, _ lines: Int, _ next: Int, _ long: Double) {
            let k = (-Int(long * 3)...Int(long * 3)).map { exp(-Double($0 * $0) / (2 * long * long)) }, sum = k.reduce(0, +), half = k.count / 2
            for l in 0..<lines { let line = (0..<n).map { v[l * next + $0 * step] }; for i in 0..<n { var t = 0.0; for (q, f) in k.enumerated() { t += line[min(max(i + q - half, 0), n - 1)] * f }; v[l * next + i * step] = t / sum } }
        }
        if across > 0 { smear(w, 1, h, w, across) }; if down > 0 { smear(tall, w, w, 1, down) }
        var px = [UInt8](repeating: 0, count: w * h); for i in 0..<(w * h) { px[i] = UInt8(min(max(v[i] + (r() - 0.5) * noise, 0), 255)) }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: 0), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    func testBlurIsFoundInWhateverDirectionTheCameraMoved() throws {
        let sharp = try XCTUnwrap(Sharpness.width(picture())), limit = SortPlan().limit
        XCTAssertLessThan(sharp, 0.55, "crisp")
        // A small photo is judged by its own pixels. The small copy of a large one stands for more of them.
        XCTAssertEqual(try XCTUnwrap(Sharpness.width(picture(), of: 1500)), sharp); XCTAssertEqual(try XCTUnwrap(Sharpness.width(picture(), of: 6000)), sharp * 3096 / 1500, accuracy: 0.001)
        for (name, p) in [("across", picture(across: 1.6)), ("down", picture(down: 1.6)), ("out of focus", picture(across: 1.6, down: 1.6)), ("very much", picture(across: 9, down: 9)), ("a long way across", picture(across: 12))] {
            let v = Sharpness.width(p); XCTAssertGreaterThan(v ?? 99, limit, name)
        }
        // More is more, and grain doesn't make it sharp.
        let widths = [0.8, 1.6, 3.2, 6].map { Sharpness.width(picture(across: $0, down: $0)) ?? 99 }; XCTAssertEqual(widths, widths.sorted())
        XCTAssertGreaterThan(Sharpness.width(picture(across: 2, down: 2, noise: 14)) ?? 99, limit); XCTAssertLessThan(Sharpness.width(picture(noise: 14)) ?? 99, limit)
        XCTAssertNil(Sharpness.width(picture(flat: true)), "nothing to see")
    }
    /// A petal in focus with soft leaves behind it: whatever is sharp has edges in one direction only. That isn't a shaken photo.
    func testSoftEdgesBesideCrispOnesDontMakeAPhotoBlurred() throws {
        let w = 1500, h = 1000
        func shot(smeared: Double) -> CGImage {
            func step(_ x: Double, _ soft: Double) -> Double { 1 / (1 + exp(-x / max(soft, 0.05) * 1.7)) }
            var px = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w {
                // Upright stripes on the left, level ones with wide edges on the right.
                let a = Double(x % 60) - 29.5, b = Double(y % 60) - 29.5
                px[y * w + x] = UInt8(x < 1000 ? 60 + 140 * (step(a + 14, smeared) - step(a - 14, smeared)) : 60 + 140 * (step(b + 14, 1.5) - step(b - 14, 1.5)))
            } }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: 0), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let d = Sharpness.directions(shot(smeared: 0))
        XCTAssertGreaterThan(try XCTUnwrap(d.widths[2]), Sharpness.blurred, "wide in one direction"); XCTAssertLessThan(try XCTUnwrap(d.widths[0]), 0.6)
        XCTAssertLessThan(try XCTUnwrap(Sharpness.width(shot(smeared: 0))), 0.6)
        XCTAssertGreaterThan(try XCTUnwrap(Sharpness.width(shot(smeared: 1.5))), Sharpness.blurred, "now nothing is crisp")
        XCTAssertGreaterThan(Sharpness.directions(picture(across: 1.6)).sway, 1.4); XCTAssertLessThan(Sharpness.directions(picture()).sway, 1.2); XCTAssertLessThan(Sharpness.directions(picture(across: 1.6, down: 1.6)).sway, 1.2)
    }
    func testAPhotoIsLookedAtFromItsFile() throws {
        let u = dir.appendingPathComponent("p.jpg"), d = try XCTUnwrap(CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(d, picture(down: 3), [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary); XCTAssertTrue(CGImageDestinationFinalize(d))
        for faces in [false, true] {
            let r = try XCTUnwrap(FolderSort.examine(u, faces: faces))
            XCTAssertTrue(r.look.isBlurred(SortPlan().limit)); XCTAssertEqual(r.pictures?.close.width, 260); XCTAssertEqual(r.pictures.map { max($0.whole.width, $0.whole.height) }, 260); XCTAssertNil(r.pictures?.face, "nobody there"); XCTAssertEqual(r.check != nil, faces)
            XCTAssertNil(FolderSort.examine(u, faces: faces, keeps: { _ in false })?.pictures ?? nil)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(r.look.spot))
        }
        XCTAssertTrue(ShotCheck.examine(u)?.check.isSoft ?? false, "picking knows it too")
        XCTAssertNil(FolderSort.examine(dir.appendingPathComponent("missing.jpg"), faces: false))
    }
}
