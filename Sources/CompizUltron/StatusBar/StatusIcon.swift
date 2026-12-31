import AppKit

/// The menu bar icon: the system's flame symbol in the colours of a fire. Not
/// a template image, which macOS would paint in one colour; these colours
/// show up on light and dark menu bars alike.
enum StatusIcon {
    static let image: NSImage = {
        guard let flame = NSImage(systemSymbolName: "flame", accessibilityDescription: nil) else { return NSImage() }
        // Yellow at the base, through orange, to pink at the tip.
        let colors = NSGradient(colors: [
            NSColor(srgbRed: 1.00, green: 0.70, blue: 0.10, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.38, blue: 0.10, alpha: 1),
            NSColor(srgbRed: 0.96, green: 0.13, blue: 0.42, alpha: 1)])
        // Drawn on demand, so it's sharp at any scale.
        let image = NSImage(size: flame.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // The symbol, then the colours only where the symbol is.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            flame.draw(in: rect)
            context.setBlendMode(.sourceIn)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            colors?.draw(in: rect, angle: 90)
            context.endTransparencyLayer()
            context.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = "Compiz Ultron"
        return image
    }()
}
