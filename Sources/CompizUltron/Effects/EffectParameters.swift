import Foundation
import simd

/// One adjustable setting of an effect, as shown in Preferences — modeled
/// on the per-animation options Compiz's settings manager (CCSM) offers.
struct EffectParameter {
    enum Kind {
        /// `format` renders the value next to the slider, e.g. "%.2fs".
        case slider(ClosedRange<Double>, format: String)
        case color
        case choice([String])
        /// On/off; stored as 0 or 1. Consecutive toggles share one row of
        /// checkboxes in Preferences.
        case toggle
    }

    let key: String
    let title: String
    let kind: Kind
    /// One value; three (sRGB 0...1) for a colour; the option index for a
    /// choice.
    let defaultValue: [Double]

    static func duration(_ seconds: Double, range: ClosedRange<Double> = 0.2...3) -> EffectParameter {
        EffectParameter(key: "duration", title: "Duration", kind: .slider(range, format: "%.2fs"),
                         defaultValue: [seconds])
    }

    static func slider(_ key: String, _ title: String, _ range: ClosedRange<Double>, _ value: Double,
                       format: String = "%.2f") -> EffectParameter {
        EffectParameter(key: key, title: title, kind: .slider(range, format: format), defaultValue: [value])
    }

    static func color(_ key: String, _ title: String, _ r: Double, _ g: Double, _ b: Double) -> EffectParameter {
        EffectParameter(key: key, title: title, kind: .color, defaultValue: [r, g, b])
    }

    static func toggle(_ key: String, _ title: String, _ on: Bool = false) -> EffectParameter {
        EffectParameter(key: key, title: title, kind: .toggle, defaultValue: [on ? 1 : 0])
    }

    static func choice(_ key: String, _ title: String, _ options: [String], _ index: Int = 0) -> EffectParameter {
        EffectParameter(key: key, title: title, kind: .choice(options), defaultValue: [Double(index)])
    }
}

/// An effect with its own adjustments, stored under `settingsKey`.
protocol TunableEffect {
    var settingsKey: String { get }
    var displayName: String { get }
    var parameters: [EffectParameter] { get }
}

/// The current values of one effect's parameters, defaults filled in.
struct EffectValues {
    let parameters: [EffectParameter]
    let stored: [String: [Double]]

    func values(_ key: String) -> [Double] {
        guard let parameter = parameters.first(where: { $0.key == key }) else { return [0] }
        let value = stored[key] ?? parameter.defaultValue
        return value.count == parameter.defaultValue.count ? value : parameter.defaultValue
    }

    subscript(_ key: String) -> Float { Float(values(key)[0]) }

    func isOn(_ key: String) -> Bool { values(key)[0] >= 0.5 }

    /// Every one-value parameter, for effects that look their options up
    /// by name (the Compiz ports).
    var floatOptions: [String: Float] {
        var result: [String: Float] = [:]
        for parameter in parameters where parameter.defaultValue.count == 1 {
            result[parameter.key] = Float(values(parameter.key)[0])
        }
        return result
    }

    func color(_ key: String) -> SIMD3<Float> {
        let v = values(key)
        return v.count == 3 ? SIMD3(Float(v[0]), Float(v[1]), Float(v[2])) : SIMD3(1, 1, 1)
    }

    var duration: TimeInterval { values("duration")[0] }
}

/// What a shader effect's adjustments become in its uniforms. Each shader
/// documents which slot holds what.
struct ShaderTuning {
    var params0 = SIMD4<Float>(repeating: 0)
    var params1 = SIMD4<Float>(repeating: 0)
    var tint = SIMD4<Float>(repeating: 1)
    /// Where the effect starts (window UV), re-read every frame — for
    /// effects that follow the pointer. `nil` keeps the ignition point.
    var startPosition: (() -> SIMD2<Float>)?
    /// Extra values for shaders with more settings than the slots above
    /// (fragment buffer 1; the Burn-My-Windows ports).
    var extraUniforms: [SIMD4<Float>] = []
    /// A second image the shader reads (fragment texture 1), from the app's
    /// Resources/BMW.
    var auxTextureName: String?
}

// MARK: - Incinerate (Burn-My-Windows)

/// Where Incinerate's fire starts. BMW's own choices are the pointer (its
/// default) and, with "use pointer" off, its random edge point (which
/// nearly always lands on the top or left edge); the rest are additions.
let incinerateStarts = ["Pointer", "Random edge", "Random edge (Burn-My-Windows)", "Centre",
                        "Top", "Bottom", "Left", "Right", "Top left", "Top right", "Bottom left", "Bottom right"]

/// Burn-My-Windows' Incinerate settings, with its defaults (2 s; scale 1;
/// turbulence 0.3; colour rgb(255, 180, 127); start at the pointer).
/// Smoke is an addition: how thick the smoke trail is, where 1 is BMW's own.
let incinerateParameters: [EffectParameter] = [
    .duration(2.0),
    .slider("scale", "Scale", 0.1...3, 1, format: "%.2f"),
    .slider("turbulence", "Turbulence", 0...1, 0.3, format: "%.2f"),
    .color("color", "Colour", 1, 180.0 / 255, 127.0 / 255),
    .slider("smoke", "Smoke", 0...3, 1.5, format: "%.2f"),
    .choice("startAt", "Fire starts at", incinerateStarts),
]

/// params0 = (scale, turbulence, opening, duration); params1 = (seed, and
/// the window's size, set when played); tint = (colour, smoke).
func incinerateTuning(_ v: EffectValues, opening: Bool) -> ShaderTuning {
    var t = ShaderTuning()
    t.params0 = SIMD4(v["scale"], v["turbulence"], opening ? 1 : 0, Float(v.duration))
    t.tint = SIMD4(v.color("color"), v["smoke"])
    return t
}

// MARK: - Matrix (Burn-My-Windows)

/// Burn-My-Windows' Matrix settings, with its defaults (1.5 s; letters 20;
/// randomness 1; overshoot 0.25; trail rgb(25, 255, 89); tip white).
let matrixParameters: [EffectParameter] = [
    .duration(1.5),
    .slider("letterSize", "Letter size", 5...50, 20, format: "%.0f pt"),
    .slider("randomness", "Randomness", 0...1, 1, format: "%.2f"),
    .slider("overshoot", "Overshoot", 0...1, 0.25, format: "%.2f"),
    .color("trailColor", "Trail colour", 25.0 / 255, 1, 89.0 / 255),
    .color("tipColor", "Tip colour", 1, 1, 1),
]

func matrixTuning(_ v: EffectValues, opening: Bool) -> ShaderTuning {
    var t = ShaderTuning()
    t.params0 = SIMD4(v["letterSize"], v["randomness"], v["overshoot"], opening ? 1 : 0)
    t.params1 = SIMD4(v.color("tipColor"), Float(v.duration))
    t.tint = SIMD4(v.color("trailColor"), 0) // .w: window height, set when played
    return t
}

// MARK: - Close effects

extension CloseEffect: TunableEffect {
    var settingsKey: String { "close." + rawValue }

    var parameters: [EffectParameter] {
        if let compiz { return compiz.parameters }
        if let bmw { return bmw.parameters }
        switch self {
        case .burn:
            return [.duration(1.0),
                    .color("color", "Fire colour", 1.0, 0.5, 0.08),
                    .slider("flameHeight", "Flame height", 0.1...0.6, 0.3),
                    .slider("embers", "Embers", 0...1, 0.5),
                    .slider("smoke", "Smoke", 0...1, 0.5)]
        case .incinerate:
            return incinerateParameters
        case .pixelateDissolve:
            return [.duration(0.6),
                    .slider("blocks", "Final blocks", 3...30, 6, format: "%.0f")]
        case .magicLamp:
            return [.duration(0.8),
                    .slider("neck", "Neck width", 4...80, 20, format: "%.0f pt"),
                    .choice("target", "Pour into", ["Dock (bottom centre)", "Cursor"])]
        case .airplane:
            return [.duration(1.4),
                    .choice("direction", "Fly toward", ["Right", "Left"]),
                    .slider("distance", "Flight distance", 0.3...1.2, 0.7)]
        case .beamUp:
            return [.duration(0.9),
                    .color("color", "Beam colour", 0.78, 0.9, 1.0),
                    .slider("beams", "Beams", 12...80, 40, format: "%.0f"),
                    .slider("rise", "Rise height", 0.5...2.5, 1.3)]
        case .curvedFold:
            return [.duration(0.6),
                    .slider("depth", "Curve depth", 0...1.2, 0.55),
                    .choice("toward", "Fold toward", ["Top", "Bottom"])]
        case .matrix:
            return matrixParameters
        default:
            return []
        }
    }

    /// Slot layout per shader — keep in step with the comments in
    /// ShaderSource.swift.
    func shaderTuning(_ v: EffectValues) -> ShaderTuning {
        var t = ShaderTuning()
        switch self {
        case .burn:
            t.params0 = SIMD4(v["flameHeight"], v["embers"], v["smoke"], 0)
            t.tint = SIMD4(v.color("color"), 1)
        case .incinerate:
            t = incinerateTuning(v, opening: false)
        case .pixelateDissolve:
            t.params0 = SIMD4(v["blocks"], 0, 0, 0)
        case .beamUp:
            t.params0 = SIMD4(v["beams"], v["rise"], 0, 0)
            t.tint = SIMD4(v.color("color"), 1)
        case .matrix:
            t = matrixTuning(v, opening: false)
        default:
            break
        }
        return t
    }
}

// MARK: - Open effects

extension OpenEffect: TunableEffect {
    var settingsKey: String { "open." + rawValue }

    var parameters: [EffectParameter] {
        if let compiz { return compiz.parameters }
        if let bmw { return bmw.parameters }
        switch self {
        case .dissolveIn:
            return [.duration(0.6), .slider("blocks", "Starting blocks", 4...40, 10, format: "%.0f")]
        case .zoom:
            return [.duration(0.45),
                    .slider("springiness", "Springiness", 0...1, 0.5),
                    .choice("from", "Zoom from", ["Cursor", "Centre"])]
        case .glide:
            return [.duration(0.5),
                    .slider("tilt", "Tilt", 0...85, 63, format: "%.0f°"),
                    .slider("distance", "Distance", 0...2, 0.8)]
        case .sidekick:
            return [.duration(0.75),
                    .slider("spins", "Spins", 0.25...3, 0.65),
                    .slider("startSize", "Starting size", 0.1...1, 0.4)]
        case .dream:
            return [.duration(0.8), .slider("waves", "Wave strength", 0...2, 1)]
        case .matrix:
            return matrixParameters
        case .incinerate:
            return incinerateParameters
        default:
            return []
        }
    }

    func shaderTuning(_ v: EffectValues) -> ShaderTuning {
        var t = ShaderTuning()
        switch self {
        case .dissolveIn: t.params0 = SIMD4(v["blocks"], 0, 0, 0)
        case .dream: t.params0 = SIMD4(v["waves"], 0, 0, 0)
        case .matrix: t = matrixTuning(v, opening: true)
        case .incinerate: t = incinerateTuning(v, opening: true)
        default: break
        }
        return t
    }
}

// MARK: - Adjust effects

extension AdjustEffect: TunableEffect {
    var settingsKey: String { "adjust." + rawValue }

    var parameters: [EffectParameter] {
        switch self {
        case .wobbly:
            // Compiz's wobbly plugin options, with its defaults and ranges
            // (the duration, of a maximize/minimize, is ours).
            return [.duration(0.36),
                    .slider("stiffness", "Spring K", 0.1...10, 8, format: "%.1f"),
                    .slider("friction", "Friction", 0.1...10, 3, format: "%.1f"),
                    .slider("gridResolution", "Grid resolution", 1...64, 8, format: "%.0f"),
                    .slider("minGridSize", "Min grid size", 4...128, 8, format: "%.0f pt"),
                    .choice("mapEffect", "Map effect", ["None", "Shiver"]),
                    .choice("focusEffect", "Focus effect", ["None", "Shiver"]),
                    .choice("snapKey", "Snap key", ["Shift", "Control", "Option", "Command"]),
                    .toggle("maximizeEffect", "Maximize effect", true),
                    .toggle("snapInverted", "Snap inverted")]
        case .systemDefault:
            return []
        }
    }
}

// MARK: - Focus effects

extension FocusEffect: TunableEffect {
    var settingsKey: String { "focus." + rawValue }

    /// Compiz's options: Wave shares the Wave effect's width and amplitude.
    /// Compiz's focus duration default is 300 ms. (Compiz's Dodge isn't
    /// offered: it moves other windows, and only this app's own windows
    /// can be moved without the Accessibility permission.)
    var parameters: [EffectParameter] {
        switch self {
        case .none:
            return []
        case .wave:
            return [.duration(0.3),
                    .slider("width", "Wave width", 0.02...3, 0.7, format: "%.2f"),
                    .slider("ampMult", "Amplitude", -20...20, 1, format: "%.1f")]
        }
    }
}

// MARK: - Mesh effects

extension MeshEffect.Tuning {
    init(close effect: CloseEffect, _ v: EffectValues) {
        switch effect {
        case .magicLamp:
            lampNeck = v["neck"]
            lampIntoCursor = v["target"] == 1
        case .airplane:
            airplaneLeft = v["direction"] == 1
            airplaneDistance = v["distance"]
        case .curvedFold:
            foldDepth = v["depth"]
            foldTowardBottom = v["toward"] == 1
        default:
            break
        }
    }

    init(open effect: OpenEffect, _ v: EffectValues) {
        switch effect {
        case .zoom:
            zoomSpringiness = v["springiness"]
            zoomFromCenter = v["from"] == 1
        case .glide:
            glideTilt = v["tilt"] * .pi / 180
            glideDistance = v["distance"]
        case .sidekick:
            sidekickSpins = v["spins"]
            sidekickStartSize = v["startSize"]
        default:
            break
        }
    }
}

// MARK: - Particle effects

extension ParticleBurnOverlay.Options {
    init(_ v: EffectValues) {
        self.init()
        particles = Int(v["particles"].rounded())
        size = v["size"]
        slowdown = v["slowdown"]
        life = v["life"]
        color = v.color("color")
        direction = ParticleBurnOverlay.Direction(rawValue: Int(v["direction"])) ?? .down
        constantSpeed = v.isOn("constantSpeed")
        smoke = v.isOn("smoke")
        mystical = v.isOn("mystical")
        bonanzaOrigin = Int(v["origin"])
    }
}
