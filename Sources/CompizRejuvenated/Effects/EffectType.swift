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
    /// A Burn-My-Windows port (see BMWEffect).
    case bmw(BMWEffect)
}

/// Effects listed by name, A to Z, as the menus and Preferences show them.
protocol NamedEffect: CaseIterable {
    var displayName: String { get }
}

extension NamedEffect {
    static var menuOrder: [Self] {
        allCases.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
}

enum CloseEffect: String, NamedEffect, Identifiable, Codable {
    case burn
    case incinerate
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
    // Burn-My-Windows ports (see BMWEffect); also in OpenEffect.
    case apparition, auraGlow, brokenGlass, doom, energizeA, energizeB, hexagon, morph
    case paintBrush, pixelWheel, pixelWipe, snapOfDisintegration, teamRocket, tvEffect
    case venetianBlinds, wisps

    var id: String { rawValue }

    var compiz: CompizEffect? { CompizEffect(rawValue: rawValue) }
    var bmw: BMWEffect? { BMWEffect(rawValue: rawValue) }

    var displayName: String {
        if let compiz { return compiz.displayName }
        if let bmw { return bmw.displayName }
        switch self {
        case .burn: return "Burn"
        case .incinerate: return "Incinerate"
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
        if let bmw { return .bmw(bmw) }
        switch self {
        case .burn: return .shader("burnFragment", padding: .none)
        case .incinerate: return .shader("incinerateFragment", padding: .none)
        case .pixelateDissolve: return .shader("pixelateDissolveFragment", padding: .none)
        case .beamUp: return .shader("beamUpFragment", padding: .rising)
        case .magicLamp: return .mesh(.magicLamp)
        case .airplane: return .mesh(.airplane)
        case .curvedFold: return .mesh(.curvedFold)
        case .matrix: return .shader("matrixFragment", padding: .none) // padding set from Overshoot
        default: return .shader("pixelateDissolveFragment", padding: .none) // unreachable: ports return above
        }
    }
}

enum OpenEffect: String, NamedEffect, Identifiable, Codable {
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
    // Burn-My-Windows ports (see BMWEffect); also in CloseEffect.
    case apparition, auraGlow, brokenGlass, doom, energizeA, energizeB, hexagon, morph
    case paintBrush, pixelWheel, pixelWipe, snapOfDisintegration, teamRocket, tvEffect
    case venetianBlinds, wisps

    var id: String { rawValue }

    var compiz: CompizEffect? { CompizEffect(rawValue: rawValue) }
    var bmw: BMWEffect? { BMWEffect(rawValue: rawValue) }

    var displayName: String {
        if let compiz { return compiz.displayName }
        if let bmw { return bmw.displayName }
        switch self {
        // The same blocky dissolve as the close effect, so the same name.
        case .dissolveIn: return "Pixelate Dissolve"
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
        if let bmw { return .bmw(bmw) }
        switch self {
        case .dissolveIn: return .shader("dissolveInFragment", padding: .none)
        case .dream: return .shader("dreamFragment", padding: .none)
        case .matrix: return .shader("matrixFragment", padding: .none) // padding set from Overshoot
        case .incinerate: return .shader("incinerateFragment", padding: .none)
        case .zoom: return .mesh(.zoom)
        case .glide: return .mesh(.glide)
        case .sidekick: return .mesh(.sidekick)
        default: return .shader("dissolveInFragment", padding: .none) // unreachable: ports return above
        }
    }
}

/// How window adjustments look — maximize/restore and minimize — and, for
/// Wobbly, also dragging a window by its title bar.
enum AdjustEffect: String, NamedEffect, Identifiable, Codable {
    case wobbly
    case systemDefault

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wobbly: return "Wobbly"
        case .systemDefault: return "System Default"
        }
    }
}

/// What happens when a window becomes the active one — the focus effects of
/// Compiz's core animation plugin (its default is None).
enum FocusEffect: String, NamedEffect, Identifiable, Codable {
    case none
    case wave

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .wave: return "Wave"
        }
    }
}

/// Which direction an effect plays: close effects burn/fade a frozen
/// screenshot *away*, open effects reveal a freshly captured window *in*.
enum EffectDirection {
    case closing
    case opening
}
