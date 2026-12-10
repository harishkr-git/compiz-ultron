import Foundation

/// How an open/close effect is drawn.
enum EffectLook {
    /// A fragment shader over a quad covering the window plus `padding`
    /// (see OverlayWindow).
    case shader(String, padding: OverlayWindow.Padding)
    /// The window on a grid moved in 3D (see MeshAnimations).
    case mesh(MeshEffect)
    /// A Compiz port, with its own renderer (see CompizEffect).
    case compiz(CompizEffect)
}

enum CloseEffect: String, CaseIterable, Identifiable, Codable {
    case burn
    case incinerate
    case brokenGlass
    case pixelateDissolve
    case magicLamp
    case airplane
    case beamUp
    case curvedFold
    case matrix
    // Compiz ports (see CompizEffect); also in OpenEffect.
    case compizBurn, bonanza
    case explode, shatter, leafSpread, domino, razr, skewer, fold, glide3, helix, blinds
    case horizontalFolds, wave, rollUp, compizMagicLamp, vacuum, fade
    case flyIn, rotateIn, bounce, expand, expandPiecewise, sheet
    case blackHole, flicker, ghost, popcorn, raindrop

    var id: String { rawValue }

    var compiz: CompizEffect? { CompizEffect(rawValue: rawValue) }

    var displayName: String {
        if let compiz { return compiz.displayName }
        switch self {
        case .burn: return "Burn"
        case .incinerate: return "Incinerate"
        case .brokenGlass: return "Broken Glass"
        case .pixelateDissolve: return "Pixelate Dissolve"
        case .magicLamp: return "Magic Lamp"
        case .airplane: return "Airplane"
        case .beamUp: return "Beam Up"
        case .curvedFold: return "Curved Fold"
        case .matrix: return "Matrix"
        default: return rawValue
        }
    }

    /// Shader effects stay exactly the window's size unless they genuinely
    /// need room past its edges (glass shards flying out, beams rising) —
    /// otherwise they read as a separate, bigger window opening up.
    var look: EffectLook {
        if let compiz { return .compiz(compiz) }
        switch self {
        case .burn: return .shader("burnFragment", padding: .none)
        case .incinerate: return .shader("incinerateFragment", padding: .none)
        case .brokenGlass: return .shader("brokenGlassFragment", padding: .flying)
        case .pixelateDissolve: return .shader("pixelateDissolveFragment", padding: .none)
        case .beamUp: return .shader("beamUpFragment", padding: .rising)
        case .magicLamp: return .mesh(.magicLamp)
        case .airplane: return .mesh(.airplane)
        case .curvedFold: return .mesh(.curvedFold)
        case .matrix: return .shader("matrixFragment", padding: .none) // padding set from Overshoot
        default: return .shader("pixelateDissolveFragment", padding: .none) // unreachable: Compiz ports return above
        }
    }
}

enum OpenEffect: String, CaseIterable, Identifiable, Codable {
    case energize
    case dissolveIn
    case zoom
    case glide
    case sidekick
    case dream
    case matrix
    case incinerate
    // Compiz ports (see CompizEffect); also in CloseEffect.
    case compizBurn, bonanza
    case explode, shatter, leafSpread, domino, razr, skewer, fold, glide3, helix, blinds
    case horizontalFolds, wave, rollUp, compizMagicLamp, vacuum, fade
    case flyIn, rotateIn, bounce, expand, expandPiecewise, sheet
    case blackHole, flicker, ghost, popcorn, raindrop

    var id: String { rawValue }

    var compiz: CompizEffect? { CompizEffect(rawValue: rawValue) }

    var displayName: String {
        if let compiz { return compiz.displayName }
        switch self {
        case .energize: return "Energize"
        case .dissolveIn: return "Dissolve In"
        case .zoom: return "Zoom"
        case .glide: return "Glide"
        case .sidekick: return "Sidekick"
        case .dream: return "Dream"
        case .matrix: return "Matrix"
        case .incinerate: return "Incinerate"
        default: return rawValue
        }
    }

    var look: EffectLook {
        if let compiz { return .compiz(compiz) }
        switch self {
        case .energize: return .shader("energizeFragment", padding: .none)
        case .dissolveIn: return .shader("dissolveInFragment", padding: .none)
        case .dream: return .shader("dreamFragment", padding: .none)
        case .matrix: return .shader("matrixFragment", padding: .none) // padding set from Overshoot
        case .incinerate: return .shader("incinerateFragment", padding: .none)
        case .zoom: return .mesh(.zoom)
        case .glide: return .mesh(.glide)
        case .sidekick: return .mesh(.sidekick)
        default: return .shader("dissolveInFragment", padding: .none) // unreachable: Compiz ports return above
        }
    }
}

/// How window adjustments look — maximize/restore and minimize — and, for
/// Wobbly, also dragging a window by its title bar.
enum AdjustEffect: String, CaseIterable, Identifiable, Codable {
    case wobbly
    case glide
    case systemDefault

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wobbly: return "Wobbly"
        case .glide: return "Glide"
        case .systemDefault: return "System Default"
        }
    }
}

/// What happens when a window becomes the active one — the focus effects of
/// Compiz's core animation plugin (its default is None).
enum FocusEffect: String, CaseIterable, Identifiable, Codable {
    case none
    case wave
    case dodge

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .wave: return "Wave"
        case .dodge: return "Dodge"
        }
    }
}

/// Which direction an effect plays: close effects burn/fade a frozen
/// screenshot *away*, open effects reveal a freshly captured window *in*.
enum EffectDirection {
    case closing
    case opening
}
