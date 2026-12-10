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
            NSLog("Compiz Rejuvenated: window capture failed for window \(windowID): \(error)")
            return nil
        }
    }

    /// What's on screen *behind* a window, over the window's own rect —
    /// the display captured with that window (and Compiz Rejuvenated's own overlays)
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
            NSLog("Compiz Rejuvenated: backdrop capture failed for window \(windowID): \(error)")
            return nil
        }
    }
}

/// Captures one of Compiz Rejuvenated's own windows exactly as the window server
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
        NSLog("Compiz Rejuvenated: own-window capture failed, using layer render: \(error)")
        return nil
    }
}

/// Captures one of Compiz Rejuvenated's own windows — the whole window, title bar and
/// traffic lights included — by rendering the frame view (NSThemeFrame)
/// that hosts the content view into a bitmap. This needs no Accessibility
/// or Screen Recording permission at all — it isn't screen capture, just
/// normal Core Animation compositing — so Compiz Rejuvenated can animate its own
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
