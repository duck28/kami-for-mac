import KamiCore
import SwiftUI

struct FoldMark: View {
    var size: CGFloat = 84
    var body: some View {
        Canvas { c, s in
            let w = s.width, h = s.height
            func shape(_ pts: [(Double, Double)], _ col: String) { var p = Path(); p.addLines(pts.map { CGPoint(x: $0.0 * w, y: $0.1 * h) }); p.closeSubpath(); c.fill(p, with: .color(Color(hex: col))) }
            // A letter K folded from one strip of paper.
            shape([(0.2, 0.12), (0.4, 0.12), (0.4, 0.88), (0.2, 0.88)], "6F8BC2")
            shape([(0.4, 0.42), (0.62, 0.12), (0.86, 0.12), (0.4, 0.74)], "A9BCE0")
            shape([(0.4, 0.42), (0.53, 0.56), (0.4, 0.74)], "3A5488")
            shape([(0.53, 0.56), (0.655, 0.392), (0.88, 0.88), (0.65, 0.88)], "4C69A3")
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct OnboardingView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIService
    @AppStorage(Pref.onboarded) private var onboarded = false
    @AppStorage(Pref.appearance) private var appearance = "system"
    @State private var step = 0
    @State private var folder = UserDefaults.standard.string(forKey: Pref.path).map { URL(fileURLWithPath: $0) } ?? Pref.suggestedLocation
    @State private var name = "My workspace"
    @State private var style = 0
    /// Set when the guide opens a vault instead of creating a workspace.
    @State private var useVault = false
    @State private var vault: URL?
    @State private var vaults: [URL] = []

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step { case 0: welcome; case 1: location; case 2: look; default: local }
            }.frame(maxWidth: 560, maxHeight: .infinity).padding(40)
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack {
                if step > 0 { Button("Back") { step -= 1 }.buttonStyle(.kQuiet) }
                Spacer()
                HStack(spacing: 6) { ForEach(0..<4, id: \.self) { Circle().fill($0 == step ? Color.indigoInk : .primary.opacity(0.15)).frame(width: 7, height: 7) } }.accessibilityElement().accessibilityLabel("Step \(step + 1) of 4")
                Spacer()
                Button(step == 3 ? "Start writing" : "Continue") { step == 3 ? finish() : (step += 1) }.buttonStyle(.kPrimary).keyboardShortcut(.defaultAction).disabled(step == 1 && !located)
            }.padding(20)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            FoldMark(size: 120)
            Text("Kami").font(.system(size: 44, weight: .bold))
            Text("Pages, tasks, boards and an assistant,\nall kept on your Mac.").font(.title3).multilineTextAlignment(.center).foregroundStyle(Ink.dim)
        }
    }
    private var located: Bool { useVault ? vault != nil : WorkspaceStore.isWorkspace(folder) || !name.trimmingCharacters(in: .whitespaces).isEmpty }
    private var location: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where are your notes?").font(.title.bold())
            Segments("Notes", selection: $useVault, options: [Choice(false, "Kami workspace"), Choice(true, "Open an Obsidian vault")])
            if useVault {
                Text("Kami edits the notes in place, in the vault's own Markdown files. Obsidian can keep using the same vault.").foregroundStyle(Ink.dim)
                VStack(spacing: 4) {
                    ForEach(vaults + (vault.map { vaults.contains($0) ? [] : [$0] } ?? []), id: \.self) { u in
                        Button { vault = u } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) { Text(u.lastPathComponent).fontWeight(.medium); Text((u.path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(Ink.dim).truncationMode(.middle) }.lineLimit(1)
                                Spacer(minLength: 0)
                                if vault == u { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.indigoInk) }
                            }.padding(.horizontal, 12).frame(height: 48).background(RoundedRectangle(cornerRadius: Ink.radius).fill(vault == u ? Color.indigoInk.opacity(0.12) : Ink.fill)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(vault == u ? .isSelected : [])
                    }
                }.scrollsWhen(vaults.count > 4, height: 220)
                Button(vaults.isEmpty && vault == nil ? "Choose a vault…" : "Choose another vault…") { if let u = AppState.pickFolder("Choose") { vault = u } }.buttonStyle(.kSoft)
            } else {
                Text("Every page is saved as a file in this folder. A folder in iCloud Drive also works. You can move it later in Settings.").foregroundStyle(Ink.dim)
                HStack(spacing: 12) {
                    Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 0); Button("Choose…") { if let u = AppState.pickFolder("Choose") { folder = WorkspaceStore.resolve(u) } }.buttonStyle(.kSoft)
                }.padding(.leading, 12).padding(8).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.radius))
                if WorkspaceStore.isWorkspace(folder) { Label("This folder already holds a workspace. Kami will open it.", systemImage: "checkmark.circle").foregroundStyle(Ink.good) }
                else { KRow("Workspace name") { TextField("Workspace name", text: $name, prompt: Text("")).hint("Name", name.isEmpty, label: "Workspace name").kField().frame(width: 280) } }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).onAppear { vaults = AppState.knownVaults }
    }
    private var look: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a look for new pages").font(.title.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 16) {
                ForEach(PageStyle.presets.indices, id: \.self) { i in
                    let s = PageStyle.presets[i]
                    Button { style = i } label: {
                        VStack { VStack(spacing: 0) { CoverView(style: s.style).frame(height: 30); ZStack { s.style.paperColor; Text("Aa").font(Font(s.style.nsFont(22, .semibold))).foregroundStyle(s.style.tint) } }.frame(height: 92).clipShape(RoundedRectangle(cornerRadius: Ink.radius)).overlay(RoundedRectangle(cornerRadius: Ink.radius).strokeBorder(style == i ? Color.indigoInk : .primary.opacity(0.15), lineWidth: style == i ? 2 : 1)); Text(s.name).font(.callout) }
                    }.buttonStyle(.plain).accessibilityAddTraits(style == i ? .isSelected : [])
                }
            }
            KRow("Appearance") { Segments("Appearance", selection: $appearance, options: Appearance.choices) }
        }
    }
    private var local: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("AI that stays on your Mac").font(.title.bold())
            Text("Kami uses Ollama to run models locally. You can skip this and set it up later.").foregroundStyle(Ink.dim)
            OllamaSetup(ai: ai)
            Rectangle().fill(Ink.line).frame(height: 1)
            UpdateToggle()
        }.frame(maxWidth: .infinity, alignment: .leading).task { await ai.refresh() }
    }
    private func finish() {
        if useVault, let vault {
            guard state.openVault(vault) else { if state.notice == nil { state.say(state.openError ?? "The vault couldn't be opened.", error: true) }; step = 1; return }
        } else if !state.open(folder, create: true, name: name) { state.say(state.openError ?? "The workspace couldn't be created there.", error: true); step = 1; return }
        if style != 0 { state.meta.defaultStyle = PageStyle.presets[style].style }
        onboarded = true
        if let w = state.live.first(where: \.starred) { state.go(.doc(w.id)) }
    }
}

/// Connection state, model choice and model downloads; used in the setup guide and in Settings.
struct OllamaSetup: View {
    @ObservedObject var ai: AIService
    @AppStorage(Pref.chat) private var chat = ""
    @AppStorage(Pref.embed) private var embed = ""
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch ai.status {
            case .unknown: ProgressView().controlSize(.small)
            case .offline(let m):
                Label(m, systemImage: "bolt.slash").foregroundStyle(Ink.warn)
                HStack(spacing: 8) { Button("Get Ollama") { NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!) }; Button("Check again") { Task { await ai.refresh() } } }.buttonStyle(.kSoft)
            case .noModels, .ready:
                Label("Connected to Ollama", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.good)
                if ai.chatModels.isEmpty { Text("Install a chat model to begin.") } else {
                    KRow("Writing and chat") {
                        Dropdown("Writing and chat", selection: Binding(get: { ai.chatModel?.name ?? "" }, set: { chat = $0; ai.objectWillChange.send() }),
                                 options: ai.chatModels.map { m in Choice(m.name, m.name, note: [m.isCloud ? "runs in Ollama's cloud" : nil, m.can("vision") ? "reads images" : nil, m.can("tools") ? "uses tools" : nil].compactMap { $0 }.joined(separator: " · ").nilIfEmpty) }, width: 280)
                    }
                    if ai.chatModel?.isCloud == true { Label("This model does not run on this Mac. Ollama sends your text to its own servers.", systemImage: "exclamationmark.triangle").foregroundStyle(Ink.warn) }
                }
                if ai.embedModels.isEmpty { KRow("Search by meaning", note: "Needs a small extra model.") { Button("Download nomic-embed-text") { ai.pull("nomic-embed-text") }.buttonStyle(.kSoft).disabled(ai.pulling != nil) } }
                else { KRow("Search by meaning") { Dropdown("Search by meaning", selection: Binding(get: { ai.embedModel?.name ?? "" }, set: { embed = $0; ai.objectWillChange.send(); ai.scheduleIndexing() }), options: ai.embedModels.map { Choice($0.name, $0.name, note: $0.isCloud ? "runs in Ollama's cloud" : nil) }, width: 280) } }
                if ai.embedModel?.isCloud == true { Label("Search by meaning sends the text of all your pages to Ollama's servers.", systemImage: "exclamationmark.triangle").foregroundStyle(Ink.warn) }
                HStack(spacing: 8) { TextField("Download another model", text: $name, prompt: Text("")).hint("Download another model, by its Ollama name", name.isEmpty).kField(); Button("Download") { ai.pull(name.trimmingCharacters(in: .whitespaces)); name = "" }.buttonStyle(.kSoft).disabled(name.isEmpty || ai.pulling != nil) }
            }
            if let p = ai.pulling {
                HStack(spacing: 12) { VStack(alignment: .leading, spacing: 4) { Text("Downloading \(p)"); ProgressView(value: ai.pullFraction ?? 0); Text(ai.pullText).font(.caption).foregroundStyle(Ink.dim).lineLimit(1) }; Button("Cancel") { ai.cancelPull() }.buttonStyle(.kSoft) }
            }
        }
    }
}

@MainActor enum Appearance {
    static let choices = [Choice("system", "Match system"), Choice("light", "Light"), Choice("dark", "Dark")]
    /// Set for the whole app, so windows, dialogs and panels always change together. SwiftUI's preferredColorScheme
    /// leaves parts of a window behind when it goes back to the system's appearance.
    static func apply() {
        let name: NSAppearance.Name? = ["light": .aqua, "dark": .darkAqua][UserDefaults.standard.string(forKey: Pref.appearance) ?? ""]
        if NSApp.appearance?.name != name { NSApp.appearance = name.flatMap(NSAppearance.init(named:)) }
    }
}
private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
private extension View {
    @ViewBuilder func scrollsWhen(_ on: Bool, height: CGFloat) -> some View { if on { ScrollView { self }.frame(height: height) } else { self } }
}

/// A label on the left and its control on the right.
struct KRow<Control: View>: View {
    let title: String, note: String?
    @ViewBuilder let control: () -> Control
    init(_ title: String, note: String? = nil, @ViewBuilder control: @escaping () -> Control) { self.title = title; self.note = note; self.control = control }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) { Text(title); if let note { Text(note).font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) } }.accessibilityElement(children: .combine)
            Spacer(minLength: 0); control()
        }.frame(minHeight: Ink.height)
    }
}
/// A titled group of rows in Settings.
struct KSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader); content() }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIService
    enum Page: String, CaseIterable { case workspace = "Workspace", ai = "AI", calendar = "Calendar", appearance = "Appearance" }
    private var page: Page { state.settingsPage }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Page.allCases, id: \.self) { p in
                    Button { state.settingsPage = p } label: {
                        Text(p.rawValue).fontWeight(page == p ? .semibold : .regular).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: Ink.radius).fill(page == p ? Ink.hover : .clear)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(page == p ? .isSelected : [])
                }
                Spacer()
            }.padding(12).frame(width: 168).accessibilityElement(children: .contain).accessibilityLabel("Settings sections")
            Rectangle().fill(Ink.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(page.rawValue).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    switch page {
                    case .workspace: WorkspaceSettings(state: state)
                    case .ai: AISettings(state: state, ai: ai)
                    case .calendar: CalendarSettings(state: state)
                    case .appearance: GeneralSettings(state: state)
                    }
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }.id(page)
        }.font(.system(size: 13)).frame(width: 760, height: 560).background(Color(nsColor: .textBackgroundColor))
    }
}

struct WorkspaceSettings: View {
    @ObservedObject var state: AppState
    @AppStorage(Pref.historyDays) private var days = 0
    @State private var target: URL?
    @State private var vaults: [URL] = []
    private func short(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }
    var body: some View {
        let others = state.recent.filter { p in !state.isOpen(URL(fileURLWithPath: p)) && !vaults.contains { $0.path == p } }
        VStack(alignment: .leading, spacing: 32) {
            KSection(state.isVault ? "This vault" : "This workspace") {
                KRow("Name") { TextField("Name", text: $state.meta.name, prompt: Text("")).hint("Name", state.meta.name.isEmpty).kField().frame(width: 280) }
                KRow("Location") { Text(short(state.store?.root.path ?? "None")).foregroundStyle(Ink.dim).textSelection(.enabled).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing).frame(maxWidth: 280, alignment: .trailing) }
                if state.isVault { Text("The vault stays where Obsidian keeps it.").font(.system(size: 12)).foregroundStyle(Ink.dim) }
                HStack(spacing: 8) {
                    if !state.isVault { Button("Move to another folder…") { target = AppState.pickFolder("Move here").map(WorkspaceStore.resolve) } }
                    Button("Show in Finder") { if let r = state.store?.root { NSWorkspace.shared.open(r) } }
                }.buttonStyle(.kSoft).disabled(state.store == nil)
            }
            KSection("Obsidian vaults") {
                Text("Kami edits the notes in place, in the vault's own Markdown files.").font(.system(size: 12)).foregroundStyle(Ink.dim)
                ForEach(vaults, id: \.self) { u in
                    if state.isOpen(u) { KRow(u.lastPathComponent, note: short(u.path)) { Label("Open", systemImage: "checkmark").foregroundStyle(Ink.dim) } }
                    else { KRow(u.lastPathComponent, note: short(u.path)) { Button("Open") { state.openVault(u) }.buttonStyle(.kSmall).accessibilityLabel("Open \(u.lastPathComponent)") } }
                }
                Button(vaults.isEmpty ? "Open Obsidian vault…" : "Choose another vault…") { state.pickVault() }.buttonStyle(.kSoft)
            }
            KSection("Other workspaces") {
                ForEach(others, id: \.self) { p in place(short(p), open: "Open \(short(p))") { state.reopen(p) } }
                Button("Open or create workspace…") { state.pickWorkspace() }.buttonStyle(.kSoft)
            }
            KSection("Version history") {
                KRow("Keep versions", note: "Older versions are removed the next time the workspace opens.") { Dropdown("Keep versions", selection: $days, options: [Choice(0, "Forever"), Choice(365, "1 year"), Choice(90, "90 days"), Choice(30, "30 days")], width: 128) }
            }
        }.onAppear { vaults = AppState.knownVaults }
            .confirmationDialog("Move the workspace?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { t in
                Button("Move") { state.moveWorkspace(to: t) }
            } message: { t in Text("Kami copies everything to \(t.path), checks the copy, and then puts the old files in the Trash.") }
    }
    private func place(_ t: String, open: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 16) { Text(t).lineLimit(1).truncationMode(.middle); Spacer(minLength: 0); Button("Open", action: run).buttonStyle(.kSmall).accessibilityLabel(open) }
    }
}

struct AISettings: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIService
    @AppStorage(Pref.host) private var host = ""
    @AppStorage(Pref.temperature) private var temperature = 0.6
    @AppStorage(Pref.context) private var context = 16384
    @AppStorage(Pref.think) private var think = false
    @AppStorage(Pref.semantic) private var semantic = true
    @AppStorage(Pref.assistantEdits) private var edits = true
    @AppStorage(Pref.instructions) private var instructions = ""
    @State private var name = ""
    @State private var prompt = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            KSection("Ollama") {
                KRow("Address") { TextField("Address", text: $host, prompt: Text("")).hint("http://localhost:11434", host.isEmpty, label: "Address").kField().frame(width: 280).onSubmit { Task { await ai.refresh() } } }
                if !ai.isLocal { Label("This address is not on this Mac. Your text will be sent there.", systemImage: "exclamationmark.triangle").foregroundStyle(Ink.warn) }
                OllamaSetup(ai: ai)
            }
            KSection("Behaviour") {
                KRow("Creativity") { HStack(spacing: 12) { Slider(value: $temperature, in: 0...1.2).controlSize(.small).accessibilityLabel("Creativity"); Text(temperature.formatted(.number.precision(.fractionLength(1)))).monospacedDigit() }.frame(width: 280) }
                KRow("Context size") { Dropdown("Context size", selection: $context, options: [4096, 8192, 16384, 32768, 65536].map { Choice($0, "\($0 / 1024)K tokens") }, width: 128) }
                Group {
                    Toggle("Let the model think first (slower)", isOn: $think)
                    Toggle("Search by meaning", isOn: $semantic).onChange(of: semantic) { ai.scheduleIndexing() }
                    Toggle("Assistant can create pages and tasks", isOn: $edits)
                }.toggleStyle(.kami).frame(minHeight: Ink.height)
                VStack(alignment: .leading, spacing: 8) { Text("Standing instructions"); TextField("Standing instructions", text: $instructions, prompt: Text(""), axis: .vertical).hint("For example: use Swiss spelling", instructions.isEmpty, label: "Standing instructions").lineLimit(2...5).kField() }
            }
            KSection("Your prompts") {
                ForEach(state.meta.prompts) { p in KRow(p.name, note: p.prompt) { Button("Delete \(p.name)", systemImage: "trash") { state.meta.prompts.removeAll { $0.id == p.id } }.buttonStyle(.kIcon).help("Delete") } }
                TextField("Name", text: $name, prompt: Text("")).hint("Name", name.isEmpty).kField(); TextField("Prompt", text: $prompt, prompt: Text(""), axis: .vertical).hint("Prompt", prompt.isEmpty).kField()
                Button("Add prompt") { state.meta.prompts.append(SavedPrompt(name: name, prompt: prompt)); name = ""; prompt = "" }.buttonStyle(.kSoft).disabled(name.isEmpty || prompt.isEmpty)
            }
        }.task { await ai.refresh() }
    }
}

struct GeneralSettings: View {
    @ObservedObject var state: AppState
    @AppStorage(Pref.appearance) private var appearance = "system"
    var body: some View {
        let styles = PageStyle.presets + state.meta.styles
        VStack(alignment: .leading, spacing: 12) {
            KRow("Appearance") { Segments("Appearance", selection: $appearance, options: Appearance.choices) }
            KRow("Style for new pages") {
                Dropdown("Style for new pages", selection: $state.meta.defaultStyle, options: unique(styles) + (styles.contains { $0.style == state.meta.defaultStyle } ? [] : [Choice(state.meta.defaultStyle, "Custom")]), width: 160)
            }
            UpdateSettings()
        }
    }
    /// Two saved styles can look the same; the list is keyed by the look.
    private func unique(_ l: [SavedStyle]) -> [Choice<PageStyle>] { var seen = Set<PageStyle>(); return l.filter { seen.insert($0.style).inserted }.map { Choice($0.style, $0.name) } }
}
