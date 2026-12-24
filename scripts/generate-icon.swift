// Draws Resources/AppIcon.icns. Run: swift scripts/generate-icon.swift
import AppKit
func color(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let n = base * k, s = CGFloat(n)
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSGradient(starting: color(0xF8F7F2), ending: color(0xDDE3EE))!.draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -90)
    func shape(_ p: [(Double, Double)], _ c: UInt32) {
        let b = NSBezierPath()
        for (i, q) in p.enumerated() { let pt = NSPoint(x: s * (0.2 + 0.6 * q.0), y: s * (0.8 - 0.6 * q.1)); i == 0 ? b.move(to: pt) : b.line(to: pt) }
        b.close(); color(c).setFill(); b.fill()
    }
    shape([(0.2, 0.12), (0.4, 0.12), (0.4, 0.88), (0.2, 0.88)], 0x6F8BC2)
    shape([(0.4, 0.42), (0.62, 0.12), (0.86, 0.12), (0.4, 0.74)], 0xA9BCE0)
    shape([(0.4, 0.42), (0.53, 0.56), (0.4, 0.74)], 0x3A5488)
    shape([(0.53, 0.56), (0.655, 0.392), (0.88, 0.88), (0.65, 0.88)], 0x4C69A3)
    try r.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(base)x\(base)\(k == 2 ? "@2x" : "").png"))
} }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
