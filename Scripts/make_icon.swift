// Draws the app icon and writes Resources/AppIcon.icns. Only needed after
// changing the drawing below; the .icns is kept in the repository.
//
//     swift Scripts/make_icon.swift
//
// The menu bar icon is separate: Sources/CompizUltron/StatusBar/StatusIcon.swift.
import AppKit
import SwiftUI

// MARK: Drawing helpers

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
}

extension CGContext {
    func fill(_ path: CGPath, _ colors: CGGradient, from start: CGPoint, to end: CGPoint) {
        saveGState()
        addPath(path)
        clip()
        drawLinearGradient(colors, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func fill(_ path: CGPath, _ fill: CGColor, shadow: CGColor, blur: CGFloat, dy: CGFloat = 0) {
        saveGState()
        setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: shadow)
        addPath(path)
        setFillColor(fill)
        fillPath()
        restoreGState()
    }
}

// MARK: Shapes, on a 1024 × 1024 canvas with y going up

/// Apple's icon shape: 824 points wide, with room around it for the shadow.
let tile = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
    .path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath

/// A window bent the way a dragged one is. Its points are given from the
/// centre of the window.
struct BentWindow {
    var center: CGPoint
    var size: CGSize
    var bend: CGFloat
    var angle: CGFloat

    var rect: CGRect { CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height) }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let u = x / (size.width / 2), v = y / (size.height / 2)
        let bentX = x + bend * (0.95 * sin(v * 1.9 + 0.3) + 0.25 * u * v)
        let bentY = y + bend * (0.85 * sin(u * 2.5 - 0.35) + 0.2 * u * v)
        return CGPoint(x: center.x + bentX * cos(angle) - bentY * sin(angle),
                       y: center.y + bentX * sin(angle) + bentY * cos(angle))
    }

    func path(_ rect: CGRect, radius: CGFloat = 0) -> CGPath {
        var points: [CGPoint] = []
        func side(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            for i in 0..<60 {
                let t = CGFloat(i) / 60
                points.append(point(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t))
            }
        }
        func corner(_ x: CGFloat, _ y: CGFloat, from degrees: CGFloat) {
            for i in 0..<24 {
                let a = (degrees + 90 * CGFloat(i) / 24) * .pi / 180
                points.append(point(x + radius * cos(a), y + radius * sin(a)))
            }
        }
        let r = radius
        side(rect.minX + r, rect.minY, rect.maxX - r, rect.minY)
        corner(rect.maxX - r, rect.minY + r, from: -90)
        side(rect.maxX, rect.minY + r, rect.maxX, rect.maxY - r)
        corner(rect.maxX - r, rect.maxY - r, from: 0)
        side(rect.maxX - r, rect.maxY, rect.minX + r, rect.maxY)
        corner(rect.minX + r, rect.maxY - r, from: 90)
        side(rect.minX, rect.maxY - r, rect.minX, rect.minY + r)
        corner(rect.minX + r, rect.minY + r, from: 180)
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }
}

/// Builds a closed outline from curves given in fractions of `rect`.
func outline(in rect: CGRect, start: (CGFloat, CGFloat),
             _ curves: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)]) -> CGPath {
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
    let path = CGMutablePath()
    path.move(to: at(start.0, start.1))
    for c in curves { path.addCurve(to: at(c.4, c.5), control1: at(c.0, c.1), control2: at(c.2, c.3)) }
    path.closeSubpath()
    return path
}

func flame(in rect: CGRect) -> CGPath {
    outline(in: rect, start: (0.50, 0), [
        (0.20, 0.000, 0.00, 0.167, 0.02, 0.367),
        (0.03, 0.517, 0.15, 0.600, 0.13, 0.740),
        (0.23, 0.690, 0.29, 0.610, 0.30, 0.500),
        (0.34, 0.670, 0.37, 0.850, 0.57, 1.000),
        (0.54, 0.820, 0.78, 0.717, 0.77, 0.500),
        (0.83, 0.540, 0.87, 0.600, 0.87, 0.670),
        (0.96, 0.567, 1.02, 0.450, 0.98, 0.317),
        (0.94, 0.117, 0.76, 0.000, 0.50, 0.000)])
}

func flameCore(in rect: CGRect) -> CGPath {
    outline(in: rect, start: (0.50, 0), [
        (0.20, 0.00, 0.00, 0.20, 0.04, 0.42),
        (0.08, 0.66, 0.44, 0.72, 0.54, 1.00),
        (0.62, 0.78, 0.98, 0.66, 0.96, 0.40),
        (0.95, 0.18, 0.78, 0.00, 0.50, 0.00)])
}

// MARK: The icon

/// `small` is for 32 pixels and less: everything bigger, nothing fiddly.
func drawIcon(_ g: CGContext, small: Bool) {
    g.fill(tile, color(0x1A1038), shadow: color(0, 0.35), blur: 24, dy: -10)
    g.fill(tile, gradient([(0, color(0x6A35E8)), (0.5, color(0x35187F)), (1, color(0x140934))]),
           from: CGPoint(x: 330, y: 924), to: CGPoint(x: 700, y: 100))

    // Firelight on the backdrop.
    g.saveGState()
    g.addPath(tile)
    g.clip()
    g.drawRadialGradient(gradient([(0, color(0xFF5A1F, 0.6)), (0.45, color(0xFF3D55, 0.26)), (1, color(0xFF3D55, 0))]),
                         startCenter: CGPoint(x: 512, y: 300), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 300), endRadius: 500, options: [])
    g.restoreGState()

    // The window.
    let window = BentWindow(center: CGPoint(x: 512, y: small ? 560 : 556),
                            size: small ? CGSize(width: 650, height: 520) : CGSize(width: 600, height: 462),
                            bend: 27, angle: -0.05)
    let frame = window.rect, bar = frame.height * (small ? 0.26 : 0.2)
    let shape = window.path(frame, radius: small ? 74 : 62)
    g.fill(shape, color(0xFFFFFF), shadow: color(0x05010F, 0.6), blur: 60, dy: -24)
    g.fill(shape, gradient([(0, color(0xFFFFFF)), (1, color(0xCFC3FF))]),
           from: CGPoint(x: 0, y: window.center.y + frame.height / 2), to: CGPoint(x: 0, y: window.center.y - frame.height / 2))
    g.saveGState()
    g.addPath(shape)
    g.clip()
    g.addPath(window.path(CGRect(x: frame.minX - 40, y: frame.maxY - bar, width: frame.width + 80, height: bar + 60)))
    g.setFillColor(color(small ? 0xB9A8F7 : 0xE1D8FF))
    g.fillPath()
    g.restoreGState()
    if !small {
        for (i, dot) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            let p = window.point(frame.minX + 66 + CGFloat(i) * 65, frame.maxY - bar / 2)
            g.setFillColor(color(UInt32(dot)))
            g.fillEllipse(in: CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44))
        }
    }

    // The fire.
    let fire = small ? CGRect(x: 292, y: 150, width: 440, height: 540) : CGRect(x: 332, y: 180, width: 370, height: 480)
    let flames = flame(in: fire)
    g.fill(flames, color(0xFF5A1F), shadow: color(0xFF4B1F, 0.8), blur: small ? 30 : 64)
    g.fill(flames, gradient([(0, color(0xFFA51F)), (0.42, color(0xFF5A1F)), (0.8, color(0xF9266B)), (1, color(0xD91A8C))]),
           from: CGPoint(x: 0, y: fire.minY), to: CGPoint(x: 0, y: fire.maxY))
    let core = CGRect(x: fire.minX + fire.width * 0.22, y: fire.minY, width: fire.width * 0.56, height: fire.height * 0.6)
    g.fill(flameCore(in: core), gradient([(0, color(0xFFF6C9)), (0.4, color(0xFFD93B)), (1, color(0xFF9A1F))]),
           from: CGPoint(x: 0, y: core.minY), to: CGPoint(x: 0, y: core.maxY))

    // Light along the top edge.
    g.addPath(tile)
    g.clip()
    g.addPath(tile)
    g.setLineWidth(7)
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(gradient([(0, color(0xFFFFFF, 0.55)), (0.4, color(0xFFFFFF, 0.08)), (1, color(0xFFFFFF, 0.16))]),
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
}

func icon(pixels: Int) -> CGImage {
    // Drawn large and scaled down: shadows keep their size relative to the icon.
    func context(_ size: Int) -> CGContext {
        CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let full = context(1024)
    drawIcon(full, small: pixels <= 32)
    guard pixels < 1024 else { return full.makeImage()! }
    let scaled = context(pixels)
    scaled.interpolationQuality = .high
    scaled.draw(full.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return scaled.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { fatalError("Couldn't write \(url.lastPathComponent)") }
}

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    write(icon(pixels: size), to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    write(icon(pixels: size * 2), to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", project.appendingPathComponent("Resources/AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
write(icon(pixels: 256), to: project.appendingPathComponent("Docs/media/icon.png"))
print("Wrote Resources/AppIcon.icns and Docs/media/icon.png")
