import AppKit
import Metal
import ApplicationServices

/// Wobbly for other apps' windows, as close as macOS allows to what
/// `WobblyWindow` does for our own.
///
/// Another app's window can't be hidden, so the overlay covers it with a
/// capture of what's behind it (just around the window) and wobbles a
/// capture of the window on top. Where it can, the real window is held
/// still until the wobble is over and only then put where the wobble came
/// to rest, under the overlay's last frame, as our own windows are:
/// - **Dragging.** Once a drag has started (the window moved with the mouse
///   held), an event tap stops passing the drag on, so the real window
///   stops; the mesh follows the mouse, snapping as our own windows do, and
///   the real window is moved where it settles.
/// - **Maximize and restore by double-clicking the title bar.** The double
///   click is taken; the mesh glides to the new frame (corners pinned, or
///   the middle anchor for a restore) and the real window is resized to it
///   at the end.
///
/// Everything else (a resize by an edge, a zoom from the app's own button,
/// a menu or a shortcut) is only seen once it's happened: when it's over,
/// the mesh is flung over the new frame with the change's momentum.
@MainActor
final class ForeignWobble {
    static let shared = ForeignWobble()

    private struct Sample {
        let time: CFTimeInterval
        let frame: CGRect // screen coordinates (AppKit)
        let mouseDown: Bool
    }

    private struct Track {
        var element: AXUIElement?
        /// The frame when the last change ended: where the next one starts.
        var settled: CGRect?
        var samples: [Sample] = []
        var pending: DispatchWorkItem?
        var mesh: WobblyMesh?
        /// Where the real window is while `mesh` wobbles over it; a
        /// notification that it's still there doesn't stop the wobble.
        var meshFrame: CGRect?
        /// While resizing by hand: what's behind the window on its screen,
        /// captured early so the wobble can start as soon as it's let go.
        var behind: Task<CGImage?, Never>?
        var behindScreen: CGRect = .zero
    }

    private struct Drag {
        let key: AXElementKey
        let element: AXUIElement
        let windowID: CGWindowID
        let screen: NSScreen
        let size: CGSize
        var mesh: WobblyMesh?
        /// The mesh is up and the real window held: drag events are taken.
        var holding = false
        var released = false
        /// Where it's put once let go: covered from then on.
        var landing: CGRect?
        /// What it's drawn from, for grabbing it again straight away.
        var images: DragImages?
        /// The window's origin minus the mouse, from the press that started
        /// the drag: where the window is meant to be, wherever the mouse is.
        let grabOffset: CGPoint
        var lastOrigin: CGPoint = .zero
        /// The last drag position passed on before the drag was held
        /// (Quartz coordinates).
        var heldAt: CGPoint?
        var snapTargets: WobblyMesh.SnapTargets?
        /// What's behind the window on each screen it's reached (by screen
        /// frame): the press's screen from the start, others captured once
        /// the mouse gets there.
        var backdrops: [(screen: CGRect, task: Task<WobblyMesh.Backdrop?, Never>)] = []
        let started = CACurrentMediaTime()
        var releasedAt: CFTimeInterval?
    }

    /// How long without a moved/resized notification before a change is
    /// over: a maximize or restore arrives all at once (within a few ms).
    private static let quietTime: TimeInterval = 0.03
    /// A change seen only afterwards (no mouse): its momentum is the whole
    /// change over this long, at most `maxSpeed`.
    private static let jumpTime: CGFloat = 0.3
    private static let jumpMaxSpeed: Float = 1500
    /// How far past the window the backdrop reaches, to cover its shadow.
    private static let shadowCover: CGFloat = 40
    /// macOS 26's standard window corner; other apps' can't be read.
    private static let cornerRadius: CGFloat = 16
    /// A double click this far below a window's top is on its title bar.
    private static let titleBarHeight: CGFloat = 36
    /// A double click on one of these isn't a title-bar double click.
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXPopUpButton", "AXMenuButton",
        "AXCheckBox", "AXRadioButton", "AXComboBox", "AXTab", "AXLink", "AXSlider", "AXIncrementor",
        "AXDisclosureTriangle", "AXMenuBarItem", "AXScrollBar", "AXWebArea", "AXImage",
    ]

    /// Captures started when a title bar is pressed, so a drag that
    /// follows can take over at once.
    private struct Prefetch {
        let windowID: CGWindowID
        let size: CGSize
        /// The window's frame at the press (AppKit coordinates).
        let frame: CGRect
        let screen: NSScreen
        let time: CFTimeInterval
        let images: Task<DragImages?, Never>
        /// The window, to start its drag on its first move.
        let element: AXUIElement?
        /// From the drag just before (grabbed again while landing): kept
        /// for this press wherever the window has got to meanwhile.
        var reused = false
    }

    /// A window and what's behind it on its whole screen, uploaded: a drag
    /// only has to show them.
    private struct DragImages {
        let window: CGImage
        let windowTexture: MTLTexture
        /// Its own screen's.
        let backdrop: WobblyMesh.Backdrop
        /// Every screen's, its own first: a fast drag can carry the real
        /// window onto another before it's held.
        var backdrops: [WobblyMesh.Backdrop]

        @MainActor init?(window: CGImage, backdrop: CGImage, screen: NSScreen,
                         others: [(image: CGImage, screen: CGRect)] = []) {
            guard let windowTexture = WobblyMesh.texture(window),
                  let backdropTexture = WobblyMesh.texture(backdrop) else { return nil }
            self.window = window
            self.windowTexture = windowTexture
            self.backdrop = WobblyMesh.Backdrop(texture: backdropTexture, spans: screen.frame)
            backdrops = [self.backdrop] + others.compactMap { other in
                WobblyMesh.texture(other.image).map { WobblyMesh.Backdrop(texture: $0, spans: other.screen) }
            }
        }

        /// The same images for the window grabbed again (none has changed:
        /// it was held still, and every backdrop leaves it out), with
        /// `screen`, where it is now, as its own.
        /// `window`: captured again, if it changed (landed at another
        /// size, say); what's behind it hasn't.
        init?(reusing images: DragImages, on screen: NSScreen, window recaptured: CGImage? = nil) {
            guard let own = images.backdrops.first(where: { $0.spans == screen.frame }) else { return nil }
            let image = recaptured ?? images.window
            // In the colour space of the screen it's on now, like that
            // screen's backdrop.
            if let space = screen.colorSpace?.cgColorSpace, !WobblyMesh.sameSpace(image.colorSpace, space),
               let converted = WobblyMesh.image(image, convertedTo: space),
               let texture = WobblyMesh.texture(converted) {
                window = converted
                windowTexture = texture
            } else if let recaptured {
                guard let texture = WobblyMesh.texture(recaptured) else { return nil }
                window = recaptured
                windowTexture = texture
            } else {
                window = images.window
                windowTexture = images.windowTexture
            }
            backdrop = own
            backdrops = [own] + images.backdrops.filter { $0.spans != screen.frame }
        }
    }

    /// A press this far below a window's top may start a drag: title bars
    /// and unified toolbars.
    private static let dragAreaHeight: CGFloat = 60

    private var tracks: [AXElementKey: Track] = [:]
    private var drag: Drag?
    private var prefetch: Prefetch? {
        didSet {
            // Of no use after 2 s, and its images (every screen's) are large.
            guard let time = prefetch?.time else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.prefetch?.time == time { self?.prefetch = nil }
            }
        }
    }
    /// The last drag position passed on to the system (Quartz coordinates):
    /// where a window it's dragging was last put.
    private var lastPassedDrag: CGPoint?
    /// Windows we're moving or resizing ourselves: their notifications are
    /// ours.
    private var busy = Busy()

    /// Windows marked as being moved by us. A mark lapses after a few
    /// seconds whatever happens: one left behind would keep that window
    /// from ever wobbling again.
    private struct Busy {
        private var since: [AXElementKey: CFTimeInterval] = [:]
        mutating func insert(_ key: AXElementKey) { since[key] = CACurrentMediaTime() }
        mutating func remove(_ key: AXElementKey) { since[key] = nil }
        func contains(_ key: AXElementKey) -> Bool {
            guard let start = since[key] else { return false }
            return CACurrentMediaTime() - start < 5
        }
    }
    /// Frames to restore to, for windows maximized by a title-bar double
    /// click.
    private var savedFrames: [AXElementKey: CGRect] = [:]
    private var lastMouseUp: CFTimeInterval = 0
    /// Where the last press was (AppKit coordinates).
    private var pressMouse: CGPoint?
    private var swallowNextMouseUp = false
    /// Lets go of a release held back while its window's new place is
    /// covered.
    private var heldBackRelease: (() -> Void)?
    /// A press waiting for the window let go just before it to land, and
    /// its release if it came meanwhile.
    private var landingPress: CGEvent?
    private var landingRelease: CGEvent?
    private var tap: CFMachPort?
    private var mouseUpMonitor: Any?

    private init() {}

    private var wobblyOn: Bool {
        Settings.shared.isEnabled && Settings.shared.adjustEffect == .wobbly
    }

    private var wobblyValues: EffectValues { Settings.shared.values(for: AdjustEffect.wobbly) }

    // MARK: - Starting

    /// Installs the event tap that lets drags and title-bar double clicks
    /// be taken over. Needs the Accessibility permission.
    func start() {
        guard tap == nil else { return }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { ForeignWobble.shared.watchdog() }
        }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ForeignWobble>.fromOpaque(refcon).takeUnretainedValue()
            return MainActor.assumeIsolated { me.handle(type, event) }
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            NSLog("Compiz Ultron: no event tap; other apps' windows wobble only after they change")
            mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                MainActor.assumeIsolated { self?.lastMouseUp = CACurrentMediaTime() }
            }
            return
        }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        // Our own release, held back until the window's new place was
        // covered, goes straight on; so does the press that came during it,
        // but only once handled like any other press.
        let reposted = event.getIntegerValueField(.eventSourceUserData) == Self.heldRelease
        if reposted && type != .leftMouseDown { return pass }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .leftMouseDown:
            // Pressing while a window let go is still landing: the press
            // waits until it has, so it hits the window where it really is
            // (and nothing moves the window under the drag it may start).
            if !reposted, let held = drag, held.holding, held.released, let press = event.copy() {
                press.setIntegerValueField(.eventSourceUserData, value: Self.heldRelease)
                pressAfterLanding(press, held)
                return nil
            }
            pressMouse = Self.cocoaPoint(event.location)
            lastPassedDrag = event.location
            let location = event.location
            DispatchQueue.main.async { [weak self] in self?.prefetchForPress(at: location) }
            if drag?.holding == true {
                // Not placed yet: a press during a held drag means its
                // release was missed. Let it go and put it in place.
                drag?.mesh?.release()
                drag?.released = true
                placeDraggedWindowNow()
            } else {
                drag = nil
            }
            if event.getIntegerValueField(.mouseEventClickState) == 2,
               let window = titleBarDoubleClickWindow(at: event.location) {
                swallowNextMouseUp = true
                DispatchQueue.main.async { [weak self] in self?.zoom(window) }
                return nil
            }
            return pass
        case .leftMouseDragged:
            // A press waiting for its window to land: the drag goes on from
            // wherever the mouse is once it's let through.
            if landingPress != nil { return nil }
            guard var drag, drag.holding, !drag.released else {
                lastPassedDrag = event.location
                if self.drag == nil, NSEvent.pressedMouseButtons & 1 != 0 { noticeEarlyMove() }
                return pass
            }
            // Never keep taking drags once the button is up, whatever
            // happened to its release.
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                releaseDrag(nil)
                return pass
            }
            let mouse = Self.cocoaPoint(event.location)
            let origin = dragOrigin(drag, mouse: mouse)
            // Reaching another screen: capture what's behind it there now,
            // ready for when it's let go.
            if drag.mesh != nil {
                let reach = CGRect(origin: origin, size: drag.size).insetBy(dx: -Self.shadowCover, dy: -Self.shadowCover)
                for screen in NSScreen.screens where screen.frame.intersects(reach)
                    && !drag.backdrops.contains(where: { $0.screen == screen.frame }) {
                    _ = backdrop(on: screen)
                    drag = self.drag ?? drag
                }
            }
            drag.lastOrigin = origin
            self.drag = drag
            // Held, but the mesh isn't up yet: the window just waits.
            guard let mesh = drag.mesh else { return nil }
            mesh.move(windowOrigin: origin)
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            mesh.setSnapping(WobblyMesh.snapEnabled(wobblyValues, flags: flags) ? drag.snapTargets : nil)
            return nil
        case .leftMouseUp:
            lastMouseUp = CACurrentMediaTime()
            if landingPress != nil, let release = event.copy() {
                release.setIntegerValueField(.eventSourceUserData, value: Self.heldRelease)
                landingRelease = release
                return nil
            }
            if swallowNextMouseUp {
                swallowNextMouseUp = false
                return nil
            }
            if var drag {
                if drag.holding, drag.mesh != nil {
                    // The system moves the window to where its drag is let
                    // go. Hold the release back until that's covered, then
                    // let it: the system places the window as for any drag
                    // (which, unlike an Accessibility move, works for every
                    // app and anywhere across displays).
                    if let release = event.copy() {
                        release.setIntegerValueField(.eventSourceUserData, value: Self.heldRelease)
                        releaseDrag(release)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                            self?.settleHandResizes()
                        }
                        return nil
                    }
                    if let held = drag.heldAt { event.location = held }
                    releaseDrag(nil)
                } else if drag.holding {
                    // Let go while the window was held but before the mesh
                    // was up: just put it where it was dragged to.
                    self.drag = nil
                    drag.lastOrigin = dragOrigin(drag, mouse: Self.cocoaPoint(event.location))
                    busy.insert(drag.key)
                    apply(CGRect(origin: drag.lastOrigin, size: drag.size), to: drag.element, resizing: false) {
                        [weak self] in
                        self?.busy.remove(drag.key)
                        self?.noteFrame(of: drag.element)
                    }
                } else {
                    // Let go before the mesh was ready: the window simply
                    // moved.
                    self.drag = nil
                    noteFrame(of: drag.element)
                }
            }
            // A resize by hand is over: wobble now, not after a pause.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in self?.settleHandResizes() }
            return pass
        default:
            return pass
        }
    }

    /// Where a dragged window goes for the mouse at `mouse`, its title bar
    /// kept below the menu bar as the system does.
    /// Where the window goes for the mouse at `mouse`: its title bar kept
    /// below the menu bar of the screen the mouse is on.
    private func dragOrigin(_ drag: Drag, mouse: CGPoint) -> CGPoint {
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.screens.min { Self.distance(mouse, $0.frame) < Self.distance(mouse, $1.frame) }
            ?? drag.screen
        return CGPoint(x: mouse.x + drag.grabOffset.x,
                       y: min(mouse.y + drag.grabOffset.y, screen.visibleFrame.maxY - drag.size.height))
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }

    private static func cocoaPoint(_ quartz: CGPoint) -> CGPoint {
        CGPoint(x: quartz.x, y: (NSScreen.screens.first?.frame.height ?? 0) - quartz.y)
    }

    private func makeMesh(image: CGImage, frame: CGRect, screen: NSScreen, windowID: CGWindowID,
                          backdrop: (image: CGImage, frame: CGRect),
                          onSettled: @escaping (WobblyMesh) -> Void) -> WobblyMesh? {
        let values = wobblyValues
        let mesh = WobblyMesh(image: image, frame: frame, screen: screen, cornerRadius: Self.cornerRadius,
                              stiffness: values["stiffness"], friction: values["friction"],
                              gridResolution: Int(values["gridResolution"]), minGridSize: values["minGridSize"],
                              backdrop: backdrop, onReady: {}, onSettled: onSettled)
        if let mesh { Self.coverLive(mesh, windowID: windowID, colorSpace: image.colorSpace) }
        return mesh
    }

    /// Covers the real window under `mesh` with what's behind it live, and
    /// only where it is (plus `also`, e.g. where it's landing): a still
    /// capture, or a cover any wider, would freeze what plays around it.
    ///
    /// A screen starts streaming only while `streaming()`: starting a stream
    /// takes ScreenCaptureKit a few hundred milliseconds, and holds up every
    /// capture meanwhile. Once a drag's let go, its window is under the
    /// wobble settling over it, for less time than that.
    private static func coverLive(_ mesh: WobblyMesh, windowID: CGWindowID, colorSpace: CGColorSpace?,
                                  also: @escaping () -> CGRect? = { nil },
                                  streaming: @escaping () -> Bool = { true }) {
        let live = LiveBackdrop(windowID: windowID, colorSpace: colorSpace) { [weak mesh] texture, spans, screen in
            mesh?.setLiveBackdrop(texture, spans: spans, screen: screen)
        }
        mesh.liveBackdrop = live
        mesh.backdropClip = { [weak live] in
            guard let now = serverFrame(windowID) else { return nil }
            var clip = now
            if let extra = also() { clip = clip.union(extra) }
            clip = clip.insetBy(dx: -shadowCover - clipSlack, dy: -shadowCover - clipSlack)
            if streaming() { live?.cover(clip) }
            return clip
        }
    }

    /// How far a held window may still move from where it's read, from
    /// moves already on their way.
    private static let inFlightReach: CGFloat = 60

    /// The area a window and its shadow (and `reach` more) cover on
    /// `screen`, whole points.
    private static func cover(_ frame: CGRect, on screen: NSScreen, reach: CGFloat = 0) -> CGRect {
        frame.insetBy(dx: -shadowCover - reach, dy: -shadowCover - reach).intersection(screen.frame).integral
    }

    /// The part of a capture of `screenFrame` under `rect`.
    private static func crop(_ image: CGImage, of screenFrame: CGRect, to rect: CGRect) -> CGImage? {
        let s = CGFloat(image.width) / screenFrame.width
        return image.cropping(to: CGRect(x: (rect.minX - screenFrame.minX) * s, y: (screenFrame.maxY - rect.maxY) * s,
                                         width: rect.width * s, height: rect.height * s).integral)
    }

    private static func screen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max {
            $0.frame.intersection(frame).width * $0.frame.intersection(frame).height
                < $1.frame.intersection(frame).width * $1.frame.intersection(frame).height
        }
    }

    // MARK: - Accessibility notifications

    /// Remembers a window's frame, the starting point of its next change.
    func noteFrame(of element: AXUIElement) {
        let key = AXElementKey(element: element)
        guard tracks[key]?.samples.isEmpty ?? true, drag?.key != key, !busy.contains(key),
              let ax = AXBridge.frame(of: element) else { return }
        tracks[key, default: Track()].settled = Geometry.axFrameToCocoa(ax)
    }

    /// The window was moved or resized (an Accessibility notification).
    func windowChanged(_ element: AXUIElement) {
        let key = AXElementKey(element: element)
        // A drag follows the mouse, and our own moves are expected.
        if drag?.key == key || busy.contains(key) { return }
        guard AXBridge.isStandardWindow(element), let ax = AXBridge.frame(of: element) else { return }
        let frame = Geometry.axFrameToCocoa(ax)
        var track = tracks[key, default: Track()]
        track.element = element
        if track.mesh != nil {
            // Still where the wobble will settle: nothing to do.
            if track.meshFrame == frame { return }
            // Moved under a wobble: its capture is out of date.
            track.mesh?.finishNow()
            track.mesh = nil
            track.meshFrame = nil
        }
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0

        // The first move of a drag: same size as when pressed, mouse held.
        if mouseDown, tap != nil, drag == nil, wobblyOn, let press = pressMouse,
           let start = pressedFrame(element) ?? (track.samples.isEmpty ? track.settled : nil),
           start.size == frame.size, start.origin != frame.origin,
           Self.inDragArea(press, of: start), !isFullScreen(element) {
            track.pending?.cancel()
            track.pending = nil
            track.samples = []
            tracks[key] = track
            beginDrag(key, element, frame: frame, settled: start)
            return
        }

        WindowCapture.shared.prefetchContent()
        // A resize by hand has begun: capture what's behind the window now.
        if mouseDown, track.behind == nil, let settled = track.settled, settled.size != frame.size,
           let windowID = AXBridge.windowID(for: element), let screen = Self.screen(for: frame) {
            let screenFrame = screen.frame
            track.behindScreen = screenFrame
            track.behind = Task {
                await WindowCapture.shared.captureBehindQuickly(windowID: windowID,
                                                                axRect: Geometry.cocoaFrameToAX(screenFrame))
            }
        }
        track.samples.append(Sample(time: CACurrentMediaTime(), frame: frame, mouseDown: mouseDown))
        if track.samples.count > 60 { track.samples.removeFirst(track.samples.count - 60) }
        track.pending?.cancel()
        track.pending = scheduleSettle(key, element)
        tracks[key] = track
    }

    func windowGone(_ element: AXUIElement) {
        let key = AXElementKey(element: element)
        if drag?.key == key {
            drag?.mesh?.finishNow()
            drag = nil
        }
        tracks[key]?.pending?.cancel()
        tracks[key]?.mesh?.finishNow()
        tracks[key] = nil
        savedFrames[key] = nil
        busy.remove(key)
    }

    /// An app quit: its windows may never be reported gone.
    func appGone(_ pid: pid_t) {
        for key in Set(tracks.keys).union(savedFrames.keys) where AXBridge.pid(for: key.element) == pid {
            windowGone(key.element)
        }
    }

    // MARK: - Dragging

    /// - Parameter settled: the window's frame before the drag, where it
    ///   was when the mouse was pressed.
    /// Where the window was when its title bar was pressed, if that press
    /// was on it: fresher than the frame last seen settled, which an
    /// unnoticed move leaves out of date.
    private func pressedFrame(_ element: AXUIElement) -> CGRect? {
        guard let prefetch, CACurrentMediaTime() - prefetch.time < 2,
              AXBridge.windowID(for: element) == prefetch.windowID else { return nil }
        return prefetch.frame
    }

    private func beginDrag(_ key: AXElementKey, _ element: AXUIElement, frame: CGRect, settled: CGRect) {
        guard let windowID = AXBridge.windowID(for: element) else { return }
        watchButton(key)
        let press = pressMouse ?? NSEvent.mouseLocation
        // Captured when the title bar was pressed: take over as soon as
        // they're in (at once, usually). Until then the window follows the
        // mouse as usual: held without its wobble, it would stand still.
        if let prefetch, prefetch.windowID == windowID, prefetch.size == frame.size,
           CACurrentMediaTime() - prefetch.time < 2 {
            self.prefetch = nil
            drag = Drag(key: key, element: element, windowID: windowID, screen: prefetch.screen,
                        size: frame.size, grabOffset: CGPoint(x: settled.minX - press.x, y: settled.minY - press.y))
            Task { @MainActor [weak self] in
                let images = await prefetch.images.value
                guard let self, var drag = self.drag, drag.key == key, !drag.holding else { return }
                guard let images, NSEvent.pressedMouseButtons & 1 != 0 else {
                    self.drag = nil
                    return
                }
                drag.holding = true
                drag.heldAt = self.lastPassedDrag
                drag.lastOrigin = self.dragOrigin(drag, mouse: NSEvent.mouseLocation)
                self.drag = drag
                self.showDragMesh(key, images)
            }
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? Self.screen(for: frame) else { return }
        drag = Drag(key: key, element: element, windowID: windowID, screen: screen, size: frame.size,
                    grabOffset: CGPoint(x: settled.minX - press.x, y: settled.minY - press.y))
        Task { @MainActor [weak self] in
            // What's behind the window anywhere on the screen: it's still
            // moving while this is taken.
            let captured = await WindowCapture.shared.captureWindowAndBackdrop(
                windowID: windowID, pointSize: frame.size, backdropAXRect: Geometry.cocoaFrameToAX(screen.frame))
            guard let self, var drag = self.drag, drag.key == key, !drag.holding else { return }
            guard let captured, NSEvent.pressedMouseButtons & 1 != 0,
                  let images = DragImages(window: captured.window, backdrop: captured.backdrop, screen: screen) else {
                self.drag = nil
                return
            }
            // From here on the drag isn't passed on, so the real window
            // stops; give the moves already on their way time to land.
            drag.holding = true
            drag.heldAt = self.lastPassedDrag
            drag.lastOrigin = self.dragOrigin(drag, mouse: NSEvent.mouseLocation)
            self.drag = drag
            self.showDragMesh(key, images)
        }
    }

    /// A drag whose release was missed (no events at all) must not stay
    /// held: check the button while it lasts.
    private func watchButton(_ key: AXElementKey) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let drag = self.drag, drag.key == key, !drag.released else { return }
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return self.watchButton(key) }
            if drag.mesh != nil {
                self.releaseDrag(nil)
            } else if drag.holding {
                self.cancelHeldDrag()
            } else {
                self.drag = nil
            }
        }
    }

    /// Lets the wobble go, and puts the real window where it will come to
    /// rest straight away (under a cover of what's behind it there), so a
    /// click on the settling window reaches it rather than what's behind.
    ///
    /// `release` is the mouse-up held back from the system, to post once
    /// the cover is up (the system then moves the window); without one (the
    /// release was missed), the window is moved with Accessibility.
    private func releaseDrag(_ release: CGEvent?) {
        guard var drag, let mesh = drag.mesh, !drag.released else {
            release?.post(tap: .cghidEventTap)
            return
        }
        mesh.release()
        drag.released = true
        drag.releasedAt = CACurrentMediaTime()
        let key = drag.key, element = drag.element, target = dragTarget(drag)
        drag.landing = target
        self.drag = drag
        let reach = target.insetBy(dx: -Self.shadowCover, dy: -Self.shadowCover).integral
        let tasks = NSScreen.screens.filter { $0.frame.intersects(reach) }.compactMap { backdrop(on: $0) }
        var placed = false
        let place = { [weak self] in
            guard !placed else { return }
            placed = true
            self?.heldBackRelease = nil
            // Only while its drag lasts: this can run after it's over.
            if self?.drag?.key == key { self?.busy.insert(key) }
            if let release {
                release.post(tap: .cghidEventTap)
            } else {
                var origin = Geometry.cocoaFrameToAX(target).origin
                if let value = AXValueCreate(.cgPoint, &origin) {
                    AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
                }
            }
        }
        if release != nil { heldBackRelease = place }
        // A capture of another screen still on its way: don't keep the
        // release waiting long for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseWait, execute: place)
        Task { @MainActor [weak self] in
            var pieces: [WobblyMesh.Backdrop] = []
            for task in tasks {
                if let piece = await task.value { pieces.append(piece) }
            }
            guard self != nil, !placed else { return }
            guard !mesh.isFinished, !pieces.isEmpty else { return place() }
            mesh.addBackdrops(pieces, area: reach, shown: place)
        }
    }

    /// Lets a press made while `held` is still landing through once it has
    /// landed: its release goes first, then, if the system hasn't put it
    /// where it was let go, Accessibility does, before the press can start
    /// a drag that a move would cancel.
    private func pressAfterLanding(_ press: CGEvent, _ held: Drag) {
        landingPress = press
        heldBackRelease?()
        let target = dragTarget(held), start = CACurrentMediaTime()
        var nudged = false
        func check() {
            let elapsed = CACurrentMediaTime() - start
            let now = Self.serverFrame(held.windowID)
            // By its top-left corner: it may land at another size.
            let landed = now.map { abs($0.minX - target.minX) <= 1 && abs($0.maxY - target.maxY) <= 1 } ?? true
            if !landed, elapsed < 0.15 {
                if elapsed > 0.04, !nudged {
                    nudged = true
                    var origin = Geometry.cocoaFrameToAX(target).origin
                    if let value = AXValueCreate(.cgPoint, &origin) {
                        AXUIElementSetAttributeValue(held.element, kAXPositionAttribute as CFString, value)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { check() }
                return
            }
            if drag?.key == held.key {
                busy.insert(held.key)
                drag?.mesh?.finishNow()
                if drag?.key == held.key { drag = nil }
                busy.remove(held.key)
            }
            // Grabbed again: what it's drawn from is ready, so it can be held
            // from its first move (a capture now would let it move rigidly
            // until done). Unless it landed at another size: some windows
            // take the size they last had on the screen they land on.
            let landedAt = Self.serverFrame(held.windowID) ?? target
            var capturing: Task<DragImages?, Never>?
            // (Not possible, e.g. no backdrop of that screen: the press
            // captures afresh, as any other.)
            if let images = held.images, let screen = Self.screen(for: landedAt),
               images.backdrops.contains(where: { $0.spans == screen.frame }) {
                let reused: Task<DragImages?, Never>
                if landedAt.size == held.size, let same = DragImages(reusing: images, on: screen) {
                    reused = Task { same }
                } else {
                    // Landed at another size: only the window needs taking
                    // again, and now, before the press lets the system drag
                    // it (a capture of a window being dragged waits for the
                    // drag to end).
                    let windowID = held.windowID
                    reused = Task { @MainActor in
                        guard let window = await WindowCapture.shared.captureWindowQuickly(
                            windowID: windowID, pointSize: landedAt.size, near: Geometry.cocoaFrameToAX(landedAt))
                        else { return nil }
                        return DragImages(reusing: images, on: screen, window: window)
                    }
                    capturing = reused
                }
                prefetch = Prefetch(windowID: held.windowID, size: landedAt.size, frame: landedAt, screen: screen,
                                    time: CACurrentMediaTime(), images: reused, element: held.element,
                                    reused: true)
            }
            func letGo() {
                let release = landingRelease
                landingPress = nil
                landingRelease = nil
                press.post(tap: .cghidEventTap)
                release?.post(tap: .cghidEventTap)
            }
            guard let capturing else { return letGo() }
            // Not for long, though.
            var done = false
            Task { @MainActor in
                _ = await capturing.value
                if !done { done = true; letGo() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if !done { done = true; letGo() }
            }
        }
        check()
    }

    /// How far past the real window (and its shadow) the cover reaches: a
    /// move can land before the next frame catches up with it.
    private static let clipSlack: CGFloat = 16

    /// Marks the release we post ourselves.
    private static let heldRelease: Int64 = 0x5755_4C54 // "WULT"
    /// The longest a release waits for its cover.
    private static let releaseWait: TimeInterval = 0.15

    /// A drag must never outlive the mouse button for long: while one is
    /// held, every other drag passes through as a plain move.
    private func watchdog() {
        guard let drag, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        let now = CACurrentMediaTime()
        if drag.mesh == nil {
            guard now - drag.started > 1 else { return }
            NSLog("Compiz Ultron: a drag without its wobble outlived the mouse button; ended it")
            if drag.holding { cancelHeldDrag() } else { self.drag = nil }
        } else if !drag.released {
            NSLog("Compiz Ultron: a drag's release was missed; let it go")
            releaseDrag(nil)
        } else if let releasedAt = drag.releasedAt, now - releasedAt > 4 {
            NSLog("Compiz Ultron: a dragged window's wobble didn't settle; placed it")
            heldBackRelease?()
            placeDraggedWindowNow()
            if self.drag?.key == drag.key {
                self.drag = nil
                busy.remove(drag.key)
            }
        }
    }

    /// What's behind the dragged window on `screen`: captured now if it
    /// hasn't been.
    private func backdrop(on screen: NSScreen) -> Task<WobblyMesh.Backdrop?, Never>? {
        guard var drag else { return nil }
        let frame = screen.frame
        if let known = drag.backdrops.first(where: { $0.screen == frame }) { return known.task }
        let windowID = drag.windowID
        let task = Task { @MainActor () -> WobblyMesh.Backdrop? in
            guard let image = await WindowCapture.shared.captureScreenBehind(
                      windowID: windowID, screenAXFrame: Geometry.cocoaFrameToAX(frame)),
                  let texture = WobblyMesh.texture(image) else { return nil }
            return WobblyMesh.Backdrop(texture: texture, spans: frame)
        }
        drag.backdrops.append((frame, task))
        self.drag = drag
        return task
    }

    /// No wobble after all: let the held window go back to following the
    /// mouse, where it should be by now.
    private func cancelHeldDrag() {
        guard let drag else { return }
        self.drag = nil
        busy.insert(drag.key)
        apply(CGRect(origin: drag.lastOrigin, size: drag.size), to: drag.element, resizing: false) { [weak self] in
            self?.busy.remove(drag.key)
            self?.noteFrame(of: drag.element)
        }
    }

    /// Whether a press (AppKit coordinates) is where a drag of a window at
    /// `frame` starts: its title bar or toolbar.
    private static func inDragArea(_ press: CGPoint, of frame: CGRect) -> Bool {
        frame.contains(press) && frame.maxY - press.y <= dragAreaHeight
    }

    /// A press on another app's title bar. On its close button: take its
    /// picture for its close effect. Elsewhere: capture it and what's behind
    /// it now, in case it turns into a drag.
    private func prefetchForPress(at point: CGPoint) {
        guard Settings.shared.isEnabled, tap != nil else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let normal = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
        // Front to back: the first window under the press is the one hit.
        guard let index = normal.firstIndex(where: { info in
                  guard let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                  return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
                      .contains(point)
              }),
              let pid = normal[index][kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
              let windowID = normal[index][kCGWindowNumber as String] as? CGWindowID,
              let b = normal[index][kCGWindowBounds as String] as? [String: CGFloat],
              !Settings.shared.isExcluded(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        else { return }
        let bounds = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        guard point.y - bounds.minY <= Self.dragAreaHeight else { return }
        let element = Self.window(pid: pid, windowID: windowID)
        if let element, AXBridge.isOnCloseButton(point, of: element) {
            WindowWatcher.shared.closeButtonPressed(on: element)
            return
        }
        guard wobblyOn, let screen = Self.screen(for: Geometry.axFrameToCocoa(bounds)) else { return }
        let pressed = Geometry.axFrameToCocoa(bounds)
        if let prefetch, prefetch.reused, prefetch.windowID == windowID,
           CACurrentMediaTime() - prefetch.time < 0.5 { return }
        if let prefetch, prefetch.windowID == windowID, prefetch.frame.size == pressed.size,
           abs(prefetch.frame.minX - pressed.minX) <= 1, abs(prefetch.frame.minY - pressed.minY) <= 1,
           CACurrentMediaTime() - prefetch.time < 1 { return }
        // A window behind others becomes active on this press and redraws
        // its title bar: capture it once it has.
        let settle: UInt64 = index == 0 ? 0 : 60_000_000
        let screenAX = Geometry.cocoaFrameToAX(screen.frame)
        let otherScreens = NSScreen.screens.map(\.frame).filter { $0 != screen.frame }
        prefetch = Prefetch(windowID: windowID, size: bounds.size, frame: Geometry.axFrameToCocoa(bounds),
                            screen: screen, time: CACurrentMediaTime(),
                            images: Task { @MainActor in
                                if settle > 0 { try? await Task.sleep(nanoseconds: settle) }
                                async let own = WindowCapture.shared.captureWindowAndBackdrop(
                                    windowID: windowID, pointSize: bounds.size, backdropAXRect: screenAX)
                                var others: [(image: CGImage, screen: CGRect)] = []
                                for frame in otherScreens {
                                    if let image = await WindowCapture.shared.captureBehindQuickly(
                                        windowID: windowID, axRect: Geometry.cocoaFrameToAX(frame)) {
                                        others.append((image, frame))
                                    }
                                }
                                guard let r = await own else { return nil }
                                return DragImages(window: r.window, backdrop: r.backdrop, screen: screen,
                                                  others: others)
                            },
                            element: element.flatMap { AXBridge.isStandardWindow($0) ? $0 : nil })
    }

    /// The Accessibility element of another app's window.
    private static func window(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
        return (value as? [AXUIElement])?.first { AXBridge.windowID(for: $0) == windowID }
    }

    /// Before Accessibility reports it (which takes ~0.1 s, by when a fast
    /// drag has carried the window far): has the pressed window started to
    /// move? Asked of the window server, on each drag event.
    private func noticeEarlyMove() {
        guard drag == nil, wobblyOn, let prefetch, let element = prefetch.element,
              CACurrentMediaTime() - prefetch.time < 2, let press = pressMouse,
              Self.inDragArea(press, of: prefetch.frame),
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, prefetch.windowID)
                  as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return }
        let frame = Geometry.axFrameToCocoa(CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0,
                                                   width: b["Width"] ?? 0, height: b["Height"] ?? 0))
        guard frame.size == prefetch.frame.size, frame.origin != prefetch.frame.origin,
              !isFullScreen(element) else { return }
        let key = AXElementKey(element: element)
        guard !busy.contains(key) else { return }
        tracks[key]?.pending?.cancel()
        tracks[key]?.pending = nil
        tracks[key]?.samples = []
        beginDrag(key, element, frame: frame, settled: prefetch.frame)
    }

    /// The drag is held: cover the real window and wobble its capture from
    /// where it is toward the mouse. Moves already on their way to the
    /// window still land after this, so the cover reaches further than
    /// usual, and is checked again once they have.
    private func showDragMesh(_ key: AXElementKey, _ images: DragImages) {
        guard var drag, drag.key == key, drag.holding, !drag.released, drag.mesh == nil else { return }
        // Where the window server has it: Accessibility's answer lags ~0.1 s
        // behind a fast drag.
        guard let real = Self.serverFrame(drag.windowID)
                ?? AXBridge.frame(of: drag.element).map(Geometry.axFrameToCocoa) else { return cancelHeldDrag() }
        // On every screen it reaches (a fast drag may already have carried
        // it onto another).
        let cover = real.insetBy(dx: -Self.shadowCover - Self.inFlightReach,
                                 dy: -Self.shadowCover - Self.inFlightReach).integral
        let values = wobblyValues
        let mesh = WobblyMesh(image: images.window, frame: real, screen: drag.screen, cornerRadius: Self.cornerRadius,
                              stiffness: values["stiffness"], friction: values["friction"],
                              gridResolution: Int(values["gridResolution"]), minGridSize: values["minGridSize"],
                              prepared: (images.windowTexture, images.backdrop, cover),
                              onReady: {},
                              onSettled: { [weak self] mesh in self?.dragFinished(key, mesh) })
        guard let mesh else { return cancelHeldDrag() }
        mesh.addBackdrops(Array(images.backdrops.dropFirst()), area: cover) {}
        mesh.holdWhenSettled = { [weak self] done in self?.placeDraggedWindow(done) }
        // Cover only where the real window is (and where it's landing), so
        // the rest of every screen, a playing video included, stays live.
        Self.coverLive(mesh, windowID: drag.windowID, colorSpace: images.window.colorSpace,
                       also: { [weak self] in self?.drag?.key == key ? self?.drag?.landing : nil },
                       streaming: { [weak self] in self?.drag?.key == key && self?.drag?.released == false })
        mesh.grab(at: NSEvent.mouseLocation, windowOrigin: real.origin)
        drag.lastOrigin = dragOrigin(drag, mouse: NSEvent.mouseLocation)
        mesh.move(windowOrigin: drag.lastOrigin)
        drag.mesh = mesh
        drag.images = images
        drag.snapTargets = WobblyMesh.snapTargets(on: drag.screen, excluding: drag.windowID)
        drag.backdrops = images.backdrops.map { backdrop in (backdrop.spans, Task { backdrop }) }
        self.drag = drag
        keepCovered(key, mesh, covered: [cover], backdrops: images.backdrops)
    }

    /// Once the moves on their way have landed: if the real window ended up
    /// outside the cover, cover where it is too.
    /// For as long as the wobble shows: wherever the real window (and its
    /// shadow) is, it's covered. Moves already on their way still land
    /// after the hold, so it's checked every 30 ms, not just once.
    private func keepCovered(_ key: AXElementKey, _ mesh: WobblyMesh, covered: [CGRect],
                             backdrops: [WobblyMesh.Backdrop]) {
        // Once let go, the window is put under the cover of where it's going.
        guard let drag, drag.key == key, drag.mesh === mesh, !mesh.isFinished, !drag.released else { return }
        var covered = covered
        if let real = Self.serverFrame(drag.windowID) {
            let needed = real.insetBy(dx: -Self.shadowCover, dy: -Self.shadowCover).integral
            if !covered.contains(where: { $0.contains(needed) }) {
                let area = needed.insetBy(dx: -Self.inFlightReach, dy: -Self.inFlightReach).integral
                covered.append(area)
                mesh.addBackdrops(backdrops, area: area) {}
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.keepCovered(key, mesh, covered: covered, backdrops: backdrops)
        }
    }

    /// A window's frame as the window server has it now (AppKit coordinates).
    private static func serverFrame(_ windowID: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return Geometry.axFrameToCocoa(CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0,
                                              width: b["Width"] ?? 0, height: b["Height"] ?? 0))
    }

    /// Where the wobble came to rest: where it was let go, or against the
    /// edge it snapped to.
    private func dragTarget(_ drag: Drag) -> CGRect {
        let origin = (drag.mesh?.floatsFree ?? false) ? drag.mesh!.restingOrigin : drag.lastOrigin
        return CGRect(origin: origin, size: drag.size)
    }

    /// The wobble is over: move the real window under its last frame, then
    /// take the overlay away.
    private func placeDraggedWindow(_ done: @escaping () -> Void) {
        guard let drag else { return done() }
        busy.insert(drag.key)
        apply(dragTarget(drag), to: drag.element, resizing: false, then: done)
    }

    private func placeDraggedWindowNow() {
        guard let drag else { return }
        busy.insert(drag.key)
        var origin = Geometry.cocoaFrameToAX(dragTarget(drag)).origin
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(drag.element, kAXPositionAttribute as CFString, value)
        }
        drag.mesh?.finishNow()
    }

    private func dragFinished(_ key: AXElementKey, _ mesh: WobblyMesh) {
        guard let drag, drag.key == key, drag.mesh === mesh else { return }
        self.drag = nil
        busy.remove(key)
        noteFrame(of: drag.element)
    }

    // MARK: - Maximize and restore (title-bar double click)

    /// The window whose title bar this double click is on, if it should be
    /// taken over: a plain spot (no control), with the system's title-bar
    /// double click set to zoom.
    private func titleBarDoubleClickWindow(at point: CGPoint) -> AXUIElement? {
        guard wobblyOn, wobblyValues.isOn("maximizeEffect") else { return nil }
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
        guard action != "Minimize", action != "None" else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let pid = AXBridge.pid(for: hit), pid != ProcessInfo.processInfo.processIdentifier,
              !Settings.shared.isExcluded(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        else { return nil }
        let role = Self.string(hit, kAXRoleAttribute)
        guard !Self.interactiveRoles.contains(role ?? "") else { return nil }
        var window = hit
        if role != kAXWindowRole {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(hit, kAXWindowAttribute as CFString, &value) == .success,
                  let value else { return nil }
            window = value as! AXUIElement
        }
        guard AXBridge.isStandardWindow(window), !isFullScreen(window), let frame = AXBridge.frame(of: window),
              frame.contains(point), point.y - frame.minY <= Self.titleBarHeight else { return nil }
        // Already filling the screen with nothing of ours to go back to:
        // leave it to the app.
        let cocoa = Geometry.axFrameToCocoa(frame)
        if let screen = Self.screen(for: cocoa), Self.close(cocoa, screen.visibleFrame),
           savedFrames[AXElementKey(element: window)] == nil { return nil }
        return window
    }

    private func zoom(_ element: AXUIElement) {
        let key = AXElementKey(element: element)
        guard drag?.key != key, !busy.contains(key), let ax = AXBridge.frame(of: element),
              let windowID = AXBridge.windowID(for: element) else { return }
        let frame = Geometry.axFrameToCocoa(ax)
        guard let screen = Self.screen(for: frame) else { return }
        let target: CGRect
        let anchor: WobblyMesh.TransformAnchor
        if let saved = savedFrames[key], Self.close(frame, screen.visibleFrame) {
            target = saved
            anchor = .middle
            savedFrames[key] = nil
        } else {
            savedFrames[key] = frame
            target = screen.visibleFrame
            anchor = .corners
        }
        tracks[key]?.mesh?.finishNow()
        busy.insert(key)
        let cover = Self.cover(frame, on: screen)
        Task { @MainActor [weak self] in
            let captured = await WindowCapture.shared.captureWindowAndBackdrop(
                windowID: windowID, pointSize: frame.size, backdropAXRect: Geometry.cocoaFrameToAX(cover))
            guard let self else { return }
            let finished = { [weak self] in
                self?.busy.remove(key)
                self?.tracks[key, default: Track()].settled = target
            }
            guard let captured else {
                self.apply(target, to: element, resizing: true, then: finished)
                return
            }
            let mesh = self.makeMesh(image: captured.window, frame: frame, screen: screen, windowID: windowID,
                                     backdrop: (captured.backdrop, cover),
                                     onSettled: { [weak self] mesh in
                                         finished()
                                         if self?.tracks[key]?.mesh === mesh { self?.tracks[key]?.mesh = nil }
                                     })
            guard let mesh else {
                self.apply(target, to: element, resizing: true, then: finished)
                return
            }
            mesh.holdWhenSettled = { [weak self] done in
                self?.apply(target, to: element, resizing: true, then: done)
            }
            mesh.transform(to: target, duration: self.wobblyValues.duration, anchor: anchor)
            // Keep it alive until it's done.
            self.tracks[key, default: Track()].mesh = mesh
            self.tracks[key, default: Track()].meshFrame = nil
        }
    }

    private static func close(_ a: CGRect, _ b: CGRect, within tolerance: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Moves (and resizes) the real window, then waits until it's there and
    /// redrawn before `then`.
    private func apply(_ frame: CGRect, to element: AXUIElement, resizing: Bool, then: @escaping () -> Void) {
        let ax = Geometry.cocoaFrameToAX(frame)
        // Already there: setting it again can make some apps (Electron)
        // put the window back where it was before.
        if !resizing, let now = AXBridge.frame(of: element), Self.close(now, ax, within: 1) {
            return then()
        }
        var origin = ax.origin
        var size = ax.size
        if resizing, let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
        if resizing, let value = AXValueCreate(.cgSize, &size) {
            // Again, in case the old position kept it from growing.
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
        let start = CACurrentMediaTime()
        func check() {
            let now = AXBridge.frame(of: element)
            if let now, Self.close(now, ax, within: 1) || CACurrentMediaTime() - start > 0.3 {
                // A resized window redraws at its new size a little later.
                DispatchQueue.main.asyncAfter(deadline: .now() + (resizing ? 0.08 : 0.02), execute: then)
            } else if now == nil {
                then()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: check)
            }
        }
        check()
    }

    // MARK: - Changes seen afterwards (resize, or zoom by other means)

    private func scheduleSettle(_ key: AXElementKey, _ element: AXUIElement) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.settle(key, element) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietTime, execute: item)
        return item
    }

    /// The mouse was let go: resizes by hand wobble now.
    private func settleHandResizes() {
        for (key, track) in tracks where track.pending != nil && track.samples.contains(where: \.mouseDown) {
            guard let element = track.element else { continue }
            track.pending?.cancel()
            settle(key, element)
        }
    }

    /// The notifications have stopped: if the mouse is up too, the change
    /// is over.
    private func settle(_ key: AXElementKey, _ element: AXUIElement) {
        guard var track = tracks[key] else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // Still holding an edge.
            track.pending = scheduleSettle(key, element)
            tracks[key] = track
            return
        }
        let samples = track.samples
        let behind = track.behind.map { ($0, track.behindScreen) }
        track.samples = []
        track.pending = nil
        track.behind = nil
        guard let ax = AXBridge.frame(of: element) else {
            tracks[key] = track
            return
        }
        let final = Geometry.axFrameToCocoa(ax)
        let start = track.settled ?? samples.first?.frame ?? final
        track.settled = final
        tracks[key] = track

        // A move without the mouse held: nothing to wobble.
        guard abs(final.width - start.width) > 1 || abs(final.height - start.height) > 1, wobblyOn else { return }
        // Entering or leaving full screen: the window is in another Space.
        guard !isFullScreen(element), !NSScreen.screens.contains(where: { $0.frame == final || $0.frame == start })
        else { return }

        let momentum: (velocities: [SIMD2<Float>], still: Int)?
        if samples.contains(where: \.mouseDown) {
            // Resized by hand: each edge's speed over the last ~60 ms, as
            // our own windows do. One stopped before letting go doesn't
            // wobble.
            guard let last = samples.last, lastMouseUp - last.time < 0.15,
                  let first = samples.last(where: { last.time - $0.time >= 0.06 }) ?? samples.first,
                  last.time - first.time > 0.01 else { return }
            momentum = WobblyMesh.edgeMomentum(from: first.frame, to: last.frame,
                                               over: CGFloat(last.time - first.time))
        } else {
            // Maximized, restored, or resized by the app or a shortcut.
            guard wobblyValues.isOn("maximizeEffect") else { return }
            momentum = WobblyMesh.edgeMomentum(from: start, to: final, over: Self.jumpTime,
                                               maxSpeed: Self.jumpMaxSpeed)
        }
        guard let momentum, let windowID = AXBridge.windowID(for: element),
              let screen = Self.screen(for: final) else { return }
        fling(key, element, windowID: windowID, frame: final, screen: screen, momentum: momentum, behind: behind)
    }

    private func fling(_ key: AXElementKey, _ element: AXUIElement, windowID: CGWindowID, frame: CGRect,
                       screen: NSScreen, momentum: (velocities: [SIMD2<Float>], still: Int),
                       behind: (Task<CGImage?, Never>, CGRect)?) {
        let cover = Self.cover(frame, on: screen)
        Task { @MainActor [weak self] in
            var images: (window: CGImage, backdrop: CGImage)?
            if let (behindTask, behindScreen) = behind, behindScreen == screen.frame,
               let behindImage = await behindTask.value,
               let backdrop = Self.crop(behindImage, of: behindScreen, to: cover),
               let window = await WindowCapture.shared.captureWindowQuickly(
                   windowID: windowID, pointSize: frame.size, near: Geometry.cocoaFrameToAX(cover)) {
                images = (window, backdrop)
            } else {
                images = await WindowCapture.shared.captureWindowAndBackdrop(
                    windowID: windowID, pointSize: frame.size, backdropAXRect: Geometry.cocoaFrameToAX(cover))
            }
            // Changed again while capturing: that change gets its own turn.
            guard let self, let images, var track = self.tracks[key], track.samples.isEmpty,
                  track.mesh == nil, self.drag?.key != key, !self.busy.contains(key),
                  let ax = AXBridge.frame(of: element), Geometry.axFrameToCocoa(ax) == frame else { return }
            let mesh = self.makeMesh(image: images.window, frame: frame, screen: screen, windowID: windowID,
                                     backdrop: (images.backdrop, cover),
                                     onSettled: { [weak self] mesh in
                                         guard let self, self.tracks[key]?.mesh === mesh else { return }
                                         self.tracks[key]?.mesh = nil
                                         self.tracks[key]?.meshFrame = nil
                                     })
            track.mesh = mesh
            track.meshFrame = frame
            self.tracks[key] = track
            mesh?.fling(velocities: momentum.velocities, pinning: [momentum.still])
        }
    }

    // MARK: - Helpers

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func isFullScreen(_ element: AXUIElement) -> Bool {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value) == .success else {
            return false
        }
        return (value as? Bool) ?? false
    }
}
