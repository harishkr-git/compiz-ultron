import Foundation
import MetalKit
import QuartzCore
import simd

/// Drives a single overlay window's Metal view: samples the captured window
/// texture, runs the chosen fragment shader with a 0...1 progress value over
/// `duration` seconds, then calls `onFinished` exactly once.
///
/// The animation clock does not start at init — it starts when `start()` is
/// called. Until then every frame renders at progress 0, which by
/// construction of every shader here is pixel-identical (close effects) or
/// fully transparent (open effects) — i.e. exactly what's needed to sit
/// underneath/over the real window with zero visible seam while the caller
/// swaps the real window's visibility, then kicks off the actual animation.
final class EffectRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let samplerState: MTLSamplerState
    private let texture: MTLTexture
    /// A second texture some shaders read at index 1 (Matrix's letters).
    private let extraTexture: MTLTexture?
    private let duration: TimeInterval
    private let seed: Float
    /// Given the current progress, returns where the real window currently
    /// is within the canvas's normalized UV space. Constant for open/close
    /// effects; for a maximize/minimize glide this is what actually moves
    /// the window's rect from its start frame to its end frame over time.
    private let windowRect: (Float) -> (origin: SIMD2<Float>, size: SIMD2<Float>)
    private let startPos: SIMD2<Float>
    private let aspect: Float
    private let tuning: ShaderTuning
    private var startTime: CFTimeInterval?
    private var finished = false
    private let onFinished: () -> Void

    /// True once at least one frame has actually been presented — the
    /// earliest safe moment to swap the real window's visibility.
    private(set) var hasRenderedFirstFrame = false
    var onFirstFrameRendered: (() -> Void)?

    func start() {
        guard startTime == nil else { return }
        startTime = CACurrentMediaTime()
    }

    init?(device: MTLDevice,
          library: MTLLibrary,
          fragmentFunctionName: String,
          texture: MTLTexture,
          duration: TimeInterval,
          windowRect: @escaping (Float) -> (origin: SIMD2<Float>, size: SIMD2<Float>),
          startPos: SIMD2<Float>,
          aspect: Float,
          tuning: ShaderTuning,
          onFinished: @escaping () -> Void) {
        guard let commandQueue = device.makeCommandQueue(),
              let vertexFunction = library.makeFunction(name: "effectVertex"),
              let fragmentFunction = library.makeFunction(name: fragmentFunctionName) else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        // Premultiplied-alpha blending: the shaders output premultiplied color.
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let samplerState = device.makeSamplerState(descriptor: samplerDescriptor) else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.pipelineState = pipelineState
        self.samplerState = samplerState
        self.texture = texture
        if fragmentFunctionName == "matrixFragment" {
            extraTexture = MatrixFont.texture(device: device)
        } else if let name = tuning.auxTextureName {
            extraTexture = BMWTextures.texture(named: name, device: device)
        } else {
            extraTexture = nil
        }
        self.duration = max(0.05, duration)
        self.seed = Float.random(in: 0...1000)
        self.windowRect = windowRect
        self.startPos = startPos
        self.aspect = aspect
        self.tuning = tuning
        self.onFinished = onFinished
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !finished else { return }

        let progress: Float
        if let startTime {
            progress = Float(min(1.0, (CACurrentMediaTime() - startTime) / duration))
        } else {
            progress = 0
        }

        guard let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        let (origin, size) = windowRect(progress)
        var uniforms = EffectUniforms(
            progress: progress,
            seed: seed,
            windowOrigin: origin,
            windowSize: size,
            startPos: tuning.startPosition?() ?? startPos,
            aspect: aspect,
            params0: tuning.params0,
            params1: tuning.params1,
            tint: tuning.tint
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        if let extraTexture { encoder.setFragmentTexture(extraTexture, index: 1) }
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<EffectUniforms>.stride, index: 0)
        if !tuning.extraUniforms.isEmpty {
            tuning.extraUniforms.withUnsafeBytes { bytes in
                encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
            }
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            DispatchQueue.main.async {
                if !self.hasRenderedFirstFrame {
                    self.hasRenderedFirstFrame = true
                    self.onFirstFrameRendered?()
                }
                guard self.startTime != nil, progress >= 1.0, !self.finished else { return }
                self.finished = true
                self.onFinished()
            }
        }
        commandBuffer.commit()
    }
}
