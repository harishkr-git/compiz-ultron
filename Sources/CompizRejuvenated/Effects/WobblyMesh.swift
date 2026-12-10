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
/// - Maximize/restore/minimize: the four corner masses are pinned and slide
///   to the new frame's corners; the body follows through the springs.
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
        case dragging(anchor: Int, anchorStart: SIMD2<Float>, originStart: SIMD2<Float>)
        case released(since: CFTimeInterval)
        case transforming(from: CGRect, to: CGRect, start: CFTimeInterval?, duration: CFTimeInterval)
    }

    private static let gridSize = 4
    private static let corners = [0, 3, 12, 15]
    private static let renderGrid = 20

    private let panel: NSPanel
    private let view: MTKView
    private let commandQueue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let texture: MTLTexture
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let canvas: CGRect
    private let cornerRadius: Float
    private let springs: [Spring]
    private let bernstein: [SIMD4<Float>]

    private var positions: [SIMD2<Float>]
    private var velocities: [SIMD2<Float>]
    private var pinned: [Bool]
    /// The window size the springs currently want (spring rest lengths are
    /// a third of it); changes only while transforming.
    private var size: SIMD2<Float>
    private var mode: Mode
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
    init?(image: CGImage, frame: CGRect, screen: NSScreen, cornerRadius: CGFloat,
          stiffness: Float, friction: Float,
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

        let n = Self.renderGrid
        var indices: [UInt16] = []
        for j in 0..<(n - 1) {
            for i in 0..<(n - 1) {
                let a = UInt16(j * n + i)
                let b = a + 1
                let c = a + UInt16(n)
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

        self.bernstein = (0..<n).map { k in
            let t = Float(k) / Float(n - 1)
            let s = 1 - t
            return SIMD4(s * s * s, 3 * t * s * s, 3 * t * t * s, t * t * t)
        }
        self.springs = springs
        self.springK = stiffness / (Physics.mass * Physics.stepTime * Physics.stepTime)
        self.friction = friction / (Physics.mass * Physics.stepTime)
        self.restStretch = 20 / stiffness
        self.size = SIMD2(Float(frame.width), Float(frame.height))
        self.positions = Self.rigidPositions(for: frame)
        self.velocities = Array(repeating: .zero, count: g * g)
        self.pinned = Array(repeating: false, count: g * g)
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
    func grab(at point: CGPoint, windowOrigin: CGPoint) {
        let p = SIMD2<Float>(Float(point.x), Float(point.y))
        let anchor = positions.indices.min { simd_distance(positions[$0], p) < simd_distance(positions[$1], p) } ?? 0

        pinned = pinned.map { _ in false }
        pinned[anchor] = true
        velocities[anchor] = .zero
        for spring in springs {
            let offset = restOffset(spring)
            if spring.a == anchor { velocities[spring.b] -= offset * Physics.grabKick }
            if spring.b == anchor { velocities[spring.a] += offset * Physics.grabKick }
        }
        mode = .dragging(anchor: anchor, anchorStart: positions[anchor],
                         originStart: SIMD2(Float(windowOrigin.x), Float(windowOrigin.y)))
    }

    /// The real window moved to `origin` (screen coordinates); the pinned
    /// mass moves by the same amount.
    func move(windowOrigin origin: CGPoint) {
        guard case let .dragging(anchor, anchorStart, originStart) = mode else { return }
        positions[anchor] = anchorStart + SIMD2(Float(origin.x), Float(origin.y)) - originStart
    }

    /// The cursor let go. Unlike Compiz, the grabbed mass stays pinned while
    /// the rest wobbles back into shape around it, so the window comes to
    /// rest exactly where it was dropped instead of sliding on with whatever
    /// swing the body still had.
    func release() {
        guard case .dragging = mode else { return }
        mode = .released(since: CACurrentMediaTime())
    }

    /// Slides the four corners from the current frame to `frame` over
    /// `duration` seconds, the body following through the springs.
    func transform(to frame: CGRect, duration: TimeInterval) {
        let from = CGRect(x: CGFloat(positions[0].x), y: CGFloat(positions[12].y),
                          width: CGFloat(size.x), height: CGFloat(size.y))
        pinned = pinned.indices.map { Self.corners.contains($0) }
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
        for k in Self.corners {
            positions[k] = rigid[k]
            velocities[k] = .zero
        }
    }

    private func simulate(_ dt: Float) {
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
                let accel = forces[k] - friction * velocities[k]
                velocities[k] += accel * h
                positions[k] += velocities[k] * h
                velocitySum += abs(velocities[k].x) + abs(velocities[k].y)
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
        let bu = bernstein[i]
        let bv = bernstein[j]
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
        simulate(dt)

        if hasRenderedFirstFrame && isSettled(now: now) {
            finishNow()
            return
        }

        let n = Self.renderGrid
        let margin = Shadow.margin
        var meshVertices: [SIMD4<Float>] = []
        var shadowVertices: [SIMD4<Float>] = []
        meshVertices.reserveCapacity(n * n)
        shadowVertices.reserveCapacity(n * n)
        for j in 0..<n {
            for i in 0..<n {
                let u = Float(i) / Float(n - 1)
                let v = Float(j) / Float(n - 1)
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
