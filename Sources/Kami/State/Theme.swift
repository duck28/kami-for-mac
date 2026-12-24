import AppKit
import KamiCore
import SwiftUI

extension NSColor {
    convenience init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0x3A5488
        self.init(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    var hex: String {
        guard let c = usingColorSpace(.sRGB) else { return "3A5488" }
        return String(format: "%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
    /// Lighter in dark mode, so accents stay readable on dark paper.
    static func accent(_ hex: String) -> NSColor {
        let base = NSColor(hex: hex)
        return NSColor(name: nil) { $0.isDark ? (base.blended(withFraction: 0.45, of: .white) ?? base) : base }
    }
}
extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }
extension Color {
    init(hex: String) { self.init(nsColor: NSColor(hex: hex)) }
    static func accent(_ hex: String) -> Color { Color(nsColor: .accent(hex)) }
    static let indigoInk = Color.accent("3A5488")
}

extension PageStyle {
    var tint: Color { .accent(accent) }
    var nsTint: NSColor { .accent(accent) }
    var paperColor: Color {
        let (l, d) = (NSColor(hex: paper), NSColor(hex: paperDark))
        return Color(nsColor: NSColor(name: nil) { $0.isDark ? d : l })
    }
    func nsFont(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign = [.serif: .serif, .rounded: .rounded, .mono: .monospaced][font] ?? .default
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
    static let presets: [SavedStyle] = [
        SavedStyle(name: "Plain", style: PageStyle()),
        SavedStyle(name: "Indigo", style: PageStyle(accent: "3A5488", paper: "F4F6FA", dark: "191D27", cover: .folds)),
        SavedStyle(name: "Celadon", style: PageStyle(accent: "3F7A68", paper: "F1F6F3", dark: "18211E", font: .rounded, cover: .ripples, divider: .wave)),
        SavedStyle(name: "Persimmon", style: PageStyle(accent: "B8502C", paper: "FCF5F1", dark: "261C18", cover: .dunes, card: .bold)),
        SavedStyle(name: "Plum", style: PageStyle(accent: "7D3F66", paper: "F9F3F7", dark: "231A20", font: .serif, cover: .dots, divider: .dots)),
        SavedStyle(name: "Ledger", style: PageStyle(accent: "4B5563", paper: "F7F7F5", dark: "1C1D1F", font: .mono, cover: .grid, card: .bordered)),
        SavedStyle(name: "Tea", style: PageStyle(accent: "6B6A2B", paper: "F7F6EA", dark: "20201A", font: .serif, card: .bordered, divider: .space)),
        SavedStyle(name: "Harbour", style: PageStyle(accent: "1F6F8B", paper: "EFF6F8", dark: "152126", cover: .ripples, card: .bold))
    ]
}

/// Generated cover artwork; nothing is loaded from files.
struct CoverView: View {
    let style: PageStyle
    var body: some View {
        Canvas { ctx, size in
            let c = Color(hex: style.accent)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(c.opacity(0.85)))
            let line = Color.white
            switch style.cover {
            case .none: break
            case .folds:
                let n = 7, w = size.width / CGFloat(n)
                for i in 0..<n {
                    var p = Path(); let x = CGFloat(i) * w
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x + w, y: i % 2 == 0 ? size.height * 0.35 : 0))
                    p.addLine(to: CGPoint(x: x + w, y: size.height)); p.addLine(to: CGPoint(x: x, y: size.height)); p.closeSubpath()
                    ctx.fill(p, with: .color(line.opacity(0.05 + Double(i % 3) * 0.06)))
                }
            case .ripples:
                for i in 1..<16 {
                    let r = CGFloat(i) * 26
                    ctx.stroke(Path(ellipseIn: CGRect(x: size.width * 0.78 - r, y: size.height * 0.9 - r, width: 2 * r, height: 2 * r)), with: .color(line.opacity(0.28 - Double(i) * 0.014)), lineWidth: 2)
                }
            case .grid:
                for x in stride(from: 0, to: size.width, by: 20) { ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(line.opacity(0.18))) }
                for y in stride(from: 0, to: size.height, by: 20) { ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(line.opacity(0.18))) }
            case .dunes:
                for i in 0..<4 {
                    var p = Path(); let y = size.height * (0.35 + 0.17 * CGFloat(i))
                    p.move(to: CGPoint(x: 0, y: size.height)); p.addLine(to: CGPoint(x: 0, y: y))
                    for x in stride(from: 0, through: size.width + 12, by: 12) { p.addLine(to: CGPoint(x: x, y: y + sin(x / 90 + CGFloat(i) * 1.7) * 13)) }
                    p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                    ctx.fill(p, with: .color(line.opacity(0.13)))
                }
            case .dots:
                for (r, y) in stride(from: 10.0, to: size.height, by: 22).enumerated() {
                    for x in stride(from: r % 2 == 0 ? 10.0 : 21.0, to: size.width, by: 22) {
                        let d = 3 + 5 * (x / max(size.width, 1))
                        ctx.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)), with: .color(line.opacity(0.25)))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

enum Pref {
    static let path = "workspacePath", recent = "recentWorkspaces", onboarded = "didOnboard"
    static let host = "ollamaHost", chat = "chatModel", embed = "embedModel", temperature = "temperature", context = "contextLength"
    static let think = "allowThinking", instructions = "aiInstructions", appearance = "appearance", historyDays = "historyDays"
    static let semantic = "semanticSearch", assistantEdits = "assistantEdits", calendar = "showSystemCalendar", updates = "checkForUpdates", lastUpdateCheck = "lastUpdateCheck"
    static func register() {
        UserDefaults.standard.register(defaults: [host: "http://localhost:11434", temperature: 0.6, context: 16384, appearance: "system", historyDays: 0, semantic: true, assistantEdits: true])
    }
    static var suggestedLocation: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Kami") }
}
