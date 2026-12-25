import Foundation
import ImageIO
// Everything needed to find shots taken right after each other with the same settings.
let all = (FileManager.default.enumerator(at: URL(fileURLWithPath: CommandLine.arguments[1]), includingPropertiesForKeys: nil)!.allObjects as! [URL]).filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
final class R: @unchecked Sendable { let l = NSLock(); var a: [[String: Any]] = []; func add(_ x: [String: Any]) { l.lock(); a.append(x); l.unlock() } }; let r = R()
DispatchQueue.concurrentPerform(iterations: all.count) { i in autoreleasepool { guard let s = CGImageSourceCreateWithURL(all[i] as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [String: Any], let e = p["{Exif}"] as? [String: Any], let t = p["{TIFF}"] as? [String: Any], let x = e["DateTimeOriginal"] as? String, let d = f.date(from: x) else { return }
  r.add(["path": all[i].path, "cam": t["Model"] as? String ?? "", "time": d.timeIntervalSince1970 + (Double("0." + (e["SubsecTimeOriginal"] as? String ?? "0")) ?? 0), "iso": (e["ISOSpeedRatings"] as? [Int])?.first ?? 0, "exp": e["ExposureTime"] as? Double ?? 0, "f": e["FNumber"] as? Double ?? 0, "mm": e["FocalLength"] as? Double ?? 0, "w": p["PixelWidth"] as? Int ?? 0, "h": p["PixelHeight"] as? Int ?? 0, "o": p["Orientation"] as? Int ?? 1, "soft": t["Software"] as? String ?? "", "space": p["ProfileName"] as? String ?? ""]) } }
let list = r.a.sorted { ($0["cam"] as! String, $0["time"] as! Double, $0["path"] as! String) < ($1["cam"] as! String, $1["time"] as! Double, $1["path"] as! String) }
try! JSONSerialization.data(withJSONObject: list).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
