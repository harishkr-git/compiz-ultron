import AppKit

/// An NSWindow whose maximize (zoom), minimize and title-bar drags play the
/// chosen adjust effect (Settings.adjustEffect) instead of the system's own:
/// - Wobbly: a Compiz-style spring mesh (WobblyMesh) for zoom/minimize and
///   while dragging.
/// - Glide: a smooth eased resize for zoom/minimize; drags are normal.
/// - System Default: AppKit's own behaviour.
///
/// All of it uses the same permission-free self-capture as the open/close
/// effects, so it only applies to Compiz Rejuvenated's own windows.
///
/// There's no real Dock tile to shrink toward here (Compiz Rejuvenated is a menu-bar
/// -only, accessory-policy app with no Dock icon of its own), so minimize
/// approximates the target as a small rect at the bottom-center of the
/// screen and simply hides the window at the end rather than truly
/// miniaturizing it — reopen it the normal way (e.g. the status-bar menu).
final class WobblyWindow: NSWindow {
    private struct Drag {
        let startMouse: NSPoint
        let startOrigin: NSPoint
        var hasMoved = false
        /// The window's image, captured from mouse-down so it's usually
        /// ready by the time the press turns into a drag.
        var capture: Task<CGImage?, Never>?
    }

    private var savedFrame: NSRect?
    // Guards against a second zoom/miniaturize landing while a glide is
    // still mid-flight — e.g. a double-click on the button, or AppKit
    // re-delivering the action before `onComplete` fires. Without this, two
    // overlays can end up alive at once, each moving the same real window's
    // alpha/frame independently, which looks like a ghosted double image.
    private var isGliding = false
    private var mesh: WobblyMesh?
    private var drag: Drag?

    private var effect: AdjustEffect? {
        let settings = Settings.shared
        guard settings.isEnabled, settings.adjustEffect != .systemDefault else { return nil }
        return settings.adjustEffect
    }

    // MARK: - Zoom / minimize

    override func zoom(_ sender: Any?) {
        guard let effect, let screen, !isGliding else {
            if !isGliding { super.zoom(sender) }
            return
        }
        mesh?.finishNow()

        let target: NSRect
        if let saved = savedFrame {
            target = saved
            savedFrame = nil
        } else {
            savedFrame = frame
            target = screen.visibleFrame
        }
        adjust(to: target, isMinimize: false, effect: effect, screen: screen)
    }

    override func miniaturize(_ sender: Any?) {
        guard let effect, let screen, !isGliding else {
            if !isGliding { super.miniaturize(sender) }
            return
        }
        mesh?.finishNow()

        // Deliberately doesn't touch `savedFrame` — that field belongs only
        // to zoom()'s own maximize/restore toggle. Minimize restores its own
        // pre-minimize frame (`startFrame` in `adjust`) before hiding;
        // setting `savedFrame` here too previously made a *later* zoom()
        // wrongly think a restore was pending for any window that had ever
        // been minimized.
        let dockTileWidth: CGFloat = 64
        let target = NSRect(x: screen.frame.midX - dockTileWidth / 2, y: screen.frame.minY,
                             width: dockTileWidth, height: dockTileWidth * 0.7)
        adjust(to: target, isMinimize: true, effect: effect, screen: screen)
    }

    override func performClose(_ sender: Any?) {
        mesh?.finishNow()
        super.performClose(sender)
    }

    private func adjust(to targetFrame: NSRect, isMinimize: Bool, effect: AdjustEffect, screen: NSScreen) {
        let startFrame = frame
        // Set for the capture too, not just the glide: a second click
        // landing during the capture mustn't start another adjust.
        isGliding = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Always capture at whichever of the two sizes is larger, so the
            // whole animation only ever *downscales* that single texture
            // rather than stretching a small capture up to fill a much
            // bigger rect — upscaling is what made a maximize look
            // blurry/pixelated until it settled.
            let needsLargerCapture = targetFrame.width * targetFrame.height > startFrame.width * startFrame.height
            var placeholder: NSWindow?
            let image: CGImage?
            if needsLargerCapture {
                (image, placeholder) = await self.captureOwnFrame(atSize: targetFrame.size)
            } else {
                image = await captureOwnWindow(self)
            }
            guard let image else {
                placeholder?.orderOut(nil)
                self.isGliding = false
                self.finishAdjust(to: targetFrame, from: startFrame, isMinimize: isMinimize)
                return
            }
            let onReady = { [weak self] in
                self?.alphaValue = 0
                placeholder?.orderOut(nil)
            }

            let values = Settings.shared.values(for: effect)
            switch effect {
            case .wobbly:
                self.isGliding = false
                self.mesh = WobblyMesh(image: image, frame: startFrame, screen: screen, cornerRadius: windowCornerRadius(self),
                                       stiffness: values["stiffness"], friction: values["friction"],
                                       onReady: onReady,
                                       onSettled: { [weak self] in
                                           self?.finishAdjust(to: targetFrame, from: startFrame, isMinimize: isMinimize)
                                           self?.mesh = nil
                                       })
                self.mesh?.transform(to: targetFrame, duration: values.duration)
                if self.mesh == nil {
                    placeholder?.orderOut(nil)
                    self.finishAdjust(to: targetFrame, from: startFrame, isMinimize: isMinimize)
                }
            case .glide, .systemDefault:
                OverlayWindow.playTransform(
                    image: image,
                    startFrame: startFrame,
                    endFrame: targetFrame,
                    fragmentFunctionName: "glideFragment",
                    duration: values.duration,
                    onReady: onReady,
                    onComplete: { [weak self] in
                        self?.finishAdjust(to: targetFrame, from: startFrame, isMinimize: isMinimize)
                        self?.isGliding = false
                    }
                )
            }
        }
    }

    private func finishAdjust(to targetFrame: NSRect, from startFrame: NSRect, isMinimize: Bool) {
        if isMinimize {
            // Restore the pre-minimize size/position for next time, but stay
            // hidden — there's no real Dock tile to click back from, so the
            // status-bar menu is how it reopens.
            setFrame(startFrame, display: false)
            orderOut(nil)
        } else {
            setFrame(targetFrame, display: true)
        }
        alphaValue = 1
    }

    /// Captures this window as if it were already `size` — used for a
    /// growing transform (maximize), where we want the texture at the
    /// *target* resolution rather than the current, smaller one. Resizes the
    /// window far outside any display's bounds, captures it there, then
    /// puts it back with `display: false`. The capture is asynchronous, so
    /// while the window is away a borderless placeholder showing its current
    /// look stands in its place; the caller removes it once the animation
    /// is on screen.
    private func captureOwnFrame(atSize size: NSSize) async -> (CGImage?, NSWindow?) {
        let originalFrame = frame
        let placeholder = await captureOwnWindow(self).map { showPlaceholder($0, frame: originalFrame) }
        setFrame(NSRect(origin: NSPoint(x: 1_000_000, y: 1_000_000), size: size), display: true)
        let image = await captureOwnWindow(self)
        setFrame(originalFrame, display: false)
        return (image, placeholder)
    }

    private func showPlaceholder(_ image: CGImage, frame: NSRect) -> NSWindow {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = hasShadow
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = level
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resize
        panel.contentView = view
        panel.order(.above, relativeTo: windowNumber)
        return panel
    }

    // MARK: - Wobbly drag

    /// Title-bar drags are taken over here (instead of letting AppKit move
    /// the window) so the real window can be moved by hand underneath the
    /// wobbling mesh. Clicks that don't turn into a drag, double-clicks,
    /// the traffic-light buttons and the resize edges are left to AppKit.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where startsWobblyDrag(event):
            makeKeyAndOrderFront(nil)
            drag = Drag(startMouse: NSEvent.mouseLocation, startOrigin: frame.origin)
            if mesh == nil {
                drag?.capture = Task { @MainActor [weak self] in
                    guard let self else { return nil }
                    return await captureOwnWindow(self)
                }
            }
        case .leftMouseDragged where drag != nil:
            continueDrag()
        case .leftMouseUp where drag != nil:
            if drag?.hasMoved == true { mesh?.release() }
            drag?.capture?.cancel()
            drag = nil
        default:
            super.sendEvent(event)
        }
    }

    private func startsWobblyDrag(_ event: NSEvent) -> Bool {
        guard effect == .wobbly, event.clickCount == 1, !isGliding, isMovable,
              styleMask.contains(.titled), mesh?.isTransforming != true else { return false }
        let point = event.locationInWindow
        // Edges and corners stay AppKit's so resizing always works: a 6pt
        // band along the left, right and top edges, and the rounded top
        // corners (corner radius square), where a diagonal resize can start
        // a little inside both edges. A press there is a plain move or
        // resize, without the wobble.
        let resizeEdge: CGFloat = 6
        let corner = windowCornerRadius(self)
        let fromTop = frame.height - point.y
        let inTopCorner = fromTop < corner && (point.x < corner || point.x > frame.width - corner)
        guard point.y > contentLayoutRect.maxY, fromTop > resizeEdge, !inTopCorner,
              point.x > resizeEdge, point.x < frame.width - resizeEdge else { return false }
        // Only real controls keep their clicks (the traffic lights, any
        // title-bar accessory button or editable field). The title text is
        // itself an NSTextField — a control — but a static label, and the
        // title bar must drag from it like from anywhere else.
        if let hit = contentView?.superview?.hitTest(point), isInteractive(hit) { return false }
        return true
    }

    private func isInteractive(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current, candidate !== contentView?.superview {
            if let field = candidate as? NSTextField {
                if field.isEditable || field.isSelectable { return true }
            } else if candidate is NSControl {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    private func continueDrag() {
        guard var drag else { return }
        let mouse = NSEvent.mouseLocation
        if !drag.hasMoved {
            // A plain click on the title bar shouldn't flash the overlay.
            guard hypot(mouse.x - drag.startMouse.x, mouse.y - drag.startMouse.y) >= 3 else { return }
            drag.hasMoved = true
            self.drag = drag
            beginMeshDrag()
        }

        var newFrame = frame
        newFrame.origin = NSPoint(x: drag.startOrigin.x + mouse.x - drag.startMouse.x,
                                  y: drag.startOrigin.y + mouse.y - drag.startMouse.y)
        newFrame = constrainFrameRect(newFrame, to: screen)
        setFrameOrigin(newFrame.origin)
        mesh?.move(windowOrigin: newFrame.origin)
    }

    private func beginMeshDrag() {
        // Grabbing again while the last drag is still wobbling keeps the
        // same mesh (and its motion) — the window hasn't changed since.
        if let mesh {
            mesh.grab(at: NSEvent.mouseLocation, windowOrigin: frame.origin)
            return
        }
        guard let capture = drag?.capture else { return }
        drag?.capture = nil
        // Until the capture arrives (usually already has) the real window
        // simply follows the mouse; the mesh then takes over where it is.
        Task { @MainActor [weak self] in
            let image = await capture.value
            guard let self, let image, let screen = self.screen, self.drag != nil, self.mesh == nil else { return }
            let values = Settings.shared.values(for: AdjustEffect.wobbly)
            self.mesh = WobblyMesh(image: image, frame: self.frame, screen: screen,
                                   cornerRadius: windowCornerRadius(self),
                                   stiffness: values["stiffness"], friction: values["friction"],
                                   onReady: { [weak self] in self?.alphaValue = 0 },
                                   onSettled: { [weak self] in
                                       self?.alphaValue = 1
                                       self?.mesh = nil
                                   })
            self.mesh?.grab(at: NSEvent.mouseLocation, windowOrigin: self.frame.origin)
        }
    }
}
