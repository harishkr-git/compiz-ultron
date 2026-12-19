import AppKit

/// What's behind another app's window that's just opened, shown over it
/// at once: the open effect needs the window painted before it can capture
/// it (~0.12 s, then the capture), and the window showed by itself all
/// that time before its effect began. The effect draws the same image
/// under the window it builds up, so the cover goes once that's up.
@MainActor
final class OpenCover {
    /// What's behind the window: the open effect's backdrop.
    let image: CGImage
    private let panel: NSPanel

    private init(image: CGImage, panel: NSPanel) {
        self.image = image
        self.panel = panel
    }

    /// Covers `windowID` (Quartz `axFrame`) with what's behind it, at once
    /// (never with the window itself: left out of the capture once it's
    /// listed, not on screen before). Nil if the capture fails, or `skip`
    /// says no.
    static func show(windowID: CGWindowID, axFrame: CGRect, skip: @escaping () -> Bool) async -> OpenCover? {
        guard let image = await WindowCapture.shared.captureBehindNewWindow(windowID: windowID, axRect: axFrame),
              !skip() else { return nil }
        let frame = Geometry.axFrameToCocoa(axFrame)
        let panel = OverlayWindow.makePanel(frame: frame)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resize
        panel.contentView = view
        panel.orderFrontRegardless()
        let cover = OpenCover(image: image, panel: panel)
        // Never left over the window, whatever becomes of its effect.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { cover.remove() }
        return cover
    }

    /// Takes the cover away, `delay` from now: after the effect's own
    /// overlay (ordered in front of it) has drawn its first frame.
    func remove(after delay: TimeInterval = 0) {
        guard delay > 0 else { return panel.orderOut(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [panel] in panel.orderOut(nil) }
    }
}
