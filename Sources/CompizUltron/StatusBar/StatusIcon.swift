import AppKit

/// The menu bar icon: the system's flame symbol in the colours of a fire. Not
/// a template image, which macOS would paint in one colour. It has deeper
/// colours for a light menu bar, where yellow fades into the background.
enum StatusIcon {
    static let image: NSImage = {
        // Heavier than the symbol's usual weight: in colour, its thin outline
        // all but disappears on a coloured menu bar.
        guard let flame = NSImage(systemSymbolName: "flame", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .heavy)) else { return NSImage() }
        // From the base to the tip: yellow, orange and red.
        let onDark = NSGradient(colors: [
            NSColor(srgbRed: 1.00, green: 0.80, blue: 0.18, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.50, blue: 0.11, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.27, blue: 0.36, alpha: 1)])
        // Orange to deep red.
        let onLight = NSGradient(colors: [
            NSColor(srgbRed: 0.96, green: 0.45, blue: 0.00, alpha: 1),
            NSColor(srgbRed: 0.90, green: 0.24, blue: 0.02, alpha: 1),
            NSColor(srgbRed: 0.80, green: 0.06, blue: 0.20, alpha: 1)])
        // Drawn on demand, so it's sharp at any scale and follows the menu
        // bar, which can be light or dark whatever the system's theme is.
        let image = NSImage(size: flame.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // The symbol, then the colours only where the symbol is.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            flame.draw(in: rect)
            context.setBlendMode(.sourceIn)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            (isDark ? onDark : onLight)?.draw(in: rect, angle: 90)
            context.endTransparencyLayer()
            context.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = "Compiz Ultron"
        return image
    }()
}
