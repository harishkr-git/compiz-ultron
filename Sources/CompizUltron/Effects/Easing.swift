import Foundation

enum Easing {
    static func easeOutCubic(_ t: Float) -> Float {
        let s = 1 - min(max(t, 0), 1)
        return 1 - s * s * s
    }

    static func easeInOutCubic(_ t: Float) -> Float {
        let t = min(max(t, 0), 1)
        if t < 0.5 { return 4 * t * t * t }
        let s = -2 * t + 2
        return 1 - s * s * s / 2
    }
}
