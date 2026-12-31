// Contains code ported from Compiz's animation plugins: GPL-2.0-or-later,
// (C) 2006 Erkin Bahceci and others. See THIRD_PARTY_NOTICES.md.

import AppKit
import MetalKit
import QuartzCore

/// One vertex of a particle-effect quad (see `particleVertex` in
/// ShaderSource.swift): clip-space position, the quad's own uv, colour.
struct ParticleVertex {
    var position: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
}

/// "Burn (Compiz)": a port of Compiz's Burn animation (compiz-plugins-extra,
/// animationaddon/burn.c and particle.c). A straight burn line sweeps across
/// the window and cuts it away; a particle system spawns sparks along the
/// line that rise, drift back and forth and fade, drawn additively so that
/// overlapping sparks glow, each darkening what's under it a little first.
/// Smoke is an optional second, alpha-blended particle system.
///
/// Formulas, constants and defaults follow the Compiz source, including its
/// fixed 30 ms simulation step (`time_step_intense`). Positions only advance
/// per step, not per second, so the step is kept and frames in between are
/// interpolated. Units are points where Compiz uses pixels.
final class ParticleBurnOverlay: NSObject, MTKViewDelegate {
    enum Direction: Int {
        case down, up, left, right, random, automatic
    }

    enum Mode {
        /// animationaddon's Burn: a straight line sweeps the window away.
        case burn
        /// animationplus's Bonanza: a ring of fire opens a hole from the
        /// centre out.
        case bonanza
    }

    struct Options {
        var mode = Mode.burn
        var particles = 1000
        var size: Float = 5
        var slowdown: Float = 0.5
        var life: Float = 0.7
        var color = SIMD3<Float>(1, 0.2, 0.02)
        var direction = Direction.down
        var constantSpeed = false
        var smoke = false
        var mystical = false
        /// Bonanza: where the ring of fire starts, as an index into
        /// `bonanzaOrigins` (0, the centre, is Compiz's own behaviour).
        var bonanzaOrigin = 0
    }

    /// Bonanza's "Fire starts at" choices, in order. `nil` is the cursor.
    static let bonanzaOrigins: [(name: String, uv: SIMD2<Float>?)] = [
        ("Centre", SIMD2(0.5, 0.5)), ("Cursor", nil),
        ("Top", SIMD2(0.5, 0)), ("Bottom", SIMD2(0.5, 1)), ("Left", SIMD2(0, 0.5)), ("Right", SIMD2(1, 0.5)),
        ("Top left", SIMD2(0, 0)), ("Top right", SIMD2(1, 0)), ("Bottom left", SIMD2(0, 1)), ("Bottom right", SIMD2(1, 1)),
    ]

    private struct Particle {
        var life: Float = 0
        var fade: Float = 0
        var width: Float = 0
        var height: Float = 0
        var wMod: Float = 0
        var hMod: Float = 0
        var x: Float = 0, y: Float = 0
        var xo: Float = 0
        var xi: Float = 0, yi: Float = 0
        var xg: Float = 0, yg: Float = 0
        var color = SIMD4<Float>(0, 0, 0, 0)
        // State at the previous step, for interpolating between steps.
        var lastX: Float = 0, lastY: Float = 0, lastLife: Float = 0
    }

    private struct System {
        var particles: [Particle]
        var slowdown: Float
        var darken: Float
    }

    private static var active: Set<ParticleBurnOverlay> = []

    /// Compiz steps Burn at time_step_intense (30 ms) and Bonanza at the
    /// ordinary time_step (10 ms).
    private let timeStep: Float
    private let options: Options
    private let reversed: Bool
    /// Bonanza's ring centre, window-local (y down), and the radius at
    /// which it has swallowed the whole window.
    private let ringCenter: SIMD2<Float>
    private let ringMaxRadius: Float
    private let direction: Direction
    private let frame: CGRect
    private let canvas: CGRect
    private let panel: NSPanel
    private let view: MTKView
    private let commandQueue: MTLCommandQueue
    private let windowPipeline: MTLRenderPipelineState
    private let darkenPipeline: MTLRenderPipelineState
    private let firePipeline: MTLRenderPipelineState
    private let smokePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let texture: MTLTexture
    private let onReady: (() -> Void)?
    private let onComplete: (() -> Void)?

    private var smoke: System
    private var fire: System
    private let totalTime: Float  // ms
    private var remainingTime: Float
    private var burned: Float = 0 // Compiz's `new`: how far the line has swept, 0...1
    private var lastFrameTime: CFTimeInterval?
    private var accumulated: Float = 0 // ms since the last step
    private var startTime: CFTimeInterval?
    private var finished = false

    private var width: Float { Float(frame.width) }
    private var height: Float { Float(frame.height) }

    /// - reversed: play it backwards to open a window, as Compiz does.
    static func play(image: CGImage, frame: CGRect, duration: TimeInterval, options: Options, reversed: Bool = false,
                     onReady: (() -> Void)? = nil, onComplete: (() -> Void)? = nil) {
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.main
        guard let screen,
              let overlay = ParticleBurnOverlay(image: image, frame: frame, screen: screen, duration: duration,
                                                options: options, reversed: reversed,
                                                onReady: onReady, onComplete: onComplete) else {
            NSLog("Compiz Ultron: couldn't start particle burn, skipping")
            onReady?()
            onComplete?()
            return
        }
        active.insert(overlay)
    }

    private init?(image: CGImage, frame: CGRect, screen: NSScreen, duration: TimeInterval, options: Options,
                  reversed: Bool, onReady: (() -> Void)?, onComplete: (() -> Void)?) {
        guard let device = MetalContext.device, let library = MetalContext.library,
              let commandQueue = device.makeCommandQueue(),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
                  .SRGB: false, .generateMipmaps: false
              ]) else {
            return nil
        }

        func pipeline(_ fragment: String, rgb: (MTLBlendFactor, MTLBlendFactor),
                      alpha: (MTLBlendFactor, MTLBlendFactor)) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "particleVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil,
                  let color = descriptor.colorAttachments[0] else { return nil }
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = rgb.0
            color.destinationRGBBlendFactor = rgb.1
            color.sourceAlphaBlendFactor = alpha.0
            color.destinationAlphaBlendFactor = alpha.1
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        // The output is premultiplied. Compiz's darken pass is
        // glBlendFunc(GL_ZERO, GL_ONE_MINUS_SRC_ALPHA): here it darkens the
        // colour but leaves coverage alone, so the window chars rather than
        // turning see-through. Fire is (GL_SRC_ALPHA, GL_ONE): pure light
        // added on top, which over the desktop needs no coverage of its own.
        let windowFragment = options.mode == .bonanza ? "particleWindowHoleFragment" : "particleWindowFragment"
        guard let windowPipeline = pipeline(windowFragment, rgb: (.one, .oneMinusSourceAlpha),
                                            alpha: (.one, .oneMinusSourceAlpha)),
              let darkenPipeline = pipeline("particleSpriteFragment", rgb: (.zero, .oneMinusSourceAlpha),
                                            alpha: (.zero, .one)),
              let firePipeline = pipeline("particleSpriteFragment", rgb: (.sourceAlpha, .one),
                                          alpha: (.zero, .one)),
              let smokePipeline = pipeline("particleSpriteFragment", rgb: (.sourceAlpha, .oneMinusSourceAlpha),
                                           alpha: (.one, .oneMinusSourceAlpha)) else {
            return nil
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        self.options = options
        self.reversed = reversed
        let originIndex = min(max(options.bonanzaOrigin, 0), Self.bonanzaOrigins.count - 1)
        // The cursor (where the close was clicked), as Incinerate starts.
        let uv = Self.bonanzaOrigins[originIndex].uv ?? OverlayWindow.ignitionPoint(in: frame)
        let size = SIMD2<Float>(Float(frame.width), Float(frame.height))
        ringCenter = uv * size
        if originIndex == 0 {
            // Compiz: half the window's diagonal.
            ringMaxRadius = sqrt(pow(Float(Int(size.y) / 2), 2) + pow(Float(Int(size.x) / 2), 2))
        } else {
            // Far enough to reach the farthest corner.
            let corners = [SIMD2<Float>(0, 0), SIMD2(size.x, 0), SIMD2(0, size.y), size]
            ringMaxRadius = corners.map { simd_distance($0, uv * size) }.max() ?? 0
        }
        timeStep = options.mode == .bonanza ? 10 : 30
        burned = reversed ? 1 : 0
        switch options.direction {
        case .random: direction = [.down, .up, .left, .right].randomElement()!
        // Compiz resolves Automatic toward where the window is going, which
        // only means something for minimize; a close burns downward.
        case .automatic: direction = .down
        default: direction = options.direction
        }
        self.frame = frame
        canvas = screen.frame
        self.commandQueue = commandQueue
        self.windowPipeline = windowPipeline
        self.darkenPipeline = darkenPipeline
        self.firePipeline = firePipeline
        self.smokePipeline = smokePipeline
        self.sampler = sampler
        self.texture = texture
        self.onReady = onReady
        self.onComplete = onComplete

        // fxBurnInit / fxBonanzaInit: the first system gets a tenth of the
        // particles, alpha-blended (Burn's smoke; Bonanza's fire, slowdown
        // 0.125); the second, additive, darkens what's under it by half
        // (Burn's fire; unused by Bonanza).
        smoke = System(particles: Array(repeating: Particle(), count: max(1, options.particles / 10)),
                       slowdown: options.mode == .bonanza ? 0.125 : options.slowdown / 2, darken: 0)
        fire = System(particles: Array(repeating: Particle(), count: options.mode == .bonanza ? 0 : options.particles),
                      slowdown: options.slowdown, darken: 0.5)
        var total = Float(max(0.1, duration)) * 1000
        if options.constantSpeed { total *= Float(frame.height) / 500 }
        totalTime = max(total, timeStep * 2)
        remainingTime = totalTime

        panel = OverlayWindow.makePanel(frame: screen.frame)
        view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
        (view.layer as? CAMetalLayer)?.isOpaque = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.preferredFramesPerSecond = screen.maximumFramesPerSecond

        super.init()

        view.delegate = self
        panel.contentView = OverlayWindow.contentView(canvas: screen.frame, metalView: view, backdrop: nil)
        panel.orderFrontRegardless()
    }

    // MARK: - Simulation (burn.c, particle.c)

    /// Compiz's `rVal`: `(random() & 0xff) / 255.0`.
    private func rVal() -> Float { Float(UInt8.random(in: 0...255)) / 255 }

    /// fxBurnAnimStep: advance the line one step, spawn along it, update.
    private func step() {
        let ts = timeStep
        let old = 1 - remainingTime / (totalTime - ts)
        remainingTime = max(0, remainingTime - ts)
        var new = min(1, 1 - remainingTime / (totalTime - ts))
        let stepSize = new - old
        // Opening runs the same step backwards (after the step size).
        if reversed { new = 1 - new }
        burned = new

        if options.mode == .bonanza {
            if remainingTime > 0 { genBonanzaFire(radius: new * ringMaxRadius) }
            update(&smoke, time: ts)
            return
        }

        if remainingTime > 0 {
            let w = width, h = height
            switch direction {
            case .up:
                genNewSmoke(x0: 0, y0: (1 - new) * h, width: w, height: 1, size: w / 40)
                genNewFire(x0: 0, y0: (1 - new) * h, width: w, height: stepSize * h, size: w / 40)
            case .left:
                genNewSmoke(x0: (1 - new) * w, y0: 0, width: stepSize * w, height: h, size: h / 40)
                genNewFire(x0: (1 - new) * w, y0: 0, width: stepSize * w, height: h, size: h / 40)
            case .right:
                genNewSmoke(x0: new * w, y0: 0, width: stepSize * w, height: h, size: h / 40)
                genNewFire(x0: new * w, y0: 0, width: stepSize * w, height: h, size: h / 40)
            default:
                genNewSmoke(x0: 0, y0: new * h, width: w, height: 1, size: w / 40)
                genNewFire(x0: 0, y0: new * h, width: w, height: stepSize * h, size: w / 40)
            }

            if options.smoke {
                let pull = w / 40
                for i in smoke.particles.indices {
                    smoke.particles[i].xg = smoke.particles[i].x < smoke.particles[i].xo ? pull : -pull
                }
            }
            for i in fire.particles.indices {
                fire.particles[i].xg = fire.particles[i].x < fire.particles[i].xo ? 1 : -1
            }
        }

        update(&smoke, time: ts)
        update(&fire, time: ts)
    }

    /// fxBurnGenNewFire.
    private func genNewFire(x0: Float, y0: Float, width: Float, height: Float, size: Float) {
        let fireLife = options.life
        let fireLifeNeg = 1 - fireLife
        let fadeExtra = 0.2 * (1.01 - fireLife)
        let count = fire.particles.count
        var maxNew = Int(Float(count) * (timeStep / 50) * (1.05 - fireLife))
        maxNew = min(maxNew, count / 5)

        let c = options.color
        let c2 = c / 1.7
        let partW = options.size
        let partH = partW * 1.5

        for i in fire.particles.indices {
            guard maxNew > 0 else { break }
            if fire.particles[i].life > 0 {
                fire.particles[i].xg = fire.particles[i].x < fire.particles[i].xo ? 1 : -1
                continue
            }
            var p = Particle()
            p.life = 1
            p.fade = rVal() * fireLifeNeg + fadeExtra
            p.width = partW
            p.height = partH
            let mod = size * rVal()
            p.wMod = mod
            p.hMod = mod
            p.x = x0 + (width > 1 ? rVal() * width : 0)
            p.y = y0 + (height > 1 ? rVal() * height : 0)
            p.xo = p.x
            p.xi = rVal() * 20 - 10
            p.yi = rVal() * 20 - 15
            if options.mystical {
                p.color = SIMD4(rVal(), rVal(), rVal(), 1)
            } else {
                p.color = SIMD4(c.x - rVal() * c2.x, c.y - rVal() * c2.y, c.z - rVal() * c2.z, 1)
            }
            p.xg = -1
            p.yg = -3
            p.lastX = p.x
            p.lastY = p.y
            p.lastLife = p.life
            fire.particles[i] = p
            maxNew -= 1
        }
    }

    /// fxBurnGenNewSmoke.
    private func genNewSmoke(x0: Float, y0: Float, width: Float, height: Float, size: Float) {
        guard options.smoke else { return }
        let fireLife = options.life
        let fireLifeNeg = 1 - fireLife
        let fadeExtra = 0.2 * (1.01 - fireLife)
        let count = smoke.particles.count
        var maxNew = min(count, Int(Float(count) * (timeStep / 50) * (1.05 - fireLife)))
        let partSize = options.size * size * 5

        for i in smoke.particles.indices {
            guard maxNew > 0 else { break }
            guard smoke.particles[i].life <= 0 else { continue }
            var p = Particle()
            p.life = 1
            p.fade = rVal() * fireLifeNeg + fadeExtra
            p.width = partSize
            p.height = partSize
            p.wMod = -0.8
            p.hMod = -0.8
            p.x = x0 + (width > 1 ? rVal() * width : 0)
            p.y = y0 + (height > 1 ? rVal() * height : 0)
            p.xo = p.x
            p.xi = rVal() * 20 - 10
            p.yi = (rVal() + 0.2) * -size
            let grey = rVal() / 4
            p.color = SIMD4(grey, grey, grey, 0.5 + rVal() / 2)
            p.xg = -size
            p.yg = -size
            p.lastX = p.x
            p.lastY = p.y
            p.lastLife = p.life
            smoke.particles[i] = p
            maxNew -= 1
        }
    }

    /// fxBonanzaGenFire: particles respawn on the ring around the window's
    /// centre, walking round it as they're reused.
    private func genBonanzaFire(radius: Float) {
        let fireLife = options.life
        let fireLifeNeg = 1 - fireLife
        let fadeExtra = 0.2 * (1.01 - fireLife)
        let count = smoke.particles.count
        var maxNew = Int(Float(count) * (timeStep / 50) * (1.05 - fireLife))
        let c = options.color
        let c2 = c / 1.7
        let inc = 2 * Float.pi / Float(count)
        let partW = options.size, partH = options.size * 1.5
        let size = width / 40
        let cx = ringCenter.x, cy = ringCenter.y
        // From the centre (Compiz) points past the window's edge are
        // clamped onto it; from anywhere else most of the ring can lie
        // outside, so those spots are skipped rather than piling sparks
        // along the edge.
        let clampsToEdge = options.bonanzaOrigin == 0
        var deg: Float = 0
        for i in smoke.particles.indices {
            guard maxNew > 0 else { break }
            deg += inc
            guard smoke.particles[i].life <= 0 else {
                smoke.particles[i].xg = smoke.particles[i].x < smoke.particles[i].xo ? 1 : -1
                continue
            }
            var spawnX = cx + radius * cos(deg)
            var spawnY = cy + radius * sin(deg)
            if clampsToEdge {
                spawnX = min(max(spawnX, 0), width)
                spawnY = min(max(spawnY, 0), height)
            } else if spawnX < 0 || spawnX > width || spawnY < 0 || spawnY > height {
                continue
            }
            var p = Particle()
            let r = rVal()
            p.life = 1
            p.fade = r * fireLifeNeg + fadeExtra
            p.width = partW
            p.height = partH
            p.wMod = size * r
            p.hMod = size * r
            p.x = spawnX
            p.y = spawnY
            p.xo = p.x
            p.xi = rVal() * 20 - 10
            p.yi = rVal() * 20 - 15
            if options.mystical {
                p.color = SIMD4(rVal(), rVal(), rVal(), 1)
            } else {
                p.color = SIMD4(c.x - rVal() * c2.x, c.y - rVal() * c2.y, c.z - rVal() * c2.z, 1)
            }
            p.xg = -1
            p.yg = -3
            p.lastX = p.x
            p.lastY = p.y
            p.lastLife = p.life
            smoke.particles[i] = p
            maxNew -= 1
        }
    }

    /// updateParticles. Below 990 ms a step, Compiz's slowdown term is
    /// always `slowdown * 10`.
    private func update(_ system: inout System, time: Float) {
        let speed = time / 50
        let slowdown = system.slowdown * (1 - max(0.99, time / 1000)) * 1000
        for i in system.particles.indices where system.particles[i].life > 0 {
            var p = system.particles[i]
            p.lastX = p.x
            p.lastY = p.y
            p.lastLife = p.life
            p.x += p.xi / slowdown
            p.y += p.yi / slowdown
            p.xi += p.xg * speed
            p.yi += p.yg * speed
            p.life -= p.fade * speed
            system.particles[i] = p
        }
    }

    private var hasLiveParticles: Bool {
        fire.particles.contains { $0.life > 0 } || smoke.particles.contains { $0.life > 0 }
    }

    // MARK: - Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !finished else { return }
        let now = CACurrentMediaTime()
        if startTime != nil, let last = lastFrameTime {
            accumulated += Float(now - last) * 1000
            var steps = 0
            while accumulated >= timeStep, steps < 30 {
                step()
                accumulated -= timeStep
                steps += 1
            }
            accumulated = min(accumulated, timeStep)
        }
        if startTime != nil { lastFrameTime = now }
        let blend = accumulated / timeStep

        var windowVertices: [ParticleVertex] = []
        appendWindow(to: &windowVertices)
        var smokeDarken: [ParticleVertex] = [], smokeSprites: [ParticleVertex] = []
        appendParticles(of: smoke, blend: blend, darken: &smokeDarken, sprites: &smokeSprites)
        var fireDarken: [ParticleVertex] = [], fireSprites: [ParticleVertex] = []
        appendParticles(of: fire, blend: blend, darken: &fireDarken, sprites: &fireSprites)

        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let device = view.device,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }
        // Compiz's order: the window, then each particle system (smoke,
        // then fire), each as a darken pass followed by its particles.
        func drawQuads(_ vertices: [ParticleVertex], with pipeline: MTLRenderPipelineState) {
            guard !vertices.isEmpty,
                  let buffer = device.makeBuffer(bytes: vertices,
                                                 length: vertices.count * MemoryLayout<ParticleVertex>.stride) else {
                return
            }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
        }
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        drawQuads(windowVertices, with: windowPipeline)
        drawQuads(smokeDarken, with: darkenPipeline)
        drawQuads(smokeSprites, with: smokePipeline)
        drawQuads(fireDarken, with: darkenPipeline)
        drawQuads(fireSprites, with: firePipeline)
        encoder.endEncoding()
        commandBuffer.present(drawable)

        let isDone = startTime != nil && remainingTime <= 0 && !hasLiveParticles
        let timedOut = startTime.map { now - $0 > Double(totalTime) / 1000 + 4 } ?? false
        commandBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.finished else { return }
                if self.startTime == nil {
                    self.onReady?()
                    self.startTime = CACurrentMediaTime()
                    self.lastFrameTime = self.startTime
                } else if isDone || timedOut {
                    self.finish()
                }
            }
        }
        commandBuffer.commit()
    }

    /// Window-local, y-down points → clip space.
    private func clip(_ x: Float, _ y: Float) -> SIMD2<Float> {
        let sx = Float(frame.minX - canvas.minX) + x
        let sy = Float(frame.maxY - canvas.minY) - y
        return SIMD2(sx / Float(canvas.width) * 2 - 1, sy / Float(canvas.height) * 2 - 1)
    }

    private func appendQuad(to vertices: inout [ParticleVertex], minX: Float, minY: Float, maxX: Float, maxY: Float,
                            uvMin: SIMD2<Float> = .zero, uvMax: SIMD2<Float> = .one, color: SIMD4<Float>) {
        let a = ParticleVertex(position: clip(minX, minY), uv: uvMin, color: color)
        let b = ParticleVertex(position: clip(maxX, minY), uv: SIMD2(uvMax.x, uvMin.y), color: color)
        let c = ParticleVertex(position: clip(maxX, maxY), uv: uvMax, color: color)
        let d = ParticleVertex(position: clip(minX, maxY), uv: SIMD2(uvMin.x, uvMax.y), color: color)
        vertices += [a, b, c, a, c, d]
    }

    /// The part of the window the line hasn't reached yet (the clip rects
    /// of fxBurnAnimStep).
    private func appendWindow(to vertices: inout [ParticleVertex]) {
        let w = width, h = height, n = burned
        if options.mode == .bonanza {
            // The whole window; particleWindowHoleFragment cuts the hole,
            // described in the vertex colour: centre (uv), radius / width,
            // height / width.
            guard n < 1 else { return }
            appendQuad(to: &vertices, minX: 0, minY: 0, maxX: w, maxY: h,
                       color: SIMD4(ringCenter.x / w, ringCenter.y / h, n * ringMaxRadius / w, h / w))
            return
        }
        let rect: (Float, Float, Float, Float) // minX, minY, maxX, maxY
        switch direction {
        case .up: rect = (0, 0, w, h - n * h)
        case .right: rect = (n * w, 0, w, h)
        case .left: rect = (0, 0, w - n * w, h)
        default: rect = (0, n * h, w, h)
        }
        guard rect.2 > rect.0, rect.3 > rect.1 else { return }
        appendQuad(to: &vertices, minX: rect.0, minY: rect.1, maxX: rect.2, maxY: rect.3,
                   uvMin: SIMD2(rect.0 / w, rect.1 / h), uvMax: SIMD2(rect.2 / w, rect.3 / h),
                   color: SIMD4(1, 1, 1, 1))
    }

    /// drawParticles: half-size grows or shrinks with life by `w_mod`;
    /// alpha is `life * a`, and the darken pass uses `life * a * darken`.
    private func appendParticles(of system: System, blend: Float,
                                 darken: inout [ParticleVertex], sprites: inout [ParticleVertex]) {
        for p in system.particles where p.life > 0 {
            let x = p.lastX + (p.x - p.lastX) * blend
            let y = p.lastY + (p.y - p.lastY) * blend
            let life = max(0, p.lastLife + (p.life - p.lastLife) * blend)
            var hw = p.width / 2
            var hh = p.height / 2
            hw += hw * p.wMod * life
            hh += hh * p.hMod * life
            let alpha = life * p.color.w
            if system.darken > 0 {
                appendQuad(to: &darken, minX: x - hw, minY: y - hh, maxX: x + hw, maxY: y + hh,
                           color: SIMD4(0, 0, 0, alpha * system.darken))
            }
            appendQuad(to: &sprites, minX: x - hw, minY: y - hh, maxX: x + hw, maxY: y + hh,
                       color: SIMD4(p.color.x, p.color.y, p.color.z, alpha))
        }
    }

    private func finish() {
        finished = true
        onComplete?()
        view.isPaused = true
        view.delegate = nil
        panel.orderOut(nil)
        ParticleBurnOverlay.active.remove(self)
    }
}
