import Foundation
import CoreGraphics
import Metal
import simd

/// An edit to part of the photo. Automatic areas are found again in every photo, so a mask made on one picture
/// can be copied to others and will find their faces and their sky.
public struct Mask: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case face, skin, person, background, sky, brush, linear, radial
        public var title: String {
            switch self { case .face: "Face"; case .skin: "Skin"; case .person: "People"; case .background: "Background"; case .sky: "Sky"; case .brush: "Brush"; case .linear: "Gradient"; case .radial: "Circle" }
        }
        /// Drawn as a shape instead of found in the photo.
        public var isGradient: Bool { self == .linear || self == .radial }
    }
    public var id = UUID()
    public var kind: Kind
    public var isOn = true
    public var inverted = false
    /// For faces: which ones, counted from the left. Nil means all of them.
    public var faces: Set<Int>?
    /// Painted corrections. A stroke that erases takes away; the others add.
    public var strokes: [Retouch.Stroke] = []
    /// 0...100
    public var amount = 100.0
    /// Set by the Auto button and not changed since. Copied to another photo, it is worked out again for that photo.
    public var automatic = false

    public var exposure = 0.0        // stops, -4...4
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var temperature = 0.0
    public var tint = 0.0
    public var saturation = 0.0
    public var clarity = 0.0
    public var dehaze = 0.0
    /// 0...100: out of focus, as if taken with a wide lens.
    public var blur = 0.0
    /// Gradients. Straight: x and y of the end with the full effect, then of the end without. Round: centre, the two radii
    /// (shares of the longer side), turn in radians, softness 0...1. Positions are fractions of the original photo.
    public var shape: [Double] = []

    public init(_ kind: Kind) {
        self.kind = kind
        if kind == .linear { shape = [0.5, 0, 0.5, 0.5] } else if kind == .radial { shape = [0.5, 0.45, 0.22, 0.28, 0, 0.5] }
    }

    var changesPicture: Bool {
        isOn && amount > 0 && sliders.contains { $0 != 0 }
    }
    /// What makes sense on another photo: the area and its sliders, not which face or where someone painted.
    var portable: Mask? {
        guard kind != .brush else { return nil }
        var m = self
        m.id = UUID(); m.faces = nil; m.strokes = []
        return m
    }

    /// The sliders, for telling whether someone has changed them.
    public var sliders: [Double] { [exposure, contrast, highlights, shadows, temperature, tint, saturation, clarity, dehaze, blur] }

    public var changes: Bool { sliders.contains { $0 != 0 } }
    var changesColour: Bool { sliders.dropLast().contains { $0 != 0 } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        isOn = (try? c.decode(Bool.self, forKey: .isOn)) ?? true; inverted = (try? c.decode(Bool.self, forKey: .inverted)) ?? false
        faces = try? c.decodeIfPresent(Set<Int>.self, forKey: .faces); strokes = (try? c.decode([Retouch.Stroke].self, forKey: .strokes)) ?? []
        func d(_ k: CodingKeys, _ v: Double = 0) -> Double { (try? c.decode(Double.self, forKey: k)) ?? v }
        automatic = (try? c.decode(Bool.self, forKey: .automatic)) ?? false
        amount = d(.amount, 100); exposure = d(.exposure); contrast = d(.contrast); highlights = d(.highlights); shadows = d(.shadows)
        temperature = d(.temperature); tint = d(.tint); saturation = d(.saturation); clarity = d(.clarity); dehaze = d(.dehaze); blur = d(.blur)
        shape = (try? c.decode([Double].self, forKey: .shape)) ?? Mask(kind).shape
    }
}
