// Contains code ported from Compiz's animation plugins: GPL-2.0-or-later,
// (C) 2006 Erkin Bahceci and others. See THIRD_PARTY_NOTICES.md.

import CoreGraphics
import Foundation
import simd

/// A port of Compiz's polygon engine (compiz-plugins-extra
/// animationaddon/polygon.c) and the effects built on it — Explode, Leaf
/// Spread, Domino, Razr, Skewer, Fold, Glide 3 (animationaddon) and Helix,
/// Blinds, Shatter (animationplus).
///
/// The window is cut into pieces (rectangles, hexagons or glass shards,
/// optionally extruded to a thickness). Each piece has a final offset, a
/// rotation axis, pivot and angle, and its own move/fade timing; the engine
/// interpolates them with progress and draws every piece rigidly.
///
/// Compiz's frame is kept: window-local pixels with y down, rotations in
/// degrees about axes in that frame; the result is flipped into AppKit's
/// y-up screen points at the end. Compiz keeps z in screen-width units
/// with the camera 0.866 widths away; here z is in points with the camera
/// 0.866 display widths away, the same thing.
final class PolygonAnimation: MeshAnimation {
    enum Kind {
        case explode, leafSpread, domino, razr, skewer, fold, glide3, helix, blinds, shatter
    }

    private enum Step { case linear, decelerating, skewer, fold }

    fileprivate struct Polygon {
        var outline: [SIMD2<Float>]          // relative to the centre
        var center: SIMD2<Float>             // window-local start centre
        var relCenter: SIMD2<Float>          // centre / window size
        var halfThickness: Float = 0
        var rotAxis = SIMD3<Float>(0, 0, 0)
        var rotAxisOffset = SIMD3<Float>(0, 0, 0)
        var finalRelPos = SIMD3<Float>(0, 0, 0)
        var finalRotAngle: Float = 0         // degrees
        var moveStart: Float = 0
        var moveDuration: Float = 0
        var fadeStart: Float = 0
        var fadeDuration: Float = 0
        var foldRow: Int = -1                // Fold: row index for row pieces
    }

    let kind: Kind
    private let options: [String: Float]
    private var polygons: [Polygon] = []
    private var built = false
    private var step = Step.linear
    private var allFadeDuration: Float = -1
    private var backAndSidesFadeDuration: Float = 0
    // Fold's timing and cell size.
    private var foldDirection: Float = 1
    private var foldGrid = SIMD2<Int>(1, 1)

    init(_ kind: Kind, options: [String: Float]) {
        self.kind = kind
        self.options = options
    }

    private func option(_ key: String, _ fallback: Float) -> Float { options[key] ?? fallback }

    private func random() -> Float { Float.random(in: 0...1) }

    // MARK: - MeshAnimation

    func indices(context: MeshEffect.Context) -> [UInt32] {
        build(context)
        var result: [UInt32] = []
        var base: UInt32 = 0
        for polygon in polygons {
            let n = UInt32(polygon.outline.count)
            // Front and back faces: fans.
            for i in 1..<(n - 1) {
                result += [base, base + i, base + i + 1]
                result += [base + n, base + n + i + 1, base + n + i]
            }
            // Sides: one quad per edge.
            if polygon.halfThickness > 0 {
                let sides = base + 2 * n
                for i in 0..<n {
                    let q = sides + 4 * i
                    result += [q, q + 1, q + 2, q, q + 2, q + 3]
                }
            }
            base += polygon.halfThickness > 0 ? 6 * n : 2 * n
        }
        return result
    }

    func vertices(t: Float, context: MeshEffect.Context, canvas: CGRect) -> [MeshVertex] {
        build(context)
        let display = context.displayFrame
        let projector = MeshProjector(canvas: canvas, cameraDistance: 0.866 * Float(display.width))
        let frame = context.frame
        let size = SIMD2<Float>(Float(frame.width), Float(frame.height))
        let screenWidth = Float(display.width)

        var result: [MeshVertex] = []
        result.reserveCapacity(polygons.count * 24)
        for polygon in polygons {
            var (center, angle) = place(polygon, t: t, screenWidth: screenWidth)
            var opacity: Float = 1
            if allFadeDuration > -1 {
                let passed = t - (1 - allFadeDuration)
                if passed > 1e-5 {
                    var ratio = passed / allFadeDuration
                    if step == .decelerating { ratio = compizDecelerate(ratio) }
                    opacity = clamp(1 - ratio, 0, 1)
                }
            } else if polygon.fadeDuration > 0 {
                let passed = t - polygon.fadeStart
                if passed > 1e-5 { opacity = clamp(1 - passed / polygon.fadeDuration, 0, 1) }
            }
            var backOpacity = opacity
            if backAndSidesFadeDuration > 0, t <= backAndSidesFadeDuration {
                backOpacity *= t / backAndSidesFadeDuration
            }
            // A piece that's faded away must not write depth either.
            let hidden = opacity < 1e-4
            if hidden { angle = 0 }

            let axisLength = simd_length(polygon.rotAxis)
            let axis = axisLength > 0 ? polygon.rotAxis / axisLength : SIMD3<Float>(0, 0, 1)
            let radians = angle * .pi / 180

            func transform(_ local: SIMD3<Float>) -> SIMD3<Float> {
                var p = local - polygon.rotAxisOffset
                if axisLength > 0 { p = rotate(p, axis: axis, angle: radians) }
                p += polygon.rotAxisOffset
                let c = SIMD3<Float>(center.x, center.y, center.z) + p
                // Compiz frame (y down) → screen points (y up).
                return SIMD3(Float(frame.minX) + c.x, Float(frame.maxY) - c.y, c.z)
            }
            func normal(_ n: SIMD3<Float>) -> SIMD3<Float> {
                let r = axisLength > 0 ? rotate(n, axis: axis, angle: radians) : n
                return SIMD3(r.x, -r.y, r.z)
            }
            func uv(_ o: SIMD2<Float>) -> SIMD2<Float> {
                SIMD2((polygon.center.x + o.x) / size.x, (polygon.center.y + o.y) / size.y)
            }

            let h = polygon.halfThickness
            let front = MeshProjector.shade(normal: normal(SIMD3(0, 0, 1)))
            let back = MeshProjector.shade(normal: normal(SIMD3(0, 0, -1)))
            let collapse = hidden ? transform(.zero) : nil
            for o in polygon.outline {
                result.append(projector.vertex(collapse ?? transform(SIMD3(o.x, o.y, h)), uv: uv(o),
                                               shade: front, alpha: opacity))
            }
            for o in polygon.outline {
                result.append(projector.vertex(collapse ?? transform(SIMD3(o.x, o.y, -h)), uv: uv(o),
                                               shade: back, alpha: backOpacity))
            }
            if h > 0 {
                let n = polygon.outline.count
                for i in 0..<n {
                    let a = polygon.outline[i], b = polygon.outline[(i + 1) % n]
                    let edge = b - a
                    let outward = SIMD3<Float>(edge.y, -edge.x, 0)
                    let shade = MeshProjector.shade(normal: normal(outward)) * 0.8
                    for (o, z) in [(a, h), (b, h), (b, -h), (a, -h)] {
                        result.append(projector.vertex(collapse ?? transform(SIMD3(o.x, o.y, z)), uv: uv(o),
                                                       shade: shade, alpha: backOpacity))
                    }
                }
            }
        }
        return result
    }

    /// The piece's centre (Compiz frame, z in points) and rotation angle at
    /// progress `t`: polygonsLinearAnimStepPolygon, its decelerating twin,
    /// fxSkewerAnimStepPolygon and fxFoldAnimStepPolygon.
    private func place(_ p: Polygon, t: Float, screenWidth: Float) -> (SIMD3<Float>, Float) {
        var progress = t - p.moveStart
        if p.moveDuration > 0 { progress /= p.moveDuration }
        progress = clamp(progress, 0, 1)
        let start = SIMD3<Float>(p.center.x, p.center.y, -p.halfThickness)

        switch step {
        case .linear, .decelerating:
            if step == .decelerating { progress = compizDecelerate(progress) }
            return (start + p.finalRelPos * progress, progress * p.finalRotAngle)
        case .skewer:
            let q = progress * progress
            return (start + p.finalRelPos * q, q * p.finalRotAngle)
        case .fold:
            return foldPlace(p, progress: progress, start: start)
        }
    }

    private func foldPlace(_ p: Polygon, progress: Float, start: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        let dir = foldDirection
        var angle = dir * progress * p.finalRotAngle
        let theta = angle * .pi / 180
        let cellX = foldCell.x, cellY = foldCell.y
        var c = start
        if p.foldRow >= 0 {
            if p.foldRow == foldGrid.y - 2 || abs(angle) < 90 {
                c.y = start.y + cellY / 2 - cos(theta) * cellY / 2
                c.z = start.z + sin(-theta) * cellY / 2
            } else {
                let alpha = (angle - dir * 90) * .pi / 180
                let alpha2 = 2 * alpha
                angle = (angle - dir * 90) * 2 + dir * 90
                c.y = start.y + cellY / 2 + cellY - cos(alpha) * cellY + dir * sin(alpha2) * cellY / 2
                c.z = start.z + (-sin(alpha) * cellY - dir * cos(alpha2) * cellY / 2)
            }
        } else if p.rotAxis.y < 0 {        // left half of the bottom row
            c.x = start.x + cellX / 2 - cos(theta) * cellX / 2
            c.z = start.z - sin(theta) * cellX / 2
        } else if p.finalRotAngle > 90 {   // right half
            c.x = start.x - cellX / 2 + cos(-theta) * cellX / 2
            c.z = start.z + sin(-theta) * cellX / 2
        }                                  // middle piece: rotation only
        return (c, angle)
    }

    private var foldCell = SIMD2<Float>(0, 0)

    // MARK: - Tessellation (polygon.c)

    private func rectangles(_ size: SIMD2<Float>, gridX: Int, gridY: Int, thickness: Float) -> [Polygon] {
        var gx = max(1, gridX), gy = max(1, gridY)
        if size.x / Float(gx) < 10 { gx = max(1, Int(size.x / 10)) }
        if size.y / Float(gy) < 10 { gy = max(1, Int(size.y / 10)) }
        let cell = SIMD2<Float>(size.x / Float(gx), size.y / Float(gy))
        let half = cell / 2
        var result: [Polygon] = []
        for y in 0..<gy {
            for x in 0..<gx {
                let center = SIMD2<Float>((Float(x) + 0.5) * cell.x, (Float(y) + 0.5) * cell.y)
                result.append(Polygon(outline: [SIMD2(-half.x, -half.y), SIMD2(half.x, -half.y),
                                                SIMD2(half.x, half.y), SIMD2(-half.x, half.y)],
                                      center: center, relCenter: center / size, halfThickness: thickness / 2))
            }
        }
        return result
    }

    /// Hexagons in offset rows, clipped to the window (polygon.c's
    /// tessellateIntoHexagons gives the same half-hexes at the edges).
    private func hexagons(_ size: SIMD2<Float>, gridX: Int, gridY: Int, thickness: Float) -> [Polygon] {
        var gx = max(1, gridX), gy = max(1, gridY)
        if size.x / Float(gx) < 20 { gx = max(1, Int(size.x / 20)) }
        if size.y / Float(gy) < 20 { gy = max(1, Int(size.y / 20)) }
        let cellW = size.x / Float(gx), cellH = size.y / Float(gy)
        let hex: [SIMD2<Float>] = [SIMD2(0, -2 * cellH / 3), SIMD2(cellW / 2, -cellH / 3), SIMD2(cellW / 2, cellH / 3),
                                   SIMD2(0, 2 * cellH / 3), SIMD2(-cellW / 2, cellH / 3), SIMD2(-cellW / 2, -cellH / 3)]
        var result: [Polygon] = []
        for row in 0...gy {
            let odd = row % 2 == 1
            let count = odd ? gx + 1 : gx
            for column in 0..<count {
                let cx = (Float(column) + (odd ? 0 : 0.5)) * cellW
                let cy = Float(row) * cellH
                let clipped = clip(hex.map { $0 + SIMD2(cx, cy) }, to: size)
                guard clipped.count >= 3 else { continue }
                let centroid = clipped.reduce(SIMD2<Float>(0, 0), +) / Float(clipped.count)
                result.append(Polygon(outline: clipped.map { $0 - centroid }, center: centroid,
                                      relCenter: centroid / size, halfThickness: thickness / 2))
            }
        }
        return result
    }

    /// Glass shards: 4 × spokes spokes from the centre to the edges (through
    /// the corners, the rest evenly spaced and jittered), cut into tiers.
    private func glass(_ size: SIMD2<Float>, spokes: Int, tiers: Int, thickness: Float) -> [Polygon] {
        guard size.x >= 100, size.y >= 100 else {
            return rectangles(size, gridX: 13, gridY: 10, thickness: thickness)
        }
        let perSide = max(1, spokes), tierCount = max(1, tiers)
        let corners: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(size.x, 0), SIMD2(size.x, size.y), SIMD2(0, size.y)]
        var ends: [SIMD2<Float>] = []
        for side in 0..<4 {
            let a = corners[side], b = corners[(side + 1) % 4]
            for k in 0..<perSide {
                var f = Float(k) / Float(perSide)
                if k > 0 { f += (random() - 0.5) * 2 * (1 / Float(perSide)) / 3 }
                ends.append(a + (b - a) * f)
            }
        }
        let center = size / 2
        // points[r][s]: tier boundary r (1...tiers) on spoke s.
        var points: [[SIMD2<Float>]] = []
        for r in 1...tierCount {
            var ring: [SIMD2<Float>] = []
            for end in ends {
                var f = Float(r) / Float(tierCount)
                if r < tierCount { f += (random() - 0.5) * 2 * (1 / Float(tierCount)) / 3 }
                ring.append(center + (end - center) * f)
            }
            points.append(ring)
        }
        var result: [Polygon] = []
        let n = ends.count
        for s in 0..<n {
            let s2 = (s + 1) % n
            var shards: [[SIMD2<Float>]] = [[center, points[0][s], points[0][s2]]]
            for r in 1..<tierCount {
                shards.append([points[r - 1][s], points[r][s], points[r][s2], points[r - 1][s2]])
            }
            for shard in shards {
                let centroid = shard.reduce(SIMD2<Float>(0, 0), +) / Float(shard.count)
                result.append(Polygon(outline: shard.map { $0 - centroid }, center: centroid,
                                      relCenter: centroid / size, halfThickness: thickness / 2))
            }
        }
        return result
    }

    /// Sutherland–Hodgman clip of a convex polygon to (0, 0)–size.
    private func clip(_ polygon: [SIMD2<Float>], to size: SIMD2<Float>) -> [SIMD2<Float>] {
        var output = polygon
        let edges: [(SIMD2<Float>) -> Float] = [{ $0.x }, { size.x - $0.x }, { $0.y }, { size.y - $0.y }]
        for inside in edges {
            let input = output
            output = []
            guard !input.isEmpty else { break }
            for i in 0..<input.count {
                let a = input[i], b = input[(i + 1) % input.count]
                let da = inside(a), db = inside(b)
                if da >= 0 { output.append(a) }
                if (da >= 0) != (db >= 0) { output.append(a + (b - a) * (da / (da - db))) }
            }
        }
        return output
    }

    // MARK: - Effects (per-polygon setup)

    /// Compiz's getActualAnimDirection with openDir: Random picks one of
    /// the four; Automatic points away from the "icon" — for an open/close,
    /// the pointer.
    private func direction(_ option: Int, context: MeshEffect.Context) -> Int {
        switch option {
        case 4: return Int.random(in: 0...3)
        case 5:
            let frame = context.frame
            let relX = Float((frame.midX - context.pointer.x) / frame.width)
            let relY = Float((context.pointer.y - frame.midY) / frame.height) // y down
            if abs(relY) > abs(relX) { return relY > 0 ? 0 : 1 }               // Down : Up
            return relX > 0 ? 3 : 2                                            // Right : Left
        default: return option
        }
    }

    private func build(_ context: MeshEffect.Context) {
        guard !built else { return }
        built = true
        let size = SIMD2<Float>(Float(context.frame.width), Float(context.frame.height))
        let display = context.displayFrame
        let screenWidth = Float(display.width)
        let camera: Float = 0.866 * screenWidth // DEFAULT_Z_CAMERA × screen width

        switch kind {
        case .explode:
            // explode3d.c
            let thickness = option("thickness", 15)
            switch Int(option("tessellation", 0)) {
            case 1: polygons = hexagons(size, gridX: Int(option("gridX", 13)), gridY: Int(option("gridY", 10)),
                                        thickness: thickness)
            case 2: polygons = glass(size, spokes: Int(option("spokes", 2)), tiers: Int(option("tiers", 3)),
                                     thickness: thickness)
            default: polygons = rectangles(size, gridX: Int(option("gridX", 13)), gridY: Int(option("gridY", 10)),
                                           thickness: thickness)
            }
            for i in polygons.indices {
                var p = polygons[i]
                p.rotAxis = SIMD3(random(), random(), random())
                let speed = 0.8 * camera / 10 * (0.2 + random())
                let xx = 2 * (p.relCenter.x - 0.5), yy = 2 * (p.relCenter.y - 0.5)
                p.finalRelPos.x = speed * 2 * (xx + 0.5 * (random() - 0.5))
                p.finalRelPos.y = speed * 2 * (yy + 0.5 * (random() - 0.5))
                let moveMult = max(0, 1 - sqrt(xx * xx + yy * yy) / sqrt(2))
                p.finalRelPos.z = speed * 10 * (0.1 + random() * pow(moveMult, 0.5))
                p.finalRotAngle = random() * 540 - 270
                polygons[i] = p
            }
            allFadeDuration = 0.3
            backAndSidesFadeDuration = 0.2

        case .leafSpread:
            // leafspread.c: fixed 20 × 14 pieces, 15 px thick.
            polygons = rectangles(size, gridX: 20, gridY: 14, thickness: 15)
            let fadeDuration: Float = 0.26, life: Float = 0.4, spread: Float = 3.5, randYMax: Float = 0.07
            let facX = size.x / 800, facY = size.y / 800, facZ = (size.x + size.y) / 2 / 800
            for i in polygons.indices {
                var p = polygons[i]
                p.rotAxis = SIMD3(random(), random(), random())
                let speed = 0.8 * camera / 10 * (0.2 + random())
                let xx = 2 * (p.relCenter.x - 0.5), yy = 2 * (p.relCenter.y - 0.5)
                p.finalRelPos.x = speed * facX * spread * (xx + 0.5 * (random() - 0.5))
                p.finalRelPos.y = speed * facY * spread * (yy + 0.5 * (random() - 0.5))
                p.finalRelPos.z = speed * facZ * 7 * ((random() - 0.5) / 0.5)
                p.moveStart = p.relCenter.y * (1 - fadeDuration - randYMax) + randYMax * random()
                p.moveDuration = 1
                p.fadeStart = min(p.moveStart + life, 1 - fadeDuration)
                p.fadeDuration = fadeDuration
                p.finalRotAngle = 150
                polygons[i] = p
            }

        case .domino, .razr:
            buildDomino(size: size, isRazr: kind == .razr, context: context)

        case .skewer:
            // skewer.c
            let thickness = option("thickness", 0)
            let gx = Int(option("gridX", 6)), gy = Int(option("gridY", 4))
            polygons = Int(option("tessellation", 0)) == 1
                ? hexagons(size, gridX: gx, gridY: gy, thickness: thickness)
                : rectangles(size, gridX: gx, gridY: gy, thickness: thickness)
            var directionOption = Int(option("direction", 8))
            if directionOption == 9 { directionOption = Int.random(in: 0...7) }
            let allowed: [Int]
            switch directionOption {
            case 0: allowed = [0]
            case 1: allowed = [1]
            case 2: allowed = [0, 1]
            case 3: allowed = [3]
            case 4: allowed = [4]
            case 5: allowed = [3, 4]
            case 6: allowed = [6]
            case 7: allowed = [7]
            default: allowed = [6, 7]
            }
            let rotation = option("rotation", 0)
            let screenHeight = Float(display.height)
            var slots = Array(0..<polygons.count).shuffled()
            for i in polygons.indices {
                var p = polygons[i]
                switch allowed[Int(random() * Float(allowed.count)) % allowed.count] {
                case 0: p.finalRelPos.x = -screenWidth; p.rotAxis.x = rotation
                case 1: p.finalRelPos.x = screenWidth; p.rotAxis.x = rotation
                case 3: p.finalRelPos.y = -screenHeight; p.rotAxis.y = rotation
                case 4: p.finalRelPos.y = screenHeight; p.rotAxis.y = rotation
                case 6: p.finalRelPos.z = -0.8 * camera; p.rotAxis.x = rotation; p.rotAxis.y = rotation
                default: p.finalRelPos.z = 0.8 * camera; p.rotAxis.x = rotation; p.rotAxis.y = rotation
                }
                p.finalRotAngle = rotation
                let k = slots.removeLast()
                p.moveStart = 0.8 / Float(polygons.count) * Float(k)
                p.moveDuration = 1 - p.moveStart
                p.fadeStart = p.moveStart + 0.2
                p.fadeDuration = 1 - p.fadeStart
                polygons[i] = p
            }
            step = .skewer

        case .fold:
            buildFold(size: size)

        case .glide3:
            // glide3.c: the whole window as one (optionally thick) piece.
            polygons = rectangles(size, gridX: 1, gridY: 1, thickness: option("thickness", 0))
            for i in polygons.indices {
                polygons[i].rotAxis = SIMD3(1, 0, 0)
                polygons[i].finalRelPos = SIMD3(0, 0, option("awayPosition", -0.4) * 0.8 * camera)
                polygons[i].finalRotAngle = option("awayAngle", 45)
            }
            step = .decelerating
            allFadeDuration = 1
            backAndSidesFadeDuration = 0.2

        case .helix:
            // helix.c: strips spun by amounts that step down the window.
            let gridY = max(5, Int(option("gridY", 90)))
            polygons = rectangles(size, gridX: 1, gridY: gridY, thickness: option("thickness", 0))
            let twists = option("numTwists", 2)
            let vertical = option("vertical", 0) >= 0.5
            let clockwise = option("spinDirection", 1) >= 0.5
            let rows = polygons.count
            for i in polygons.indices {
                var p = polygons[i]
                p.rotAxis = vertical ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
                if vertical { p.finalRelPos.y = -1 * Float(Int(size.y) / rows) * Float(i - rows / 2) }
                p.finalRotAngle = clockwise ? 270 - 2 * twists * Float(i) : 2 * twists * Float(i) - 270
                polygons[i] = p
            }
            allFadeDuration = 0.4
            backAndSidesFadeDuration = 0.2

        case .blinds:
            // blinds.c: vertical slats turning in place.
            polygons = rectangles(size, gridX: Int(option("gridX", 20)), gridY: 1, thickness: option("thickness", 0))
            for i in polygons.indices {
                polygons[i].rotAxis = SIMD3(0, 1, 0)
                polygons[i].finalRotAngle = 180 * option("numHalftwists", 2)
            }
            allFadeDuration = 0.4
            backAndSidesFadeDuration = 0.2

        case .shatter:
            // shatter.c: glass shards fall to the bottom of the screen,
            // turning as they go.
            polygons = glass(size, spokes: Int(option("numSpokes", 2)), tiers: Int(option("numTiers", 2)), thickness: 1)
            let windowTop = Float(display.maxY - context.frame.maxY) // y down
            let screenHeight = Float(display.height)
            for i in polygons.indices {
                var p = polygons[i]
                p.rotAxis = SIMD3(0, 0, 1)
                p.finalRelPos.y = -(windowTop + p.center.y) + screenHeight
                if p.finalRelPos.y != 0 { p.finalRotAngle = random() * 120 * (random() < 0.5 ? -1 : 1) }
                polygons[i] = p
            }
            allFadeDuration = 0.4
            backAndSidesFadeDuration = 0.2
        }
    }

    /// domino.c: tiles fall over (Domino) or flip over an edge (Razr) row
    /// by row from the starting edge, each column a little out of step.
    private func buildDomino(size: SIMD2<Float>, isRazr: Bool, context: MeshEffect.Context) {
        let fallDirection = direction(Int(option("direction", 5)), context: context)
        let defaultGrid: Float = 20, minCell: Float = 30
        let aspect: Float = isRazr ? 1 : 1.25
        let vertical = fallDirection == 0 || fallDirection == 1
        var gridX: Int, gridY: Int
        var cellW: Float, cellH: Float
        let fallGrid: Int, columns: Int
        if vertical {
            gridX = size.x / defaultGrid < minCell ? max(1, Int(size.x / minCell)) : Int(defaultGrid)
            cellW = size.x / Float(gridX)
            gridY = max(1, Int(size.y / (cellW * aspect)))
            cellH = size.y / Float(gridY)
            fallGrid = gridY
            columns = gridX
        } else {
            gridY = size.y / defaultGrid < minCell ? max(1, Int(size.y / minCell)) : Int(defaultGrid)
            cellH = size.y / Float(gridY)
            gridX = max(1, Int(size.x / (cellH * aspect)))
            cellW = size.x / Float(gridX)
            fallGrid = gridX
            columns = gridY
        }
        let thickness = min(cellW, cellH) / 3.5
        polygons = rectangles(size, gridX: gridX, gridY: gridY, thickness: thickness)
        let halfW = cellW / 2, halfH = cellH / 2
        let minDistStartEdge = (1 / Float(fallGrid)) / 2
        let seeds = (0..<max(columns, 1)).map { _ in random() }
        let riseDuration: Float = isRazr ? (1 - 0.2) / Float(fallGrid) : 0.2
        let fadeDuration: Float = isRazr ? riseDuration / 2 : 0.18

        for i in polygons.indices {
            var p = polygons[i]
            p.rotAxisOffset = SIMD3(0, 0, thickness / 2)
            switch fallDirection {
            case 1: // Up
                p.rotAxis.x = 1
                if isRazr { p.rotAxisOffset.y = halfH } else {
                    p.finalRelPos.y = halfH + thickness
                    p.finalRelPos.z = halfH - thickness / 2
                }
            case 2: // Left
                p.rotAxis.y = -1
                if isRazr { p.rotAxisOffset.x = halfW } else {
                    p.finalRelPos.x = halfW + thickness
                    p.finalRelPos.z = halfW - thickness / 2
                }
            case 3: // Right
                p.rotAxis.y = 1
                if isRazr { p.rotAxisOffset.x = -halfW } else {
                    p.finalRelPos.x = -(halfW + thickness)
                    p.finalRelPos.z = halfW - thickness / 2
                }
            default: // Down
                p.rotAxis.x = -1
                if isRazr { p.rotAxisOffset.y = -halfH } else {
                    p.finalRelPos.y = -(halfH + thickness)
                    p.finalRelPos.z = halfH - thickness / 2
                }
            }
            let distStartEdge: Float, distPerpEdge: Float
            switch fallDirection {
            case 1: distStartEdge = p.relCenter.y; distPerpEdge = p.relCenter.x
            case 2: distStartEdge = p.relCenter.x; distPerpEdge = p.relCenter.y
            case 3: distStartEdge = 1 - p.relCenter.x; distPerpEdge = p.relCenter.y
            default: distStartEdge = 1 - p.relCenter.y; distPerpEdge = p.relCenter.x
            }
            let riseRand = seeds[min(Int(distPerpEdge * Float(columns)), seeds.count - 1)] * 0.2
            let mult = fallGrid <= 1 ? 1 : (distStartEdge - minDistStartEdge) / (1 - 2 * minDistStartEdge)
            p.moveDuration = riseDuration
            p.moveStart = mult * (1 - riseDuration - 0.2) + riseRand
            if isRazr {
                p.fadeStart = p.moveStart + riseDuration / 2
                p.finalRotAngle = -180
            } else {
                p.fadeStart = p.moveStart + riseDuration - riseRand + 0.03
                p.finalRotAngle = -90
            }
            p.fadeDuration = fadeDuration
            p.fadeStart = min(p.fadeStart, 1 - fadeDuration)
            polygons[i] = p
        }
    }

    /// fold3d.c: rows fold up one after another, then the bottom row folds
    /// in from both sides to the middle.
    private func buildFold(size: SIMD2<Float>) {
        let gridX = max(1, Int(option("gridX", 3))), gridY = max(1, Int(option("gridY", 3)))
        polygons = rectangles(size, gridX: gridX, gridY: gridY, thickness: 1)
        // rectangles() may have reduced the grid for tiny windows.
        let gx = Int((size.x / (2 * abs(polygons[0].outline[0].x))).rounded())
        let gy = max(1, polygons.count / max(gx, 1))
        let foldIn: Float = Int(option("direction", 1)) == 0 ? 1 : 0
        foldDirection = Int(option("direction", 1)) == 0 ? 1 : -1
        foldGrid = SIMD2(gx, gy)
        foldCell = SIMD2(size.x / Float(gx), size.y / Float(gy))

        let half = Float(gx / 2)
        let fDuration: Float, rowsDuration: Float
        if gy == 1 {
            fDuration = 1 / (Float(gy) + 2 * half)
            rowsDuration = 0
        } else {
            fDuration = 1 / (Float(gy) + 2 * half + 1 + foldIn)
            rowsDuration = (Float(gy) - 1 + foldIn) * fDuration
        }
        let duration = 2 * fDuration
        let count = polygons.count
        for i in polygons.indices {
            var p = polygons[i]
            p.moveDuration = duration
            if i <= count - gx - 1 {
                let row = i / gx
                p.moveStart = Float(row) * fDuration
                p.rotAxis = SIMD3(180, 0, 0)
                p.foldRow = row
                p.finalRotAngle = 180
                p.fadeDuration = fDuration
                p.fadeStart = p.moveStart + (row < gy - 2 || foldIn > 0 ? fDuration : 0)
            } else {
                let column = i - (count - gx)
                // Outer pieces first, each side mirroring the other; the
                // piece at gridX / 2 folds last, a quarter turn.
                let mirrored = column == gx / 2 ? gx / 2 : min(column, gx - 1 - column)
                p.moveStart = rowsDuration + duration * Float(mirrored)
                if column == gx / 2 {
                    p.rotAxis = SIMD3(0, 90, 0)
                    p.finalRotAngle = 90
                } else if column < gx / 2 {
                    p.rotAxis = SIMD3(0, -180, 0)
                    p.finalRotAngle = 180
                } else {
                    p.rotAxis = SIMD3(0, 180, 0)
                    p.finalRotAngle = 180
                }
                p.fadeStart = p.moveStart + fDuration
                p.fadeDuration = fDuration
            }
            polygons[i] = p
        }
        step = .fold
    }
}
