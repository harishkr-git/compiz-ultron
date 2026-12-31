// Contains code ported from Compiz's animation plugins: GPL-2.0-or-later,
// (C) 2006 Erkin Bahceci and others. See THIRD_PARTY_NOTICES.md.

import AppKit

/// The effects ported from Compiz's animation plugins — core `animation`,
/// `animationaddon`, `animationsim`, `animationplus` and `animationjc` —
/// each with exactly the options its plugin's metadata defines (same
/// defaults and ranges; option names camel-cased).
///
/// Every one is written as a close; as in Compiz, opening plays it in
/// reverse. Each appears in both the Close and Open menus (CloseEffect and
/// OpenEffect use the same raw values), with separate settings for each.
enum CompizEffect: String, CaseIterable {
    case compizBurn, bonanza
    case explode, shatter, leafSpread, domino, razr, skewer, fold, glide3, helix, blinds
    case horizontalFolds, wave, rollUp, compizMagicLamp, vacuum, fade
    case flyIn, rotateIn, bounce, expand, expandPiecewise, sheet
    case blackHole, flicker, ghost, popcorn, raindrop

    var displayName: String {
        switch self {
        case .compizBurn: return "Burn (Compiz)"
        case .bonanza: return "Bonanza"
        case .explode: return "Explode"
        case .shatter: return "Shatter"
        case .leafSpread: return "Leaf Spread"
        case .domino: return "Domino"
        case .razr: return "Razr"
        case .skewer: return "Skewer"
        case .fold: return "Fold"
        case .glide3: return "Glide 3"
        case .helix: return "Helix"
        case .blinds: return "Blinds"
        case .horizontalFolds: return "Horizontal Folds"
        case .wave: return "Wave"
        case .rollUp: return "Roll Up"
        case .compizMagicLamp: return "Magic Lamp (Compiz)"
        case .vacuum: return "Vacuum"
        case .fade: return "Fade"
        case .flyIn: return "Fly In"
        case .rotateIn: return "Rotate In"
        case .bounce: return "Bounce"
        case .expand: return "Expand"
        case .expandPiecewise: return "Expand Piecewise"
        case .sheet: return "Sheet"
        case .blackHole: return "Black Hole"
        case .flicker: return "Flicker"
        case .ghost: return "Ghost"
        case .popcorn: return "Popcorn"
        case .raindrop: return "Raindrop"
        }
    }

    private enum Renderer {
        case particles(ParticleBurnOverlay.Mode)
        case polygons(PolygonAnimation.Kind)
        case mesh(CompizMesh.Kind)
    }

    private var renderer: Renderer {
        switch self {
        case .compizBurn: return .particles(.burn)
        case .bonanza: return .particles(.bonanza)
        case .explode: return .polygons(.explode)
        case .shatter: return .polygons(.shatter)
        case .leafSpread: return .polygons(.leafSpread)
        case .domino: return .polygons(.domino)
        case .razr: return .polygons(.razr)
        case .skewer: return .polygons(.skewer)
        case .fold: return .polygons(.fold)
        case .glide3: return .polygons(.glide3)
        case .helix: return .polygons(.helix)
        case .blinds: return .polygons(.blinds)
        case .horizontalFolds: return .mesh(.horizontalFolds)
        case .wave: return .mesh(.wave)
        case .rollUp: return .mesh(.rollUp)
        case .compizMagicLamp: return .mesh(.magicLamp)
        case .vacuum: return .mesh(.vacuum)
        case .fade: return .mesh(.fade)
        case .flyIn: return .mesh(.flyIn)
        case .rotateIn: return .mesh(.rotateIn)
        case .bounce: return .mesh(.bounce)
        case .expand: return .mesh(.expand)
        case .expandPiecewise: return .mesh(.expandPiecewise)
        case .sheet: return .mesh(.sheet)
        case .blackHole: return .mesh(.blackHole)
        case .flicker: return .mesh(.flicker)
        case .ghost: return .mesh(.ghost)
        case .popcorn: return .mesh(.popcorn)
        case .raindrop: return .mesh(.raindrop)
        }
    }

    /// Compiz's own options for the effect (its plugin metadata), after our
    /// per-effect Duration. Compiz has one duration per event instead
    /// (150–200 ms by default), so the durations here are our own.
    var parameters: [EffectParameter] {
        let directions4 = ["Down", "Up", "Left", "Right", "Random", "Automatic"]
        switch self {
        case .compizBurn:
            return [.duration(1.0),
                    .slider("particles", "Particles", 100...10000, 1000, format: "%.0f"),
                    .slider("size", "Particle size", 0.1...20, 5, format: "%.1f"),
                    .slider("slowdown", "Slowdown", 0.1...10, 0.5, format: "%.1f"),
                    .slider("life", "Particle life", 0.1...1, 0.7, format: "%.2f"),
                    .color("color", "Fire colour", 1.0, 0.2, 0.0196),
                    .choice("direction", "Direction", directions4),
                    .toggle("constantSpeed", "Constant speed"),
                    .toggle("smoke", "Smoke"),
                    .toggle("mystical", "Mystical fire")]
        case .bonanza:
            return [.duration(1.0),
                    .slider("particles", "Particles", 100...10000, 1000, format: "%.0f"),
                    .slider("size", "Particle size", 0.1...20, 5, format: "%.1f"),
                    .slider("life", "Particle life", 0.1...1, 0.7, format: "%.2f"),
                    .color("color", "Fire colour", 1.0, 0.2, 0.0196),
                    // Not a Compiz option (Compiz always starts at the
                    // centre, still the default).
                    .choice("origin", "Fire starts at", ParticleBurnOverlay.bonanzaOrigins.map(\.name)),
                    .toggle("mystical", "Mystical fire")]
        case .explode:
            return [.duration(0.9),
                    .choice("tessellation", "Tessellation", ["Rectangular", "Hexagonal", "Glass"]),
                    .slider("gridX", "Grid width", 1...200, 13, format: "%.0f"),
                    .slider("gridY", "Grid height", 1...200, 10, format: "%.0f"),
                    .slider("spokes", "Glass spokes", 1...100, 2, format: "%.0f"),
                    .slider("tiers", "Glass tiers", 1...100, 3, format: "%.0f"),
                    .slider("thickness", "Thickness", 0...100, 15, format: "%.0f px")]
        case .shatter:
            return [.duration(1.2),
                    .slider("numSpokes", "Spokes", 1...100, 2, format: "%.0f"),
                    .slider("numTiers", "Tiers", 1...100, 2, format: "%.0f")]
        case .leafSpread:
            return [.duration(1.2)]
        case .domino:
            return [.duration(1.0), .choice("direction", "Direction", directions4, 5)]
        case .razr:
            return [.duration(1.0), .choice("direction", "Direction", directions4, 5)]
        case .skewer:
            return [.duration(1.0),
                    .choice("direction", "Direction", ["Left", "Right", "Left-right", "Up", "Down", "Up-down",
                                                        "In", "Out", "In-out", "Random"], 8),
                    .choice("tessellation", "Tessellation", ["Rectangular", "Hexagonal"]),
                    .slider("gridX", "Grid width", 1...100, 6, format: "%.0f"),
                    .slider("gridY", "Grid height", 1...100, 4, format: "%.0f"),
                    .slider("thickness", "Thickness", 0...100, 0, format: "%.0f px"),
                    .slider("rotation", "Rotation", -720...720, 0, format: "%.0f°")]
        case .fold:
            return [.duration(1.2),
                    .slider("gridX", "Grid width", 1...100, 3, format: "%.0f"),
                    .slider("gridY", "Grid height", 1...100, 3, format: "%.0f"),
                    .choice("direction", "Fold", ["In", "Out"], 1)]
        case .glide3:
            return [.duration(0.6),
                    .slider("awayPosition", "Away position", -2...1, -0.4, format: "%.2f"),
                    .slider("awayAngle", "Away angle", -540...540, 45, format: "%.0f°"),
                    .slider("thickness", "Thickness", 0...100, 0, format: "%.0f px")]
        case .helix:
            return [.duration(1.0),
                    .slider("numTwists", "Twists", 1...10, 2, format: "%.0f"),
                    .slider("gridY", "Grid height", 5...300, 90, format: "%.0f"),
                    .slider("thickness", "Thickness", 0...50, 0, format: "%.0f px"),
                    .choice("spinDirection", "Spin", ["Counter-clockwise", "Clockwise"], 1),
                    .toggle("vertical", "Vertical helix")]
        case .blinds:
            return [.duration(0.9),
                    .slider("numHalftwists", "Half twists", 1...10, 2, format: "%.0f"),
                    .slider("gridX", "Grid width", 1...100, 20, format: "%.0f"),
                    .slider("thickness", "Thickness", 0...50, 0, format: "%.0f px")]
        case .horizontalFolds:
            return [.duration(0.6),
                    .slider("numFolds", "Folds", 1...50, 3, format: "%.0f"),
                    .slider("ampMult", "Amplitude", -1...3, 1, format: "%.2f")]
        case .wave:
            return [.duration(0.6),
                    .slider("width", "Wave width", 0.02...3, 0.7, format: "%.2f"),
                    .slider("ampMult", "Amplitude", -20...20, 1, format: "%.1f")]
        case .rollUp:
            return [.duration(0.6), .toggle("fixedInterior", "Fixed window interior")]
        case .compizMagicLamp:
            return [.duration(0.7),
                    .slider("gridRes", "Grid resolution", 4...200, 100, format: "%.0f"),
                    .slider("maxWaves", "Max waves", 0...20, 0, format: "%.0f"),
                    .slider("ampMin", "Min wave amp", 200...2000, 200, format: "%.0f"),
                    .slider("ampMax", "Max wave amp", 200...2000, 300, format: "%.0f"),
                    .slider("openStartWidth", "Start width", 0...500, 30, format: "%.0f px"),
                    .toggle("movingEnd", "Follow the pointer", true)]
        case .vacuum:
            return [.duration(0.7),
                    .slider("gridRes", "Grid resolution", 2...200, 100, format: "%.0f"),
                    .slider("openStartWidth", "Start width", 0...500, 30, format: "%.0f px"),
                    .toggle("movingEnd", "Follow the pointer", true)]
        case .fade:
            return [.duration(0.3)]
        case .flyIn:
            return [.duration(0.4),
                    .choice("direction", "Direction", ["Up", "Left", "Down", "Right", "User defined"]),
                    .slider("distance", "Distance", 5...1000, 20, format: "%.0f px"),
                    .slider("directionX", "Custom X", -1000...1000, 0, format: "%.0f"),
                    .slider("directionY", "Custom Y", -1000...1000, 0, format: "%.0f"),
                    .toggle("fade", "Fade", true)]
        case .rotateIn:
            return [.duration(0.5),
                    .choice("direction", "Direction", ["Up", "Left", "Down", "Right"], 2),
                    .slider("angle", "Angle", -720...720, 90, format: "%.0f°")]
        case .bounce:
            return [.duration(0.6),
                    .slider("maxSize", "Maximum size", 1...3, 1.2, format: "%.2f"),
                    .slider("minSize", "Minimum size", 0.1...1, 0.6, format: "%.2f"),
                    .slider("number", "Bounces", 0...10, 3, format: "%.0f"),
                    .toggle("fade", "Fade", true)]
        case .expand:
            return [.duration(0.5)]
        case .expandPiecewise:
            return [.duration(0.6),
                    .slider("initialHoriz", "Initial width", 0...50, 20, format: "%.0f px"),
                    .slider("initialVert", "Initial height", 0...50, 20, format: "%.0f px"),
                    .slider("delay", "Delay", 0...1, 0.25, format: "%.2f"),
                    .toggle("horizFirst", "Horizontal first", true)]
        case .sheet:
            return [.duration(0.6), .slider("startPercent", "Starting percent", 1...150, 80, format: "%.0f%%")]
        case .blackHole:
            return [.duration(0.8), .slider("delay", "Delay", 0...0.99, 0.75, format: "%.2f")]
        case .flicker:
            return [.duration(0.8), .slider("amplitude", "Amplitude", 1...10, 3, format: "%.0f")]
        case .ghost:
            return [.duration(0.8),
                    .slider("grid", "Grid", 2...20, 20, format: "%.0f"),
                    .slider("saturation", "Saturation", 0...1, 0, format: "%.1f"),
                    .slider("amplitude", "Amplitude", 0...5, 1, format: "%.1f"),
                    .slider("waveSpeed", "Wave speed", 0...5, 1, format: "%.1f")]
        case .popcorn:
            return [.duration(0.9), .slider("kernelHeight", "Kernel height", 0...5, 1, format: "%.1f")]
        case .raindrop:
            return [.duration(0.9),
                    .slider("amplitude", "Amplitude", -5...5, 1, format: "%.1f"),
                    .slider("wavelength", "Wavelength", 0...1, 0.4, format: "%.2f"),
                    .slider("numWaves", "Waves", 1...5, 1, format: "%.0f")]
        }
    }

    /// Plays the effect: forwards to close a window, reversed to open one.
    func play(image: CGImage, frame: CGRect, values: EffectValues, opening: Bool, backdrop: CGImage?,
              onReady: (() -> Void)?, onComplete: (() -> Void)?) {
        let options = values.floatOptions
        switch renderer {
        case let .particles(mode):
            var particleOptions = ParticleBurnOverlay.Options(values)
            particleOptions.mode = mode
            ParticleBurnOverlay.play(image: image, frame: frame, duration: values.duration, options: particleOptions,
                                     reversed: opening, onReady: onReady, onComplete: onComplete)
        case let .polygons(kind):
            MeshEffectOverlay.play(PolygonAnimation(kind, options: options), image: image, frame: frame,
                                   duration: values.duration, tuning: MeshEffect.Tuning(), backdrop: backdrop,
                                   reversed: opening, onReady: onReady, onComplete: onComplete)
        case let .mesh(kind):
            let follows = (kind == .magicLamp || kind == .vacuum) && values.isOn("movingEnd")
            MeshEffectOverlay.play(CompizMesh(kind, options: options), image: image, frame: frame,
                                   duration: values.duration, tuning: MeshEffect.Tuning(), backdrop: backdrop,
                                   reversed: opening, followsPointer: follows,
                                   onReady: onReady, onComplete: onComplete)
        }
    }
}
