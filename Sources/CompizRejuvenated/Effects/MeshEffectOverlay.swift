import AppKit
import MetalKit
import QuartzCore

/// Plays a `MeshEffect` (Magic Lamp, Airplane, Curved Fold, Zoom, Glide,
/// Sidekick): the captured window is drawn on a grid that the effect moves
/// in 3D, projected with perspective, in a click-through overlay covering
/// the window's whole screen — these effects travel well past the window's
/// own frame.
///
/// Same sequencing as `OverlayWindow`: the first frame is drawn at progress
/// 0 (the window exactly in place for a close, nothing for an open) and
/// `onReady` fires once it's on screen; only then does the clock start.
final class MeshEffectOverlay: NSObject, MTKViewDelegate {
    private static var active: Set<MeshEffectOverlay> = []

    private let effect: MeshAnimation
    private var context: MeshEffect.Context
    private let reversed: Bool
    private let followsPointer: Bool
    private let panel: NSPanel
    private let view: MTKView
    private let canvas: CGRect
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private let texture: MTLTexture
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let duration: TimeInterval
    private let onReady: (() -> Void)?
    private let onComplete: (() -> Void)?
    private var startTime: CFTimeInterval?
    private var finished = false

    /// - Parameters:
    ///   - frame: the window's frame, screen coordinates.
    ///   - backdrop: what's behind the window, drawn under the effect over
    ///     the window's rect (see `OverlayWindow.play`).
    ///   - reversed: play a close effect backwards, to open a window.
    ///   - followsPointer: keep `Context.pointer` on the live cursor.
    static func play(_ effect: MeshAnimation, image: CGImage, frame: CGRect, duration: TimeInterval,
                     tuning: MeshEffect.Tuning, backdrop: CGImage? = nil,
                     reversed: Bool = false, followsPointer: Bool = false,
                     onReady: (() -> Void)? = nil, onComplete: (() -> Void)? = nil) {
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.main
        guard let screen,
              let overlay = MeshEffectOverlay(effect: effect, image: image, frame: frame, screen: screen,
                                              duration: duration, tuning: tuning, backdrop: backdrop,
                                              reversed: reversed, followsPointer: followsPointer,
                                              onReady: onReady, onComplete: onComplete) else {
            NSLog("Compiz Rejuvenated: couldn't start mesh effect, skipping")
            onReady?()
            onComplete?()
            return
        }
        active.insert(overlay)
    }

    private init?(effect: MeshAnimation, image: CGImage, frame: CGRect, screen: NSScreen, duration: TimeInterval,
                  tuning: MeshEffect.Tuning, backdrop: CGImage?, reversed: Bool, followsPointer: Bool,
                  onReady: (() -> Void)?, onComplete: (() -> Void)?) {
        guard let device = MetalContext.device, let library = MetalContext.library,
              let commandQueue = device.makeCommandQueue(),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
                  .SRGB: false, .generateMipmaps: false
              ]) else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "effectMeshVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "effectMeshFragment")
        descriptor.depthAttachmentPixelFormat = .depth32Float
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil,
              let color = descriptor.colorAttachments[0] else { return nil }
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        let context = MeshEffect.Context(frame: frame, screen: screen.visibleFrame, pointer: NSEvent.mouseLocation,
                                         tuning: tuning, display: screen.frame, opening: reversed)
        let indices = effect.indices(context: context)
        guard !indices.isEmpty,
              let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride,
                                                  options: .storageModeShared) else { return nil }

        self.effect = effect
        self.context = context
        self.reversed = reversed
        self.followsPointer = followsPointer
        self.canvas = screen.frame
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.depthState = depthState
        self.sampler = sampler
        self.texture = texture
        self.indexBuffer = indexBuffer
        self.indexCount = indices.count
        self.duration = max(0.05, duration)
        self.onReady = onReady
        self.onComplete = onComplete

        panel = OverlayWindow.makePanel(frame: screen.frame)
        view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
        (view.layer as? CAMetalLayer)?.isOpaque = false
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.clearDepth = 1
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.preferredFramesPerSecond = screen.maximumFramesPerSecond

        super.init()

        view.delegate = self
        panel.contentView = OverlayWindow.contentView(canvas: screen.frame, metalView: view,
                                                      backdrop: backdrop.map { ($0, frame) })
        panel.orderFrontRegardless()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !finished else { return }
        let progress = startTime.map { Float(min(1, (CACurrentMediaTime() - $0) / duration)) } ?? 0
        if followsPointer { context.pointer = NSEvent.mouseLocation }

        let vertices = effect.vertices(t: reversed ? 1 - progress : progress, context: context, canvas: canvas)
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let device = view.device,
              let vertexBuffer = device.makeBuffer(bytes: vertices,
                                                   length: vertices.count * MemoryLayout<MeshVertex>.stride),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                      indexBuffer: indexBuffer, indexBufferOffset: 0)
        encoder.endEncoding()
        commandBuffer.present(drawable)

        let isLastFrame = startTime != nil && progress >= 1
        commandBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.finished else { return }
                if self.startTime == nil {
                    self.onReady?()
                    self.startTime = CACurrentMediaTime()
                } else if isLastFrame {
                    self.finish()
                }
            }
        }
        commandBuffer.commit()
    }

    private func finish() {
        finished = true
        onComplete?()
        view.isPaused = true
        view.delegate = nil
        panel.orderOut(nil)
        MeshEffectOverlay.active.remove(self)
    }
}
