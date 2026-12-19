import AppKit
import CoreGraphics

enum Geometry {
    /// Accessibility (and CGWindowList) report frames in "Quartz display
    /// space": origin at the top-left of the primary display, Y growing
    /// downward. AppKit's NSScreen/NSWindow frames use a bottom-left origin
    /// with Y growing upward. This converts the former into the latter so
    /// an overlay NSWindow lines up with the real window underneath it.
    static func axFrameToCocoa(_ axFrame: CGRect) -> CGRect {
        guard let primary = NSScreen.screens.first else { return axFrame }
        let primaryHeight = primary.frame.height
        let y = primaryHeight - axFrame.origin.y - axFrame.height
        return CGRect(x: axFrame.origin.x, y: y, width: axFrame.width, height: axFrame.height)
    }

    /// The same flip the other way (it's its own inverse).
    static func cocoaFrameToAX(_ cocoaFrame: CGRect) -> CGRect {
        axFrameToCocoa(cocoaFrame)
    }
}
