import Foundation
import CoreGraphics
import simd

/// What to do with every photo of a shoot. Each one is measured by itself.
public struct FinishPlan: Codable, Equatable, Sendable {
    public var light = true, noise = true, straighten = true, skin = false, pimples = false
    /// 0...100, for the skin under the eyes.
    public var circles = 0.0
    public init() {}
    public var isEmpty: Bool { !light && !noise && !straighten && !skin && !pimples && circles == 0 }
}

/// Finishes a photo without anyone looking at it. What was already set by hand stays as it is.
public enum Finisher {
    public struct Done: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let light = Done(rawValue: 1), noise = Done(rawValue: 2), straight = Done(rawValue: 4), faces = Done(rawValue: 8)
    }

    public static func finish(_ photo: Photo, _ old: Adjustments, _ plan: FinishPlan, engine: Engine = .shared) -> (edits: Adjustments, done: Done) {
        var a = old, done: Done = []
        if plan.straighten, a.geometry.straighten == 0, a.geometry.vertical == 0, a.geometry.horizontal == 0, a.geometry.isFullFrame, a.geometry.quarterTurns % 4 == 0,
           let g = Straightener.find(photo, a.geometry, engine: engine), abs(g.straighten) <= 7, abs(g.straighten) >= 0.15 || abs(g.vertical) >= 2 { a.geometry = g; done.insert(.straight) }
        if plan.light, [a.exposure, a.contrast, a.highlights, a.shadows, a.whites, a.blacks].allSatisfy({ $0 == 0 }) {
            let n = engine.auto(photo, a)
            a.exposure = n.exposure; a.contrast = n.contrast; a.highlights = n.highlights; a.shadows = n.shadows; a.whites = n.whites; a.blacks = n.blacks
            if a != old { done.insert(.light) }
        }
        if plan.skin || plan.pimples || plan.circles > 0, let n = photo.scene(engine: engine)?.faces.count, n > 0 {
            let r = a.retouch
            if plan.skin { a.retouch.faces = true }
            if plan.pimples { a.retouch.pimples = true }
            if plan.circles > 0, a.retouch.circles == 0 { a.retouch.circles = plan.circles }
            if a.retouch != r { done.insert(.faces) }
        }
        if plan.noise, !a.reducesNoise, let n = photo.sampledNoiseReduction(engine: engine), n.light >= 10 || n.colour >= 10 { a.noiseLuminance = n.light; a.noiseColor = n.colour; done.insert(.noise) }
        return (a, done)
    }
}

extension Photo {
    /// Sensitivity of the sensor, from the camera's notes.
    public var iso: Int? { ((properties["{Exif}"] as? [String: Any])?["ISOSpeedRatings"] as? [Any])?.first.flatMap { $0 as? Int } }

    /// Like `suggestedNoiseReduction`, from six pieces of the photo. That takes a tenth of the time, which counts for a whole shoot.
    public func sampledNoiseReduction(engine: Engine = .shared) -> (light: Double, colour: Double)? {
        if let iso, iso <= 160 { return (0, 0) }
        guard Cleaner.isAvailable, let t = try? full(engine: engine) else { return nil }
        let T = CGFloat(Cleaner.tile)
        guard t.size.width >= T, t.size.height >= T else { return suggestedNoiseReduction(engine: engine) }
        var all: [Float] = []
        for y in [0.22, 0.72] { for x in [0.08, 0.5, 0.92] {
            let at = CGAffineTransform(translationX: ((t.size.width - T) * x).rounded(), y: ((t.size.height - T) * y).rounded())
            guard let pass = try? Pass(engine.gpu), let piece = try? pass.make("place", Int(T), Int(T), [t], (PhotoMap(at).packed, SIMD4<Float>(1, 0, 0, 0))), (try? pass.finish()) != nil,
                  let n = try? Cleaner.noise(in: piece, engine: engine), let read = try? Pass(engine.gpu), let v = try? engine.floats(read, n) else { return nil }
            // Every fifth pixel says enough.
            for i in stride(from: 0, to: v.count, by: 20) { all += [v[i], v[i + 1], v[i + 2], 1] }
        } }
        return Cleaner.strength(for: all)
    }
}
