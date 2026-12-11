import AppKit

/// Plays the chosen open/close effect with whichever renderer draws it, at
/// that effect's own duration and adjustments.
enum EffectPlayer {
    /// - Parameters:
    ///   - frame: the window's frame, screen coordinates.
    ///   - onReady: the overlay is showing the window exactly in place —
    ///     the moment to hide the real one, if it's ours.
    static func playClose(_ effect: CloseEffect, image: CGImage, frame: CGRect,
                          onReady: (() -> Void)? = nil, onComplete: (() -> Void)? = nil) {
        let values = Settings.shared.values(for: effect)
        switch effect.look {
        case let .shader(name, padding):
            var tuning = effect.shaderTuning(values)
            if effect == .incinerate { prepareIncinerate(values, frame: frame, tuning: &tuning) }
            OverlayWindow.play(image: image, cocoaFrame: frame, fragmentFunctionName: name, duration: values.duration,
                               padding: effect == .matrix ? matrixPadding(values, frame: frame, tuning: &tuning) : padding,
                               tuning: tuning, onReady: onReady, onComplete: onComplete)
        case let .mesh(mesh):
            MeshEffectOverlay.play(mesh, image: image, frame: frame, duration: values.duration,
                                   tuning: MeshEffect.Tuning(close: effect, values),
                                   onReady: onReady, onComplete: onComplete)
        case let .compiz(compiz):
            compiz.play(image: image, frame: frame, values: values, opening: false, backdrop: nil,
                        onReady: onReady, onComplete: onComplete)
        case let .bmw(bmw):
            bmw.play(image: image, frame: frame, values: values, opening: false, backdrop: nil,
                     onReady: onReady, onComplete: onComplete)
        }
    }

    /// - Parameters:
    ///   - backdrop: what's behind the window, for another app's window,
    ///     which can't be hidden while the effect builds it up.
    ///   - onComplete: the effect has finished with the window fully shown
    ///     — the moment to reveal the real one, if it's ours.
    static func playOpen(_ effect: OpenEffect, image: CGImage, frame: CGRect, backdrop: CGImage? = nil,
                         onComplete: (() -> Void)? = nil) {
        let values = Settings.shared.values(for: effect)
        switch effect.look {
        case let .shader(name, padding):
            var tuning = effect.shaderTuning(values)
            if effect == .incinerate { prepareIncinerate(values, frame: frame, tuning: &tuning) }
            OverlayWindow.play(image: image, cocoaFrame: frame, fragmentFunctionName: name, duration: values.duration,
                               padding: effect == .matrix ? matrixPadding(values, frame: frame, tuning: &tuning) : padding,
                               tuning: tuning, backdrop: backdrop, onComplete: onComplete)
        case let .mesh(mesh):
            MeshEffectOverlay.play(mesh, image: image, frame: frame, duration: values.duration,
                                   tuning: MeshEffect.Tuning(open: effect, values), backdrop: backdrop,
                                   onComplete: onComplete)
        case let .compiz(compiz):
            compiz.play(image: image, frame: frame, values: values, opening: true, backdrop: backdrop,
                        onReady: nil, onComplete: onComplete)
        case let .bmw(bmw):
            bmw.play(image: image, frame: frame, values: values, opening: true, backdrop: backdrop,
                     onReady: nil, onComplete: onComplete)
        }
    }

    /// Matrix's rain runs past the window's top and bottom by Overshoot / 2
    /// each (Burn-My-Windows stretches its actor by 1 + overshoot); the
    /// shader also needs the window's height in points.
    private static func matrixPadding(_ values: EffectValues, frame: CGRect, tuning: inout ShaderTuning)
        -> OverlayWindow.Padding {
        tuning.tint.w = Float(frame.height)
        let half = CGFloat(values["overshoot"]) / 2
        return OverlayWindow.Padding(top: half, bottom: half, left: 0, right: 0)
    }

    /// Incinerate.js's begin-animation: a random seed, and the start point
    /// from "Fire starts at" (window UV, y down).
    private static func prepareIncinerate(_ values: EffectValues, frame: CGRect, tuning: inout ShaderTuning) {
        let seed = SIMD2<Float>(Float.random(in: 0..<1), Float.random(in: 0..<1))
        tuning.params1 = SIMD4(seed.x, seed.y, Float(frame.width), Float(frame.height))
        let start: SIMD2<Float>
        switch Int(values["startAt"]) {
        case 0:
            // BMW's "use pointer": re-read every frame, clamped to the window.
            tuning.startPosition = {
                let mouse = NSEvent.mouseLocation
                return SIMD2(Float(min(max((mouse.x - frame.minX) / max(frame.width, 1), 0), 1)),
                             Float(min(max((frame.maxY - mouse.y) / max(frame.height, 1), 0), 1)))
            }
            return
        case 1:
            // Any edge equally likely, anywhere along it.
            let along = Float.random(in: 0...1)
            switch Int.random(in: 0...3) {
            case 0: start = SIMD2(along, 0)
            case 1: start = SIMD2(along, 1)
            case 2: start = SIMD2(0, along)
            default: start = SIMD2(1, along)
            }
        case 2:
            // BMW's own random edge point (from its seed).
            start = seed.x > seed.y ? SIMD2(seed.x, (seed.y + 0.5).rounded(.down))
                                    : SIMD2((seed.x + 0.5).rounded(.down), seed.y)
        case 3: start = SIMD2(0.5, 0.5)
        case 4: start = SIMD2(0.5, 0)
        case 5: start = SIMD2(0.5, 1)
        case 6: start = SIMD2(0, 0.5)
        case 7: start = SIMD2(1, 0.5)
        case 8: start = SIMD2(0, 0)
        case 9: start = SIMD2(1, 0)
        case 10: start = SIMD2(0, 1)
        default: start = SIMD2(1, 1)
        }
        tuning.startPosition = { start }
    }
}
