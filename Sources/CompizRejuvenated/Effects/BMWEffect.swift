import AppKit
import MetalKit

/// Effects ported from Burn-My-Windows (GPL-3.0-or-later, © Simon Schneegans):
/// its shaders, translated to Metal in BMWShaderSource.swift, with exactly the
/// settings its preferences offer (same defaults and ranges; `animation-time`
/// is the Duration). Each works as a close and as an open effect, as in
/// Burn-My-Windows; CloseEffect and OpenEffect use the same raw values.
enum BMWEffect: String, CaseIterable {
    case apparition, auraGlow, brokenGlass, doom, energizeA, energizeB, hexagon, morph
    case paintBrush, pixelWheel, pixelWipe, snapOfDisintegration, teamRocket, tvEffect
    case venetianBlinds, wisps

    var displayName: String {
        switch self {
        case .apparition: return "Apparition"
        case .auraGlow: return "Aura Glow"
        case .brokenGlass: return "Broken Glass"
        case .doom: return "Doom"
        case .energizeA: return "Energize A"
        case .energizeB: return "Energize B"
        case .hexagon: return "Hexagon"
        case .morph: return "Morph"
        case .paintBrush: return "Paint Brush"
        case .pixelWheel: return "Pixel Wheel"
        case .pixelWipe: return "Pixel Wipe"
        case .snapOfDisintegration: return "Snap of Disintegration"
        case .teamRocket: return "Team Rocket"
        case .tvEffect: return "TV Effect"
        case .venetianBlinds: return "Venetian Blinds"
        case .wisps: return "Wisps"
        }
    }

    /// The shader's id in BMWShaderSource (fragment `bmw<id>Fragment`).
    private var shaderID: String {
        switch self {
        case .apparition: return "Apparition"
        case .auraGlow: return "AuraGlow"
        case .brokenGlass: return "BrokenGlass"
        case .doom: return "Doom"
        case .energizeA: return "EnergizeA"
        case .energizeB: return "EnergizeB"
        case .hexagon: return "Hexagon"
        case .morph: return "Morph"
        case .paintBrush: return "PaintBrush"
        case .pixelWheel: return "PixelWheel"
        case .pixelWipe: return "PixelWipe"
        case .snapOfDisintegration: return "Snap"
        case .teamRocket: return "TeamRocket"
        case .tvEffect: return "TVEffect"
        case .venetianBlinds: return "VenetianBlinds"
        case .wisps: return "Wisps"
        }
    }

    /// Burn-My-Windows' settings for the effect: its schema defaults and the
    /// ranges of its preferences dialog.
    var parameters: [EffectParameter] {
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) { (r / 255, g / 255, b / 255) }
        switch self {
        case .apparition:
            return [.duration(0.3, range: 0.1...3),
                    .slider("randomness", "Randomness", 0...1, 0.5),
                    .slider("twirl", "Twirl intensity", -10...10, 5, format: "%.1f"),
                    .slider("shake", "Shake intensity", 0...10, 3, format: "%.1f"),
                    .slider("suction", "Suction intensity", 0...1, 0.75)]
        case .auraGlow:
            return [.duration(0.75, range: 0.1...3),
                    .slider("startHue", "Start hue", 0...1, 0, format: "%.1f"),
                    .slider("speed", "Speed", -5...5, 2.5),
                    .slider("saturation", "Saturation", 0...1, 0.75, format: "%.1f"),
                    .slider("edgeSize", "Edge size", 0...1, 0.75),
                    .slider("edgeHardness", "Edge hardness", 0...1, 0.25, format: "%.1f"),
                    .slider("blur", "Blur amount", 0...30, 15, format: "%.1f"),
                    .toggle("randomColor", "Random colour")]
        case .brokenGlass:
            return [.duration(1.0, range: 0.1...3),
                    .slider("scale", "Scale", 0.2...5, 1),
                    .slider("gravity", "Gravity", -2...2, -1),
                    .slider("blowForce", "Blow force", -2...2, 0.5),
                    .toggle("usePointer", "Shatter from pointer")]
        case .doom:
            return [.duration(1.0, range: 0.1...3),
                    .slider("horizontalScale", "Horizontal scale", 1...50, 10, format: "%.0f"),
                    .slider("verticalScale", "Vertical scale", 1...50, 10, format: "%.0f"),
                    .slider("pixelSize", "Pixel size", 1...50, 10, format: "%.0f")]
        case .energizeA:
            let c = rgb(255, 200, 50)
            return [.duration(2.0, range: 0.1...3),
                    .slider("scale", "Scale", 0.1...10, 1),
                    .color("color", "Colour", c.0, c.1, c.2)]
        case .energizeB:
            let c = rgb(160, 180, 255)
            return [.duration(1.0, range: 0.1...3),
                    .slider("scale", "Scale", 0.1...10, 1),
                    .color("color", "Colour", c.0, c.1, c.2)]
        case .hexagon:
            let line = rgb(200, 255, 255), glow = rgb(20, 80, 255)
            return [.duration(1.5, range: 0.1...3),
                    .slider("scale", "Scale", 0.1...10, 3),
                    .slider("lineWidth", "Mesh line width", 0...10, 2, format: "%.1f"),
                    .color("lineColor", "Line colour", line.0, line.1, line.2),
                    .slider("lineOpacity", "Line opacity", 0...1, 0.5),
                    .color("glowColor", "Glow colour", glow.0, glow.1, glow.2),
                    .slider("glowOpacity", "Glow opacity", 0...1, 0.5),
                    .toggle("additiveBlending", "Additive blending", true)]
        case .morph:
            return [.duration(1.5, range: 0.5...10),
                    .choice("style", "Style", ["Liquid Flow", "Melt", "Pixelate"]),
                    .slider("strength", "Strength", 0...2.5, 1)]
        case .paintBrush:
            return [.duration(1.0, range: 0.1...3),
                    .slider("size", "Brush size", 1...4, 3, format: "%.0f")]
        case .pixelWheel:
            return [.duration(0.3, range: 0.1...3),
                    .slider("spokeCount", "Spoke count", 1...50, 12, format: "%.0f"),
                    .slider("pixelSize", "Pixel size", 1...50, 10, format: "%.0f")]
        case .pixelWipe:
            return [.duration(1.0, range: 0.1...3),
                    .slider("pixelSize", "Pixel size", 1...50, 10, format: "%.0f")]
        case .snapOfDisintegration:
            let c = rgb(50, 40, 35)
            return [.duration(1.5, range: 0.1...3),
                    .slider("scale", "Scale", 0.1...20, 3),
                    .color("color", "Colour", c.0, c.1, c.2)]
        case .teamRocket:
            return [.duration(1.5, range: 0.1...5),
                    .slider("animationSplit", "Animation split", 0.2...0.8, 0.5),
                    .slider("horizontalSparklePosition", "Sparkle position X", -1...1, 0),
                    .slider("verticalSparklePosition", "Sparkle position Y", -1...1, 0.5),
                    .slider("sparkleSize", "Sparkle size", 0.5...1, 0.75, format: "%.1f"),
                    .slider("sparkleRot", "Sparkle rotation", -1...1, 0.33),
                    .toggle("windowRotation", "Rotate window", true)]
        case .tvEffect:
            return [.duration(0.4, range: 0.1...3), .color("color", "Colour", 1, 1, 1)]
        case .venetianBlinds:
            return [.duration(0.7, range: 0.1...3),
                    .slider("slats", "Number of slats", 2...15, 9, format: "%.0f"),
                    .slider("delay", "Delay", 0...0.7, 0.4),
                    .toggle("perspective", "Perspective"),
                    .toggle("pullUp", "Pull up")]
        case .wisps:
            let c1 = rgb(255, 100, 200), c2 = rgb(100, 100, 255), c3 = rgb(100, 200, 255)
            return [.duration(1.5, range: 0.1...3),
                    .slider("scale", "Scale", 0.1...10, 1),
                    .color("color1", "Colour 1", c1.0, c1.1, c1.2),
                    .color("color2", "Colour 2", c2.0, c2.1, c2.2),
                    .color("color3", "Colour 3", c3.0, c3.1, c3.2)]
        }
    }

    /// Burn-My-Windows' getActorScale: how much bigger than the window the
    /// effect's area is, centred on it.
    private func actorScale(frame: CGRect, screen: CGRect) -> CGSize {
        switch self {
        case .apparition, .brokenGlass: return CGSize(width: 2, height: 2)
        case .snapOfDisintegration: return CGSize(width: 1.2, height: 1.2)
        case .doom: return CGSize(width: 1, height: 2 * max(1, screen.height / max(frame.height, 1)))
        default: return CGSize(width: 1, height: 1)
        }
    }

    /// Morph's layer reaches this far past the window on every side
    /// (MORPH_MARGIN in Morph.js).
    private static let morphMargin: CGFloat = 160

    /// The image a shader reads besides the window (Burn-My-Windows'
    /// resources/img), from the app's Resources/BMW.
    private var auxTextureName: String? {
        switch self {
        case .brokenGlass: return "shards"
        case .snapOfDisintegration: return "dust"
        case .paintBrush: return "brush"
        default: return nil
        }
    }

    /// The uniforms the effect's begin-animation sets, by GLSL name.
    private func uniforms(_ v: EffectValues, frame: CGRect, screen: CGRect, opening: Bool) -> [String: SIMD4<Float>] {
        func f(_ x: Float) -> SIMD4<Float> { SIMD4(x, 0, 0, 0) }
        func b(_ on: Bool) -> SIMD4<Float> { f(on ? 1 : 0) }
        func rgb(_ key: String, alpha: Float = 1) -> SIMD4<Float> { SIMD4(v.color(key), alpha) }
        let seed = SIMD4<Float>(Float.random(in: 0..<1), Float.random(in: 0..<1), 0, 0)
        let mouse = NSEvent.mouseLocation
        let pointer = SIMD4<Float>(Float(min(max((mouse.x - frame.minX) / max(frame.width, 1), 0), 1)),
                                   Float(min(max((frame.maxY - mouse.y) / max(frame.height, 1), 0), 1)), 0, 0)
        switch self {
        case .apparition:
            return ["uSeed": seed, "uShake": f(v["shake"]), "uTwirl": f(v["twirl"]),
                    "uSuction": f(v["suction"]), "uRandomness": f(v["randomness"])]
        case .auraGlow:
            return ["uSpeed": f(v["speed"]), "uRandomColor": b(v.isOn("randomColor")), "uStartHue": f(v["startHue"]),
                    "uSaturation": f(v["saturation"]), "uEdgeSize": f(v["edgeSize"]),
                    "uEdgeHardness": f(v["edgeHardness"]), "uBlur": f(v["blur"]), "uSeed": seed]
        case .brokenGlass:
            // The epicentre is the pointer only when closing with the option on.
            let epicenter = !opening && v.isOn("usePointer") ? pointer : SIMD4(0.5, 0.5, 0, 0)
            return ["uSeed": seed, "uEpicenter": epicenter, "uShardScale": f(v["scale"]),
                    "uBlowForce": f(v["blowForce"]), "uGravity": f(v["gravity"])]
        case .doom:
            return ["uActorScale": f(Float(actorScale(frame: frame, screen: screen).height)),
                    "uHorizontalScale": f(v["horizontalScale"]), "uVerticalScale": f(v["verticalScale"]),
                    "uPixelSize": f(v["pixelSize"].rounded())]
        case .energizeA, .energizeB:
            return ["uColor": rgb("color"), "uScale": f(v["scale"])]
        case .hexagon:
            return ["uAdditiveBlending": b(v.isOn("additiveBlending")), "uSeed": seed, "uScale": f(v["scale"]),
                    "uLineWidth": f(v["lineWidth"]), "uGlowColor": rgb("glowColor", alpha: v["glowOpacity"]),
                    "uLineColor": rgb("lineColor", alpha: v["lineOpacity"])]
        case .morph:
            let m = Float(Self.morphMargin)
            return ["uFrameRect": SIMD4(m, m, Float(frame.width), Float(frame.height)), "uSeed": seed,
                    "uStyle": f(v["style"]), "uStrength": f(v["strength"])]
        case .paintBrush:
            return ["uBrushSize": f(v["size"].rounded())]
        case .pixelWheel:
            return ["uPixelSize": f(v["pixelSize"]), "uSpokeCount": f(v["spokeCount"].rounded())]
        case .pixelWipe:
            return ["uPixelSize": f(v["pixelSize"].rounded()), "uStartPos": pointer]
        case .snapOfDisintegration:
            return ["uDustColor": rgb("color"), "uSeed": seed, "uDustScale": f(v["scale"])]
        case .teamRocket:
            return ["uAnimationSplit": f(v["animationSplit"]),
                    "uHorizontalSparklePosition": f(v["horizontalSparklePosition"]),
                    "uVerticalSparklePosition": f(v["verticalSparklePosition"]),
                    "uWindowRotation": b(v.isOn("windowRotation")), "uSparkleRot": f(v["sparkleRot"]),
                    "uSparkleSize": f(v["sparkleSize"]), "uSeed": seed]
        case .tvEffect:
            return ["uColor": rgb("color")]
        case .venetianBlinds:
            return ["uSlats": f(v["slats"].rounded()), "uDelay": f(v["delay"]),
                    "uPerspective": b(v.isOn("perspective")), "uPullUp": b(v.isOn("pullUp"))]
        case .wisps:
            return ["uSeed": seed, "uScale": f(v["scale"]), "uColor1": rgb("color1"),
                    "uColor2": rgb("color2"), "uColor3": rgb("color3")]
        }
    }

    /// Everything a play needs besides the images: the canvas padding around
    /// the window, the fragment function, its buffer(1) values (slot 0:
    /// opening, duration, size; then the uniforms in shader order) and the
    /// extra texture's name.
    struct RenderSetup {
        let padding: OverlayWindow.Padding
        let fragment: String
        let slots: [SIMD4<Float>]
        let auxTextureName: String?
    }

    func renderSetup(values: EffectValues, frame: CGRect, screen: CGRect, opening: Bool) -> RenderSetup {
        let padding: OverlayWindow.Padding
        let size: SIMD2<Float>
        if self == .morph {
            let m = Self.morphMargin
            padding = OverlayWindow.Padding(top: m / frame.height, bottom: m / frame.height,
                                            left: m / frame.width, right: m / frame.width)
            size = SIMD2(Float(frame.width + 2 * m), Float(frame.height + 2 * m))
        } else {
            let scale = actorScale(frame: frame, screen: screen)
            padding = OverlayWindow.Padding(top: (scale.height - 1) / 2, bottom: (scale.height - 1) / 2,
                                            left: (scale.width - 1) / 2, right: (scale.width - 1) / 2)
            size = SIMD2(Float(frame.width), Float(frame.height))
        }
        let byName = uniforms(values, frame: frame, screen: screen, opening: opening)
        var slots = [SIMD4<Float>(opening ? 1 : 0, Float(values.duration), size.x, size.y)]
        for name in BMWShaderSource.uniforms[shaderID] ?? [] { slots.append(byName[name] ?? .zero) }
        return RenderSetup(padding: padding, fragment: "bmw\(shaderID)Fragment", slots: slots,
                           auxTextureName: auxTextureName)
    }

    /// Plays the effect over `frame`: closing, or opening (Burn-My-Windows'
    /// uForOpening — the shaders run their opening variant themselves).
    func play(image: CGImage, frame: CGRect, values: EffectValues, opening: Bool, backdrop: CGImage?,
              onReady: (() -> Void)?, onComplete: (() -> Void)?) {
        let screen = (NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main)?.frame ?? frame
        let setup = renderSetup(values: values, frame: frame, screen: screen, opening: opening)
        var tuning = ShaderTuning()
        tuning.extraUniforms = setup.slots
        tuning.auxTextureName = setup.auxTextureName
        OverlayWindow.play(image: image, cocoaFrame: frame, fragmentFunctionName: setup.fragment,
                           duration: values.duration, padding: setup.padding, tuning: tuning, backdrop: backdrop,
                           onReady: onReady, onComplete: onComplete)
    }
}

/// Burn-My-Windows' images (resources/img), loaded once from the app bundle.
enum BMWTextures {
    private static var cache: [String: MTLTexture] = [:]

    static func texture(named name: String, device: MTLDevice) -> MTLTexture? {
        if let cached = cache[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "BMW")
                ?? Bundle.main.url(forResource: name, withExtension: "png"),
              let texture = try? MTKTextureLoader(device: device).newTexture(URL: url, options: [
                  .SRGB: false, .generateMipmaps: false
              ]) else {
            NSLog("Compiz Rejuvenated: missing Burn-My-Windows texture \(name).png")
            return nil
        }
        cache[name] = texture
        return texture
    }
}
