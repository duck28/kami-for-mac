import AppKit
import SwiftUI

// Kami's own controls: flat, quiet, one radius, one accent. They replace the standard macOS look of
// buttons, dropdowns, segmented pickers, switches and fields.

enum Ink {
    /// One radius family: 6 inside a control, 8 for controls, 12 for panels and cards.
    static let inner: CGFloat = 6, radius: CGFloat = 8, outer: CGFloat = 12
    static let height: CGFloat = 28
    static let fill = Color.primary.opacity(0.055)
    static let hover = Color.primary.opacity(0.095)
    static let line = Color.primary.opacity(0.11)
    /// Quieter text. The system's secondary colour stays below a contrast of 4.5:1 on white.
    static let dim = Color.primary.opacity(0.72)
    /// Text on a filled accent; the accent is light in dark mode.
    static let onAccent = Color(nsColor: .textBackgroundColor)
    static let danger = pair("B3261E", "FF8A80"), warn = pair("8A5300", "F0B45C"), good = pair("23703F", "7CCB97")
    /// Surface of popups, and of the chosen segment, which must stand out from the fill around it.
    static let panel = pair("FFFFFF", "2A2B2E"), raised = pair("FFFFFF", "54565B")
    private static func pair(_ light: String, _ dark: String) -> Color {
        let (l, d) = (NSColor(hex: light), NSColor(hex: dark))
        return Color(nsColor: NSColor(name: nil) { $0.isDark ? d : l })
    }
}

extension View {
    /// A readable placeholder for a text field with an empty prompt; the system one is too pale and ignores colours.
    /// `label` is the field's name for VoiceOver, if the placeholder is only an example.
    func hint(_ s: String, _ empty: Bool, label: String? = nil) -> some View {
        accessibilityLabel(label ?? s).overlay(alignment: .topLeading) { if empty { Text(s).foregroundStyle(Ink.dim).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) } }
    }
    /// Hides a control until the pointer is near. At an opacity of 0 VoiceOver would not find it either.
    func revealed(_ on: Bool) -> some View { opacity(on ? 1 : 0.002) }
}

/// Items in a row that wraps. One that is wider than the whole row gets the row's width.
struct Flow: Layout {
    var spacing: CGFloat = 8, line: CGFloat = 4
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { frames(p.width ?? .infinity, subviews).reduce(CGRect.zero) { $0.union($1) }.size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, f) in zip(subviews, frames(b.width, subviews)) { v.place(at: CGPoint(x: b.minX + f.minX, y: b.minY + f.minY), proposal: ProposedViewSize(f.size)) }
    }
    private func frames(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        var out: [CGRect] = [], row = 0, x: CGFloat = 0, y: CGFloat = 0
        /// Centres the items of the row that ends here.
        func close() -> CGFloat { let h = out[row...].map(\.height).max() ?? 0; for i in row..<out.count { out[i].origin.y += (h - out[i].height) / 2 }; row = out.count; return h }
        for v in views {
            var s = v.sizeThatFits(.unspecified)
            if s.width > width { s = v.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + s.width > width + 0.5 { y += close() + line; x = 0 }
            out.append(CGRect(origin: CGPoint(x: x, y: y), size: s)); x += s.width + spacing
        }
        _ = close()
        return out
    }
}

// MARK: Buttons

struct KButtonStyle: ButtonStyle {
    enum Kind { case primary, soft, quiet, danger }
    var kind = Kind.soft
    var small = false
    func makeBody(configuration c: Configuration) -> some View { Face(c: c, kind: kind, small: small) }

    private struct Face: View {
        let c: Configuration, kind: Kind, small: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            c.label.font(.system(size: small ? 12 : 13, weight: .medium)).lineLimit(1)
                .padding(.horizontal, small ? 8 : 12).frame(height: small ? 24 : Ink.height)
                .foregroundStyle(kind == .primary ? Ink.onAccent : kind == .danger || c.role == .destructive ? Ink.danger : .primary)
                .background(RoundedRectangle(cornerRadius: Ink.radius).fill(back))
                .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4)
                .contentShape(RoundedRectangle(cornerRadius: Ink.radius)).onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
        private var back: Color {
            switch kind {
            case .primary: return Color.indigoInk.opacity(hover && enabled ? 0.88 : 1)
            case .soft: return hover && enabled ? Ink.hover : Ink.fill
            case .quiet: return hover && enabled ? Ink.fill : .clear
            case .danger: return Ink.danger.opacity(hover && enabled ? 0.14 : 0.08)
            }
        }
    }
}

/// A square button that shows only the icon of its label.
struct KIconStyle: ButtonStyle {
    var active = false
    var size: CGFloat = 28
    func makeBody(configuration c: Configuration) -> some View { Face(c: c, active: active, size: size) }
    private struct Face: View {
        let c: Configuration, active: Bool, size: CGFloat
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            c.label.labelStyle(.iconOnly).font(.system(size: size * 0.48, weight: .medium)).frame(width: size, height: size)
                .foregroundStyle(active ? Color.indigoInk : .primary.opacity(0.75))
                .background(RoundedRectangle(cornerRadius: Ink.radius).fill(active ? Color.indigoInk.opacity(0.13) : hover && enabled ? Ink.hover : .clear))
                .opacity(enabled ? (c.isPressed ? 0.6 : 1) : 0.3)
                .contentShape(RoundedRectangle(cornerRadius: Ink.radius)).onHover { hover = $0 }
        }
    }
}

extension ButtonStyle where Self == KButtonStyle {
    static var kPrimary: KButtonStyle { KButtonStyle(kind: .primary) }
    static var kSoft: KButtonStyle { KButtonStyle(kind: .soft) }
    static var kQuiet: KButtonStyle { KButtonStyle(kind: .quiet) }
    static var kDanger: KButtonStyle { KButtonStyle(kind: .danger) }
    static var kSmall: KButtonStyle { KButtonStyle(kind: .soft, small: true) }
}
extension ButtonStyle where Self == KIconStyle {
    static var kIcon: KIconStyle { KIconStyle() }
    static func kIcon(active: Bool = false, size: CGFloat = 28) -> KIconStyle { KIconStyle(active: active, size: size) }
}

// MARK: Switch, segments, field

struct KToggleStyle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View { Face(c: c) }
    private struct Face: View {
        let c: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            Button { c.isOn.toggle() } label: {
                HStack(spacing: 12) {
                    c.label.multilineTextAlignment(.leading); Spacer(minLength: 8)
                    Capsule().fill(c.isOn ? Color.indigoInk : .primary.opacity(0.26)).frame(width: 32, height: 20)
                        .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(c.isOn ? Ink.onAccent : .white).padding(3) }
                        .animation(still ? nil : .easeOut(duration: 0.15), value: c.isOn)
                }.opacity(enabled ? 1 : 0.4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(.isToggle).accessibilityValue(c.isOn ? "On" : "Off")
        }
    }
}
/// A box instead of a switch, for tight places such as table cells.
struct KCheckStyle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(c.isOn ? Color.indigoInk : .clear).overlay { if !c.isOn { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.45), lineWidth: 1.5) } }
                    .overlay { if c.isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Ink.onAccent) } }
                    .frame(width: 18, height: 18)
                c.label
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(.isToggle).accessibilityValue(c.isOn ? "On" : "Off")
    }
}
extension ToggleStyle where Self == KToggleStyle { static var kami: KToggleStyle { KToggleStyle() } }
extension ToggleStyle where Self == KCheckStyle { static var kCheck: KCheckStyle { KCheckStyle() } }

struct Choice<Value: Hashable>: Identifiable {
    var id: Value { value }
    let value: Value, title: String
    var icon: String?
    var note: String?
    init(_ value: Value, _ title: String, icon: String? = nil, note: String? = nil) { self.value = value; self.title = title; self.icon = icon; self.note = note }
}

/// A row of options with a sliding highlight. `iconsOnly` shows icons and keeps the titles for VoiceOver.
struct Segments<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Choice<Value>]
    var iconsOnly = false
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still
    init(_ label: String, selection: Binding<Value>, options: [Choice<Value>], iconsOnly: Bool = false) {
        self.label = label; _selection = selection; self.options = options; self.iconsOnly = iconsOnly
    }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { o in
                let on = o.value == selection
                Button { withAnimation(still ? nil : .easeOut(duration: 0.16)) { selection = o.value } } label: {
                    Group { if iconsOnly, let i = o.icon { Image(systemName: i) } else { Text(o.title).lineLimit(1) } }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(on ? Color.primary : Ink.dim)
                        .padding(.horizontal, iconsOnly ? 8 : 12).frame(height: 24)
                        .background { if on { RoundedRectangle(cornerRadius: Ink.inner).fill(Ink.raised).shadow(color: .black.opacity(0.12), radius: 1, y: 0.5).matchedGeometryEffect(id: "on", in: space) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(iconsOnly ? o.title : "").accessibilityLabel(o.title).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(2).background(RoundedRectangle(cornerRadius: Ink.radius).fill(Ink.fill)).fixedSize()
            .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

extension View {
    /// Flat look for a text field.
    func kField() -> some View { modifier(FieldFace()) }
}
private struct FieldFace: ViewModifier {
    @FocusState private var focus: Bool
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(.system(size: 13)).focused($focus).padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: Ink.height)
            .background(RoundedRectangle(cornerRadius: Ink.radius).fill(Ink.fill))
            .overlay(RoundedRectangle(cornerRadius: Ink.radius).strokeBorder(Color.indigoInk.opacity(focus ? 0.7 : 0)).allowsHitTesting(false))
    }
}
extension View { func choiceFace() -> some View { modifier(ChoiceFace()) } }
/// The face of dropdowns and date fields. `quiet` shows no fill until the pointer is over it.
private struct ChoiceFace: ViewModifier {
    var quiet = false
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.font(.system(size: 13)).padding(.horizontal, quiet ? 8 : 12).frame(height: Ink.height)
            .background(RoundedRectangle(cornerRadius: Ink.radius).fill(hover && enabled ? Ink.hover : quiet ? .clear : Ink.fill))
            .opacity(enabled ? 1 : 0.4).contentShape(RoundedRectangle(cornerRadius: Ink.radius)).onHover { hover = $0 }
    }
}

// MARK: Dropdowns

/// An icon is the name of a symbol, or "#" and a colour for a dot in that colour.
enum MenuItem {
    case action(String, icon: String? = nil, checked: Bool = false, danger: Bool = false, disabled: Bool = false, run: () -> Void)
    case menu(String, icon: String? = nil, items: [MenuItem])
    case header(String)
    case divider
}

/// A dropdown that sets a value.
struct Dropdown<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Choice<Value>]
    var width: CGFloat?
    var quiet = false
    /// `label` is read by VoiceOver; put visible text next to the dropdown. `width` nil fits the content.
    init(_ label: String, selection: Binding<Value>, options: [Choice<Value>], width: CGFloat? = nil, quiet: Bool = false) {
        self.label = label; _selection = selection; self.options = options; self.width = width; self.quiet = quiet
    }
    var body: some View {
        let now = options.first { $0.value == selection }
        ActionMenu(items: options.map { o in .action(o.note.map { o.title + " · " + $0 } ?? o.title, icon: o.icon, checked: o.value == selection) { selection = o.value } }) {
            HStack(spacing: 8) {
                if let i = now?.icon { Image(systemName: i).foregroundStyle(Ink.dim) }
                Text(now?.title ?? "Choose").lineLimit(1).truncationMode(.middle)
                if width != nil { Spacer(minLength: 0) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.dim)
            }.frame(width: width.map { $0 - (quiet ? 16 : 24) }).modifier(ChoiceFace(quiet: quiet))
        }.accessibilityLabel(label).accessibilityValue(now?.title ?? "")
    }
}

/// Lets the user type a value a list does not offer. `read` returns what the text means and the action that sets it.
struct Entry { let hint: String, read: (String) -> (title: String, run: () -> Void)? }

/// Any label that opens a list of actions. The label draws its own background.
struct ActionMenu<Label: View>: View {
    private let items: () -> [MenuItem], entry: Entry?, label: () -> Label
    @State private var open = false
    /// The items are built only when the list opens.
    init(items: @autoclosure @escaping () -> [MenuItem], entry: Entry? = nil, @ViewBuilder label: @escaping () -> Label) { self.items = items; self.entry = entry; self.label = label }
    var body: some View {
        Button { open.toggle() } label: { label().contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHint("Opens a list")
            .popup(isPresented: $open) { close in MenuList(items: items(), entry: entry, close: close) }
    }
}

/// An icon that opens a list, with the look of `.kIcon`.
struct IconMenu: View {
    private let title: String, icon: String, width: CGFloat?, items: () -> [MenuItem]
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, systemImage: String, width: CGFloat? = nil, items: @autoclosure @escaping () -> [MenuItem]) { self.title = title; icon = systemImage; self.width = width; self.items = items }
    var body: some View {
        ActionMenu(items: items()) {
            Image(systemName: icon).font(.system(size: width == nil ? 13.5 : 9, weight: width == nil ? .medium : .semibold)).foregroundStyle(.primary.opacity(0.75))
                .frame(width: width ?? Ink.height, height: Ink.height)
                .background(RoundedRectangle(cornerRadius: Ink.radius).fill(hover && enabled ? Ink.hover : .clear)).opacity(enabled ? 1 : 0.3).onHover { hover = $0 }
        }.help(title).accessibilityLabel(title)
    }
}

/// VoiceOver does not follow into a window that never becomes key, so what is highlighted there is spoken.
@MainActor private func announce(_ s: String) {
    guard NSWorkspace.shared.isVoiceOverEnabled, let w = NSApp.keyWindow else { return }
    NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}
private extension NSEvent {
    /// The characters of a key that writes something; nil for arrows, function keys and the like.
    var typedText: String? {
        guard let c = characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
        return c
    }
}
/// Shows what is being typed into a popup. A real field there could not get the focus.
private struct TypedLine: View {
    let typed: String, hint: String
    var result: String?
    var body: some View {
        HStack(spacing: 8) {
            Text(typed.isEmpty ? hint : typed).foregroundStyle(typed.isEmpty ? Ink.dim : .primary).truncationMode(.head); Spacer(minLength: 0)
            if let result { Text(result).foregroundStyle(Ink.dim).layoutPriority(1) }
        }.font(.system(size: 12)).lineLimit(1).padding(.horizontal, 8).frame(height: 28).background(RoundedRectangle(cornerRadius: Ink.inner).fill(Ink.fill)).accessibilityElement(children: .combine)
    }
}

private struct MenuList: View {
    let items: [MenuItem], entry: Entry?, close: () -> Void
    @Environment(\.popupLink) private var link
    /// The open submenus, each with the row it was opened from.
    @State private var path: [(title: String, items: [MenuItem], from: Int)] = []
    @State private var index: Int?
    @State private var typed = ""
    @State private var typedAt = Date.distantPast
    private var rows: [MenuItem] { path.last?.items ?? items }

    var body: some View {
        // Sizes are worked out here: a scroll view inside a fitted window would otherwise ask for its whole content.
        let size = measure()
        VStack(spacing: 0) { list; if let entry { TypedLine(typed: typed, hint: entry.hint, result: entry.read(typed)?.title).padding([.horizontal, .bottom], 4) } }
            .frame(width: size.width, height: size.height).font(.system(size: 13)).onPopupKey(key)
    }
    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let p = path.last { row(-1, p.title, icon: "chevron.left", bold: true) { back() } }
                    ForEach(rows.indices, id: \.self) { i in
                        switch rows[i] {
                        case .divider: Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 8).accessibilityHidden(true)
                        case .header(let t): Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.dim).lineLimit(1).padding(.horizontal, 8).frame(height: 24).accessibilityAddTraits(.isHeader)
                        case .menu(let t, let icon, _): row(i, t, icon: icon, more: true) { choose(i) }
                        case .action(let t, let icon, let checked, let danger, let disabled, _):
                            row(i, t, icon: icon, checked: checked, danger: danger, disabled: disabled) { choose(i) }
                        }
                    }
                }.padding(4)
            }.scrollBounceBehavior(.basedOnSize)
                .onChange(of: [path.count, index ?? -2]) { old, new in
                    if old[0] != new[0] { arrive(proxy) } else if let i = index, link?.byKey == true { proxy.scrollTo(i); if let t = spoken(i) { announce(t) } }
                }
                .onAppear { index = rows.indices.first { checked($0) }; arrive(proxy) }
        }
    }
    /// A list or submenu came up: show its current row, and tell VoiceOver what is there.
    private func arrive(_ proxy: ScrollViewProxy) {
        if let i = index { DispatchQueue.main.async { proxy.scrollTo(i, anchor: .center) } }
        announce(([path.last?.title, enabled.count == 1 ? "1 item" : "\(enabled.count) items", index.flatMap(spoken)] as [String?]).compactMap { $0 }.joined(separator: ", "))
    }

    private func measure() -> CGSize {
        var text: CGFloat = 0, height: CGFloat = (path.isEmpty ? 8 : 36) + (entry == nil ? 0 : 32), icons = !path.isEmpty
        func fit(_ t: String, _ size: CGFloat, _ w: NSFont.Weight = .regular) { text = max(text, (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: w)]).width) }
        if let p = path.last { fit(p.title, 13, .semibold) }
        for r in rows {
            switch r {
            case .divider: height += 9
            case .header(let t): height += 24; fit(t, 11, .medium)
            case .menu(let t, let i, _): height += 28; fit(t, 13); icons = icons || i != nil
            case .action(let t, let i, _, _, _, _): height += 28; fit(t, 13); icons = icons || i != nil
            }
        }
        let wide = ceil(text) + 8 + 16 + 24 + (icons ? 24 : 0)
        return CGSize(width: min(max(wide, link?.width ?? 0, 168), 360), height: min(height, 388, link?.room ?? 388))
    }

    private func key(_ e: NSEvent) -> Bool {
        let recent = entry == nil ? Date().timeIntervalSince(typedAt) < 1 : !typed.isEmpty
        if entry != nil, [125, 126, 115, 116, 119, 121].contains(e.keyCode) { typed = "" }
        switch e.keyCode {
        case 125: step(1)
        case 126: step(-1)
        case 115, 116: index = enabled.first
        case 119, 121: index = enabled.last
        case 36 where entry != nil && recent, 76 where entry != nil && recent:
            if let r = entry?.read(typed) { close(); DispatchQueue.main.async(execute: r.run) } else { NSSound.beep() }
        case 36, 76: if let index { choose(index) }
        case 51 where entry != nil: typed = String(typed.dropLast()); follow()
        case 49 where !recent: if let index { choose(index) }
        case 124: if let i = index, i >= 0, case .menu = rows[i] { choose(i) }
        case 123: if !path.isEmpty { back() }
        default:
            guard let c = e.typedText?.lowercased() else { return false }
            if entry != nil { typed += c; follow(); return true }
            typed = recent ? typed + c : c; typedAt = Date()
            // The same letter again moves to the next match; other letters narrow the search.
            let same = Set(typed).count == 1, want = same ? String(typed.prefix(1)) : typed, from = (index ?? -1) + (same ? 1 : 0)
            if let i = enabled.first(where: { $0 >= from && begins($0, want) }) ?? enabled.first(where: { begins($0, want) }) { index = i }
        }
        return true
    }
    /// The highlight goes to the row that equals the typed value, if there is one.
    private func follow() {
        let t = entry?.read(typed)?.title
        index = t.flatMap { t in enabled.first { title($0) == t } }
        if index == nil, let t { announce(t) }
    }
    private var enabled: [Int] { rows.indices.filter { title($0) != nil } }
    private func begins(_ i: Int, _ s: String) -> Bool { title(i)?.lowercased().hasPrefix(s) == true }
    private func title(_ i: Int) -> String? {
        guard rows.indices.contains(i) else { return nil }
        switch rows[i] { case .action(let t, _, _, _, let off, _): return off ? nil : t; case .menu(let t, _, _): return t; default: return nil }
    }
    private func checked(_ i: Int) -> Bool { if case .action(_, _, true, _, _, _) = rows[i] { return true }; return false }
    private func step(_ d: Int) {
        let ok = enabled
        guard !ok.isEmpty else { return }
        guard let i = index, let p = ok.firstIndex(of: i) else { index = d > 0 ? ok.first : ok.last; return }
        index = ok[(p + d + ok.count) % ok.count]
    }
    private func spoken(_ i: Int) -> String? { title(i).map { $0 + (checked(i) ? ", selected" : "") } }
    private func back() { index = path.removeLast().from }
    private func choose(_ i: Int) {
        guard i != -1 else { return back() }
        guard rows.indices.contains(i) else { return }
        switch rows[i] {
        case .action(_, _, _, _, let off, let run): if !off { close(); DispatchQueue.main.async(execute: run) }
        case .menu(let t, _, let sub): path.append((t, sub, i)); index = link?.byKey == true ? enabled.first : nil
        default: break
        }
    }
    private func row(_ i: Int, _ t: String, icon: String?, checked: Bool = false, more: Bool = false, danger: Bool = false, disabled: Bool = false, bold: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                if let icon, icon.hasPrefix("#") { Circle().fill(Color(hex: String(icon.dropFirst()))).overlay(Circle().strokeBorder(.primary.opacity(0.2))).frame(width: 14, height: 14).frame(width: 16) }
                else if let icon { Image(systemName: icon).font(.system(size: 12)).frame(width: 16).foregroundStyle(danger ? Ink.danger : Ink.dim) }
                Text(t).fontWeight(bold ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if checked { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.indigoInk).frame(width: 12) }
                if more { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.dim).frame(width: 12) }
            }
            .foregroundStyle(danger ? Ink.danger : .primary).opacity(disabled ? 0.4 : 1)
            .padding(.horizontal, 8).frame(height: 28).background(RoundedRectangle(cornerRadius: Ink.inner).fill(index == i && !disabled ? Ink.hover : .clear)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled).help(t.count > 44 ? t : "").id(i)
            .background(HoverSensor { inside in
                // Rows scrolled under a resting pointer by the arrow keys do not take the highlight.
                if let l = link { if l.byKey, l.mouse == NSEvent.mouseLocation { return }; l.byKey = false }
                if inside { index = i } else if index == i { index = nil }
            })
            .accessibilityLabel(i == -1 ? "Back, " + t : t).accessibilityAddTraits(checked ? .isSelected : [])
    }
}

// MARK: Dates

/// Shows a day, and a time if `time` is true. Opens a small month view and a list of times.
struct DateField: View {
    let label: String
    @Binding var date: Date
    var time = false, quiet = false
    init(_ label: String, date: Binding<Date>, time: Bool = false, quiet: Bool = false) { self.label = label; _date = date; self.time = time; self.quiet = quiet }
    @State private var open = false
    private let cal = Calendar.current
    var body: some View {
        HStack(spacing: 4) {
            Button { open.toggle() } label: { face(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()), icon: "calendar") }.buttonStyle(.plain)
                .popup(isPresented: $open) { close in
                    MonthGrid(day: date) { d in
                        let t = cal.dateComponents([.hour, .minute], from: date)
                        date = cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: d) ?? d; close()
                    }
                }.accessibilityLabel(label + ", day").accessibilityValue(date.formatted(date: .complete, time: .omitted))
            if time {
                ActionMenu(items: times, entry: Entry(hint: "Type a time") { s in
                    Typed.time(s).flatMap { t in cal.date(bySettingHour: t.0, minute: t.1, second: 0, of: date) }.map { d in (d.formatted(date: .omitted, time: .shortened), { date = d }) }
                }) { face(date.formatted(date: .omitted, time: .shortened), icon: nil) }
                    .accessibilityLabel(label + ", time").accessibilityValue(date.formatted(date: .omitted, time: .shortened))
            }
        }
    }
    private var times: [MenuItem] {
        let now = cal.dateComponents([.hour, .minute], from: date), current = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        return Set(stride(from: 0, to: 1440, by: 15)).union([current]).sorted().map { m in
            let d = cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: date) ?? date
            return .action(d.formatted(date: .omitted, time: .shortened), checked: m == current) { date = d }
        }
    }
    private func face(_ t: String, icon: String?) -> some View {
        HStack(spacing: 8) { if let icon, !quiet { Image(systemName: icon).foregroundStyle(Ink.dim) }; Text(t).monospacedDigit().lineLimit(1) }.modifier(ChoiceFace(quiet: quiet))
    }
}

/// Reads dates and times as people type them.
enum Typed {
    /// "24.12.1985", "12/24/85", "1985-12-24", "24 dec", "dec 1985", "1985" or "24". Parts left out come from `near`.
    /// Two bare numbers follow the order of the locale.
    static func day(_ s: String, near: Date, cal: Calendar = .current, locale: Locale = .current) -> Date? {
        let words = plain(s).split { !$0.isLetter && !$0.isNumber }.map(String.init), now = cal.dateComponents([.era, .year, .month, .day], from: near)
        var n: [String] = [], month: Int?
        for w in words {
            if Int(w) != nil { n.append(w); continue }
            guard month == nil, w.count > 2 || words.count > 1, let m = cal.monthSymbols.firstIndex(where: { $0.lowercased().hasPrefix(w) }) ?? cal.shortMonthSymbols.firstIndex(where: { $0.lowercased().hasPrefix(w) }) else { return nil }
            month = m + 1
        }
        guard !words.isEmpty, n.count <= (month == nil ? 3 : 2) else { return nil }
        var year: String?
        if let i = [0, n.count - 1].first(where: { n.indices.contains($0) && n[$0].count == 4 }) { year = n.remove(at: i) }
        else if n.count == (month == nil ? 3 : 2) { year = n.removeLast() }
        guard n.allSatisfy({ $0.count < 3 }), year.map({ $0.count == 2 || $0.count == 4 }) ?? true else { return nil }
        var c = now, rest = n.compactMap { Int($0) }
        if var y = year.flatMap({ Int($0) }) {
            if year?.count == 2 { let this = now.year ?? 2000; y += this / 100 * 100; if y > this + 50 { y -= 100 } else if y < this - 50 { y += 100 } }
            c.year = y
        }
        let order = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "d", dayLast = words[0].count == 4 || (order.firstIndex(of: "M") ?? order.endIndex) < (order.firstIndex(of: "d") ?? order.endIndex)
        if let month { c.month = month } else if rest.count == 2 { c.month = dayLast ? rest.removeFirst() : rest.removeLast() } else if year != nil, rest.count == 1 { c.month = rest.removeFirst() }
        if let d = rest.first { c.day = d } else {
            // Without a day the shown one is kept, but 31 must not make a shorter month invalid.
            c.day = 1
            guard c.isValidDate(in: cal), let first = cal.date(from: c), let len = cal.range(of: .day, in: .month, for: first)?.count else { return nil }
            c.day = min(now.day ?? 1, len)
        }
        return c.isValidDate(in: cal) ? cal.date(from: c) : nil
    }
    /// "9:05", "905", "9", "21.30" or "9:05 pm".
    static func time(_ s: String) -> (Int, Int)? {
        let t = plain(s), half = t.filter(\.isLetter), n = t.split { !$0.isNumber }.map(String.init)
        guard ["", "h", "a", "am", "p", "pm"].contains(half), t.first?.isNumber == true, let a = n.first else { return nil }
        let hm: (String, String)
        switch n.count {
        case 1 where a.count <= 2: hm = (a, "0")
        case 1 where a.count <= 4: hm = (String(a.dropLast(2)), String(a.suffix(2)))
        case 2 where a.count <= 2 && n[1].count == 2: hm = (a, n[1])
        default: return nil
        }
        guard var h = Int(hm.0), let m = Int(hm.1), h < 24, m < 60 else { return nil }
        if let c = half.first, c != "h" { guard 1...12 ~= h else { return nil }; h = h % 12 + (c == "p" ? 12 : 0) }
        return (h, m)
    }
    /// Lower case, with the digits of any script as 0 to 9.
    private static func plain(_ s: String) -> String { String(s.lowercased().flatMap { c in c.isNumber ? c.wholeNumberValue.map { Array("\($0)") } ?? [c] : [c] }) }
}

struct MonthGrid: View {
    let day: Date, pick: (Date) -> Void
    @State private var month: Date
    /// The day the arrow keys are on.
    @State private var cursor: Date?
    @State private var typed = ""
    /// The day shown when typing began; what is left out of the typed date comes from it.
    @State private var base = Date()
    private let cal = Calendar.current
    init(day: Date, pick: @escaping (Date) -> Void) { self.day = day; self.pick = pick; _month = State(initialValue: day) }
    var body: some View {
        let first = cal.dateInterval(of: .month, for: month)!.start, offset = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                stepper(.month, "month", month.formatted(.dateTime.month(.wide))).frame(maxWidth: .infinity)
                stepper(.year, "year", month.formatted(.dateTime.year())).frame(width: 80)
            }.font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 2), count: 7), spacing: 2) {
                ForEach(0..<7, id: \.self) { i in Text(cal.veryShortWeekdaySymbols[(i + cal.firstWeekday - 1) % 7]).font(.system(size: 10)).foregroundStyle(Ink.dim).accessibilityHidden(true) }
                // Keyed by date: plain numbers would clash with the weekday row above and hide the first week.
                ForEach((0..<42).map { cal.date(byAdding: .day, value: $0 - offset, to: first)! }, id: \.self) { d in
                    let on = cal.isDate(d, inSameDayAs: day)
                    Button { pick(d) } label: {
                        Text("\(cal.component(.day, from: d))").font(.system(size: 12, weight: cal.isDateInToday(d) ? .bold : .regular)).frame(width: 28, height: 28)
                            .foregroundStyle(on ? Ink.onAccent : cal.isDateInToday(d) ? .indigoInk : cal.isDate(d, equalTo: month, toGranularity: .month) ? .primary : Ink.dim.opacity(0.9))
                            .background(RoundedRectangle(cornerRadius: Ink.inner).fill(on ? Color.indigoInk : .clear))
                            .overlay { if let cursor, cal.isDate(d, inSameDayAs: cursor) { RoundedRectangle(cornerRadius: Ink.inner).strokeBorder(Color.indigoInk, lineWidth: 1.5).padding(on ? -2 : 0) } }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(d.formatted(date: .complete, time: .omitted)).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                TypedLine(typed: typed, hint: "Type a date")
                Button("Today") { pick(cal.startOfDay(for: Date())) }.buttonStyle(.kSmall).fixedSize()
            }
        }.frame(width: 208).padding(12).fixedSize().onPopupKey(key)
            .onAppear { announce("Month view, " + day.formatted(date: .complete, time: .omitted)) }
    }
    private func stepper(_ c: Calendar.Component, _ name: String, _ text: String) -> some View {
        HStack(spacing: 0) {
            Button("Previous \(name)", systemImage: "chevron.left") { move(c, -1, from: month) }.buttonStyle(.kIcon(size: 22)).help("Previous \(name)")
            Text(text).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            Button("Next \(name)", systemImage: "chevron.right") { move(c, 1, from: month) }.buttonStyle(.kIcon(size: 22)).help("Next \(name)")
        }
    }
    /// The month shown always holds the day the keys are on, so Return never picks a day out of sight.
    private func go(_ d: Date) { cursor = d; month = d; announce(d.formatted(date: .complete, time: .omitted)) }
    private func move(_ c: Calendar.Component, _ n: Int, from d: Date) { typed = ""; if let to = cal.date(byAdding: c, value: n, to: d) { go(to) } }
    private func type(_ s: String) {
        if typed.isEmpty { base = month }
        typed = s
        if s.isEmpty { go(base) } else if let d = Typed.day(s, near: base, cal: cal) { go(d) }
    }
    private func key(_ e: NSEvent) -> Bool {
        let at = cursor ?? day, page: Calendar.Component = e.modifierFlags.contains(.option) ? .year : .month
        switch e.keyCode {
        case 123: move(.day, -1, from: at)
        case 124: move(.day, 1, from: at)
        case 125: move(.day, 7, from: at)
        case 126: move(.day, -7, from: at)
        case 116: move(page, -1, from: at)
        case 121: move(page, 1, from: at)
        case 51: if !typed.isEmpty { type(String(typed.dropLast())) }
        case 36, 76:
            if !typed.isEmpty, Typed.day(typed, near: base, cal: cal) == nil { NSSound.beep() } else { pick(cal.startOfDay(for: at)) }
        case 49 where typed.isEmpty: pick(cal.startOfDay(for: at))
        default: guard let c = e.typedText else { return false }; type(typed + c)
        }
        return true
    }
}

// MARK: Colour

/// A swatch that opens the system colour panel.
struct ColorField: View {
    let label: String
    @Binding var color: Color
    init(_ label: String, color: Binding<Color>) { self.label = label; _color = color }
    var body: some View {
        Button { ColorPanel.shared.open(NSColor(color)) { color = Color(nsColor: $0) } } label: {
            RoundedRectangle(cornerRadius: Ink.inner).fill(color).overlay(RoundedRectangle(cornerRadius: Ink.inner).strokeBorder(.primary.opacity(0.2))).frame(width: 40, height: 20).padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Choose a colour").accessibilityLabel(label).accessibilityHint("Opens the colour panel")
    }
}
@MainActor final class ColorPanel: NSObject {
    static let shared = ColorPanel()
    private var change: ((NSColor) -> Void)?
    private var observer: NSObjectProtocol?
    func open(_ c: NSColor, _ f: @escaping (NSColor) -> Void) {
        let p = NSColorPanel.shared
        // Setting the colour also sends the action, so the old receiver goes first.
        change = nil; p.showsAlpha = false; p.isContinuous = true; p.color = c
        p.setTarget(self); p.setAction(#selector(picked(_:)))
        change = f
        if observer == nil { observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.change = nil } } }
        p.makeKeyAndOrderFront(nil)
    }
    /// The panel outlives the swatch, so it must be let go when its page is left, or it would recolour that page unseen.
    func release() { guard change != nil else { return }; change = nil; NSColorPanel.shared.close() }
    @objc private func picked(_ p: NSColorPanel) { change?(p.color) }
}

// MARK: Popup window

extension View {
    /// Shows content in a borderless window below this view. It closes on Escape, on a click elsewhere, and when
    /// the app loses focus. The window never becomes key, so the text caret stays where it was.
    func popup<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping (_ close: @escaping () -> Void) -> C) -> some View {
        background(PopupAnchor(shown: isPresented) { AnyView(content { isPresented.wrappedValue = false }) })
    }
    /// Receives keys while this content is shown in a popup. Return true when the key was used.
    fileprivate func onPopupKey(_ f: @escaping (NSEvent) -> Bool) -> some View { background(KeySink(f: f)) }
}

/// Shared by one popup and its content. Every popup has its own, so closing one never affects another.
@MainActor private final class PopupLink {
    var handler: ((NSEvent) -> Bool)?
    /// True while the highlight follows the keys, and where the pointer was then.
    var byKey = false, mouse = NSPoint.zero
    /// Width of the control and the height that fits on the screen.
    var width: CGFloat = 0, room: CGFloat = 388
}
private struct PopupLinkKey: EnvironmentKey { static var defaultValue: PopupLink? { nil } }
private extension EnvironmentValues { var popupLink: PopupLink? { get { self[PopupLinkKey.self] } set { self[PopupLinkKey.self] = newValue } } }
private struct KeySink: NSViewRepresentable {
    let f: (NSEvent) -> Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) { context.environment.popupLink?.handler = f }
}

private struct PopupAnchor: NSViewRepresentable {
    @Binding var shown: Bool
    let content: () -> AnyView
    func makeCoordinator() -> Popup { Popup() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let p = context.coordinator
        p.dismissed = { if shown { shown = false } }
        p.wanted = shown
        // By the time this runs the popup may have been closed again.
        if shown { DispatchQueue.main.async { if p.wanted { p.show(at: v, content()) } } } else { p.close() }
    }
    static func dismantleNSView(_ v: NSView, coordinator: Popup) { coordinator.wanted = false; coordinator.close() }
}

/// One monitor serves all popups. macOS asks monitors in the order they were added, so this one goes in at launch,
/// before those of the editor and the whiteboard, which would otherwise take the arrow keys.
@MainActor enum Popups {
    fileprivate static var open: [Popup] = []
    private static var monitor: Any?
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { e in open.last.map { $0.take(e) } ?? e }
    }
}

@MainActor private final class Popup {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { false }; override var canBecomeMain: Bool { false } }
    private final class Host: NSHostingView<AnyView> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
    private var panel: Panel?, host: Host?, observers: [NSObjectProtocol] = [], link = PopupLink()
    private weak var anchor: NSView?
    var dismissed: () -> Void = {}, wanted = false

    func show(at v: NSView, _ content: AnyView) {
        guard let w = v.window else { return end() }
        if panel == nil { link = PopupLink(); anchor = v; measure() }
        let face = AnyView(content.environment(\.popupLink, link).tint(.indigoInk)
            .background(RoundedRectangle(cornerRadius: Ink.outer).fill(Ink.panel)).overlay(RoundedRectangle(cornerRadius: Ink.outer).strokeBorder(Ink.line).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: Ink.outer))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] _ in DispatchQueue.main.async { self?.place() } })
        if let host { host.rootView = face; place(); return }
        let h = Host(rootView: face), p = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        h.sizingOptions = [.intrinsicContentSize]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .popUpMenu; p.isReleasedWhenClosed = false; p.animationBehavior = .none
        p.contentView = h
        panel = p; host = h
        place()
        w.addChildWindow(p, ordered: .above)
        Popups.install(); Popups.open.append(self)
        for (n, o) in [(NSApplication.didResignActiveNotification, nil), (NSWindow.didResignKeyNotification, w), (NSWindow.willCloseNotification, w), (NSWindow.didResizeNotification, w)] as [(Notification.Name, NSWindow?)] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: o, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.end() } })
        }
    }

    /// Returns nil when the popup used the event.
    func take(_ e: NSEvent) -> NSEvent? {
        guard let p = panel else { return e }
        if e.type == .keyDown {
            if e.keyCode == 53 || e.keyCode == 48 { end(); return nil }
            if e.modifierFlags.contains(.command) { end(); return e }
            link.byKey = true; link.mouse = NSEvent.mouseLocation
            // Unused keys stop here too: the text field behind the popup still has the focus.
            _ = link.handler?(e); return nil
        }
        if e.window === p { return e }
        // A scroll that is still coasting from before the click must not close the popup.
        if e.type == .scrollWheel, !e.momentumPhase.isEmpty { return nil }
        end()
        // A click on the control that opened the popup only closes it.
        if e.type != .scrollWheel, let a = anchor, e.window === a.window, a.bounds.contains(a.convert(e.locationInWindow, from: nil)) { return nil }
        return e
    }

    /// The control in screen coordinates and the usable part of its screen.
    private func spot() -> (NSRect, NSRect)? {
        guard let v = anchor, let w = v.window else { return nil }
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        return (r, (w.screen ?? NSScreen.main)?.visibleFrame ?? r)
    }
    private func measure() {
        guard let (r, area) = spot() else { return }
        link.width = r.width; link.room = max(120, r.minY - area.minY - 8, area.maxY - r.maxY - 8)
    }
    private func place() {
        guard let p = panel, let h = host, let (r, area) = spot() else { return }
        h.layoutSubtreeIfNeeded()
        let s = h.fittingSize
        var y = r.minY - 4 - s.height
        if y < area.minY + 4 { y = r.maxY + 4 + s.height <= area.maxY ? r.maxY + 4 : max(area.minY + 4, min(y, area.maxY - s.height)) }
        let x = max(area.minX + 4, min(r.minX, area.maxX - s.width - 4)), f = NSRect(x: x, y: y, width: s.width, height: s.height)
        guard f != p.frame else { return }
        p.setFrame(f, display: true); p.invalidateShadow()
    }
    private func end() { wanted = false; close(); dismissed() }
    func close() {
        guard let p = panel else { return }
        Popups.open.removeAll { $0 === self }
        observers.forEach(NotificationCenter.default.removeObserver)
        panel = nil; host = nil; observers = []; link.handler = nil
        p.parent?.removeChildWindow(p); p.orderOut(nil); p.contentView = nil
    }
}

/// Reports the pointer even in windows that are not key, where `onHover` stays silent.
private struct HoverSensor: NSViewRepresentable {
    let change: (Bool) -> Void
    final class V: NSView {
        var change: ((Bool) -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with e: NSEvent) { change?(true) }
        override func mouseMoved(with e: NSEvent) { change?(true) }
        override func mouseExited(with e: NSEvent) { change?(false) }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.change = change; return v }
    func updateNSView(_ v: V, context: Context) { v.change = change }
}
