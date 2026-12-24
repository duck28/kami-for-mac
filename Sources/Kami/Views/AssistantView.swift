import KamiCore
import SwiftUI

struct AssistantView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIService
    @AppStorage(Pref.assistantEdits) private var edits = true
    @State private var text = ""
    @FocusState private var focus: Bool
    @Environment(\.openSettings) private var openSettings
    private var page: Doc? { if case .doc(let id) = state.route { return state.docs[id] }; return nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Assistant").font(.headline); Spacer()
                ModelMenu(ai: ai)
                IconMenu("Assistant options", systemImage: "ellipsis", items: [
                    .action("Can create pages and tasks", checked: edits) { edits.toggle() },
                    .action("Clear conversation", disabled: ai.turns.isEmpty) { ai.clearChat() },
                    .divider,
                    .action("AI settings…") { state.settingsPage = .ai; openSettings() }
                ])
            }.padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            if case .offline(let m) = ai.status { banner(m) } else if ai.status == .noModels { banner("Ollama has no chat model yet.") }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if ai.turns.isEmpty { starters }
                        ForEach(ai.turns) { turn($0) }
                        if ai.answering { ProgressView().controlSize(.small) }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }.onChange(of: ai.turns) { proxy.scrollTo("end") }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let p = page { Label("Sees “\(p.displayTitle)”", systemImage: "doc.text").font(.caption).foregroundStyle(Ink.dim).lineLimit(1) }
                HStack(alignment: .bottom) {
                    TextField("Ask about your notes", text: $text, prompt: Text(""), axis: .vertical).hint("Ask about your notes", text.isEmpty).textFieldStyle(.plain).lineLimit(1...6).focused($focus).onSubmit(send).padding(.vertical, 4)
                    Button(ai.answering ? "Stop" : "Send", systemImage: ai.answering ? "stop.fill" : "arrow.up") { ai.answering ? ai.stopChat() : send() }.buttonStyle(.kIcon(active: true, size: 24)).help(ai.answering ? "Stop" : "Send")
                }.padding(8).padding(.leading, 4).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.outer))
                let away = ai.assistantAway
                Label(away ?? "Runs on this Mac", systemImage: away == nil ? "lock" : "network").font(.caption2).foregroundStyle(away == nil ? Ink.dim : Ink.warn)
            }.padding(12)
        }.onAppear { focus = true; if ai.status != .ready { Task { await ai.refresh() } } }
    }
    private func send() { let t = text.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty, !ai.answering { ai.ask(t); text = "" } }
    private func banner(_ m: String) -> some View { HStack { Text(m).font(.callout); Spacer(); Button("Retry") { Task { await ai.refresh() } }.buttonStyle(.kSmall) }.padding(.horizontal, 16).padding(.vertical, 8).background(Ink.warn.opacity(0.1)) }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask anything about your workspace.").foregroundStyle(Ink.dim)
            ForEach(page?.kind == .note ? ["Summarize this page", "What is still open on this page?", "Find pages related to this one"] : ["What should I do today?", "Which pages did I write about planning?", "Create a packing list for a weekend trip"], id: \.self) { s in
                Button(s) { ai.ask(s) }.buttonStyle(StarterStyle())
            }
        }
    }
    @ViewBuilder private func turn(_ t: ChatTurn) -> some View {
        switch t.role {
        case .user: Text(t.text).padding(.horizontal, 12).padding(.vertical, 8).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.outer)).frame(maxWidth: .infinity, alignment: .trailing).textSelection(.enabled)
        case .activity: Button { if let l = t.link { state.go(.doc(l)) } } label: { Label(t.text, systemImage: t.link == nil ? "circle.dotted" : "doc.text").font(.caption).foregroundStyle(Ink.dim) }.buttonStyle(.plain)
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                MarkdownText(t.text).textSelection(.enabled)
                if !t.text.isEmpty, !ai.answering {
                    HStack(spacing: 4) {
                        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t.text, forType: .string) }
                        if let p = page, p.kind == .note { Button("Add to page") { state.mutate(p.id, keepVersion: true) { $0.blocks += MarkdownCodec.blocks(from: t.text) } } }
                        Button("New page") { state.create(blocks: MarkdownCodec.blocks(from: t.text)) }
                    }.buttonStyle(KButtonStyle(kind: .quiet, small: true)).padding(.leading, -8)
                }
            }
        }
    }
}

struct ModelMenu: View {
    @ObservedObject var ai: AIService
    @AppStorage(Pref.chat) private var chat = ""
    var body: some View {
        ActionMenu(items: ai.chatModels.map { m in .action(m.isCloud ? "\(m.name) (cloud)" : m.name, checked: ai.chatModel == m) { chat = m.name; ai.objectWillChange.send() } } + (ai.chatModels.isEmpty ? [] : [.divider]) + [.action("Refresh") { Task { await ai.refresh() } }]) {
            HStack(spacing: 4) { Text(ai.chatModel?.name ?? "No model").lineLimit(1).truncationMode(.middle); Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }.font(.system(size: 12)).foregroundStyle(Ink.dim).padding(.horizontal, 8).frame(height: Ink.height)
        }.accessibilityLabel("Model").accessibilityValue(ai.chatModel?.name ?? "No model")
    }
}

/// A suggested question: a full-width row that may wrap.
private struct StarterStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Face(c: c) }
    private struct Face: View {
        let c: Configuration
        @State private var hover = false
        var body: some View {
            c.label.multilineTextAlignment(.leading).padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(hover ? Ink.hover : Ink.fill, in: RoundedRectangle(cornerRadius: Ink.radius)).opacity(c.isPressed ? 0.7 : 1).contentShape(Rectangle()).onHover { hover = $0 }
        }
    }
}
