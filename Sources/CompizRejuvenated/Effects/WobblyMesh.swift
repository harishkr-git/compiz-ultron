import AppKit
import MetalKit
import QuartzCore
import simd

/// Compiz-style wobbly windows for Compiz Rejuvenated's own windows, following the
/// model of Compiz's wobbly plugin: a 4×4 grid of masses joined to their
/// neighbours by springs, drawn as a bicubic Bézier patch so the window
/// bends smoothly instead of in facets.
///
/// - Dragging: only the mass nearest the cursor is pinned and moves with it;
///   the rest are pulled along through the springs, so the window trails and
///   bends behind the grab point and jiggles back into shape after release.
/// - Maximize/minimize: the four corner masses are pinned and slide to the
///   new frame's corners; the body follows through the springs. Restore
///   pins the mass a third of the way in instead (Compiz's middle anchor).
/// - Dragging a maximized window moves its four pinned corners.
/// - Shiver: every free mass gets a random push outward from the centre.
/// - Snapping: while enabled, edge masses within 25 pt of a target edge
///   moving toward it are pulled in and stick, and tear free when the
///   springs pull harder than the escape speed (Compiz's EDGE_DISTANCE and
///   EDGE_VELOCITY).
/// - Drawing: the patch is tessellated the way Compiz's Grid Resolution and
///   Minimum Grid Size options say.
///
/// A captured image of the whole window is drawn on that patch in a
/// click-through overlay while the real window stays hidden, until the
/// model settles.
final class WobblyMesh: NSObject, MTKViewDelegate {
    // Compiz's model (mass 15, applied every 15 ms), converted to per-second
    // units so it runs at any frame rate. Its spring_k and friction (Compiz
    // defaults 8 and 3) are the Wobbly effect's Stiffness and Friction.
    private enum Physics {
        static let stepTime: Float = 0.015
        static let mass: Float = 15
        static let substep: Float = 1.0 / 600.0
        /// Compiz nudges the grabbed mass's neighbours toward it on grab.
        static let grabKick: Float = 0.05 / stepTime
        /// Compiz's "still wobbling" thresholds: summed |velocity| in px per
        /// step, and summed spring force (k × stretch) under 20.
        static let restVelocity: Float = 0.5 / stepTime
        static let maxSettleTime: CFTimeInterval = 4
        /// Compiz's snapping: pulled in within 25 pt, torn free above 13 pt
        /// per step.
        static let edgeDistance: Float = 25
        static let edgeVelocity: Float = 13
        /// Compiz's shiver: each free mass gets up to 7.5 × its normalised
        /// offset from the centre, in pt per step.
        static let shiverScale: Float = 7.5
    }

    /// Edges a window can snap to: vertical lines (x, over a y range) and
    /// horizontal lines (y, over an x range), in screen points.
    struct SnapTargets {
        var vertical: [(x: Float, minY: Float, maxY: Float)]
        var horizontal: [(y: Float, minX: Float, maxX: Float)]
    }

    /// Which masses a maximize/restore pins.
    enum TransformAnchor {
        case corners
        case middle
    }

    private let springK: Float
    private let friction: Float
    private let restStretch: Float

    private enum Shadow {
        static let margin: Float = 28
        static let drop: Float = 12
        static let opacity: Float = 0.4
    }

    private struct ShadowParams {
        var size: SIMD2<Float>
        var radius: Float
        var margin: Float
        var opacity: Float
    }

    private struct Spring {
        let a: Int
        let b: Int
        let horizontal: Bool
    }

    private enum Mode {
        case dragging(anchors: [Int], anchorStarts: [SIMD2<Float>], originStart: SIMD2<Float>)
        case released(since: CFTimeInterval)
        case transforming(from: CGRect, to: CGRect, start: CFTimeInterval?, duration: CFTimeInterval)
    }

    private static let gridSize = 4
    private static let corners = [0, 3, 12, 15]
    /// Compiz's middle anchor: row 1, column 1 — a third of the way in.
    private static let middleAnchor = 5

    private let panel: NSPanel
    private let view: MTKView
    private let commandQueue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let texture: MTLTexture
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let renderColumns: Int
    private let renderRows: Int
    private let canvas: CGRect
    private let cornerRadius: Float
    private let springs: [Spring]
    private let bernsteinU: [SIMD4<Float>]
    private let bernsteinV: [SIMD4<Float>]

    private var positions: [SIMD2<Float>]
    private var velocities: [SIMD2<Float>]
    private var pinned: [Bool]
    /// The window size the springs currently want (spring rest lengths are
    /// a third of it); changes only while transforming.
    private var size: SIMD2<Float>
    private var mode: Mode
    private var transformAnchor = TransformAnchor.corners
    // Snapping state per mass: the line it's stuck to on each axis, and its
    // current escape speed (Compiz lowers it once the window is let go).
    private var snapTargets: SnapTargets?
    private var snapX: [Float?]
    private var snapY: [Float?]
    private var escapeVelocity: [Float]
    private var velocitySum: Float = 0
    private var stretchSum: Float = 0
    private var lastTime: CFTimeInterval?
    private var hasRenderedFirstFrame = false
    private(set) var isFinished = false
    private let onReady: () -> Void
    private let onSettled: () -> Void

    /// - Parameters:
    ///   - frame: the window's current frame, in screen coordinates.
    ///   - onReady: the overlay is on screen and pixel-identical to the
    ///     window — the moment to hide the real one.
    ///   - onSettled: the wobble has died down (or `finishNow` was called);
    ///     show the real window again. A drag ends exactly where the real
    ///     window already is; a transform ends at its target frame.
    ///   - gridResolution, minGridSize: Compiz's drawing grid — about
    ///     `gridResolution` cells across, each at least `minGridSize` pt.
    init?(image: CGImage, frame: CGRect, screen: NSScreen, cornerRadius: CGFloat,
          stiffness: Float, friction: Float, gridResolution: Int = 8, minGridSize: Float = 8,
          onReady: @escaping () -> Void, onSettled: @escaping () -> Void) {
        guard let device = MetalContext.device, let library = MetalContext.library,
              let commandQueue = device.makeCommandQueue(),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
                  .SRGB: false, .generateMipmaps: false
              ]),
              let meshPipeline = Self.makePipeline(device: device, library: library, fragment: "meshFragment"),
              let shadowPipeline = Self.makePipeline(device: device, library: library, fragment: "meshShadowFragment")
        else {
            return nil
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        // wobblyAddWindowGeometry: cell size = size / Grid Resolution, but
        // never under Minimum Grid Size.
        func cells(_ length: CGFloat) -> Int {
            let cell = max(Float(length) / Float(max(gridResolution, 1)), max(minGridSize, 1))
            return min(max(1, Int((Float(length) / cell).rounded(.up))), 128)
        }
        let columns = cells(frame.width) + 1
        let rows = cells(frame.height) + 1
        var indices: [UInt16] = []
        for j in 0..<(rows - 1) {
            for i in 0..<(columns - 1) {
                let a = UInt16(j * columns + i)
                let b = a + 1
                let c = a + UInt16(columns)
                let d = c + 1
                indices += [a, b, c, b, d, c]
            }
        }
        guard let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.stride,
                                                  options: .storageModeShared) else { return nil }

        var springs: [Spring] = []
        let g = Self.gridSize
        for j in 0..<g {
            for i in 0..<g {
                if i + 1 < g { springs.append(Spring(a: j * g + i, b: j * g + i + 1, horizontal: true)) }
                if j + 1 < g { springs.append(Spring(a: j * g + i, b: (j + 1) * g + i, horizontal: false)) }
            }
        }

        func bernstein(_ count: Int) -> [SIMD4<Float>] {
            (0..<count).map { k in
                let t = Float(k) / Float(count - 1)
                let s = 1 - t
                return SIMD4(s * s * s, 3 * t * s * s, 3 * t * t * s, t * t * t)
            }
        }
        self.bernsteinU = bernstein(columns)
        self.bernsteinV = bernstein(rows)
        self.renderColumns = columns
        self.renderRows = rows
        self.springs = springs
        self.springK = stiffness / (Physics.mass * Physics.stepTime * Physics.stepTime)
        self.friction = friction / (Physics.mass * Physics.stepTime)
        self.restStretch = 20 / stiffness
        self.size = SIMD2(Float(frame.width), Float(frame.height))
        self.positions = Self.rigidPositions(for: frame)
        self.velocities = Array(repeating: .zero, count: g * g)
        self.pinned = Array(repeating: false, count: g * g)
        self.snapX = Array(repeating: nil, count: g * g)
        self.snapY = Array(repeating: nil, count: g * g)
        self.escapeVelocity = Array(repeating: Physics.edgeVelocity, count: g * g)
        self.mode = .released(since: CACurrentMediaTime())
        self.cornerRadius = Float(cornerRadius)
        self.canvas = screen.frame
        self.commandQueue = commandQueue
        self.meshPipeline = meshPipeline
        self.shadowPipeline = shadowPipeline
        self.sampler = sampler
        self.texture = texture
        self.indexBuffer = indexBuffer
        self.indexCount = indices.count
        self.onReady = onReady
        self.onSettled = onSettled

        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
        (view.layer as? CAMetalLayer)?.isOpaque = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.preferredFramesPerSecond = screen.maximumFramesPerSecond

        super.init()

        view.delegate = self
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    private static func makePipeline(device: MTLDevice, library: MTLLibrary, fragment: String) -> MTLRenderPipelineState? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "meshVertex")
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil,
              let color = descriptor.colorAttachments[0] else { return nil }
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Mass positions for an undeformed window at `frame`; row 0 is its top.
    private static func rigidPositions(for frame: CGRect) -> [SIMD2<Float>] {
        var result: [SIMD2<Float>] = []
        for j in 0..<gridSize {
            for i in 0..<gridSize {
                let u = Float(i) / Float(gridSize - 1)
                let v = Float(j) / Float(gridSize - 1)
                result.append(SIMD2(Float(frame.minX) + u * Float(frame.width),
                                    Float(frame.maxY) - v * Float(frame.height)))
            }
        }
        return result
    }

    var isTransforming: Bool {
        if case .transforming = mode { return true }
        return false
    }

    // MARK: - Driving the model

    /// Takes hold of the window at `point` (screen coordinates) while its
    /// origin is `windowOrigin`: the nearest mass is pinned to the cursor.
    /// A maximized window is held by its four corners instead, as Compiz
    /// keeps them anchored while maximized.
    func grab(at point: CGPoint, windowOrigin: CGPoint, maximized: Bool = false) {
        let p = SIMD2<Float>(Float(point.x), Float(point.y))
        let anchors: [Int]
        if maximized {
            anchors = Self.corners
        } else {
            anchors = [positions.indices.min { simd_distance(positions[$0], p) < simd_distance(positions[$1], p) } ?? 0]
        }

        pinned = pinned.indices.map { anchors.contains($0) }
        for anchor in anchors {
            velocities[anchor] = .zero
            snapX[anchor] = nil
            snapY[anchor] = nil
        }
        for k in escapeVelocity.indices { escapeVelocity[k] = Physics.edgeVelocity }
        if !maximized, let anchor = anchors.first {
            for spring in springs {
                let offset = restOffset(spring)
                if spring.a == anchor { velocities[spring.b] -= offset * Physics.grabKick }
                if spring.b == anchor { velocities[spring.a] += offset * Physics.grabKick }
            }
        }
        mode = .dragging(anchors: anchors, anchorStarts: anchors.map { positions[$0] },
                         originStart: SIMD2(Float(windowOrigin.x), Float(windowOrigin.y)))
    }

    /// The real window moved to `origin` (screen coordinates); the pinned
    /// masses move by the same amount.
    func move(windowOrigin origin: CGPoint) {
        guard case let .dragging(anchors, anchorStarts, originStart) = mode else { return }
        let delta = SIMD2(Float(origin.x), Float(origin.y)) - originStart
        for (anchor, start) in zip(anchors, anchorStarts) { positions[anchor] = start + delta }
    }

    /// The cursor let go. Unlike Compiz, the grabbed mass stays pinned while
    /// the rest wobbles back into shape around it, so the window comes to
    /// rest exactly where it was dropped instead of sliding on with whatever
    /// swing the body still had — unless an edge is snapped: then, as in
    /// Compiz, the window is let go and settles against that edge.
    func release() {
        guard case .dragging = mode else { return }
        if isSnapped {
            pinned = pinned.map { _ in false }
            floatsFree = true
        }
        mode = .released(since: CACurrentMediaTime())
    }

    /// Turns snapping on (with these targets) or off. Off lets go of every
    /// stuck edge (Compiz's modelDisableSnapping).
    func setSnapping(_ targets: SnapTargets?) {
        snapTargets = targets
        if targets == nil {
            for k in snapX.indices {
                snapX[k] = nil
                snapY[k] = nil
            }
        }
    }

    /// True once a drag was let go with an edge snapped: the window then
    /// floats free and its final place is the model's (`restingOrigin`).
    private(set) var floatsFree = false

    var isSnapped: Bool { snapX.contains { $0 != nil } || snapY.contains { $0 != nil } }

    /// Where the window's frame origin is in the model once settled — for a
    /// snapped window, which ends up against the edge rather than where the
    /// real window was dropped.
    var restingOrigin: CGPoint {
        CGPoint(x: CGFloat(positions[0].x), y: CGFloat(positions[0].y - size.y))
    }

    /// Compiz's shiver (modelAdjustObjectsForShiver): every free mass gets a
    /// push outward from the window's centre — its offset normalised by the
    /// window's size, times a random 0...7.5 pt per step. The middle anchor
    /// is pinned, as Compiz's Shiver action does, so the window shivers in
    /// place.
    func shiver() {
        let center = (positions[0] + positions[15]) / 2
        pinned = pinned.indices.map { $0 == Self.middleAnchor }
        for k in positions.indices where !pinned[k] {
            let offset = (positions[k] - center) / size
            velocities[k] += offset * Float.random(in: 0..<Physics.shiverScale) / Physics.stepTime
        }
        mode = .released(since: CACurrentMediaTime())
    }

    /// Gives the masses velocities (pt/s) — e.g. a resize's momentum, per
    /// edge — and lets the window settle, holding `pinnedMasses` still.
    func fling(velocities perMass: [SIMD2<Float>], pinning pinnedMasses: [Int]) {
        for k in velocities.indices where k < perMass.count { velocities[k] += perMass[k] }
        pinned = pinned.indices.map { pinnedMasses.contains($0) }
        mode = .released(since: CACurrentMediaTime())
    }

    /// Slides the window from the current frame to `frame` over `duration`
    /// seconds, the body following through the springs: the four corners
    /// are pinned (maximize, minimize), or only the middle anchor (restore,
    /// as Compiz anchors an un-maximized window).
    func transform(to frame: CGRect, duration: TimeInterval, anchor: TransformAnchor = .corners) {
        let from = CGRect(x: CGFloat(positions[0].x), y: CGFloat(positions[12].y),
                          width: CGFloat(size.x), height: CGFloat(size.y))
        transformAnchor = anchor
        pinned = pinned.indices.map { anchor == .corners ? Self.corners.contains($0) : $0 == Self.middleAnchor }
        mode = .transforming(from: from, to: frame, start: nil, duration: max(duration, 0.05))
    }

    /// Ends immediately — e.g. before a zoom/minimize/close takes over.
    func finishNow() {
        guard !isFinished else { return }
        isFinished = true
        view.isPaused = true
        view.delegate = nil
        panel.orderOut(nil)
        // The owner typically drops its reference to us in here; both window
        // changes land in the same main-thread turn, so nothing flashes.
        withExtendedLifetime(self) { onSettled() }
    }

    private func restOffset(_ spring: Spring) -> SIMD2<Float> {
        let g = Float(Self.gridSize - 1)
        return spring.horizontal ? SIMD2(size.x / g, 0) : SIMD2(0, -size.y / g)
    }

    private func advanceTransform(now: CFTimeInterval) {
        guard case let .transforming(from, to, start, duration) = mode else { return }
        let begin = start ?? now
        if start == nil { mode = .transforming(from: from, to: to, start: begin, duration: duration) }
        let t = Float(min(1, (now - begin) / duration))
        let e = Easing.easeOutCubic(t)
        let frame = CGRect(x: from.minX + (to.minX - from.minX) * CGFloat(e),
                           y: from.minY + (to.minY - from.minY) * CGFloat(e),
                           width: from.width + (to.width - from.width) * CGFloat(e),
                           height: from.height + (to.height - from.height) * CGFloat(e))
        size = SIMD2(Float(frame.width), Float(frame.height))
        let rigid = Self.rigidPositions(for: frame)
        for k in transformAnchor == .corners ? Self.corners : [Self.middleAnchor] {
            positions[k] = rigid[k]
            velocities[k] = .zero
        }
    }

    private func simulate(_ dt: Float) {
        let step = Physics.stepTime
        var remaining = dt
        while remaining > 0 {
            let h = min(Physics.substep, remaining)
            remaining -= h

            var forces = Array(repeating: SIMD2<Float>.zero, count: positions.count)
            stretchSum = 0
            for spring in springs {
                let stretch = 0.5 * (positions[spring.b] - positions[spring.a] - restOffset(spring))
                forces[spring.a] += springK * stretch
                forces[spring.b] -= springK * stretch
                stretchSum += 2 * (abs(stretch.x) + abs(stretch.y))
            }
            velocitySum = 0
            for k in positions.indices where !pinned[k] {
                var accel = forces[k] - friction * velocities[k]
                // A stuck edge holds unless one Compiz step's worth of pull
                // (in pt per step) beats its escape speed; then it jumps
                // free by twice that, as objectRelease*Edge does.
                if let line = snapX[k] {
                    let pull = accel.x * step * step
                    if abs(pull) > escapeVelocity[k] {
                        snapX[k] = nil
                        positions[k].x += pull * 2
                        velocities[k].x = pull / step
                    } else {
                        positions[k].x = line
                        velocities[k].x = 0
                        accel.x = 0
                    }
                }
                if let line = snapY[k] {
                    let pull = accel.y * step * step
                    if abs(pull) > escapeVelocity[k] {
                        snapY[k] = nil
                        positions[k].y += pull * 2
                        velocities[k].y = pull / step
                    } else {
                        positions[k].y = line
                        velocities[k].y = 0
                        accel.y = 0
                    }
                }
                velocities[k] += accel * h
                positions[k] += velocities[k] * h
                if snapTargets != nil { attract(k, h: h) }
                velocitySum += abs(velocities[k].x) + abs(velocities[k].y)
            }
        }
    }

    /// Compiz's edge attraction (modelStepObject): an edge mass moving
    /// toward its next edge within 25 pt is pulled in, and sticks once it
    /// crosses it. North/south (and west/east) exclude each other.
    private func attract(_ k: Int, h: Float) {
        guard let targets = snapTargets else { return }
        let g = Self.gridSize
        let column = k % g, row = k / g
        let step = Physics.stepTime
        let p = positions[k]
        let snappedWest = (0..<g).contains { snapX[$0 * g] != nil }
        let snappedEast = (0..<g).contains { snapX[$0 * g + g - 1] != nil }
        let snappedNorth = (0..<g).contains { snapY[$0] != nil }
        let snappedSouth = (0..<g).contains { snapY[(g - 1) * g + $0] != nil }

        if snapX[k] == nil, column == 0 || column == g - 1 {
            let west = column == 0
            if west ? !snappedEast : !snappedWest {
                let candidates = targets.vertical.filter { $0.minY <= p.y && p.y <= $0.maxY }
                let line = west ? candidates.map(\.x).filter { $0 <= p.x + 0.5 }.max()
                                : candidates.map(\.x).filter { $0 >= p.x - 0.5 }.min()
                if let line {
                    let attractAt = west ? line + Physics.edgeDistance : line - Physics.edgeDistance
                    let toward = west ? velocities[k].x < 0 && p.x < attractAt : velocities[k].x > 0 && p.x > attractAt
                    if toward {
                        if west ? p.x < line : p.x > line {
                            snapX[k] = line
                            positions[k].x = line
                            velocities[k].x = 0
                        } else {
                            velocities[k].x -= (attractAt - p.x) / step * (h / step)
                        }
                    }
                }
            }
        }
        if snapY[k] == nil, row == 0 || row == g - 1 {
            let north = row == 0 // the top row; screen y grows upward
            if north ? !snappedSouth : !snappedNorth {
                let candidates = targets.horizontal.filter { $0.minX <= p.x && p.x <= $0.maxX }
                let line = north ? candidates.map(\.y).filter { $0 >= p.y - 0.5 }.min()
                                 : candidates.map(\.y).filter { $0 <= p.y + 0.5 }.max()
                if let line {
                    let attractAt = north ? line - Physics.edgeDistance : line + Physics.edgeDistance
                    let toward = north ? velocities[k].y > 0 && p.y > attractAt : velocities[k].y < 0 && p.y < attractAt
                    if toward {
                        if north ? p.y > line : p.y < line {
                            snapY[k] = line
                            positions[k].y = line
                            velocities[k].y = 0
                        } else {
                            velocities[k].y -= (attractAt - p.y) / step * (h / step)
                        }
                    }
                }
            }
        }
    }

    private func isSettled(now: CFTimeInterval) -> Bool {
        let resting = velocitySum < Physics.restVelocity && stretchSum < restStretch
        switch mode {
        case .dragging:
            return false
        case let .released(since):
            return resting || now - since > Physics.maxSettleTime
        case let .transforming(_, _, start, duration):
            guard let start, now - start >= duration else { return false }
            return resting || now - start - duration > Physics.maxSettleTime
        }
    }

    // MARK: - Rendering

    /// The bicubic Bézier patch through the 16 masses, at render-grid (i, j).
    private func patchPoint(_ i: Int, _ j: Int) -> SIMD2<Float> {
        let bu = bernsteinU[i]
        let bv = bernsteinV[j]
        var p = SIMD2<Float>.zero
        for row in 0..<4 {
            let rowPoint = positions[row * 4] * bu[0] + positions[row * 4 + 1] * bu[1]
                + positions[row * 4 + 2] * bu[2] + positions[row * 4 + 3] * bu[3]
            p += rowPoint * bv[row]
        }
        return p
    }

    private func ndc(_ p: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2((p.x - Float(canvas.minX)) / Float(canvas.width) * 2 - 1,
              (p.y - Float(canvas.minY)) / Float(canvas.height) * 2 - 1)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !isFinished else { return }

        let now = CACurrentMediaTime()
        let dt = lastTime.map { Float(min(now - $0, 1.0 / 20.0)) } ?? 0
        lastTime = now
        advanceTransform(now: now)
        // Compiz also lowers a stuck edge's escape speed once the window is
        // let go while still stretched (modelReduceEdgeEscapeVelocity).
        // Ported as is, the edge came loose at once and the window's swing
        // carried it past the edge it had just snapped to, so that step is
        // left out: a snapped edge holds unless pulled hard.
        simulate(dt)

        if hasRenderedFirstFrame && isSettled(now: now) {
            finishNow()
            return
        }

        let columns = renderColumns, rows = renderRows
        let margin = Shadow.margin
        var meshVertices: [SIMD4<Float>] = []
        var shadowVertices: [SIMD4<Float>] = []
        meshVertices.reserveCapacity(columns * rows)
        shadowVertices.reserveCapacity(columns * rows)
        for j in 0..<rows {
            for i in 0..<columns {
                let u = Float(i) / Float(columns - 1)
                let v = Float(j) / Float(rows - 1)
                let point = patchPoint(i, j)
                let p = ndc(point)
                meshVertices.append(SIMD4(p.x, p.y, u, v))

                // The shadow follows the same patch, pushed out past the
                // window's edges by `margin` and dropped a little; its "uv"
                // is in points from the window's top-left.
                let outward = SIMD2<Float>((u * 2 - 1) * margin, (1 - v * 2) * margin)
                let s = ndc(point + outward - SIMD2(0, Shadow.drop))
                shadowVertices.append(SIMD4(s.x, s.y, u * (size.x + 2 * margin) - margin,
                                            v * (size.y + 2 * margin) - margin))
            }
        }

        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let device = view.device,
              let meshBuffer = device.makeBuffer(bytes: meshVertices,
                                                 length: meshVertices.count * MemoryLayout<SIMD4<Float>>.stride),
              let shadowBuffer = device.makeBuffer(bytes: shadowVertices,
                                                   length: shadowVertices.count * MemoryLayout<SIMD4<Float>>.stride),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }

        var shadow = ShadowParams(size: size, radius: cornerRadius, margin: margin, opacity: Shadow.opacity)
        encoder.setRenderPipelineState(shadowPipeline)
        encoder.setVertexBuffer(shadowBuffer, offset: 0, index: 0)
        encoder.setFragmentBytes(&shadow, length: MemoryLayout<ShadowParams>.stride, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                      indexBuffer: indexBuffer, indexBufferOffset: 0)

        encoder.setRenderPipelineState(meshPipeline)
        encoder.setVertexBuffer(meshBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                      indexBuffer: indexBuffer, indexBufferOffset: 0)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        if !hasRenderedFirstFrame {
            commandBuffer.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, !self.hasRenderedFirstFrame, !self.isFinished else { return }
                    self.hasRenderedFirstFrame = true
                    self.onReady()
                }
            }
        }
        commandBuffer.commit()
    }
}
