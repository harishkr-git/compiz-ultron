import CoreGraphics
import Foundation
import simd

/// One vertex as `effectMeshVertex` reads it: clip-space position, then
/// (u, v, shade, alpha), then (saturation, -, -, -).
struct MeshVertex {
    var position: SIMD4<Float>
    var attributes: SIMD4<Float>
    var extra = SIMD4<Float>(1, 0, 0, 0)
}

/// Where one point of the window is at some moment: x/y in screen points
/// (AppKit, y up), z toward the viewer, plus its opacity and colour
/// saturation (1 = the window's own colours, 0 = grey).
struct MeshPoint {
    var position: SIMD3<Float>
    var alpha: Float
    var saturation: Float = 1
}

/// Anything `MeshEffectOverlay` can draw: a fixed set of triangles over the
/// captured window whose vertices move with progress `t`.
protocol MeshAnimation {
    func vertices(t: Float, context: MeshEffect.Context, canvas: CGRect) -> [MeshVertex]
    func indices(context: MeshEffect.Context) -> [UInt32]
}

/// Perspective as Compiz draws it: the camera looks straight at the
/// canvas's centre with a 60° vertical field of view. Positions are
/// projected on the CPU but `w` is kept, so the GPU still interpolates
/// texture coordinates perspective-correctly across large tilted faces.
struct MeshProjector {
    let canvas: CGRect
    let eye: SIMD2<Float>
    let distance: Float

    /// - cameraDistance: defaults to a 60° vertical field of view; Compiz
    ///   ports pass 0.866 × the display's width, Compiz's DEFAULT_Z_CAMERA.
    init(canvas: CGRect, cameraDistance: Float? = nil) {
        self.canvas = canvas
        eye = SIMD2(Float(canvas.midX), Float(canvas.midY))
        distance = cameraDistance ?? Float(canvas.height) * 0.866 // (h / 2) / tan(30°)
    }

    func vertex(_ p: SIMD3<Float>, uv: SIMD2<Float>, shade: Float, alpha: Float, saturation: Float = 1) -> MeshVertex {
        let w = max(distance - p.z, 1) / distance
        let screen = eye + (SIMD2(p.x, p.y) - eye) / w
        let clip = SIMD2<Float>((screen.x - Float(canvas.minX)) / Float(canvas.width) * 2 - 1,
                                (screen.y - Float(canvas.minY)) / Float(canvas.height) * 2 - 1)
        let depth = min(max(0.5 - p.z / (4 * distance), 0), 1)
        return MeshVertex(position: SIMD4(clip.x * w, clip.y * w, depth * w, w),
                          attributes: SIMD4(uv.x, uv.y, shade, alpha),
                          extra: SIMD4(saturation, 0, 0, 0))
    }

    /// Lighting from a face's normal: lit faces facing the viewer, darker
    /// as they turn away, back faces darker still.
    static func shade(normal: SIMD3<Float>) -> Float {
        let length = simd_length(normal)
        let facing = length > 0 ? normal.z / length : 1
        return facing >= 0 ? 0.55 + 0.45 * facing : 0.35 + 0.25 * -facing
    }

    /// Vertices for a grid of points (`layers` stacked copies of
    /// columns x rows, row-major), shaded from neighbouring points.
    func gridVertices(columns: Int, rows: Int, layers: Int = 1,
                      point: (_ u: Float, _ v: Float, _ layer: Int) -> MeshPoint) -> [MeshVertex] {
        var vertices: [MeshVertex] = []
        vertices.reserveCapacity(columns * rows * layers)
        for layer in 0..<layers {
            var points: [MeshPoint] = []
            points.reserveCapacity(columns * rows)
            for j in 0..<rows {
                for i in 0..<columns {
                    points.append(point(Float(i) / Float(columns - 1), Float(j) / Float(rows - 1), layer))
                }
            }
            for j in 0..<rows {
                for i in 0..<columns {
                    let k = j * columns + i
                    let du = points[j * columns + min(i + 1, columns - 1)].position
                        - points[j * columns + max(i - 1, 0)].position
                    let dv = points[min(j + 1, rows - 1) * columns + i].position
                        - points[max(j - 1, 0) * columns + i].position
                    // u runs right and v runs down, so a window facing the
                    // viewer has cross(du, dv) pointing into the screen.
                    let shade = Self.shade(normal: -cross(du, dv))
                    vertices.append(vertex(points[k].position,
                                           uv: SIMD2(Float(i) / Float(columns - 1), Float(j) / Float(rows - 1)),
                                           shade: shade, alpha: points[k].alpha, saturation: points[k].saturation))
                }
            }
        }
        return vertices
    }

    static func gridIndices(columns: Int, rows: Int, layers: Int = 1) -> [UInt32] {
        var result: [UInt32] = []
        for layer in 0..<layers {
            let base = UInt32(layer * columns * rows)
            for j in 0..<(rows - 1) {
                for i in 0..<(columns - 1) {
                    let a = base + UInt32(j * columns + i)
                    let b = a + 1
                    let c = a + UInt32(columns)
                    let d = c + 1
                    result += [a, b, c, b, d, c]
                }
            }
        }
        return result
    }
}

/// The geometric open/close effects, modeled on Compiz's animation plugins.
/// Each is a function from a window point (u, v — (0, 0) is the window's
/// top-left) and progress t (0 → 1) to a point in 3D, evaluated over a grid
/// and drawn with perspective by `MeshEffectOverlay`.
///
/// Close effects return the window exactly in place at t = 0; open effects
/// return it exactly in place at t = 1 and fully transparent at t = 0 — so
/// the hand-off to and from the real window never shows a seam.
enum MeshEffect {
    case magicLamp
    case airplane
    case curvedFold
    case zoom
    case glide
    case sidekick

    struct Context {
        /// The window's frame, screen coordinates.
        let frame: CGRect
        /// The visible frame of the screen it's on.
        let screen: CGRect
        /// The cursor when the effect started (kept up to date during the
        /// effect for those that follow it).
        var pointer: CGPoint
        /// The effect's adjustments.
        var tuning = Tuning()
        /// The whole screen the overlay covers; `.zero` means `screen`.
        var display: CGRect = .zero
        /// Whether a window is opening (the effect plays in reverse).
        var opening = false

        var displayFrame: CGRect { display == .zero ? screen : display }
    }

    /// The adjustments a mesh effect reads (set from the effect's settings
    /// in EffectParameters.swift), resolved once per play rather than looked
    /// up for every vertex.
    struct Tuning {
        var lampNeck: Float = 20
        var lampIntoCursor = false
        var airplaneLeft = false
        var airplaneDistance: Float = 0.7
        var foldDepth: Float = 0.55
        var foldTowardBottom = false
        var zoomSpringiness: Float = 0.5
        var zoomFromCenter = false
        var glideTilt: Float = 1.1        // radians
        var glideDistance: Float = 0.8
        var sidekickSpins: Float = 0.65   // turns
        var sidekickStartSize: Float = 0.4

    }

    var gridSize: (columns: Int, rows: Int) {
        switch self {
        case .magicLamp: return (16, 64)
        case .airplane: return (64, 64)
        case .curvedFold: return (8, 48)
        case .zoom: return (2, 2)
        case .glide, .sidekick: return (16, 16)
        }
    }

    func point(u: Float, v: Float, t: Float, in context: Context) -> MeshPoint {
        let frame = context.frame
        let width = Float(frame.width)
        let height = Float(frame.height)
        let center = SIMD3<Float>(Float(frame.midX), Float(frame.midY), 0)
        // Window point relative to its own centre, y up.
        let local = SIMD3<Float>((u - 0.5) * width, (0.5 - v) * height, 0)

        switch self {
        case .magicLamp:
            return magicLamp(u: u, v: v, t: t, local: local, center: center, context: context)
        case .airplane:
            return airplane(t: t, local: local, center: center, size: SIMD2(width, height), context: context)

        case .curvedFold:
            // Bows backward in the middle while rolling up toward its top
            // edge, then fades.
            let e = easeInOut(t)
            let tuning = context.tuning
            let y = tuning.foldTowardBottom
                ? Float(frame.minY) + (1 - v) * height * (1 - 0.92 * e)
                : Float(frame.maxY) - v * height * (1 - 0.92 * e)
            let z = -sin(.pi * v) * height * tuning.foldDepth * e
            return MeshPoint(position: SIMD3(center.x + local.x, y, z), alpha: 1 - smoothstep(0.55, 1, t))

        case .zoom:
            // Springs up out of the cursor (when the window opened under it)
            // or its own centre, overshooting a little before settling.
            let spring = Double(context.tuning.zoomSpringiness) * 16
            let grow = Float(1 - 0.85 * exp(-5.5 * Double(t)) * cos(spring * Double(t)))
            let scale = grow + (1 - grow) * smoothstep(0.9, 1, t)
            let origin = zoomOrigin(context)
            let rest = center + local
            let p = origin + (rest - origin) * scale
            return MeshPoint(position: p, alpha: smoothstep(0, 0.25, t))

        case .glide:
            // Glides forward from behind the screen, tilted back, and
            // settles flat.
            let e = easeOut(t)
            let tilted = rotate(local, axis: SIMD3(1, 0, 0), angle: -(1 - e) * context.tuning.glideTilt)
            let p = tilted + SIMD3(0, 0, -(1 - e) * height * context.tuning.glideDistance)
            return MeshPoint(position: center + p, alpha: smoothstep(0, 0.45, t))

        case .sidekick:
            // Spins in around its vertical axis while growing.
            let e = easeOut(t)
            let start = context.tuning.sidekickStartSize
            let scaled = local * (start + (1 - start) * e)
            let p = rotate(scaled, axis: SIMD3(0, 1, 0), angle: (1 - e) * context.tuning.sidekickSpins * 2 * .pi)
            return MeshPoint(position: center + p, alpha: smoothstep(0, 0.3, t))
        }
    }

    private func zoomOrigin(_ context: Context) -> SIMD3<Float> {
        let pointer = context.pointer
        if !context.tuning.zoomFromCenter, context.frame.insetBy(dx: -40, dy: -40).contains(pointer) {
            return SIMD3(Float(pointer.x), Float(pointer.y), 0)
        }
        return SIMD3(Float(context.frame.midX), Float(context.frame.midY), 0)
    }

    /// The genie effect: the window narrows into a lamp-shaped neck that
    /// pours into a spot at the bottom-centre of the screen (where the Dock
    /// usually is) or the cursor, bottom rows first.
    private func magicLamp(u: Float, v: Float, t: Float, local: SIMD3<Float>, center: SIMD3<Float>,
                           context: Context) -> MeshPoint {
        let frame = context.frame
        let target = context.tuning.lampIntoCursor
            ? SIMD2<Float>(Float(context.pointer.x), Float(context.pointer.y))
            : SIMD2<Float>(Float(context.screen.midX), Float(context.screen.minY))
        let top = Float(frame.maxY)
        let halfWidth = Float(frame.width) / 2
        let neckHalfWidth = context.tuning.lampNeck / 2

        let rest = center + local
        // Rows pour down into the target, the bottom ones well ahead of
        // the top, so the window first stretches into a long funnel.
        let pour = clamp((t - 0.05) / 0.95 * 2.2 - (1 - v) * 1.2, 0, 1)
        let y = rest.y + (target.y - rest.y) * pow(pour, 1.6)
        // How wide the lamp is at this height: a neck near the target,
        // flaring out to the full window width near the window's top.
        let d = clamp((y - target.y) / max(top - target.y, 1), 0, 1)
        let flare = pow(smoothstep(0, 1, d), 1.4)
        let lampCenter = target.x + (center.x - target.x) * flare
        let lampHalf = neckHalfWidth + (halfWidth - neckHalfWidth) * flare
        let lampX = lampCenter + (u - 0.5) * 2 * lampHalf
        // The sides pinch into that shape over the first part of the effect.
        let shape = smoothstep(0, 0.3, t)
        let x = rest.x + (lampX - rest.x) * shape
        return MeshPoint(position: SIMD3(x, y, 0), alpha: 1 - smoothstep(0.88, 1, t))
    }

    /// Folds into a paper dart — top corners to the centre line, then the
    /// sides in again, then a shallow crease down the middle — and flies off
    /// up, to one side and into the screen.
    private func airplane(t: Float, local: SIMD3<Float>, center: SIMD3<Float>, size: SIMD2<Float>,
                          context: Context) -> MeshPoint {
        let w = size.x
        let h = size.y
        let nose = SIMD3<Float>(0, h / 2, 0)
        var p = local

        // 1. Top corners down onto the centre line. Folding a hair short of
        //    flat keeps the layers apart so they don't flicker in the depth
        //    test.
        let fold1 = 0.97 * Float.pi * smoothstep(0.0, 0.22, t)
        p = fold(p, through: nose, toward: SIMD3(-w / 2, h / 2 - w / 2, 0), angle: fold1)
        p = fold(p, through: nose, toward: SIMD3(w / 2, h / 2 - w / 2, 0), angle: fold1)

        // 2. The new slanted sides in again, into a narrow dart.
        let fold2 = 0.95 * Float.pi * smoothstep(0.18, 0.4, t)
        p = fold(p, through: nose, toward: SIMD3(-w * 0.14, -h / 2, 0), angle: fold2)
        p = fold(p, through: nose, toward: SIMD3(w * 0.14, -h / 2, 0), angle: fold2)

        // 3. A shallow valley crease down the middle, wings up.
        let crease = 0.45 * smoothstep(0.36, 0.5, t)
        p = rotate(p, axis: SIMD3(0, 1, 0), angle: local.x < 0 ? crease : -crease)

        // 4. Fly: bank right, pitch the nose into the screen, and accelerate
        //    up, right and away.
        let turn = smoothstep(0.45, 0.9, t)
        let go = pow(clamp((t - 0.45) / 0.55, 0, 1), 2)
        let side: Float = context.tuning.airplaneLeft ? -1 : 1
        let distance = context.tuning.airplaneDistance
        p = rotate(p, axis: SIMD3(0, 0, 1), angle: -0.6 * turn * side)
        p = rotate(p, axis: SIMD3(1, 0, 0), angle: -0.9 * turn)
        let screen = context.screen
        p += SIMD3(Float(screen.width) * distance * go * side, Float(screen.height) * distance * 0.93 * go,
                   -h * 1.2 * go)

        return MeshPoint(position: center + p, alpha: 1 - smoothstep(0.85, 1, t))
    }
}

// MARK: - Geometry helpers

/// Rotates `p` about the line through `pivot` along `axis` (unit length),
/// right-handed.
func rotate(_ p: SIMD3<Float>, axis: SIMD3<Float>, angle: Float, pivot: SIMD3<Float> = .zero) -> SIMD3<Float> {
    let v = p - pivot
    let c = cos(angle)
    let s = sin(angle)
    let rotated = v * c + cross(axis, v) * s + axis * dot(axis, v) * (1 - c)
    return rotated + pivot
}

/// Folds paper along the crease from `a` toward `b` (both in the z = 0
/// plane): points on the side of the crease away from the window's centre
/// line turn about it by `angle`, coming up toward the viewer.
private func fold(_ p: SIMD3<Float>, through a: SIMD3<Float>, toward b: SIMD3<Float>, angle: Float) -> SIMD3<Float> {
    guard angle > 0 else { return p }
    let axis = normalize(b - a)
    let side = axis.x * (p.y - a.y) - axis.y * (p.x - a.x)
    // The flap is whichever side of the crease is farther from x = 0.
    let flapSide: Float = axis.x < 0 ? -1 : 1
    guard side * flapSide > 0 else { return p }
    return rotate(p, axis: axis, angle: angle * flapSide, pivot: a)
}

func clamp(_ x: Float, _ lo: Float, _ hi: Float) -> Float { min(max(x, lo), hi) }

func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

private func easeOut(_ t: Float) -> Float { Easing.easeOutCubic(t) }
private func easeInOut(_ t: Float) -> Float { Easing.easeInOutCubic(t) }

// MARK: - Tessellation and projection

extension MeshEffect: MeshAnimation {
    /// Evaluates the effect over its grid at progress `t` and projects it
    /// for `canvas` (screen coordinates).
    func vertices(t: Float, context: Context, canvas: CGRect) -> [MeshVertex] {
        let (columns, rows) = gridSize
        return MeshProjector(canvas: canvas).gridVertices(columns: columns, rows: rows) { u, v, _ in
            point(u: u, v: v, t: t, in: context)
        }
    }

    func indices(context: Context) -> [UInt32] {
        MeshProjector.gridIndices(columns: gridSize.columns, rows: gridSize.rows)
    }
}
