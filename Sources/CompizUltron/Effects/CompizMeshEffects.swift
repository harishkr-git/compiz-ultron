// Contains code ported from Compiz's animation plugins: GPL-2.0-or-later,
// (C) 2006 Erkin Bahceci and others. See THIRD_PARTY_NOTICES.md.

import CoreGraphics
import Foundation
import simd

// MARK: - Compiz's progress curves (compiz-animation.h, animation.c)

/// `sigmoid(fx)`: 1 / (1 + exp(-10 (fx - 0.5))).
func compizSigmoid(_ x: Float) -> Float { 1 / (1 + exp(-10 * (x - 0.5))) }

/// `sigmoid2(fx, s)`: 1 / (1 + exp(-2s (fx - 0.5))).
func compizSigmoid2(_ x: Float, _ s: Float) -> Float { 1 / (1 + exp(-s * 2 * (x - 0.5))) }

/// `sigmoidAnimProgress`: progress through a normalized sigmoid.
func compizSigmoidProgress(_ p: Float) -> Float {
    (compizSigmoid(p) - compizSigmoid(0)) / (compizSigmoid(1) - compizSigmoid(0))
}

/// `decelerateProgress` = decelerateProgressCustom(p, 0.5, 0.75).
func compizDecelerate(_ progress: Float, minX: Float = 0.5, maxX: Float = 0.75) -> Float {
    let x = 1 - progress
    let s: Float = 8
    return 1 - (compizSigmoid2(minX + x * (maxX - minX), s) - compizSigmoid2(minX, s))
        / (compizSigmoid2(maxX, s) - compizSigmoid2(minX, s))
}

/// Ports of the grid-model open/close effects of Compiz's animation plugins
/// — core `animation`, `animationsim` and `animationjc` — plus Fade. Each
/// moves the points of a grid over the window the way the plugin's model
/// step does, in Compiz's own frame (window-local pixels, y down; z in
/// screen-width units with the camera at 0.866), converted to points here.
///
/// Progress `t` runs 0 → 1 as a window closes; opening plays it backwards,
/// as Compiz does. `options` holds the effect's settings under the keys in
/// EffectParameters.swift (Compiz's option names, camel-cased).
///
/// Where Compiz changes no opacity at all (the window simply vanishes on the
/// last frame), the last 10% fades out instead, so it doesn't pop.
final class CompizMesh: MeshAnimation {
    enum Kind {
        case fade, wave, horizontalFolds, rollUp, magicLamp, vacuum, sheet
        case flyIn, rotateIn, bounce, expand, expandPiecewise
        case blackHole, flicker, ghost, popcorn, raindrop
    }

    private struct LampWave {
        var amp: Float
        var pos: Float
        var halfWidth: Float
    }

    let kind: Kind
    private let options: [String: Float]
    private var waves: [LampWave]?

    init(_ kind: Kind, options: [String: Float]) {
        self.kind = kind
        self.options = options
    }

    private func option(_ key: String, _ fallback: Float) -> Float { options[key] ?? fallback }

    private func grid(_ context: MeshEffect.Context) -> (columns: Int, rows: Int, layers: Int) {
        switch kind {
        case .fade: return (2, 2, 1)
        case .wave: return (8, 100, 1)
        case .horizontalFolds:
            let folds = max(1, Int(option("numFolds", 3)))
            return (8, 2 * folds * 8 + 1, 1)
        case .rollUp: return (8, 64, 1)
        case .magicLamp, .vacuum: return (8, max(4, Int(option("gridRes", 100))), 1)
        case .sheet: return (30, 30, 1)
        case .flyIn, .rotateIn, .bounce, .expand, .expandPiecewise: return (8, 8, 1)
        case .blackHole, .raindrop: return (20, 20, 1)
        case .flicker: return (2, 20, 5)
        case .ghost:
            let n = min(max(2, Int(option("grid", 20))), 20)
            return (n, n, 1)
        case .popcorn: return (2, 2, 6)
        }
    }

    func indices(context: MeshEffect.Context) -> [UInt32] {
        let g = grid(context)
        return MeshProjector.gridIndices(columns: g.columns, rows: g.rows, layers: g.layers)
    }

    func vertices(t: Float, context: MeshEffect.Context, canvas: CGRect) -> [MeshVertex] {
        if kind == .magicLamp, waves == nil { waves = makeWaves(context) }
        let g = grid(context)
        let frame = context.frame
        let size = SIMD2<Float>(Float(frame.width), Float(frame.height))
        let projector = MeshProjector(canvas: canvas, cameraDistance: 0.866 * Float(context.displayFrame.width))
        return projector.gridVertices(columns: g.columns, rows: g.rows, layers: g.layers) { u, v, layer in
            self.point(u: u, v: v, layer: layer, t: t, size: size, context: context)
        }
    }

    // MARK: Helpers

    /// Window-local Compiz point (pixels, y down) → screen point (y up).
    private func screenPoint(_ x: Float, _ y: Float, _ z: Float = 0, frame: CGRect) -> SIMD3<Float> {
        SIMD3(Float(frame.minX) + x, Float(frame.maxY) - y, z)
    }

    /// Compiz z (screen-width units, camera at 0.866) → points toward the
    /// viewer (camera at 0.866 × the display's width).
    private func zPoints(_ z: Float, _ context: MeshEffect.Context) -> Float {
        z * Float(context.displayFrame.width)
    }

    private func endFade(_ t: Float) -> Float { 1 - smoothstep(0.9, 1, t) }

    /// Scale about the window's centre.
    private func scaled(_ u: Float, _ v: Float, sx: Float, sy: Float, size: SIMD2<Float>, frame: CGRect) -> SIMD3<Float> {
        let x = size.x / 2 + (u - 0.5) * size.x * sx
        let y = size.y / 2 + (v - 0.5) * size.y * sy
        return screenPoint(x, y, frame: frame)
    }

    // MARK: Model steps

    private func point(u: Float, v: Float, layer: Int, t: Float, size: SIMD2<Float>,
                       context: MeshEffect.Context) -> MeshPoint {
        let frame = context.frame
        let w = size.x, h = size.y
        let x0 = u * w, y0 = v * h
        let screenHeight = Float(context.displayFrame.height)

        switch kind {
        case .fade:
            // fade.c: opacity = stored * (1 - progress).
            return MeshPoint(position: screenPoint(x0, y0, frame: frame), alpha: 1 - t)

        case .wave:
            // wave.c: a raised cosine bump travels over the window.
            let p = 1 - t
            let halfWidth = h * option("width", 0.7) / 2
            let amp = 0.02 * pow(h / screenHeight, 0.4) * option("ampMult", 1)
            let position = -halfWidth + p * (h + 2 * halfWidth)
            let d = y0 - position
            let z = abs(d) < halfWidth ? amp * (cos(d * .pi / halfWidth) + 1) / 2 : 0
            // As a focus effect the window stays fully visible throughout.
            let alpha = option("focus", 0) >= 0.5 ? 1 : endFade(t)
            return MeshPoint(position: screenPoint(x0, y0, zPoints(z, context), frame: frame), alpha: alpha)

        case .horizontalFolds:
            // horizontalfold.c: rows alternate between the fold peaks (z 0)
            // and valleys while all of them close in on the middle.
            let folds = max(1, Int(option("numFolds", 3)))
            let halfFolds = 2 * folds
            let amp = 0.3 * pow((h / Float(halfFolds)) / screenHeight, 0.3) * option("ampMult", 1)
            let sinProgress = sin(t * .pi / 2)
            func crease(_ row: Int) -> SIMD2<Float> { // (y, z) of crease row
                let origY = h * Float(row) / Float(halfFolds)
                let relDist: Float = row % 2 == 0 ? 0.5 : 0
                let z = -(sinProgress * amp * 2 * (0.5 - relDist))
                return SIMD2((1 - t) * origY + t * (h / 2), z)
            }
            let k = min(Int(v * Float(halfFolds)), halfFolds - 1)
            let f = v * Float(halfFolds) - Float(k)
            let a = crease(k), b = crease(k + 1)
            let yz = a + (b - a) * f
            return MeshPoint(position: screenPoint(x0, yz.x, zPoints(yz.y, context), frame: frame), alpha: endFade(t))

        case .rollUp:
            // rollup.c (its shade path): the window rolls up into its title
            // bar; with Fixed Interior the content slides up under it
            // instead of squashing.
            let top: Float = min(28, h)
            let e = compizSigmoidProgress(t)
            var y = y0
            if y0 > top {
                y = option("fixedInterior", 0) >= 0.5 ? max(top, y0 - e * (h - top)) : top + (y0 - top) * (1 - e)
            }
            return MeshPoint(position: screenPoint(x0, y, frame: frame), alpha: endFade(t))

        case .magicLamp, .vacuum:
            return lamp(u: u, v: v, t: t, size: size, context: context)

        case .sheet:
            return sheet(u: u, v: v, t: t, size: size, context: context)

        case .flyIn:
            // flyin.c: translate by the (decelerated) progress times an
            // offset; Up/Left/Down/Right, or a user-defined vector.
            let p = compizDecelerate(t)
            let d = option("distance", 20)
            var offset = SIMD2<Float>(0, d)
            switch Int(option("direction", 0)) {
            case 1: offset = SIMD2(d, 0)
            case 2: offset = SIMD2(0, -d)
            case 3: offset = SIMD2(-d, 0)
            case 4: offset = SIMD2(option("directionX", 0), option("directionY", 0))
            default: break
            }
            let alpha = option("fade", 1) >= 0.5 ? 1 - p : endFade(t)
            return MeshPoint(position: screenPoint(x0 - p * offset.x, y0 - p * offset.y, frame: frame), alpha: alpha)

        case .rotateIn:
            // rotatein.c: swing about a hinge edge by the decelerated
            // progress times the angle, the far edge going into the screen.
            let p = compizDecelerate(t)
            let angle = p * option("angle", 90) * .pi / 180
            let local = SIMD3<Float>((u - 0.5) * w, (0.5 - v) * h, 0)
            let rotated: SIMD3<Float>
            switch Int(option("direction", 2)) {
            case 0: // Up: hinge on the bottom edge
                rotated = rotate(local, axis: SIMD3(1, 0, 0), angle: -angle, pivot: SIMD3(0, -h / 2, 0))
            case 1: // Left: hinge on the left edge
                rotated = rotate(local, axis: SIMD3(0, 1, 0), angle: angle, pivot: SIMD3(-w / 2, 0, 0))
            case 3: // Right: hinge on the right edge
                rotated = rotate(local, axis: SIMD3(0, 1, 0), angle: -angle, pivot: SIMD3(w / 2, 0, 0))
            default: // Down: hinge on the top edge
                rotated = rotate(local, axis: SIMD3(1, 0, 0), angle: angle, pivot: SIMD3(0, h / 2, 0))
            }
            let center = SIMD3<Float>(Float(frame.midX), Float(frame.midY), 0)
            return MeshPoint(position: center + rotated, alpha: endFade(t))

        case .bounce:
            let scale = bounceScale(openProgress: 1 - t)
            let alpha = option("fade", 1) >= 0.5 ? 1 - t : endFade(t)
            return MeshPoint(position: scaled(u, v, sx: scale, sy: scale, size: size, frame: frame), alpha: alpha)

        case .expand:
            // expand.c: height grows linearly while the width goes from 30%
            // to full over the first half.
            let q = 1 - compizDecelerate(t)
            let expandProgress = q < 0.5 ? q / 0.5 : 1
            return MeshPoint(position: scaled(u, v, sx: 0.3 + 0.7 * expandProgress, sy: q, size: size, frame: frame),
                             alpha: 1)

        case .expandPiecewise:
            let s = expandPiecewiseScale(1 - t, size: size)
            return MeshPoint(position: scaled(u, v, sx: s.x, sy: s.y, size: size, frame: frame), alpha: endFade(t))

        case .blackHole:
            // blackhole.cpp: points are pulled into the centre, the outer
            // ones (by grid distance) starting later.
            let delay = option("delay", 0.75)
            let gridDistance = 2 * max(abs(u - 0.5), abs(v - 0.5))
            let cutoff = gridDistance * delay
            let tau = (1 - delay) / 8
            let r = t <= cutoff ? 1 : exp(-(t - cutoff) / max(tau, 1e-4))
            let x = w / 2 + (x0 - w / 2) * r
            let y = h / 2 + (y0 - h / 2) * r
            return MeshPoint(position: screenPoint(x, y, frame: frame), alpha: endFade(t))

        case .flicker:
            return flicker(u: u, v: v, x0: x0, y0: y0, drawOrder: layer, t: t, frame: frame)

        case .ghost:
            // ghost.cpp: two crossing sine waves each way, fading out and
            // losing colour (Saturation is what's left at the end).
            let amp = 3 * option("amplitude", 1) * t
            let speed = option("waveSpeed", 1)
            let w1 = 0.25 * t * speed, w2 = -0.25 * t * speed
            let dx = amp * (sin((v - w1) / 0.4 * 2 * .pi) + sin((v - w2) / 0.3 * 2 * .pi))
            let dy = amp * (sin((u - w1) / 0.45 * 2 * .pi) + sin((u - w2) / 0.35 * 2 * .pi))
            let saturation = 1 + (option("saturation", 0) - 1) * t
            return MeshPoint(position: screenPoint(x0 + dx, y0 + dy, frame: frame), alpha: 1 - t,
                             saturation: saturation)

        case .popcorn:
            // popcorn.cpp: five copies pop off in a star and fly at the
            // viewer, one after another, over the fading window.
            guard layer > 0 else {
                return MeshPoint(position: screenPoint(x0, y0, frame: frame), alpha: 1 - t)
            }
            let tStart = Float(5 - layer) / 6
            let p = clamp((t - tStart) * 3, 0, 1)
            let theta = (54 + 144 * Float(layer - 1)) * .pi / 180
            let dx = 40 * cos(theta) * p
            let dy = -40 * sin(theta) * p
            let dz = 0.16 * p * option("kernelHeight", 1)
            return MeshPoint(position: screenPoint(x0 + dx, y0 + dy, zPoints(dz, context), frame: frame),
                             alpha: (1 - t) * (1 - p))

        case .raindrop:
            // raindrop.cpp: ripples spread out from the centre.
            let wavelength = max(option("wavelength", 0.4), 0.01)
            let count = max(1, option("numWaves", 1))
            let amp = pow(h / screenHeight, 0.4) * 0.08 * option("amplitude", 1)
            let position = -wavelength * count + (1 + wavelength * count) * t
            let gridDistance = sqrt((u - 0.5) * (u - 0.5) + (v - 0.5) * (v - 0.5)) * sqrt(2)
            let d = position - gridDistance
            var z: Float = 0
            if d > 0, d < wavelength * count {
                let s = sin(.pi * d / wavelength)
                z = amp * sin(.pi * d / wavelength / count) * s * s
            }
            return MeshPoint(position: screenPoint(x0, y0, zPoints(z, context), frame: frame), alpha: endFade(t))
        }
    }

    /// flicker.cpp: four faint copies, each pushed one way (left, right,
    /// up, down) by a sine bump that runs down the window, over the window
    /// itself. Drawn window first, then layers 4, 3, 2, 1, whose opacities
    /// (0.2, 0.25, 1/3, 0.5) give every copy the same weight.
    private func flicker(u: Float, v: Float, x0: Float, y0: Float, drawOrder: Int, t: Float,
                         frame: CGRect) -> MeshPoint {
        let fade = 1 - t
        guard drawOrder > 0 else { return MeshPoint(position: screenPoint(x0, y0, frame: frame), alpha: fade) }
        let layer = 5 - drawOrder // 4, 3, 2, 1
        let o: Float = 0.2
        let opacity = o / (1 - Float(4 - layer) * o)
        let position = -0.4 + 1.4 * (1 - t)
        let d = v - position
        let displacement = d > 0 && d <= 0.4 ? option("amplitude", 3) * sin(d / 0.4 * .pi) : 0
        var x = x0, y = y0
        switch layer {
        case 1: x -= displacement
        case 2: x += displacement
        case 3: y -= displacement
        default: y += displacement
        }
        return MeshPoint(position: screenPoint(x, y, frame: frame), alpha: opacity * fade)
    }

    /// bounce.c's options as a clean spring: up from Minimum Size, past
    /// Maximum Size, then Number of Bounces, each half the last, settling
    /// at full size.
    private func bounceScale(openProgress q: Float) -> Float {
        let minSize = option("minSize", 0.6)
        let maxSize = option("maxSize", 1.2)
        let bounces = max(0, Int(option("number", 3)))
        var keys: [Float] = [minSize]
        if bounces > 0 {
            keys.append(maxSize)
            var swing = (maxSize - 1) * -0.5
            for _ in 1..<max(bounces, 1) {
                keys.append(1 + swing)
                swing *= -0.5
            }
        }
        keys.append(1)
        let segments = Float(keys.count - 1)
        let position = clamp(q, 0, 1) * segments
        let i = min(Int(position), keys.count - 2)
        let f = smoothstep(0, 1, position - Float(i))
        return keys[i] + (keys[i + 1] - keys[i]) * f
    }

    /// expand-piecewise.c: one axis grows from its initial size first, the
    /// other after it, overlapping by Delay.
    private func expandPiecewiseScale(_ fp: Float, size: SIMD2<Float>) -> SIMD2<Float> {
        let w = size.x, h = size.y
        let ix = min(option("initialHoriz", 20) / w, 1)
        let iy = min(option("initialVert", 20) / h, 1)
        let delay = option("delay", 0.25)
        let delta: Float = 0.0001
        let horizontalFirst = option("horizFirst", 1) >= 0.5
        let first = horizontalFirst ? w / (w + h) : h / (w + h)
        let second = 1 - first
        let switchP = min(first + second * delay, 1 - delta)
        let switchN = max(first - first * delay, delta)
        let grownFirst: Float = fp < switchN ? 1 - (switchN - fp) / switchN : 1
        let grownSecond: Float = fp > switchP ? (fp - switchP) / (1 - switchP) : 0
        if horizontalFirst {
            return SIMD2(ix + (1 - ix) * grownFirst, iy + (1 - iy) * grownSecond)
        }
        return SIMD2(ix + (1 - ix) * grownSecond, iy + (1 - iy) * grownFirst)
    }

    // MARK: Magic Lamp, Vacuum, Sheet (magiclamp.c, sheet.c)

    private struct LampGeometry {
        var iconX: Float, iconY: Float, iconWidth: Float, iconHeight: Float
        var winX: Float, winY: Float, winW: Float, winH: Float
    }

    /// The window and the "icon" it pours into, in Compiz's screen frame
    /// (y down from the top of the display). For an open/close the icon is
    /// the pointer, `Open Start Width` wide.
    private func lampGeometry(_ context: MeshEffect.Context) -> LampGeometry {
        let top = Float(context.displayFrame.maxY)
        let frame = context.frame
        let iconWidth = max(4, option("openStartWidth", 30))
        let iconHeight: Float = 4
        return LampGeometry(iconX: Float(context.pointer.x) - iconWidth / 2,
                            iconY: top - Float(context.pointer.y) - iconHeight / 2,
                            iconWidth: iconWidth, iconHeight: iconHeight,
                            winX: Float(frame.minX), winY: top - Float(frame.maxY),
                            winW: Float(frame.width), winH: Float(frame.height))
    }

    private func makeWaves(_ context: MeshEffect.Context) -> [LampWave] {
        let maxWaves = option("maxWaves", 0)
        guard maxWaves > 0 else { return [] }
        let g = lampGeometry(context)
        let toTop = g.winY + g.winH / 2 > g.iconY + g.iconHeight / 2
        let distance = toTop ? g.winY + g.winH - g.iconY : g.iconY - g.winY
        let count = max(1, Int(1 + maxWaves * abs(distance) / Float(context.displayFrame.height)))
        let ampMin = option("ampMin", 200)
        let ampMax = max(option("ampMax", 300), ampMin)
        var sign: Float = Bool.random() ? 1 : -1
        var result: [LampWave] = []
        for i in 0..<count {
            let amp = sign * (ampMax - ampMin) * Float.random(in: 0...1) + sign * ampMin
            let halfWidth = Float.random(in: 0...1) * (0.38 - 0.22) + 0.22
            let available = 1 - 2 * halfWidth
            let inSegment = i > 0 ? Float.random(in: 0...1) * available / Float(count) : 0
            let pos = inSegment + Float(i) * available / Float(count) + halfWidth
            result.append(LampWave(amp: amp, pos: pos, halfWidth: halfWidth))
            sign = -sign
        }
        return result
    }

    private func lamp(u: Float, v: Float, t: Float, size: SIMD2<Float>, context: MeshEffect.Context) -> MeshPoint {
        let g = lampGeometry(context)
        let toTop = g.winY + g.winH / 2 > g.iconY + g.iconHeight / 2
        let iconFarEndY = toTop ? g.iconY : g.iconY + g.iconHeight
        let iconCloseEndY = toTop ? g.iconY + g.iconHeight : g.iconY
        let winFarEndY = toTop ? g.winY + g.winH : g.winY
        let winVisibleCloseEndY = toTop ? max(g.winY, iconCloseEndY) : min(g.winY + g.winH, iconCloseEndY)
        let span = (iconCloseEndY - winFarEndY) + (iconCloseEndY - winVisibleCloseEndY)
        let stretchPhaseEnd = max(0.32, 0.22 + 0.78 * (span != 0 ? (iconCloseEndY - winVisibleCloseEndY) / span : 0))

        let origX = g.winX + g.winW * u
        let origY = g.winY + g.winH * v
        let iconY = g.iconY + g.iconHeight * v
        let stretched = toTop ? v * origY + (1 - v) * iconY : (1 - v) * origY + v * iconY

        var y: Float
        if t < stretchPhaseEnd {
            let s = t / stretchPhaseEnd
            y = (1 - s) * origY + s * stretched
        } else {
            let p = (t - stretchPhaseEnd) / (1 - stretchPhaseEnd)
            y = (1 - p) * stretched + p * (stretched + (iconCloseEndY - winFarEndY))
        }

        let range = iconCloseEndY - winFarEndY
        let fx = range != 0 ? (iconCloseEndY - y) / range : 1
        let fy = (compizSigmoid(fx) - compizSigmoid(0)) / (compizSigmoid(1) - compizSigmoid(0))
        let iconX = g.iconX + g.iconWidth * u
        var targetX = fy * (origX - iconX) + iconX
        for wave in waves ?? [] {
            let c = (fx - wave.pos) / wave.halfWidth
            if abs(c) <= 1 { targetX += wave.amp * (cos(c * .pi) + 1) / 2 }
        }

        var x = targetX
        if t < 0.22 {
            let preShape = 1 - compizDecelerate(1 - t / 0.22)
            x = (1 - preShape) * origX + preShape * targetX
        }
        y = toTop ? max(y, iconFarEndY) : min(y, iconFarEndY)

        let top = Float(context.displayFrame.maxY)
        return MeshPoint(position: SIMD3(x, top - y, 0), alpha: endFade(t))
    }

    /// sheet.c: like the lamp, toward a target at the top of the screen,
    /// with a straight (not sigmoid) taper. With no parent window on macOS
    /// the target is the top centre of the screen, `Starting Percent` of
    /// the window's width wide.
    private func sheet(u: Float, v: Float, t: Float, size: SIMD2<Float>, context: MeshEffect.Context) -> MeshPoint {
        let top = Float(context.displayFrame.maxY)
        let frame = context.frame
        let winX = Float(frame.minX), winY = top - Float(frame.maxY)
        let winW = size.x, winH = size.y
        let iconWidth = winW * option("startPercent", 80) / 100
        let iconX = Float(context.screen.midX) - iconWidth / 2
        let iconY = top - Float(context.screen.maxY)

        let iconFarEndY = iconY
        let iconCloseEndY = iconY
        let winFarEndY = winY + winH
        let winVisibleCloseEndY = max(winY, iconCloseEndY)
        let span = (iconCloseEndY - winFarEndY) + (iconCloseEndY - winVisibleCloseEndY)
        let stretchPhaseEnd = max(0.32, 0.22 + 0.78 * (span != 0 ? (iconCloseEndY - winVisibleCloseEndY) / span : 0))

        let origX = winX + winW * u
        let origY = winY + winH * v
        let stretched = v * origY + (1 - v) * iconY
        var y: Float
        if t < stretchPhaseEnd {
            let s = t / stretchPhaseEnd
            y = (1 - s) * origY + s * stretched
        } else {
            let p = (t - stretchPhaseEnd) / (1 - stretchPhaseEnd)
            y = (1 - p) * stretched + p * (stretched + (iconCloseEndY - winFarEndY))
        }
        let range = iconCloseEndY - winFarEndY
        let yProgress = range != 0 ? (iconCloseEndY - y) / range : 1
        // Tapers from the window's width (far end) to the target's (near
        // end) along the way, as the lamp does but without its sigmoid.
        let iconPointX = iconX + iconWidth * u
        let targetX = yProgress * (origX - iconPointX) + iconPointX
        var x = targetX
        if t < 0.22 {
            let preShape = 1 - compizDecelerate(1 - t / 0.22)
            x = (1 - preShape) * origX + preShape * targetX
        }
        y = max(y, iconFarEndY)
        return MeshPoint(position: SIMD3(x, top - y, 0), alpha: endFade(t))
    }
}
