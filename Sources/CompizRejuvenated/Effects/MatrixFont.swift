import AppKit
import Metal
import MetalKit

/// The letter atlas `matrixFragment` samples: 16 × 16 glyphs, white with a
/// soft glow on black, read from the red channel — the same layout and
/// glyph order as Burn-My-Windows' matrixFont.png (Latin, accented letters,
/// Greek, digits, Cyrillic, symbols), but drawn here at runtime with the
/// system's monospaced font rather than shipping that image.
enum MatrixFont {
    private static var cache: [ObjectIdentifier: MTLTexture] = [:]

    private static let glyphs: [String] = {
        let sets = [
            "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
            "abcdefghijklmnopqrstuvwxyz",
            "ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïð",
            "ΑαΒβΓγΔδΕεΖζΗηΘθΙιΚκΛλΜμΝνΞξΟοΠπΡρΣσΤτΥυΦφΧχΨψΩω",
            "1234567890",
            "АаБбВвГгДдЕеЖжЗзИиЙйКкЛлМмНнОоПпРрСсТтУуФфХхЦцЧчШшЩщЪъЫыЬьЭэЮюЯя",
            "!\"#$%&()*+,-./:;<=>?@©§[\\]{|}~ªº¿®¬½¼¡¶",
        ]
        let all = sets.joined().map(String.init)
        return Array((all + all).prefix(256))
    }()

    static func texture(device: MTLDevice) -> MTLTexture? {
        let key = ObjectIdentifier(device)
        if let cached = cache[key] { return cached }
        guard let image = makeAtlas(),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
                  .SRGB: false, .generateMipmaps: false
              ]) else {
            return nil
        }
        cache[key] = texture
        return texture
    }

    private static func makeAtlas() -> CGImage? {
        let cell = 32
        let size = cell * 16
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))

        let font = NSFont.monospacedSystemFont(ofSize: 22, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // A soft white glow around each glyph, as in BMW's atlas.
        context.setShadow(offset: .zero, blur: 4, color: CGColor(gray: 1, alpha: 0.9))
        for (index, glyph) in glyphs.enumerated() {
            let column = index % 16, row = index / 16
            let text = NSAttributedString(string: glyph, attributes: attributes)
            let bounds = text.size()
            // Row 0 at the top of the image (texture v = 0).
            let origin = CGPoint(x: CGFloat(column * cell) + (CGFloat(cell) - bounds.width) / 2,
                                 y: CGFloat(size - (row + 1) * cell) + (CGFloat(cell) - bounds.height) / 2)
            text.draw(at: origin)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
