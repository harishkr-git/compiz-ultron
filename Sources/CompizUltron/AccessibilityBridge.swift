import Foundation
import ApplicationServices
import CoreGraphics

/// Private but long-stable API (used by Rectangle, Amethyst, yabai, etc.)
/// that resolves the CGWindowID backing an AXUIElement. There is no public
/// replacement; Apple has kept this symbol for over a decade.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXBridge {
    static func windowID(for element: AXUIElement) -> CGWindowID? {
        var windowID: CGWindowID = 0
        let result = _AXUIElementGetWindow(element, &windowID)
        return result == .success ? windowID : nil
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    /// An ordinary document window, not a sheet, panel, popover or dialog.
    static func isStandardWindow(_ element: AXUIElement) -> Bool {
        var subrole: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success else {
            return false
        }
        return (subrole as? String) == kAXStandardWindowSubrole
    }

    /// Whether `point` (Quartz coordinates) is on a window's close button.
    static func isOnCloseButton(_ point: CGPoint, of window: AXUIElement) -> Bool {
        var button: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button, let frame = frame(of: button as! AXUIElement) else { return false }
        return frame.contains(point)
    }

    static func pid(for element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        let result = AXUIElementGetPid(element, &pid)
        return result == .success ? pid : nil
    }
}

/// Wraps an AXUIElement so it can be used as a Dictionary key. AXUIElement
/// is a CFType; CFEqual/CFHash give it value semantics for this purpose.
struct AXElementKey: Hashable {
    let element: AXUIElement

    static func == (lhs: AXElementKey, rhs: AXElementKey) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}
