import AppKit
import ApplicationServices

/// Observes window-create/destroy events across every running application
/// via the Accessibility API, keeps a short-lived screenshot cache per
/// window, and triggers the open/close overlay effects.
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
    }

    private var appContexts: [pid_t: AppContext] = [:]
    private var windowCache: [AXElementKey: WindowInfo] = [:]
    private var refreshTimer: Timer?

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

        // Keep the currently focused window's screenshot reasonably fresh so
        // the close effect doesn't animate a stale frame if the user hasn't
        // moved/resized it recently.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshFocusedWindowSnapshot()
        }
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
        appContexts.removeValue(forKey: app.processIdentifier)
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
    }

    // MARK: - Notification handling

    private func handle(notification: String, element: AXUIElement) {
        guard Settings.shared.isEnabled else { return }

        switch notification {
        case kAXWindowCreatedNotification:
            handleWindowCreated(element)
        case kAXUIElementDestroyedNotification:
            handleWindowDestroyed(element)
        case kAXFocusedWindowChangedNotification:
            trackWindowForDestruction(element)
            captureSnapshot(for: element)
            MainActor.assumeIsolated { ForeignWobble.shared.noteFrame(of: element) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard !isExcluded(element) else { return }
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
    /// remembers its identity so we can find a cached screenshot later.
    private func trackWindowForDestruction(_ element: AXUIElement) {
        guard let pid = AXBridge.pid(for: element), let context = appContexts[pid] else { return }
        let key = AXElementKey(element: element)
        guard windowCache[key] == nil else { return }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(context.axObserver, element, kAXUIElementDestroyedNotification as CFString, refcon)

        let axFrame = AXBridge.frame(of: element) ?? .zero
        let windowID = AXBridge.windowID(for: element) ?? 0
        windowCache[key] = WindowInfo(windowID: windowID, axFrame: axFrame, image: nil)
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
            let key = AXElementKey(element: element)
            if var info = self.windowCache[key] {
                info.image = image
                self.windowCache[key] = info
            }
            let cocoaFrame = Geometry.axFrameToCocoa(axFrame)
            EffectPlayer.playOpen(Settings.shared.openEffect, image: image, frame: cocoaFrame, backdrop: backdrop)
            // The effect's overlay is in front of the cover and draws the
            // same backdrop: gone under it once that's on screen.
            cover?.remove(after: 0.25)
        }
    }

    private func handleWindowDestroyed(_ element: AXUIElement) {
        MainActor.assumeIsolated { ForeignWobble.shared.windowGone(element) }
        let key = AXElementKey(element: element)
        guard let info = windowCache.removeValue(forKey: key), let image = info.image else { return }
        let cocoaFrame = Geometry.axFrameToCocoa(info.axFrame)
        EffectPlayer.playClose(Settings.shared.closeEffect, image: image, frame: cocoaFrame)
    }

    private func captureSnapshot(for element: AXUIElement) {
        guard !isExcluded(element) else { return }
        guard let axFrame = AXBridge.frame(of: element), !Self.isTooSmall(axFrame),
              let windowID = Self.windowID(ofWindow: element),
              !Self.isMenuLevel(windowID) else { return }
        let key = AXElementKey(element: element)

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await WindowCapture.shared.captureImage(windowID: windowID, pointSize: axFrame.size) else { return }
            self.windowCache[key] = WindowInfo(windowID: windowID, axFrame: axFrame, image: image)
        }
    }

    private func refreshFocusedWindowSnapshot() {
        guard Settings.shared.isEnabled else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return }
        guard !Settings.shared.isExcluded(bundleID: frontApp.bundleIdentifier) else { return }

        let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedWindow: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
              let window = focusedWindow else { return }
        captureSnapshot(for: window as! AXUIElement)
        MainActor.assumeIsolated { ForeignWobble.shared.noteFrame(of: window as! AXUIElement) }
    }
}
