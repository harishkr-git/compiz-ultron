import AppKit

/// The menu bar icon: the system's flame symbol in the colours of a fire. Not
/// a template image, which macOS would paint in one colour; these colours
/// show up on light and dark menu bars alike.
enum StatusIcon {
    static let image: NSImage = {
        // Heavier than the symbol's usual weight: in colour, its thin outline
        // all but disappears on a coloured menu bar.
        guard let flame = NSImage(systemSymbolName: "flame", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .heavy)) else { return NSImage() }
        // Yellow at the base, through orange, to red at the tip.
        let colors = NSGradient(colors: [
            NSColor(srgbRed: 1.00, green: 0.80, blue: 0.18, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.50, blue: 0.11, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.27, blue: 0.36, alpha: 1)])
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
