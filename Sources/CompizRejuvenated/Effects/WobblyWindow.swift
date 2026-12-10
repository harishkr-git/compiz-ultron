import AppKit
import simd

/// An NSWindow whose maximize (zoom), minimize and title-bar drags play the
/// chosen adjust effect (Settings.adjustEffect) instead of the system's own:
/// - Wobbly: a Compiz-style spring mesh (WobblyMesh) for zoom/minimize,
///   while dragging (snapping to edges with the snap key), after a resize,
///   and Compiz's Shiver on open, on focus or from the menu bar.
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
    private var snapTargets: WobblyMesh.SnapTargets?
    /// The window became key on a mouse press: its focus effects wait for
    /// the release, and are dropped if the press turns into a drag.
    private var focusEffectPending = false
    private var resizeSamples: [(time: CFTimeInterval, frame: NSRect)] = []

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(liveResizeStarted),
                           name: NSWindow.willStartLiveResizeNotification, object: self)
        center.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: self)
        center.addObserver(self, selector: #selector(liveResizeEnded),
                           name: NSWindow.didEndLiveResizeNotification, object: self)
    }

    private var wobblyValues: EffectValues { Settings.shared.values(for: AdjustEffect.wobbly) }

    /// A wobbly mesh over this window with the Wobbly effect's settings.
    private func makeMesh(image: CGImage, frame: NSRect, screen: NSScreen,
                          onReady: @escaping () -> Void, onSettled: @escaping () -> Void) -> WobblyMesh? {
        let values = wobblyValues
        return WobblyMesh(image: image, frame: frame, screen: screen, cornerRadius: windowCornerRadius(self),
                          stiffness: values["stiffness"], friction: values["friction"],
                          gridResolution: Int(values["gridResolution"]), minGridSize: values["minGridSize"],
                          onReady: onReady, onSettled: onSettled)
    }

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
        let restoring = savedFrame != nil
        if let saved = savedFrame {
            target = saved
            savedFrame = nil
        } else {
            savedFrame = frame
            target = screen.visibleFrame
        }
        // Compiz's Maximize Effect off: the window just maximizes/restores.
        if effect == .wobbly, !wobblyValues.isOn("maximizeEffect") {
            setFrame(target, display: true)
            return
        }
        // Compiz pins a maximized window's corners, and an un-maximized one
        // by its middle anchor.
        adjust(to: target, isMinimize: false, effect: effect, screen: screen,
               anchor: restoring ? .middle : .corners)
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

    private func adjust(to targetFrame: NSRect, isMinimize: Bool, effect: AdjustEffect, screen: NSScreen,
                        anchor: WobblyMesh.TransformAnchor = .corners) {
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
                self.mesh = self.makeMesh(image: image, frame: startFrame, screen: screen,
                                          onReady: onReady,
                                          onSettled: { [weak self] in
                                              self?.finishAdjust(to: targetFrame, from: startFrame, isMinimize: isMinimize)
                                              self?.mesh = nil
                                          })
                self.mesh?.transform(to: targetFrame, duration: values.duration, anchor: anchor)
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
            if drag?.hasMoved == true {
                mesh?.release()
                focusEffectPending = false
            }
            drag?.capture?.cancel()
            drag = nil
            runPendingFocusEffect()
        case .flagsChanged where drag?.hasMoved == true:
            updateSnapping()
            super.sendEvent(event)
        case .leftMouseUp:
            super.sendEvent(event)
            runPendingFocusEffect()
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
            focusEffectPending = false
            snapTargets = currentSnapTargets()
            beginMeshDrag()
        }

        var newFrame = frame
        newFrame.origin = NSPoint(x: drag.startOrigin.x + mouse.x - drag.startMouse.x,
                                  y: drag.startOrigin.y + mouse.y - drag.startMouse.y)
        newFrame = constrainFrameRect(newFrame, to: screen)
        setFrameOrigin(newFrame.origin)
        mesh?.move(windowOrigin: newFrame.origin)
        updateSnapping()
    }

    private func beginMeshDrag() {
        // Grabbing again while the last drag is still wobbling keeps the
        // same mesh (and its motion) — the window hasn't changed since.
        if let mesh {
            mesh.grab(at: NSEvent.mouseLocation, windowOrigin: frame.origin, maximized: savedFrame != nil)
            updateSnapping()
            return
        }
        guard let capture = drag?.capture else { return }
        drag?.capture = nil
        // Until the capture arrives (usually already has) the real window
        // simply follows the mouse; the mesh then takes over where it is.
        Task { @MainActor [weak self] in
            let image = await capture.value
            guard let self, self.drag != nil else { return }
            // A shiver may have started a mesh meanwhile: take hold of it.
            if let mesh = self.mesh {
                mesh.grab(at: NSEvent.mouseLocation, windowOrigin: self.frame.origin, maximized: self.savedFrame != nil)
                self.updateSnapping()
                return
            }
            guard let image, let screen = self.screen else { return }
            self.mesh = self.makeMesh(image: image, frame: self.frame, screen: screen,
                                      onReady: { [weak self] in self?.alphaValue = 0 },
                                      onSettled: { [weak self] in self?.meshSettled() })
            self.mesh?.grab(at: NSEvent.mouseLocation, windowOrigin: self.frame.origin,
                            maximized: self.savedFrame != nil)
            self.updateSnapping()
        }
    }

    /// The wobble died down: show the real window — where the model ended
    /// up, if it was let go snapped to an edge.
    private func meshSettled() {
        if let mesh, mesh.floatsFree { setFrameOrigin(mesh.restingOrigin) }
        alphaValue = 1
        mesh = nil
    }

    // MARK: - Snapping

    /// Compiz's snap toggle: snapping is on while the snap key is held, or,
    /// with Snap Inverted, while it isn't.
    private func updateSnapping() {
        guard let mesh, drag?.hasMoved == true else { return }
        let values = wobblyValues
        let keys: [NSEvent.ModifierFlags] = [.shift, .control, .option, .command]
        let key = keys[min(max(Int(values["snapKey"]), 0), keys.count - 1)]
        let held = NSEvent.modifierFlags.contains(key)
        let enabled = held != values.isOn("snapInverted")
        mesh.setSnapping(enabled ? snapTargets : nil)
    }

    /// What a dragged window can snap to: the screen's usable area and the
    /// facing edges of other windows on screen. Window bounds are readable
    /// without any permission; this app's own windows are skipped.
    private func currentSnapTargets() -> WobblyMesh.SnapTargets {
        var targets = WobblyMesh.SnapTargets(vertical: [], horizontal: [])
        if let area = screen?.visibleFrame {
            targets.vertical += [(Float(area.minX), Float(area.minY), Float(area.maxY)),
                                 (Float(area.maxX), Float(area.minY), Float(area.maxY))]
            targets.horizontal += [(Float(area.minY), Float(area.minX), Float(area.maxX)),
                                   (Float(area.maxY), Float(area.minX), Float(area.maxX))]
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w > 1, h > 1 else { continue }
            // Quartz window bounds are top-left based; flip to AppKit's.
            let r = CGRect(x: x, y: primaryHeight - y - h, width: w, height: h)
            // A west edge snaps to another window's east edge, and so on.
            targets.vertical += [(Float(r.maxX), Float(r.minY), Float(r.maxY)),
                                 (Float(r.minX), Float(r.minY), Float(r.maxY))]
            targets.horizontal += [(Float(r.maxY), Float(r.minX), Float(r.maxX)),
                                   (Float(r.minY), Float(r.minX), Float(r.maxX))]
        }
        return targets
    }

    // MARK: - Shiver (Compiz's Map Effect, Focus Effect and Shiver action)

    /// Makes the window shiver in place.
    func shiver() {
        guard Settings.shared.isEnabled, isVisible, !isGliding, drag == nil else { return }
        if let mesh {
            mesh.shiver()
            return
        }
        guard alphaValue == 1 else { return }
        Task { @MainActor [weak self] in
            guard let self, let image = await captureOwnWindow(self), let screen = self.screen,
                  self.mesh == nil, self.drag == nil else { return }
            self.mesh = self.makeMesh(image: image, frame: self.frame, screen: screen,
                                      onReady: { [weak self] in self?.alphaValue = 0 },
                                      onSettled: { [weak self] in self?.meshSettled() })
            self.mesh?.shiver()
        }
    }

    /// The window has just appeared (after any open effect): Wobbly's Map
    /// Effect.
    func didMap() {
        guard effect == .wobbly, Int(wobblyValues["mapEffect"]) == 1 else { return }
        shiver()
    }

    // MARK: - Focus effects

    override func becomeKey() {
        super.becomeKey()
        guard Settings.shared.isEnabled, isVisible, alphaValue == 1 else { return }
        if NSEvent.pressedMouseButtons != 0 {
            focusEffectPending = true
        } else {
            runFocusEffects()
        }
    }

    private func runPendingFocusEffect() {
        guard focusEffectPending else { return }
        focusEffectPending = false
        runFocusEffects()
    }

    /// Wobbly's Focus Effect (Shiver), then the focus animation (Wave or
    /// Dodge) of Compiz's core animation plugin.
    private func runFocusEffects() {
        guard mesh == nil, !isGliding, drag == nil else { return }
        if effect == .wobbly, Int(wobblyValues["focusEffect"]) == 1 {
            shiver()
            return
        }
        let focus = Settings.shared.focusEffect
        let values = Settings.shared.values(for: focus)
        switch focus {
        case .none:
            break
        case .wave:
            playFocusWave(values)
        case .dodge:
            dodgeOtherWindows(values)
        }
    }

    /// Compiz's Wave as a focus effect: one wave runs down the window,
    /// which stays fully visible.
    private func playFocusWave(_ values: EffectValues) {
        Task { @MainActor [weak self] in
            guard let self, let image = await captureOwnWindow(self), self.mesh == nil, !self.isGliding else { return }
            var options = values.floatOptions
            options["focus"] = 1
            let frame = self.frame
            MeshEffectOverlay.play(CompizMesh(.wave, options: options), image: image, frame: frame,
                                   duration: values.duration, tuning: MeshEffect.Tuning(), reversed: true,
                                   onReady: { [weak self] in self?.alphaValue = 0 },
                                   onComplete: { [weak self] in self?.alphaValue = 1 })
        }
    }

    /// Compiz's Dodge: other windows overlapping this one step out of its
    /// way and back. Only this app's own windows can be moved without the
    /// Accessibility permission.
    private func dodgeOtherWindows(_ values: EffectValues) {
        let gap = CGFloat(values["gapRatio"]) * 40
        let half = values.duration / 2
        for other in NSApp.windows.compactMap({ $0 as? WobblyWindow })
        where other !== self && other.isVisible && other.frame.intersects(frame) {
            let o = other.frame, f = frame
            // The shortest way out of this window's rect, plus the gap.
            let moves = [CGVector(dx: f.minX - o.maxX - gap, dy: 0), CGVector(dx: f.maxX - o.minX + gap, dy: 0),
                         CGVector(dx: 0, dy: f.minY - o.maxY - gap), CGVector(dx: 0, dy: f.maxY - o.minY + gap)]
            guard let move = moves.min(by: { hypot($0.dx, $0.dy) < hypot($1.dx, $1.dy) }) else { continue }
            let home = o
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = half
                other.animator().setFrame(o.offsetBy(dx: move.dx, dy: move.dy), display: true)
            }, completionHandler: {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = half
                    other.animator().setFrame(home, display: true)
                }
            })
        }
    }

    // MARK: - Wobble after resizing

    @objc private func liveResizeStarted() {
        resizeSamples = [(CACurrentMediaTime(), frame)]
    }

    @objc private func resized() {
        guard inLiveResize else { return }
        resizeSamples.append((CACurrentMediaTime(), frame))
        if resizeSamples.count > 30 { resizeSamples.removeFirst(resizeSamples.count - 30) }
    }

    /// Compiz wobbles a window while it's being resized. Here the window's
    /// content is redrawn live during a resize, so a snapshot can't stand in
    /// for it; instead the wobble starts when the resize ends, carrying each
    /// edge's last momentum — the dragged side overshoots and springs back,
    /// the opposite corner held still.
    @objc private func liveResizeEnded() {
        let samples = resizeSamples
        resizeSamples = []
        guard effect == .wobbly, mesh == nil, !isGliding, let last = samples.last,
              let first = samples.last(where: { last.time - $0.time >= 0.06 }) ?? samples.first,
              last.time - first.time > 0.01, CACurrentMediaTime() - last.time < 0.15 else { return }
        let dt = CGFloat(last.time - first.time)
        let left = Float((last.frame.minX - first.frame.minX) / dt)
        let right = Float((last.frame.maxX - first.frame.maxX) / dt)
        let bottom = Float((last.frame.minY - first.frame.minY) / dt)
        let top = Float((last.frame.maxY - first.frame.maxY) / dt)
        guard max(abs(left), abs(right), abs(bottom), abs(top)) > 40 else { return }

        // Per mass (row 0 at the top): the momentum of the edges around it.
        var perMass: [SIMD2<Float>] = []
        for j in 0..<4 {
            for i in 0..<4 {
                let u = Float(i) / 3, v = Float(j) / 3
                perMass.append(SIMD2(left * (1 - u) + right * u, top * (1 - v) + bottom * v))
            }
        }
        let still = [0, 3, 12, 15].min { simd_length(perMass[$0]) < simd_length(perMass[$1]) } ?? 0

        Task { @MainActor [weak self] in
            guard let self, let image = await captureOwnWindow(self), let screen = self.screen,
                  self.mesh == nil, !self.inLiveResize else { return }
            self.mesh = self.makeMesh(image: image, frame: self.frame, screen: screen,
                                      onReady: { [weak self] in self?.alphaValue = 0 },
                                      onSettled: { [weak self] in self?.meshSettled() })
            self.mesh?.fling(velocities: perMass, pinning: [still])
        }
    }
}
