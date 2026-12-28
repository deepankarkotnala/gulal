/// The list of looks is divided into a few shelves, so that nobody has to go through all of them. Each starts with twelve looks that are good
/// and as different from each other as possible: they were compared on the same photos, and close relatives were left to the groups below.
public enum LookShelf: String, CaseIterable, Sendable {
    case people, places, film, mono

    public var title: String { switch self { case .people: "People"; case .places: "Places"; case .film: "Film"; case .mono: "B&W" } }
    /// What the first twelve are called where a name is needed, for example when they are shown side by side.
    public var bestTitle: String { switch self { case .people: "Best for people"; case .places: "Best for places"; case .film: "Best films"; case .mono: "Best in black and white" } }
    /// Ids of built-in looks, or names of the ready-made recipes.
    public var best: [String] {
        switch self {
        case .people: ["honest", "petal", "ph-fresh-ivory", "ph-cream-nostalgia", "cloud", "sindoor", "mandap", "ph-royal-red", "velvet", "ph-quiet-olive", "ph-bold-baraat", "ph-desert-peach"]
        case .places: ["epic", "goldcoast", "tropic", "ph-vivid-journey", "tealorange", "forest", "ph-cold-gold", "ph-candy-horizon", "ph-moonlit-blue", "ember", "ph-soft-ice", "bleach"]
        case .film: ["Golden Portrait", "Corner Shop 200", "Slide 64", "fx-classicNeg", "fx-nostalgicNeg", "fx-eterna", "sn-KP1", "sn-KP2", "sn-KG1", "sn-PD1", "softfilm", "partycam"]
        case .mono: BuiltInLook.all.filter { $0.group == "Black & white" }.map(\.id) + ["ph-white-gallery", "ph-hard-shadow", "fx-acros", "sn-AS1"]
        }
    }
    /// The groups with all the others, folded at first.
    public var groups: [String] {
        switch self {
        case .people: ["Wedding", "Portrait", "Bright & airy", PhotographerStyles.people]
        case .places: ["Travel", "Cinematic", "Moody", "Street & night", PhotographerStyles.places]
        case .film: ["Camera film", "Film codes", "Film", "Vintage"]
        case .mono: []
        }
    }
    /// Looks from other shelves that belong here too.
    public static let moreMono = ["fx-acrosYellow", "fx-acrosRed", "fx-acrosGreen", "fx-monochrome", "fx-sepia"]
}
