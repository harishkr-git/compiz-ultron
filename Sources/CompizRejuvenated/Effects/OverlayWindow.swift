import AppKit
import MetalKit
import QuartzCore
import simd

/// Plays one effect — burn/glass/pixelate on close, energize/dissolve on
/// open, or a glide transform for maximize/minimize — in a borderless,
/// click-through window positioned over the real window's frame (or, for a
/// transform, over wherever it travels between its start and end frames),
/// then tears itself down.
///
/// Sequencing is what makes this look like a real compositor effect instead
/// of a flicker: the overlay is ordered front first and sits at progress 0
/// (pixel-identical to the source for close effects, fully transparent for
/// open effects), so the real window can be swapped in `onReady` with zero
/// visible seam — only *then* does the animation clock actually start.
final class OverlayWindow {
    private var window: NSWindow?
    private var renderer: EffectRenderer?
    private var mtkView: MTKView?
    private var onComplete: (() -> Void)?

    /// Keeps every in-flight overlay alive (nothing else would hold a
    /// reference once `play`/`playTransform` returns).
    private static var active: Set<OverlayWindow> = []

    /// How much bigger the overlay's canvas is than the real window, as a
    /// fraction of the window's own width/height on each side — the room an
    /// effect's debris gets to extend past the window's actual edges instead
    /// of being clipped at them. Most effects (burn included) use `.none`:
    /// the "fire" must stay exactly the size of the window that's closing,
    /// not read as a separate, bigger window. Only broken glass, whose
    /// shards are meant to visibly fly outward, gets extra room.
    struct Padding {
        let top: CGFloat
        let bottom: CGFloat
        let left: CGFloat
        let right: CGFloat

        static let none = Padding(top: 0, bottom: 0, left: 0, right: 0)
        static let flying = Padding(top: 0.45, bottom: 0.25, left: 0.25, right: 0.25)
        /// Room above the window for content that rises off it (Beam Up).
        static let rising = Padding(top: 2.5, bottom: 0, left: 0.02, right: 0.02)
    }

    /// - Parameters:
    ///   - onReady: Called once the overlay has rendered its first (progress
    ///     0) frame — the safe moment to hide/show the real window. Runs on
    ///     the main thread.
    ///   - onComplete: Called once the animation reaches progress 1, right
    ///     before the overlay is torn down — the safe moment to reveal the
    ///     real window for an open effect.
    ///   - backdrop: What's behind the window, drawn under the effect over
    ///     the window's own rect — hides another app's real window (which
    ///     can't be hidden directly) while an open effect builds it up.
    static func play(image: CGImage, cocoaFrame: CGRect, fragmentFunctionName: String, duration: TimeInterval,
                      padding: Padding = .none, tuning: ShaderTuning = ShaderTuning(), backdrop: CGImage? = nil,
                      onReady: (() -> Void)? = nil, onComplete: (() -> Void)? = nil) {
        let canvasFrame = CGRect(
            x: cocoaFrame.minX - cocoaFrame.width * padding.left,
            y: cocoaFrame.minY - cocoaFrame.height * padding.bottom,
            width: cocoaFrame.width * (1 + padding.left + padding.right),
            height: cocoaFrame.height * (1 + padding.top + padding.bottom)
        )
        let rect = uvRect(for: cocoaFrame, in: canvasFrame)

        start(image: image, canvasFrame: canvasFrame, fragmentFunctionName: fragmentFunctionName, duration: duration,
              windowRect: { _ in rect }, startPos: ignitionPoint(in: cocoaFrame), aspect: aspect(of: cocoaFrame),
              tuning: tuning, backdrop: backdrop.map { ($0, cocoaFrame) }, onReady: onReady, onComplete: onComplete)
    }

    /// Where a close effect should start, in window UV (top-left origin):
    /// the cursor, when it's on the window or its title bar (i.e. the user
    /// just clicked the close button), otherwise where macOS puts the close
    /// button — so a keyboard close still ignites from a sensible spot.
    /// `cocoaFrame` may exclude the title bar, hence the slack above it.
    static func ignitionPoint(in cocoaFrame: CGRect) -> SIMD2<Float> {
        let mouse = NSEvent.mouseLocation
        let titleBarSlack: CGFloat = 40
        let hitArea = CGRect(x: cocoaFrame.minX, y: cocoaFrame.minY,
                             width: cocoaFrame.width, height: cocoaFrame.height + titleBarSlack)
        let point = hitArea.contains(mouse)
            ? CGPoint(x: mouse.x, y: min(mouse.y, cocoaFrame.maxY))
            : CGPoint(x: cocoaFrame.minX + 20, y: cocoaFrame.maxY - 14)
        return SIMD2<Float>(
            Float((point.x - cocoaFrame.minX) / max(cocoaFrame.width, 1)),
            Float((cocoaFrame.maxY - point.y) / max(cocoaFrame.height, 1))
        )
    }

    private static func aspect(of frame: CGRect) -> Float {
        Float(frame.width / max(frame.height, 1))
    }

    /// Animates the window's rect from `startFrame` to `endFrame` with an
    /// ease-in-out curve, the captured texture scaling along with it — the
    /// "Glide" maximize/minimize. (The "Wobbly" one is a spring mesh; see
    /// WobblyMesh.)
    static func playTransform(image: CGImage, startFrame: CGRect, endFrame: CGRect, fragmentFunctionName: String,
                               duration: TimeInterval, onReady: (() -> Void)? = nil, onComplete: (() -> Void)? = nil) {
        let union = startFrame.union(endFrame)
        let marginX = max(union.width, 40) * 0.3
        let marginY = max(union.height, 40) * 0.3
        let canvasFrame = union.insetBy(dx: -marginX, dy: -marginY)

        let startRect = uvRect(for: startFrame, in: canvasFrame)
        let endRect = uvRect(for: endFrame, in: canvasFrame)
        let windowRect: (Float) -> (origin: SIMD2<Float>, size: SIMD2<Float>) = { progress in
            let eased = Easing.easeInOutCubic(progress)
            return (lerp(startRect.origin, endRect.origin, eased), lerp(startRect.size, endRect.size, eased))
        }

        start(image: image, canvasFrame: canvasFrame, fragmentFunctionName: fragmentFunctionName, duration: duration,
              windowRect: windowRect, startPos: SIMD2<Float>(0.5, 0.5), aspect: aspect(of: startFrame),
              tuning: ShaderTuning(), backdrop: nil, onReady: onReady, onComplete: onComplete)
    }

    private static func start(image: CGImage, canvasFrame: CGRect, fragmentFunctionName: String, duration: TimeInterval,
                               windowRect: @escaping (Float) -> (origin: SIMD2<Float>, size: SIMD2<Float>),
                               startPos: SIMD2<Float>, aspect: Float, tuning: ShaderTuning,
                               backdrop: (CGImage, CGRect)?,
                               onReady: (() -> Void)?, onComplete: (() -> Void)?) {
        guard let device = MetalContext.device, let library = MetalContext.library else {
            NSLog("Compiz Rejuvenated: Metal is unavailable, skipping effect")
            onReady?()
            onComplete?()
            return
        }

        let overlay = OverlayWindow()
        overlay.onComplete = onComplete
        guard overlay.setUp(device: device, library: library, image: image, canvasFrame: canvasFrame,
                             fragmentFunctionName: fragmentFunctionName, duration: duration,
                             windowRect: windowRect, startPos: startPos, aspect: aspect, tuning: tuning,
                             backdrop: backdrop, onReady: onReady) else {
            onReady?()
            onComplete?()
            return
        }

        active.insert(overlay)
    }

    /// Where `rect` sits within `canvas`, in the canvas's own normalized
    /// 0...1 UV space (see EffectUniforms) — (0,0) at the canvas's visual
    /// top-left, matching the vertex shader's UV convention.
    private static func uvRect(for rect: CGRect, in canvas: CGRect) -> (origin: SIMD2<Float>, size: SIMD2<Float>) {
        let origin = SIMD2<Float>(
            Float((rect.minX - canvas.minX) / canvas.width),
            Float((canvas.maxY - rect.maxY) / canvas.height)
        )
        let size = SIMD2<Float>(Float(rect.width / canvas.width), Float(rect.height / canvas.height))
        return (origin, size)
    }

    private static func lerp(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> {
        a + (b - a) * t
    }

    private func setUp(device: MTLDevice, library: MTLLibrary, image: CGImage, canvasFrame: CGRect,
                        fragmentFunctionName: String, duration: TimeInterval,
                        windowRect: @escaping (Float) -> (origin: SIMD2<Float>, size: SIMD2<Float>),
                        startPos: SIMD2<Float>, aspect: Float, tuning: ShaderTuning,
                        backdrop: (CGImage, CGRect)?,
                        onReady: (() -> Void)?) -> Bool {
        let loader = MTKTextureLoader(device: device)
        guard let texture = try? loader.newTexture(cgImage: image, options: [
            .SRGB: false,
            .generateMipmaps: false
        ]) else {
            NSLog("Compiz Rejuvenated: failed to upload window texture")
            return false
        }

        let panel = OverlayWindow.makePanel(frame: canvasFrame)

        let view = MTKView(frame: NSRect(origin: .zero, size: canvasFrame.size), device: device)
        view.framebufferOnly = false
        (view.layer as? CAMetalLayer)?.isOpaque = false
        view.colorPixelFormat = .bgra8Unorm
        // MTKView defaults to an opaque black clear color; left as-is, every
        // pixel the shader renders with alpha 0 (meant to be fully
        // see-through) would instead render as solid black.
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60

        guard let newRenderer = EffectRenderer(device: device,
                                                library: library,
                                                fragmentFunctionName: fragmentFunctionName,
                                                texture: texture,
                                                duration: duration,
                                                windowRect: windowRect,
                                                startPos: startPos,
                                                aspect: aspect,
                                                tuning: tuning,
                                                onFinished: { [weak self] in self?.finish() }) else {
            NSLog("Compiz Rejuvenated: failed to build pipeline for \(fragmentFunctionName)")
            return false
        }

        newRenderer.onFirstFrameRendered = { [weak newRenderer] in
            onReady?()
            newRenderer?.start()
        }

        view.delegate = newRenderer
        panel.contentView = OverlayWindow.contentView(canvas: canvasFrame, metalView: view, backdrop: backdrop)
        panel.orderFrontRegardless()

        self.window = panel
        self.renderer = newRenderer
        self.mtkView = view
        return true
    }

    /// A borderless, transparent, click-through panel floating above
    /// ordinary windows on every Space — what every overlay draws into.
    static func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// The Metal view, with `backdrop` (an image and the screen rect it
    /// covers) placed behind it when there is one.
    static func contentView(canvas: CGRect, metalView: MTKView, backdrop: (CGImage, CGRect)?) -> NSView {
        guard let (image, rect) = backdrop else { return metalView }
        let container = NSView(frame: NSRect(origin: .zero, size: canvas.size))
        container.wantsLayer = true
        let plate = CALayer()
        plate.contents = image
        plate.contentsGravity = .resize
        plate.frame = CGRect(x: rect.minX - canvas.minX, y: rect.minY - canvas.minY,
                             width: rect.width, height: rect.height)
        container.layer?.addSublayer(plate)
        metalView.frame = container.bounds
        metalView.autoresizingMask = [.width, .height]
        container.addSubview(metalView)
        return container
    }

    private func finish() {
        onComplete?()
        tearDown()
    }

    private func tearDown() {
        mtkView?.isPaused = true
        window?.orderOut(nil)
        window = nil
        renderer = nil
        mtkView = nil
        OverlayWindow.active.remove(self)
    }
}

extension OverlayWindow: Hashable {
    static func == (lhs: OverlayWindow, rhs: OverlayWindow) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
