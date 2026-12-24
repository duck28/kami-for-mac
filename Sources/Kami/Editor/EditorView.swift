import KamiCore
import SwiftUI

struct EditorView: View {
    @StateObject private var model: EditorModel
    @ObservedObject var state: AppState
    let compact: Bool
    @State private var tag = ""
    @State private var pickIcon = false
    @FocusState private var titleFocus: Bool
    @State private var monitor: Any?
    @State private var host = HostWindow()

    init(doc: Doc, state: AppState, compact: Bool = false) {
        _model = StateObject(wrappedValue: EditorModel(doc: doc, state: state))
        self.state = state; self.compact = compact
    }
    private var style: PageStyle { model.doc.style }

    var body: some View {
        ScrollViewReader { proxy in
            page.onChange(of: model.focus) { _, f in
                // A block outside the visible part has no view yet; scrolling there creates it.
                guard let f else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { if model.awaitingFocus, model.focus == f { proxy.scrollTo(f.id, anchor: .center) } }
            }
            .onChange(of: model.reveal) { _, id in if let id { proxy.scrollTo(id); model.reveal = nil } }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if style.cover != .none, !compact { CoverView(style: style).frame(height: 170) }
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.leading, 34)
                    let numbers = model.numbers
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.visible) { b in BlockRow(block: b, number: numbers[b.id], style: style, model: model) }
                    }
                    Color.clear.frame(minHeight: 120).contentShape(Rectangle()).onTapGesture { tail() }
                        .dropDestination(for: String.self) { i, _ in
                            guard let id = i.first.flatMap(UUID.init(uuidString:)), model.index(id) != nil else { return false }
                            model.moveBlocks(id, before: nil); return true
                        }
                    if !compact { Backlinks(id: model.doc.id, state: state).padding(.leading, 34) }
                    Color.clear.frame(height: 220)
                }
                .frame(maxWidth: style.wide ? 1040 : 760).frame(maxWidth: .infinity).padding(.horizontal, 24)
            }
        }
        .background(HostWindowReader(host: host))
        .background(SpanReader(model: model))
        .background(style.paperColor)
        .tint(style.tint)
        .dropDestination(for: URL.self) { u, _ in let f = u.filter(\.isFileURL); model.addFiles(f, at: model.focused); return !f.isEmpty }
        .overlay(alignment: .bottom) { if !compact || model.focused != nil || model.spanning { FormatBar(model: model, tint: style.tint).padding(.bottom, 16) } }
        .sheet(item: $model.target) { t in AIPanel(model: model, target: t, ai: state.ai) }
        .onAppear { state.register(model); installKeys(); if model.doc.title.isEmpty, !compact { titleFocus = true }; model.showHeading() }
        .onDisappear { model.drag?.end(); model.commit(); if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }

    private func tail() {
        if let l = model.visible.last, l.kind == .text, l.text.isEmpty { model.focus = FocusRequest(id: l.id, place: .end) }
        else { let b = Block(); model.change { $0.append(b) }; model.focus = FocusRequest(id: b.id, place: .start) }
    }

    /// Keys for selected blocks, when no text field has the focus.
    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let w = host.window, e.window === w, w.isKeyWindow else { return e }
            model.drag?.end() // a key ends the highlighting, or the mouse would bring it back
            // While a block's view is being replaced nothing has the focus, so keys are held here, not in the text view.
            if state.activeEditor === model, model.target == nil, !e.modifierFlags.contains(.command), model.hold(e) { return nil }
            guard !model.selected.isEmpty, model.target == nil, !(e.window?.firstResponder is NSTextView) else { return e }
            let ids = model.selected, cmd = e.modifierFlags.contains(.command)
            switch (e.keyCode, e.charactersIgnoringModifiers ?? "") {
            case (51, _), (117, _): model.remove(ids)
            case (53, _): model.selected = []
            case (48, _): model.indent(ids, by: e.modifierFlags.contains(.shift) ? -1 : 1)
            case (36, _): if let l = model.doc.blocks.last(where: { ids.contains($0.id) && $0.kind.isTextual }) { model.selected = []; model.focus = FocusRequest(id: l.id, place: .end) }
            case (126, _), (125, _):
                let d = e.keyCode == 126 ? -1 : 1
                if cmd { model.shift(ids, by: d); return nil }
                let v = model.visible
                if let i = d < 0 ? v.firstIndex(where: { ids.contains($0.id) }) : v.lastIndex(where: { ids.contains($0.id) }), v.indices.contains(i + d) {
                    model.selected = e.modifierFlags.contains(.shift) ? ids.union([v[i + d].id]) : [v[i + d].id]
                }
            case (_, "c") where cmd: model.copySelection()
            case (_, "x") where cmd: model.copySelection(); model.remove(ids)
            case (_, "d") where cmd: model.duplicate(ids)
            case (_, "a") where cmd: model.selected = Set(model.doc.blocks.map(\.id))
            default: return e
            }
            return nil
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                Button { pickIcon = true } label: {
                    if let i = model.doc.icon { Text(i).font(.system(size: 46)) } else { Label("Add icon", systemImage: "face.smiling").font(.callout).foregroundStyle(.tertiary) }
                }.buttonStyle(.plain).popover(isPresented: $pickIcon) { IconPicker { i in model.edit { $0.icon = i }; pickIcon = false } }
                    .padding(.top, style.cover == .none ? 48 : (model.doc.icon == nil ? 22 : -26))
            }
            TextField("Untitled", text: Binding(get: { model.doc.title }, set: { v in model.edit { $0.title = v.replacingOccurrences(of: "\n", with: " ") } }), axis: .vertical)
                .textFieldStyle(.plain).font(Font(style.nsFont(compact ? 24 : 36, .bold))).focused($titleFocus).tracksTitle(model.doc.id, state)
                .onKeyPress(.return) { if let b = model.visible.first(where: { $0.kind.isTextual }) { model.focus = FocusRequest(id: b.id, place: .start) }; return .handled }
            if !compact {
                Flow(spacing: 6, line: 6) {
                    ForEach(model.doc.tags, id: \.self) { t in
                        HStack(spacing: 4) {
                            Button("#" + t) { state.go(.tag(t)) }.buttonStyle(.plain)
                            Button { model.edit { $0.tags.removeAll { $0 == t } } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain).accessibilityLabel("Remove tag \(t)")
                        }.font(.caption).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 3).background(style.tint.opacity(0.14), in: Capsule())
                    }
                    TextField("Add tag", text: $tag).textFieldStyle(.plain).font(.caption).frame(width: 120)
                        .help("Use a slash for nested tags, like work/clients")
                        .onSubmit {
                            let t = tag.trimmingCharacters(in: CharacterSet(charactersIn: " #/"))
                            if !t.isEmpty, !model.doc.tags.contains(t) { model.edit { $0.tags.append(t) } }
                            tag = ""
                        }
                }
            }
        }.padding(.bottom, 16).padding(.top, compact ? 20 : 0)
    }
}

/// Tells the app while the caret is in a page's title.
private struct TitleFocus: ViewModifier {
    let id: UUID, state: AppState
    @FocusState private var focus: Bool
    func body(content: Content) -> some View {
        content.focused($focus).onChange(of: focus) { _, f in state.editsTitle(id, f) }.onDisappear { state.editsTitle(id, false) }
    }
}
extension View { func tracksTitle(_ id: UUID, _ state: AppState) -> some View { modifier(TitleFocus(id: id, state: state)) } }

struct Backlinks: View {
    let id: UUID
    @ObservedObject var state: AppState
    var body: some View {
        let l = state.backlinks(id)
        if !l.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Linked from").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(l) { d in Button { state.go(.doc(d.id)) } label: { Label(d.displayTitle, systemImage: "arrow.turn.down.right") }.buttonStyle(.plain).foregroundStyle(.secondary) }
            }
        }
    }
}

struct FormatBar: View {
    @ObservedObject var model: EditorModel
    let tint: Color
    var body: some View {
        HStack(spacing: 2) {
            IconMenu("Insert", systemImage: "plus", items: Command.all.map { c in .action(c.id, icon: c.icon) { model.perform(c, at: model.focused ?? model.selected.first ?? model.doc.blocks.last!.id, caret: model.textView?.selectedRange().location ?? 0) } })
            if model.focused != nil || model.spanning {
                Divider().frame(height: 18)
                b("bold", "Bold") { model.format("**") }; b("italic", "Italic") { model.format("*") }; b("strikethrough", "Strikethrough") { model.format("~~") }
                b("highlighter", "Highlight") { model.format("==") }; b("chevron.left.forwardslash.chevron.right", "Code") { model.format("`") }; if !model.spanning { b("link", "Link") { model.addLink() } }
            }
            if !model.selected.isEmpty {
                Divider().frame(height: 18)
                Text("\(model.selected.count) selected").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
                b("increase.indent", "Indent") { model.indent(model.selected, by: 1) }; b("decrease.indent", "Outdent") { model.indent(model.selected, by: -1) }; b("trash", "Delete") { model.remove(model.selected) }
            }
            Divider().frame(height: 18)
            Button { model.askAI() } label: { Label("AI", systemImage: "sparkles") }.buttonStyle(.kQuiet).help("Ask AI (⌘J)")
        }
        .padding(4)
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: Ink.outer)).overlay(RoundedRectangle(cornerRadius: Ink.outer).strokeBorder(Ink.line)).shadow(color: .black.opacity(0.1), radius: 12, y: 4)
    }
    private func b(_ i: String, _ h: String, _ a: @escaping () -> Void) -> some View {
        Button(h, systemImage: i, action: a).buttonStyle(.kIcon).help(h)
    }
}

struct IconPicker: View {
    let pick: (String?) -> Void
    @State private var custom = ""
    private let all = "📄 📝 📚 📌 📎 🗂️ 🗓️ ✅ 💡 🧭 🎯 🚀 🔁 🧪 🧠 💬 🗣️ 👋 🏠 🏢 💼 💰 📈 🛠️ 💻 🎨 🎵 📷 🎬 ✈️ 🗺️ 🏔️ 🌊 🌿 🌸 🍵 🍳 🏃 🚲 ❤️ ⭐️ 🔥 ⚡️ ❄️ ☀️ 🌙 🐟 🐈".components(separatedBy: " ")
    var body: some View {
        VStack {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32)), count: 8)) { ForEach(all, id: \.self) { e in Button(e) { pick(e) }.buttonStyle(.plain).font(.title2) } }
            HStack(spacing: 8) { TextField("Any emoji", text: $custom, prompt: Text("")).hint("Any emoji", custom.isEmpty).kField().onSubmit { if let c = custom.first { pick(String(c)) } }; Button("Remove") { pick(nil) }.buttonStyle(.kSoft) }
        }.padding(16).frame(width: 336)
    }
}

/// Runs an AI action on a selection and lets the user decide what to do with the result.
struct AIPanel: View {
    @ObservedObject var model: EditorModel
    let target: AITarget
    @ObservedObject var ai: AIService
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var last = ""
    @State private var result = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var running = false
    @FocusState private var focus: Bool

    private var isPage: Bool { if case .page = target.scope { return true }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(isPage ? "AI on this page" : "AI on your selection", systemImage: "sparkles").font(.headline)
                Spacer()
                Text(ai.chatModel?.name ?? "No model").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Tell the AI what to do", text: $prompt, prompt: Text("")).hint("Tell the AI what to do", prompt.isEmpty).kField().focused($focus).onSubmit { if !prompt.isEmpty, !running { run(prompt) } }
                Button("Run") { run(prompt) }.buttonStyle(.kSoft).disabled(prompt.isEmpty || running)
            }
            if result.isEmpty, !running {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        section("Write", AIAction.writing); section("Think", AIAction.thinking); section("Tone", AIAction.tones); section("Translate", AIAction.languages)
                        if !model.state.meta.prompts.isEmpty { section("Your prompts", model.state.meta.prompts.map { AIAction(name: $0.name, icon: "person.text.rectangle", prompt: $0.prompt) }) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScrollView { MarkdownText(result.isEmpty ? "Thinking…" : result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
            HStack {
                Button(running ? "Stop" : "Close") { if running { task?.cancel(); running = false } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Spacer()
                if !result.isEmpty, !running {
                    Button("Back") { result = "" }
                    Button("Try again") { run(last) }
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(result, forType: .string) }
                    Button(isPage ? "Replace page" : "Replace") { model.apply(result, to: target, replace: true); dismiss() }
                    Button(isPage ? "Add to page" : "Insert below") { model.apply(result, to: target, replace: false); dismiss() }.buttonStyle(.kPrimary).keyboardShortcut(.defaultAction)
                }
            }.buttonStyle(.kSoft)
        }
        .padding(20).frame(width: 580, height: 520)
        .onAppear { focus = true; if ai.models.isEmpty { Task { await ai.refresh() } } }
        .onDisappear { task?.cancel() }
    }

    private func section(_ t: String, _ a: [AIAction]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(a) { x in Button { run(x.prompt) } label: { Label(x.name, systemImage: x.icon).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(6).contentShape(Rectangle()) }.buttonStyle(.plain).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7)) }
            }
        }
    }

    private func run(_ p: String) {
        task?.cancel(); last = p; result = ""; error = nil; running = true
        task = Task {
            do { try await ai.run(p, on: target.text) { if !Task.isCancelled { result += $0 } } }
            catch is CancellationError {} catch let e as URLError where e.code == .cancelled {
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { running = false }
        }
    }
}

/// Read-only rendering of Markdown, for AI output.
struct MarkdownText: View {
    let blocks: [Block]
    init(_ s: String) { blocks = MarkdownCodec.blocks(from: s) }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                Group {
                    switch b.kind {
                    case .h1, .h2, .h3: Text(rich(b.text)).font(b.kind == .h1 ? .title2.bold() : .headline)
                    case .bullet: HStack(alignment: .firstTextBaseline) { Text("•"); Text(rich(b.text)) }
                    case .numbered: HStack(alignment: .firstTextBaseline) { Text("–"); Text(rich(b.text)) }
                    case .task: HStack(alignment: .firstTextBaseline) { Image(systemName: b.task?.state == .done ? "checkmark.square" : "square"); Text(rich(b.text)) }
                    case .code: Text(b.text).font(.callout.monospaced()).padding(8).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    case .divider: Divider()
                    case .table: Grid(alignment: .leading) { ForEach(Array((b.table ?? []).enumerated()), id: \.offset) { i, r in GridRow { ForEach(Array(r.enumerated()), id: \.offset) { Text(rich($0.element)).fontWeight(i == 0 ? .semibold : .regular) } } } }
                    default: Text(rich(b.text))
                    }
                }.padding(.leading, CGFloat(b.indent) * 18).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func rich(_ s: String) -> AttributedString {
        var out = AttributedString()
        for (t, styles) in InlineMarkdown.runs(s) {
            var a = AttributedString(t)
            var intent: InlinePresentationIntent = []
            for x in styles {
                switch x {
                case .bold: intent.insert(.stronglyEmphasized)
                case .italic: intent.insert(.emphasized)
                case .code: intent.insert(.code)
                case .strike: intent.insert(.strikethrough)
                case .highlight: a.backgroundColor = Color(hex: "F0C94A").opacity(0.4)
                case .link(let u): if u.hasPrefix("http") { a.link = URL(string: u) }
                }
            }
            a.inlinePresentationIntent = intent
            out += a
        }
        return out
    }
}
