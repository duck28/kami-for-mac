import KamiCore
import SwiftUI

struct StylePicker: View {
    let id: UUID
    @ObservedObject var state: AppState
    @State private var name = ""
    private var style: PageStyle { state.docs[id]?.style ?? PageStyle() }
    private func set(_ f: (inout PageStyle) -> Void) { state.mutate(id) { f(&$0.style) } }
    private func color(_ k: WritableKeyPath<PageStyle, String>) -> Binding<Color> { Binding(get: { Color(hex: style[keyPath: k]) }, set: { c in set { $0[keyPath: k] = NSColor(c).hex } }) }
    private func bind<T>(_ k: WritableKeyPath<PageStyle, T>) -> Binding<T> { Binding(get: { style[keyPath: k] }, set: { v in set { $0[keyPath: k] = v } }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                grid("Styles", PageStyle.presets, own: false)
                if !state.meta.styles.isEmpty { grid("Your styles", state.meta.styles, own: true) }
                line
                KRow("Accent") { ColorField("Accent", color: color(\.accent)) }
                KRow("Paper, light mode") { ColorField("Paper, light mode", color: color(\.paper)) }
                KRow("Paper, dark mode") { ColorField("Paper, dark mode", color: color(\.paperDark)) }
                KRow("Font") { choice("Font", bind(\.font)) }
                KRow("Cover") { choice("Cover", bind(\.cover)) }
                KRow("Page cards") { choice("Page cards", bind(\.card)) }
                KRow("Dividers") { choice("Dividers", bind(\.divider)) }
                Toggle("Wide page", isOn: bind(\.wide)).toggleStyle(.kami).frame(minHeight: Ink.height)
                line
                HStack(spacing: 8) { TextField("Style name", text: $name, prompt: Text("")).hint("Style name", name.isEmpty).kField(); Button("Save style") { state.meta.styles.append(SavedStyle(name: name, style: style)); name = "" }.disabled(name.isEmpty).fixedSize() }
                Button("Use for new pages") { state.meta.defaultStyle = style; state.say("New pages will use this style.") }
            }.padding(16).font(.system(size: 13)).buttonStyle(.kSoft)
        }.frame(width: 328, height: 560)
    }
    private var line: some View { Rectangle().fill(Ink.line).frame(height: 1) }
    private func choice<T: Hashable & CaseIterable & RawRepresentable>(_ t: String, _ b: Binding<T>) -> some View where T.RawValue == String {
        Dropdown(t, selection: b, options: T.allCases.map { Choice($0, $0.rawValue.capitalized) }, width: 136)
    }
    private func grid(_ t: String, _ l: [SavedStyle], own: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(.caption.weight(.semibold)).foregroundStyle(Ink.dim)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                ForEach(l) { s in
                    Button { let w = style.wide; set { $0 = s.style; $0.wide = w } } label: {
                        VStack(spacing: 4) {
                            VStack(spacing: 0) { CoverView(style: s.style).frame(height: 16); ZStack { s.style.paperColor; Text("Aa").font(Font(s.style.nsFont(14, .semibold))).foregroundStyle(s.style.tint) } }.frame(height: 46).clipShape(RoundedRectangle(cornerRadius: Ink.inner)).overlay(RoundedRectangle(cornerRadius: Ink.inner).strokeBorder(.primary.opacity(0.15)))
                            Text(s.name).font(.caption2).lineLimit(1)
                        }
                    }.buttonStyle(.plain).contextMenu { if own { Button("Delete style", role: .destructive) { state.meta.styles.removeAll { $0.id == s.id } } } }
                }
            }
        }
    }
}

struct HistorySheet: View {
    let id: UUID
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var list: [Snapshot] = []
    @State private var pick: Snapshot.ID?
    private var preview: Doc? { list.first { $0.id == pick }.flatMap { try? state.store?.read($0) } }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                List(list, selection: $pick) { s in VStack(alignment: .leading) { Text(s.date.formatted(date: .abbreviated, time: .shortened)); Text(s.date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Ink.dim) } }.frame(minWidth: 190, maxWidth: 240)
                ScrollView {
                    if let p = preview { VStack(alignment: .leading, spacing: 12) { Text(p.displayTitle).font(.title.bold()); MarkdownText(MarkdownCodec.markdown(p) { state.docs[$0]?.title }.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")) }.padding(24).frame(maxWidth: .infinity, alignment: .leading) }
                    else { ContentUnavailableView(list.isEmpty ? "No earlier versions yet" : "Choose a version", systemImage: "clock.arrow.circlepath").frame(minHeight: 380) }
                }.frame(minWidth: 400)
            }
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack(spacing: 8) {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction); Spacer()
                Button("Restore as copy") { if let s = list.first(where: { $0.id == pick }) { dismiss(); state.copyVersion(id, s) } }.disabled(preview == nil)
                Button("Restore") { if let s = list.first(where: { $0.id == pick }) { state.restoreVersion(id, s); dismiss() } }.buttonStyle(.kPrimary).keyboardShortcut(.defaultAction).disabled(preview == nil)
            }.buttonStyle(.kSoft).padding(16)
        }.frame(width: 760, height: 520).onAppear { list = state.store?.snapshots(id) ?? []; pick = list.first?.id }
    }
}

struct PublishSheet: View {
    let doc: Doc
    @Environment(\.dismiss) private var dismiss
    @State private var o = HTMLOptions()
    @State private var lock = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Web page").font(.headline)
            Text("Kami writes one self-contained HTML file. Put it on any web host, or send it as it is.").foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            Group {
                Toggle("Show title", isOn: $o.showTitle)
                Toggle("Show table of contents", isOn: $o.contents)
                Toggle("Show “Written in Kami”", isOn: $o.footer)
                Toggle("Allow search engines to list it", isOn: $o.indexable).disabled(lock)
                Toggle("Protect with a password", isOn: $lock)
            }.toggleStyle(.kami).frame(minHeight: Ink.height)
            if lock { SecureField("Password", text: $o.password, prompt: Text("")).hint("Password", o.password.isEmpty).kField(); Text("The content is encrypted in the file. There is no way to recover a lost password.").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) { Spacer(); Button("Cancel") { dismiss() }.buttonStyle(.kSoft).keyboardShortcut(.cancelAction); Button("Export…") { if !lock { o.password = "" }; dismiss(); Exporter.export(doc, as: .html, options: o) }.buttonStyle(.kPrimary).keyboardShortcut(.defaultAction).disabled(lock && o.password.isEmpty) }.padding(.top, 8)
        }.font(.system(size: 13)).padding(24).frame(width: 432)
    }
}
