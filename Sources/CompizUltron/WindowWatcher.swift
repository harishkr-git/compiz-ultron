import AppKit
import ApplicationServices

/// Observes window-create/destroy events across every running application
/// via the Accessibility API, keeps a picture of the windows in use, and
/// triggers the open/close overlay effects.
///
/// A window is gone by the time it's reported closed, so its close effect
/// needs a picture from before. One is taken only when something happens to
/// the window: it opens, comes to the front or is resized, or its close
/// button is pressed. Never on a timer: macOS then lists the app as
/// recording the screen for as long as the Mac is in use.
final class WindowWatcher {
    static let shared = WindowWatcher()

    private struct AppContext {
        let pid: pid_t
        let axObserver: AXObserver
        let axApp: AXUIElement
    }

    private struct WindowInfo {
        let windowID: CGWindowID
        var axFrame: CGRect
        var image: CGImage?
        /// When `image` was taken.
        var taken: CFTimeInterval = 0
    }

    /// The most memory the pictures may take; the newest are kept. A window
    /// is usually closed while it's in front, and one maximized on a Retina
    /// display takes 20 MB.
    private static let pictureBudget = 100 * 1024 * 1024

    private var appContexts: [pid_t: AppContext] = [:]
    private var windowCache: [AXElementKey: WindowInfo] = [:]
    /// Windows whose picture is being taken.
    private var capturing: Set<AXElementKey> = []
    /// Windows being moved or resized: what to do once they're still.
    private var changing: [AXElementKey: DispatchWorkItem] = [:]

    private init() {}

    func start() {
        // Drags and title-bar double clicks on other apps' windows.
        DispatchQueue.main.async { MainActor.assumeIsolated { ForeignWobble.shared.start() } }
        // Ready for the first window opened: the first list takes ~1 s.
        DispatchQueue.main.async { MainActor.assumeIsolated { WindowCapture.shared.refreshStanding() } }
        for app in NSWorkspace.shared.runningApplications {
            observe(app: app)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        // An app coming forward needn't report a change of focused window.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    // MARK: - App lifecycle

    @objc private func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        // Give the app a moment to finish launching before we attach.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.observe(app: app)
        }
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        appContexts.removeValue(forKey: pid)
        // Its windows may never be reported closed. Not at once: a report
        // still on its way plays that window's close effect.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.forgetWindows(of: pid) }
    }

    private func forgetWindows(of pid: pid_t) {
        for key in windowCache.keys where AXBridge.pid(for: key.element) == pid { forget(key) }
        MainActor.assumeIsolated { ForeignWobble.shared.appGone(pid) }
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        noteFocusedWindow(of: app.processIdentifier)
    }

    private func observe(app: NSRunningApplication) {
        guard app.activationPolicy == .regular else { return }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        guard appContexts[app.processIdentifier] == nil else { return }

        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let watcher = Unmanaged<WindowWatcher>.fromOpaque(refcon).takeUnretainedValue()
            watcher.handle(notification: notification as String, element: element)
        }

        guard AXObserverCreate(pid, callback, &observer) == .success, let axObserver = observer else {
            return
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(axObserver, axApp, kAXWindowCreatedNotification as CFString, refcon)
        AXObserverAddNotification(axObserver, axApp, kAXFocusedWindowChangedNotification as CFString, refcon)
        // For Wobbly after another app's window is resized or maximized.
        AXObserverAddNotification(axObserver, axApp, kAXWindowMovedNotification as CFString, refcon)
        AXObserverAddNotification(axObserver, axApp, kAXWindowResizedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(axObserver), .defaultMode)

        appContexts[pid] = AppContext(pid: pid, axObserver: axObserver, axApp: axApp)
        if app.isActive { noteFocusedWindow(of: pid) }
    }

    // MARK: - Notification handling

    private func handle(notification: String, element: AXUIElement) {
        // Even while turned off: what's kept for the window has to go.
        if notification == kAXUIElementDestroyedNotification { return handleWindowDestroyed(element) }
        guard Settings.shared.isEnabled else { return }

        switch notification {
        case kAXWindowCreatedNotification:
            handleWindowCreated(element)
        case kAXFocusedWindowChangedNotification:
            windowFocused(element)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard !isExcluded(element) else { return }
            updateOnceStill(element)
            MainActor.assumeIsolated { ForeignWobble.shared.windowChanged(element) }
        default:
            break
        }
    }

    private func isExcluded(_ element: AXUIElement) -> Bool {
        guard let pid = AXBridge.pid(for: element),
              let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return Settings.shared.isExcluded(bundleID: app.bundleIdentifier)
    }

    /// Registers for the destroyed notification on a specific window element
    /// (required by the AX API — it won't fire on the app element) and
    /// remembers its identity so we can find its picture later.
    private func trackWindowForDestruction(_ element: AXUIElement) {
        guard let pid = AXBridge.pid(for: element), let context = appContexts[pid] else { return }
        let key = AXElementKey(element: element)
        guard windowCache[key] == nil else { return }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(context.axObserver, element, kAXUIElementDestroyedNotification as CFString, refcon)

        let axFrame = AXBridge.frame(of: element) ?? .zero
        let windowID = AXBridge.windowID(for: element) ?? 0
        windowCache[key] = WindowInfo(windowID: windowID, axFrame: axFrame, image: nil)
        // It may only just have opened: a picture once it's had time to load.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.captureSnapshot(for: element) }
    }

    /// Lets go of all that's kept for a window.
    @discardableResult
    private func forget(_ key: AXElementKey) -> WindowInfo? {
        changing.removeValue(forKey: key)?.cancel()
        return windowCache.removeValue(forKey: key)
    }

    /// Smaller than any real window: macOS opens and closes tiny untitled
    /// "dialogs" (66 × 20 pt, over the traffic lights) as apps come
    /// forward. An effect on one played as a speck of noise beside the
    /// window.
    private static func isTooSmall(_ axFrame: CGRect) -> Bool {
        axFrame.width < 100 || axFrame.height < 50
    }

    /// The window server's window behind `element`, if it is a window
    /// one opens and closes: not a pop-up the app draws as a window of its
    /// own, which says nothing of what it is (subrole AXUnknown). Opera's
    /// context menu, its address bar's suggestions and the shade over the
    /// page under them are such windows: effects on them broke up the
    /// suggestions, and the page, as you typed.
    private static func windowID(ofWindow element: AXUIElement) -> CGWindowID? {
        var role: AnyObject?, subrole: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (role as? String) == kAXWindowRole, (subrole as? String) != kAXUnknownSubrole else { return nil }
        return AXBridge.windowID(for: element)
    }

    /// A menu, pop-up or the like: at the menu bar's level or above (a
    /// context menu: 101). Effects on Opera's showed a shrunken copy of the
    /// whole browser window behind the menu, and broke it up when the menu
    /// went. Not listed yet (a window just made): not one.
    private static func isMenuLevel(_ windowID: CGWindowID) -> Bool {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
              let layer = info[kCGWindowLayer as String] as? Int else { return false }
        return layer >= Int(CGWindowLevelForKey(.mainMenuWindow))
    }

    private func handleWindowCreated(_ element: AXUIElement) {
        guard !isExcluded(element) else { return }
        guard let axFrame = AXBridge.frame(of: element), !Self.isTooSmall(axFrame),
              let windowID = Self.windowID(ofWindow: element) else { return }
        trackWindowForDestruction(element)

        // Hidden at once behind what's behind it: capturing the window
        // itself has to wait for its first paint.
        let cover = Task { @MainActor in
            await OpenCover.show(windowID: windowID, axFrame: axFrame, skip: { Self.isMenuLevel(windowID) })
        }
        // Let the window finish its first real paint before we screenshot it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.playOpen(element, windowID: windowID, axFrame: axFrame, cover: cover)
        }
    }

    /// Captures the window and plays the open effect, at once: any wait
    /// shows the window before its effect (unless it's covered).
    private func playOpen(_ element: AXUIElement, windowID: CGWindowID, axFrame: CGRect,
                          cover coverTask: Task<OpenCover?, Never>) {
        guard !Self.isMenuLevel(windowID) else {
            Task { @MainActor in await coverTask.value?.remove() }
            return
        }
        Task { @MainActor in
            let cover = await coverTask.value
            async let capturedImage = WindowCapture.shared.captureImage(windowID: windowID, pointSize: axFrame.size)
            async let capturedBackdrop = cover == nil
                ? WindowCapture.shared.captureBackdrop(windowID: windowID, axFrame: axFrame) : nil
            guard let image = await capturedImage else {
                cover?.remove()
                return
            }
            let backdrop = await capturedBackdrop ?? cover?.image
            self.keep(image, axFrame: axFrame, of: AXElementKey(element: element))
            let cocoaFrame = Geometry.axFrameToCocoa(axFrame)
            EffectPlayer.playOpen(Settings.shared.openEffect, image: image, frame: cocoaFrame, backdrop: backdrop)
            // The effect's overlay is in front of the cover and draws the
            // same backdrop: gone under it once that's on screen.
            cover?.remove(after: 0.25)
        }
    }

    private func handleWindowDestroyed(_ element: AXUIElement) {
        MainActor.assumeIsolated { ForeignWobble.shared.windowGone(element) }
        guard let info = forget(AXElementKey(element: element)), let image = info.image,
              Settings.shared.isEnabled else { return }
        let cocoaFrame = Geometry.axFrameToCocoa(info.axFrame)
        EffectPlayer.playClose(Settings.shared.closeEffect, image: image, frame: cocoaFrame)
    }

    // MARK: - Pictures for the close effect

    /// The app's focused window, now that the app has come to the front.
    private func noteFocusedWindow(of pid: pid_t) {
        var window: AnyObject?
        guard Settings.shared.isEnabled, let context = appContexts[pid],
              AXUIElementCopyAttributeValue(context.axApp, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window else { return }
        windowFocused(window as! AXUIElement)
    }

    private func windowFocused(_ element: AXUIElement) {
        trackWindowForDestruction(element)
        // Once its title bar has been redrawn as the active one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.captureSnapshot(for: element) }
        MainActor.assumeIsolated { ForeignWobble.shared.noteFrame(of: element) }
    }

    /// A window's close button was pressed; the window goes on the release.
    func closeButtonPressed(on element: AXUIElement) {
        trackWindowForDestruction(element)
        captureSnapshot(for: element)
    }

    /// A window is being moved or resized: once it's still, notes where it
    /// is, and takes its picture again if it's another size.
    private func updateOnceStill(_ element: AXUIElement) {
        let key = AXElementKey(element: element)
        guard windowCache[key] != nil else { return }
        changing[key]?.cancel()
        let update = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.changing[key] = nil
            guard let info = self.windowCache[key], let axFrame = AXBridge.frame(of: element) else { return }
            if info.image != nil, info.axFrame.size == axFrame.size {
                self.windowCache[key]?.axFrame = axFrame
            } else {
                self.captureSnapshot(for: element)
            }
        }
        changing[key] = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: update)
    }

    private func captureSnapshot(for element: AXUIElement) {
        let key = AXElementKey(element: element)
        guard Settings.shared.isEnabled, windowCache[key] != nil, !capturing.contains(key),
              !isExcluded(element) else { return }
        guard let axFrame = AXBridge.frame(of: element), !Self.isTooSmall(axFrame),
              let windowID = Self.windowID(ofWindow: element),
              !Self.isMenuLevel(windowID) else { return }

        capturing.insert(key)
        Task { @MainActor [weak self] in
            let image = await WindowCapture.shared.captureSnapshot(windowID: windowID, axFrame: axFrame)
            self?.capturing.remove(key)
            if let image { self?.keep(image, axFrame: axFrame, of: key) }
        }
    }

    /// Keeps a window's picture, unless it closed while it was being taken
    /// (nothing would ever let go of it), and drops the oldest over budget.
    private func keep(_ image: CGImage, axFrame: CGRect, of key: AXElementKey) {
        guard var info = windowCache[key] else { return }
        info.axFrame = axFrame
        info.image = image
        info.taken = CACurrentMediaTime()
        windowCache[key] = info

        var total = 0
        for (other, info) in windowCache.sorted(by: { $0.value.taken > $1.value.taken }) {
            guard let picture = info.image else { continue }
            total += picture.bytesPerRow * picture.height
            if total > Self.pictureBudget, other != key { windowCache[other]?.image = nil }
        }
    }
}
