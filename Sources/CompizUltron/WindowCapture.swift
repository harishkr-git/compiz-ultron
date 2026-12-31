import AppKit
import ScreenCaptureKit
import CoreGraphics

/// Grabs a still image of a specific on-screen window via ScreenCaptureKit's
/// single-shot screenshot API (macOS 14+). This is what feeds the Metal
/// overlay its "frozen" texture for the close/open effects.
@MainActor
final class WindowCapture {
    static let shared = WindowCapture()

    func captureImage(windowID: CGWindowID, pointSize: CGSize) async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                return nil
            }

            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            config.width = max(1, Int((pointSize.width * scale).rounded()))
            config.height = max(1, Int((pointSize.height * scale).rounded()))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            NSLog("Compiz Ultron: window capture failed for window \(windowID): \(error)")
            return nil
        }
    }

    /// What's on screen *behind* a window, over the window's own rect —
    /// the display captured with that window (and Compiz Ultron's own overlays)
    /// left out. An open effect draws this over another app's real window,
    /// which can't be hidden directly, so the effect can build the window
    /// up from nothing instead of animating on top of it.
    func captureBackdrop(windowID: CGWindowID, axFrame: CGRect) async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }),
                  let display = content.displays.first(where: { $0.frame.intersects(axFrame) }) else {
                return nil
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excluded = [scWindow] + content.windows.filter { $0.owningApplication?.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)

            let config = SCStreamConfiguration()
            config.sourceRect = axFrame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            config.width = max(1, Int((axFrame.width * scale).rounded()))
            config.height = max(1, Int((axFrame.height * scale).rounded()))
            config.showsCursor = false

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            NSLog("Compiz Ultron: backdrop capture failed for window \(windowID): \(error)")
            return nil
        }
    }

    // MARK: - Wobble captures

    /// The list of shareable windows takes tens of milliseconds to fetch.
    /// A wobble starts it as soon as a window begins to change, so it's
    /// ready by the time the change is over.
    private var prefetched: (task: Task<SCShareableContent?, Never>, time: CFTimeInterval)?

    func prefetchContent() {
        if let prefetched, CACurrentMediaTime() - prefetched.time < 0.5 { return }
        prefetched = (Task { try? await SCShareableContent.current }, CACurrentMediaTime())
    }

    func recentContent(containing windowID: CGWindowID) async -> SCShareableContent? {
        if let prefetched, CACurrentMediaTime() - prefetched.time < 2,
           let content = await prefetched.task.value,
           content.windows.contains(where: { $0.windowID == windowID }) {
            return content
        }
        return try? await SCShareableContent.current
    }

    private func scale(for axRect: CGRect) -> CGFloat {
        NSScreen.screens.first { $0.frame.intersects(Geometry.axFrameToCocoa(axRect)) }?.backingScaleFactor ?? 2
    }

    /// A window at `pointSize`, without its shadow.
    func captureWindowQuickly(windowID: CGWindowID, pointSize: CGSize, near axRect: CGRect) async -> CGImage? {
        guard let content = await recentContent(containing: windowID),
              let scWindow = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        return await capture(scWindow, pointSize: pointSize, near: axRect)
    }

    private func capture(_ scWindow: SCWindow, pointSize: CGSize, near axRect: CGRect) async -> CGImage? {
        let scale = scale(for: axRect)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((pointSize.width * scale).rounded()))
        config.height = max(1, Int((pointSize.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: config)
    }

    /// What's behind a window (and Compiz Ultron's own overlays) over
    /// `axRect`, Quartz coordinates.
    func captureBehindQuickly(windowID: CGWindowID, axRect: CGRect) async -> CGImage? {
        guard let content = await recentContent(containing: windowID),
              let scWindow = content.windows.first(where: { $0.windowID == windowID }),
              let display = content.displays.first(where: { $0.frame.intersects(axRect) }) else { return nil }
        let scale = scale(for: axRect)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excluded = [scWindow] + content.windows.filter { $0.owningApplication?.processID == ownPID }
        let config = SCStreamConfiguration()
        config.sourceRect = axRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = max(1, Int((axRect.width * scale).rounded()))
        config.height = max(1, Int((axRect.height * scale).rounded()))
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: excluded), configuration: config)
    }

    /// A window list kept for `captureBehindNewWindow` and
    /// `captureSnapshot`: a fresh one takes 30–150 ms (the first, ~1 s),
    /// longer than a new window takes to show.
    private var standing: SCShareableContent?

    /// A window's picture for its close effect, as soon as possible: a press
    /// on the close button leaves ~0.1 s. From the standing list if it has
    /// the window at this size (where it is doesn't matter), else a new one.
    func captureSnapshot(windowID: CGWindowID, axFrame: CGRect) async -> CGImage? {
        let listed = { self.standing?.windows.first { $0.windowID == windowID } }
        if listed()?.frame.size != axFrame.size, let content = try? await SCShareableContent.current {
            standing = content
        }
        guard let scWindow = listed() else { return nil }
        return await capture(scWindow, pointSize: axFrame.size, near: axFrame)
    }

    /// Fetches the standing window list (again), in the background.
    func refreshStanding() {
        Task { @MainActor in
            if let content = try? await SCShareableContent.current { standing = content }
        }
    }

    /// What's behind a window that's only just been made, over `axRect`
    /// (Quartz coordinates), as soon as possible: from the standing list,
    /// without waiting for a new one. The window (often on screen already
    /// when it's reported) isn't on that list, so it's left out with
    /// everything of its app's, and the rest of the app put back.
    func captureBehindNewWindow(windowID: CGWindowID, axRect: CGRect) async -> CGImage? {
        defer { refreshStanding() }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownerPID = ((CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first?[
            kCGWindowOwnerPID as String] as? pid_t)
        let filter: SCContentFilter
        let display: SCDisplay
        if let ownerPID, let standing, !standing.windows.contains(where: { $0.windowID == windowID }),
           let shown = standing.displays.first(where: { $0.frame.intersects(axRect) }) {
            display = shown
            let apps = standing.applications.filter { $0.processID == ownPID || $0.processID == ownerPID }
            let others = standing.windows.filter { $0.owningApplication?.processID == ownerPID }
            filter = SCContentFilter(display: shown, excludingApplications: apps, exceptingWindows: others)
        } else {
            guard let content = try? await SCShareableContent.current,
                  let shown = content.displays.first(where: { $0.frame.intersects(axRect) }) else { return nil }
            display = shown
            let excluded = content.windows.filter { $0.windowID == windowID || $0.owningApplication?.processID == ownPID }
            filter = SCContentFilter(display: shown, excludingWindows: excluded)
        }
        let scale = scale(for: axRect)
        let config = SCStreamConfiguration()
        config.sourceRect = axRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = max(1, Int((axRect.width * scale).rounded()))
        config.height = max(1, Int((axRect.height * scale).rounded()))
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// A window at `pointSize`, and what's behind it over `backdropAXRect`
    /// (Quartz coordinates), taken together.
    /// What's behind a window over all of another screen (AX coordinates),
    /// for a drag that's reached it. From a fresh window list, so overlays
    /// we put up during the drag are left out too.
    func captureScreenBehind(windowID: CGWindowID, screenAXFrame: CGRect) async -> CGImage? {
        guard let content = try? await SCShareableContent.current,
              let display = content.displays.first(where: { $0.frame.intersects(screenAXFrame) }) else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excluded = content.windows.filter {
            $0.windowID == windowID || $0.owningApplication?.processID == ownPID
        }
        let scale = scale(for: screenAXFrame)
        let config = SCStreamConfiguration()
        config.sourceRect = screenAXFrame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = max(1, Int((screenAXFrame.width * scale).rounded()))
        config.height = max(1, Int((screenAXFrame.height * scale).rounded()))
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: excluded), configuration: config)
    }

    func captureWindowAndBackdrop(windowID: CGWindowID, pointSize: CGSize,
                                  backdropAXRect: CGRect) async -> (window: CGImage, backdrop: CGImage)? {
        async let window = captureWindowQuickly(windowID: windowID, pointSize: pointSize, near: backdropAXRect)
        async let backdrop = captureBehindQuickly(windowID: windowID, axRect: backdropAXRect)
        guard let windowImage = await window, let backdropImage = await backdrop else { return nil }
        return (windowImage, backdropImage)
    }
}

/// Captures one of Compiz Ultron's own windows exactly as the window server
/// composites it: translucent title bar, Liquid Glass controls (the tab
/// strip) and rounded corners included. ScreenCaptureKit's own-process
/// content (macOS 14.4+) needs no Screen Recording permission. It falls back
/// to `captureOwnWindowFrame`, the permission-free layer render, which can't
/// draw window-server materials.
///
/// The window must be on the window list and fully opaque — an alpha-0
/// window captures as blank — but it may be off every display: callers
/// that mustn't show the window yet move it off-screen first.
@MainActor
func captureOwnWindow(_ window: NSWindow) async -> CGImage? {
    if #available(macOS 14.4, *), let image = await captureOwnWindowComposited(window) {
        return image
    }
    return captureOwnWindowFrame(window)
}

@available(macOS 14.4, *)
@MainActor
private func captureOwnWindowComposited(_ window: NSWindow) async -> CGImage? {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    let windowID = CGWindowID(window.windowNumber)
    let size = window.frame.size
    let scale = window.backingScaleFactor
    do {
        let content = try await SCShareableContent.currentProcess
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: config)
    } catch {
        NSLog("Compiz Ultron: own-window capture failed, using layer render: \(error)")
        return nil
    }
}

/// Captures one of Compiz Ultron's own windows — the whole window, title bar and
/// traffic lights included — by rendering the frame view (NSThemeFrame)
/// that hosts the content view into a bitmap. This needs no Accessibility
/// or Screen Recording permission at all — it isn't screen capture, just
/// normal Core Animation compositing — so Compiz Ultron can animate its own
/// windows (e.g. Preferences) even before those permissions are granted.
///
/// Deliberately renders via `CALayer.render(in:)` rather than
/// `cacheDisplay(in:to:)`: the latter only captures content a view draws
/// itself through the legacy `draw(rect:)` path, so any layer-backed control
/// (buttons, popup buttons, sliders, stack-view backgrounds) comes out fully
/// transparent. The result is clipped to the window's rounded corners,
/// which the window server would otherwise apply only on screen.
func captureOwnWindowFrame(_ window: NSWindow) -> CGImage? {
    guard let frameView = window.contentView?.superview, let layer = frameView.layer else { return nil }
    window.contentView?.layoutSubtreeIfNeeded()
    frameView.displayIfNeeded()

    let bounds = frameView.bounds
    let scale = window.backingScaleFactor
    let width = Int((bounds.width * scale).rounded())
    let height = Int((bounds.height * scale).rounded())
    guard width > 0, height > 0,
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height,
                                   bitsPerComponent: 8, bytesPerRow: 0,
                                   space: colorSpace,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return nil
    }
    context.scaleBy(x: scale, y: scale)
    let radius = windowCornerRadius(window)
    context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    // Translucent materials (the title bar, tab-view and sidebar
    // backgrounds) are NSVisualEffectViews whose blur happens in the window
    // server, behind the app: `render(in:)` leaves their backdrop empty and
    // draws only their thin tint. Left like that, the title bar came out
    // dark and the tab view see-through — the desktop showed through the
    // overlay. An opaque window-background base underneath, resolved in
    // the window's own appearance, is what those materials sit on for a
    // window in front, and follows light/dark mode and accent tinting.
    var base = NSColor.windowBackgroundColor.cgColor
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        base = (window.backgroundColor ?? .windowBackgroundColor).cgColor
    }
    context.setFillColor(base)
    context.fill(bounds)
    layer.layoutIfNeeded()
    layer.render(in: context)
    return context.makeImage()
}

/// The radius the window server rounds this window's corners to. AppKit
/// doesn't expose it publicly; its frame view answers `_cornerRadius`
/// (16pt on macOS 26), and 10pt — the long-standing value — is the fallback.
func windowCornerRadius(_ window: NSWindow) -> CGFloat {
    guard let frameView = window.contentView?.superview,
          frameView.responds(to: NSSelectorFromString("_cornerRadius")),
          let radius = frameView.value(forKey: "_cornerRadius") as? CGFloat else {
        return 10
    }
    return radius
}
