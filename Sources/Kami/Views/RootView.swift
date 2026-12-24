import KamiCore
import SwiftUI

struct RootView: View {
    @ObservedObject var state: AppState
    @AppStorage(Pref.onboarded) private var onboarded = false
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// Little room beside the sidebar and the assistant, so page actions move into one menu.
    @State private var compact = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Group {
            if !onboarded { OnboardingView(state: state, ai: state.ai) }
            else if state.store == nil { MissingWorkspace(state: state) }
            else { main }
        }
        .overlay(alignment: .top) { if let n = state.notice { NoticeView(notice: n) { state.notice = nil } } }
        .animation(still ? nil : .easeOut(duration: 0.2), value: state.notice)
        .sheet(item: $state.event) { EventEditor(event: $0.event, draft: $0.draft, source: $0.source) }
        .task { await state.ai.refresh() }
    }

    private var main: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(state: state).toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 340)
        } detail: {
            // The frame makes this report the space on offer; wide content would report its own width and never look narrow.
            detail.frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Bool.self) { $0.size.width < 520 } action: { compact = $0 }
                .toolbar { toolbar }
                .modifier(BarTitle(title: title, hidden: compact))
                .inspector(isPresented: $state.showAssistant) { AssistantView(state: state, ai: state.ai).inspectorColumnWidth(min: 300, ideal: 350, max: 480) }
        }
        .sheet(isPresented: $state.showSearch) { SearchView(state: state, ai: state.ai) }
        .onChange(of: state.route) { ColorPanel.shared.release() }
        .onChange(of: state.focusMode) { _, on in columns = on ? .detailOnly : .automatic; if on { state.showAssistant = false } }
    }

    private var title: String {
        switch state.route {
        case .home: return "Library"
        case .starred: return "Starred"
        case .calendar: return "Calendar"
        case .tasks: return "Tasks"
        case .templates: return "Templates"
        case .trash: return "Trash"
        case .folder(let f): return state.meta.folders.first { $0.id == f }?.name ?? "Folder"
        case .tag(let t): return "#" + t
        case .doc(let id): return state.docs[id]?.displayTitle ?? ""
        }
    }

    @ViewBuilder private var detail: some View {
        switch state.route {
        case .calendar: CalendarScreen(state: state)
        case .tasks: TasksScreen(state: state)
        case .doc(let id):
            if let d = state.docs[id] {
                VStack(spacing: 0) {
                    if d.trashedAt != nil { HStack(spacing: 12) { Text("This page is in the Trash."); Button("Restore") { state.restore(id) }.buttonStyle(.kSmall) }.padding(8).frame(maxWidth: .infinity).background(.orange.opacity(0.18)) }
                    if !state.trail(d).isEmpty { trail(d) }
                    switch d.kind {
                    case .note: EditorView(doc: d, state: state)
                    case .whiteboard: BoardView(id: id, state: state)
                    case .collection: CollectionScreen(id: id, state: state)
                    }
                }.id(id)
            } else { ContentUnavailableView("Page not found", systemImage: "doc.questionmark") }
        default: LibraryView(state: state, title: title)
        }
    }

    private func trail(_ d: Doc) -> some View {
        HStack(spacing: 6) {
            ForEach(state.trail(d)) { p in Button(p.displayTitle) { state.go(.doc(p.id)) }.buttonStyle(.plain).foregroundStyle(Ink.dim); Image(systemName: "chevron.compact.right").foregroundStyle(Ink.dim) }
            Text(d.displayTitle); Spacer()
        }.font(.callout).lineLimit(1).padding(.horizontal, 20).padding(.vertical, 8).background(d.style.paperColor)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // macOS 26 draws a glass capsule around toolbar items unless it is told not to.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) { leading }.sharedBackgroundVisibility(.hidden)
            // Without the title nothing else pushes the buttons to the right.
            if compact { ToolbarSpacer(.flexible, placement: .primaryAction) }
            ToolbarItem(placement: .primaryAction) { trailing }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { leading }
            ToolbarItem(placement: .primaryAction) { trailing }
        }
    }
    private var leading: some View {
        HStack(spacing: 4) {
            Button("Sidebar", systemImage: "sidebar.left") { withAnimation(still ? nil : .default) { columns = columns == .detailOnly ? .all : .detailOnly } }.help("Show or hide the sidebar (⌃⌘S)").keyboardShortcut("s", modifiers: [.control, .command])
            Button("Back", systemImage: "chevron.left") { state.goBack() }.help("Back (⌘[)").disabled(state.back.isEmpty)
            Button("Forward", systemImage: "chevron.right") { state.goForward() }.help("Forward (⌘])").disabled(state.forward.isEmpty)
        }.buttonStyle(.kIcon)
    }
    private var trailing: some View {
        HStack(spacing: 4) {
            if case .doc(let id) = state.route, let d = state.docs[id] { DocToolbar(doc: d, state: state, compact: compact) }
            HStack(spacing: 0) {
                Button("New page", systemImage: "square.and.pencil") { state.create() }.help("New page (⌘N)")
                IconMenu("More to create", systemImage: "chevron.down", width: 16, items: createItems)
            }
            Button("Assistant", systemImage: "sparkles") { state.showAssistant.toggle() }.buttonStyle(.kIcon(active: state.showAssistant)).help("Assistant (⌘⇧A)")
        }.buttonStyle(.kIcon)
    }
    private var createItems: [MenuItem] {
        [.action("Page", icon: "doc") { state.create() }, .action("Whiteboard", icon: "scribble.variable") { state.create(.whiteboard) }, .action("Collection", icon: "tablecells") { state.create(.collection) }, .divider]
            + (state.templates.isEmpty ? [] : [.menu("From template", icon: "doc.on.doc", items: state.templates.map { t in .action((t.icon.map { $0 + " " } ?? "") + t.displayTitle) { state.go(.doc(state.duplicate(t, fromTemplate: true).id)) } })])
            + [.action("Import Markdown…", icon: "square.and.arrow.down") { state.importMarkdown() }]
    }
}

/// The toolbar gives the title room before the buttons, so in a narrow window the title goes.
private struct BarTitle: ViewModifier {
    let title: String, hidden: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.navigationTitle(title).toolbar(removing: hidden ? .title : nil) } else { content.navigationTitle(hidden ? "" : title) }
    }
}

extension AppState {
    private static func plain(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
    func isOpen(_ u: URL) -> Bool { store.map { Self.plain($0.root) == Self.plain(u) } ?? false }
    /// Opens a folder from the recent list, which may hold vaults as well as workspaces.
    @discardableResult func reopen(_ path: String) -> Bool {
        let u = URL(fileURLWithPath: path)
        return VaultStore.isVault(u) ? openVault(u) : open(u)
    }
    var vaultItems: [MenuItem] {
        let l = Self.knownVaults
        return l.map { u in .action(u.lastPathComponent, checked: isOpen(u)) { self.openVault(u) } } + (l.isEmpty ? [] : [.divider]) + [.action("Choose another vault…") { self.pickVault() }]
    }
}

struct NoticeView: View {
    let notice: Notice, close: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(notice.isError ? Ink.warn : Ink.good).accessibilityLabel(notice.isError ? "Problem" : "Done")
            Text(notice.text).lineLimit(4)
            Button("Dismiss", systemImage: "xmark", action: close).buttonStyle(.kIcon(size: 24))
        }.padding(12).background(Ink.panel, in: RoundedRectangle(cornerRadius: Ink.outer)).overlay(RoundedRectangle(cornerRadius: Ink.outer).strokeBorder(Ink.line)).shadow(color: .black.opacity(0.12), radius: 12, y: 4).frame(maxWidth: 560).padding(.top, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: notice.id) { try? await Task.sleep(for: .seconds(notice.isError ? 12 : 4)); if !Task.isCancelled { close() } }
    }
}

struct MissingWorkspace: View {
    @ObservedObject var state: AppState
    var body: some View {
        ContentUnavailableView {
            Label("Workspace not available", systemImage: "externaldrive.badge.questionmark")
        } description: { Text(state.openError ?? "Choose where your workspace is.") } actions: {
            Button("Try again") { if let p = UserDefaults.standard.string(forKey: Pref.path) { state.reopen(p) } }.buttonStyle(.kPrimary)
            Button("Choose another folder…") { state.pickWorkspace() }.buttonStyle(.kSoft)
        }
    }
}

struct DocToolbar: View {
    let doc: Doc
    @ObservedObject var state: AppState
    var compact = false
    @State private var showStyle = false
    @State private var showHistory = false
    @State private var showPublish = false
    @State private var tagging = false

    var body: some View {
        if tagging { ProgressView().controlSize(.small) }
        if !compact {
            Button(star, systemImage: doc.starred ? "star.fill" : "star") { toggleStar() }.buttonStyle(.kIcon(active: doc.starred)).help(star)
            Button("Style", systemImage: "paintpalette") { showStyle = true }.help("Style").popover(isPresented: $showStyle) { StylePicker(id: doc.id, state: state) }
            IconMenu("Export", systemImage: "square.and.arrow.up", items: exports)
        }
        IconMenu("More", systemImage: "ellipsis", items: more)
            .popover(isPresented: Binding(get: { compact && showStyle }, set: { showStyle = $0 })) { StylePicker(id: doc.id, state: state) }
            .sheet(isPresented: $showPublish) { PublishSheet(doc: state.docs[doc.id] ?? doc) }
            .background { Color.clear.sheet(isPresented: $showHistory) { HistorySheet(id: doc.id, state: state) } }
    }
    private var star: String { doc.starred ? "Unstar" : "Star" }
    private func toggleStar() { state.mutate(doc.id) { $0.starred.toggle() } }
    private var more: [MenuItem] {
        (compact ? [.action(star, icon: doc.starred ? "star.fill" : "star") { toggleStar() }, .action("Style…", icon: "paintpalette") { showStyle = true }, .menu("Export", icon: "square.and.arrow.up", items: exports), .divider] : []) + [
            .action("Version history…", icon: "clock.arrow.circlepath") { state.flush(); showHistory = true },
            .action("Suggest title and tags", icon: "sparkles", disabled: tagging) { suggest() },
            .action("Save as template", icon: "doc.on.doc") { state.duplicate(doc, asTemplate: true); state.say("Saved to Templates.") }
        ] + DocMenu.items(doc, state)
    }
    private var exports: [MenuItem] {
        ExportFormat.allCases.filter { $0 != .html }.map { f in .action(f.rawValue, icon: f.icon) { state.flush(); if let d = state.docs[doc.id] { Exporter.export(d, as: f) } } } + [
            .divider,
            .action("Web page…", icon: "globe") { state.flush(); showPublish = true },
            .action("Print…", icon: "printer") { state.flush(); if let d = state.docs[doc.id] { Exporter.printDoc(d) } },
            .action("Copy link", icon: "link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("[\(doc.displayTitle)](kami://doc/\(doc.id.uuidString))", forType: .string); state.say("Link copied. Paste it on any page.") }
        ]
    }

    private func suggest() {
        state.flush()
        guard let d = state.docs[doc.id], !d.plainText.isEmpty else { return state.say("The page is empty.") }
        tagging = true
        Task {
            defer { tagging = false }
            do {
                let r = try await state.ai.suggestTitleAndTags(d)
                state.mutate(d.id) { x in
                    if x.title.isEmpty { x.title = r.title }
                    for t in r.tags where !x.tags.contains(t) { x.tags.append(t) }
                }
                state.say(d.title.isEmpty ? "Added a title and tags." : "Added tags. Your title is unchanged; suggested: “\(r.title)”.")
            } catch { state.say(error.localizedDescription, error: true) }
        }
    }
}

/// Actions shared by the library and the open page: as a view for context menus, as items for Kami's own menus.
struct DocMenu: View {
    let doc: Doc
    @ObservedObject var state: AppState
    var body: some View {
        if doc.trashedAt != nil {
            Button("Restore", systemImage: "arrow.uturn.backward") { state.restore(doc.id) }
        } else {
            Button("Duplicate", systemImage: "plus.square.on.square") { state.duplicate(doc) }
            Menu("Move to folder") {
                Button("No folder") { state.mutate(doc.id) { $0.folderID = nil } }
                ForEach(state.meta.folders) { f in Button(f.name) { state.mutate(doc.id) { $0.folderID = f.id } } }
            }
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) { state.trash(doc.id) }
        }
    }
    @MainActor static func items(_ doc: Doc, _ state: AppState) -> [MenuItem] {
        if doc.trashedAt != nil { return [.action("Restore", icon: "arrow.uturn.backward") { state.restore(doc.id) }] }
        let now = state.docs[doc.id]?.folderID
        return [
            .action("Duplicate", icon: "plus.square.on.square") { state.duplicate(doc) },
            .menu("Move to folder", icon: "folder", items: [.action("No folder", checked: now == nil) { state.mutate(doc.id) { $0.folderID = nil } }] + state.meta.folders.map { f in .action(f.name, checked: now == f.id) { state.mutate(doc.id) { $0.folderID = f.id } } }),
            .divider,
            .action("Move to Trash", icon: "trash", danger: true) { state.trash(doc.id) }
        ]
    }
}

struct Sidebar: View {
    @ObservedObject var state: AppState
    @State private var renaming: UUID?
    @State private var name = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        List(selection: Binding(get: { state.route }, set: { if let r = $0 { state.go(r) } })) {
            Section {
                Label("Library", systemImage: "square.grid.2x2").tag(Route.home)
                Label("Calendar", systemImage: "calendar").tag(Route.calendar)
                Label("Tasks", systemImage: "checkmark.square").badge(today).tag(Route.tasks)
                Label("Starred", systemImage: "star").tag(Route.starred)
            }
            let stars = state.live.filter(\.starred).sorted { $0.title < $1.title }.prefix(8)
            if !stars.isEmpty { Section("Pinned") { ForEach(stars) { d in docLabel(d).tag(Route.doc(d.id)) } } }
            Section {
                ForEach(roots) { f in FolderRow(folder: f, state: state, renaming: $renaming, name: $name) }
            } header: {
                HStack { Text("Folders"); Spacer(); Button("New folder", systemImage: "plus") { state.addFolder(); renaming = state.meta.folders.last?.id; name = "New folder" }.buttonStyle(.kIcon(size: 20)).help("New folder") }
            }
            if !state.tags.isEmpty {
                Section("Tags") {
                    ForEach(state.tags, id: \.self) { t in
                        Label(t.components(separatedBy: "/").last!, systemImage: "number").padding(.leading, CGFloat(t.filter { $0 == "/" }.count) * 14).tag(Route.tag(t))
                    }
                }
            }
            Section {
                Label("Templates", systemImage: "doc.on.doc").tag(Route.templates)
                Label("Trash", systemImage: "trash").tag(Route.trash)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) { VStack(spacing: 8) { spaces; search }.padding(.horizontal, 12).padding(.bottom, 6) }
    }

    private var roots: [Folder] { state.meta.folders.filter { f in f.parentID == nil || !state.meta.folders.contains { $0.id == f.parentID } } }
    private var today: Int {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        return state.tasks.filter { ($0.info.state == .todo || $0.info.state == .doing) && ($0.day.map { $0 < end } ?? false) }.count
    }
    private func docLabel(_ d: Doc) -> some View { Label { Text(d.displayTitle).lineLimit(1) } icon: { if let i = d.icon { Text(i) } else { Image(systemName: "doc.text") } } }

    private var spaces: some View {
        ActionMenu(items: spaceItems) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: Ink.inner).fill(Color.indigoInk).frame(width: 24, height: 24).overlay(Text(state.meta.name.prefix(1).uppercased()).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.onAccent))
                Text(state.meta.name).fontWeight(.semibold).lineLimit(1); Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.dim)
            }.padding(.horizontal, 4).frame(height: 32)
        }.accessibilityLabel(state.isVault ? "Vault" : "Workspace").accessibilityValue(state.meta.name)
    }
    private var spaceItems: [MenuItem] {
        state.recent.map { p in .action((p as NSString).abbreviatingWithTildeInPath, checked: state.isOpen(URL(fileURLWithPath: p))) { state.reopen(p) } } + [
            .divider,
            .action("Open or create workspace…") { state.pickWorkspace() },
            .menu("Open Obsidian vault", items: state.vaultItems),
            .divider,
            .action("Show in Finder") { if let r = state.store?.root { NSWorkspace.shared.open(r) } },
            .action("Settings…") { openSettings() }
        ]
    }
    private var search: some View {
        Button { state.showSearch = true } label: {
            HStack(spacing: 8) { Image(systemName: "magnifyingglass"); Text("Search"); Spacer(); Text("⌘K").font(.caption) }.foregroundStyle(Ink.dim).padding(.horizontal, 8).frame(height: Ink.height).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.radius)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FolderRow: View {
    let folder: Folder
    @ObservedObject var state: AppState
    @Binding var renaming: UUID?
    @Binding var name: String
    @State private var open = true
    @FocusState private var focus: Bool

    var body: some View {
        let kids = state.meta.folders.filter { $0.parentID == folder.id }
        if kids.isEmpty { row } else {
            DisclosureGroup(isExpanded: $open) { ForEach(kids) { FolderRow(folder: $0, state: state, renaming: $renaming, name: $name) } } label: { row }
        }
    }
    private var row: some View {
        Group {
            if renaming == folder.id {
                TextField("Name", text: $name).focused($focus).onAppear { focus = true }.onSubmit { rename() }.onChange(of: focus) { _, f in if !f { rename() } }
            } else { Label(folder.name, systemImage: folder.icon) }
        }
        .tag(Route.folder(folder.id))
        .dropDestination(for: String.self) { i, _ in
            guard let id = i.first.flatMap(UUID.init(uuidString:)), state.docs[id] != nil else { return false }
            state.mutate(id) { $0.folderID = folder.id }; return true
        }
        .contextMenu {
            Button("Rename") { name = folder.name; renaming = folder.id }
            Button("New subfolder") { state.addFolder(parent: folder.id); open = true; renaming = state.meta.folders.last?.id; name = "New folder" }
            Menu("Icon") { ForEach(["folder", "briefcase", "house", "graduationcap", "heart", "airplane", "book", "hammer", "leaf", "lightbulb", "person.2", "chart.bar"], id: \.self) { s in Button { if let i = state.meta.folders.firstIndex(of: folder) { state.meta.folders[i].icon = s } } label: { Label(s, systemImage: s) } } }
            Divider()
            Button("Delete folder (keeps pages)", role: .destructive) { state.deleteFolder(folder) }
        }
    }
    private func rename() {
        if let i = state.meta.folders.firstIndex(where: { $0.id == folder.id }), !name.isEmpty, renaming == folder.id { state.meta.folders[i].name = name }
        renaming = nil
    }
}

struct LibraryView: View {
    @ObservedObject var state: AppState
    let title: String
    @AppStorage("libraryAsList") private var asList = false
    @AppStorage("librarySort") private var sort = "modified"
    @State private var confirm: [Doc] = []

    private var docs: [Doc] {
        let l = state.documents(state.route)
        switch sort { case "title": return l.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }; case "created": return l.sorted { $0.created > $1.created }; default: return l }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { heading; Spacer(); empty; tools }
                    VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { heading.lineLimit(2); Spacer(minLength: 0); empty }; HStack(spacing: 8) { tools } }
                }
                if docs.isEmpty { ContentUnavailableView { Label(state.route == .trash ? "Trash is empty" : "Nothing here yet", systemImage: "doc") } actions: { if state.route != .trash, state.route != .starred, state.route != .templates { Button("New page") { state.create() }.buttonStyle(.kSoft) } }.frame(maxWidth: .infinity, minHeight: 300) }
                else if asList { LazyVStack(spacing: 0) { ForEach(docs) { d in row(d); Rectangle().fill(Ink.line).frame(height: 1) } } }
                else { LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16)], spacing: 16) { ForEach(docs) { d in DocCard(doc: d).modifier(act(d)) } } }
            }.padding(28)
        }
        .confirmationDialog("Delete \(confirm.count == 1 ? "“\(confirm[0].displayTitle)”" : "\(confirm.count) pages") permanently?", isPresented: Binding(get: { !confirm.isEmpty }, set: { if !$0 { confirm = [] } })) {
            Button("Delete permanently", role: .destructive) { state.deleteForever(confirm.map(\.id)); confirm = [] }
        } message: { Text("This also deletes their version history and can't be undone.") }
    }
    private var heading: some View { Text(title).font(.largeTitle.bold()) }
    @ViewBuilder private var empty: some View {
        if state.route == .trash, !docs.isEmpty { Button("Empty Trash…") { confirm = state.trashed }.buttonStyle(.kDanger).fixedSize() }
    }
    @ViewBuilder private var tools: some View {
        Dropdown("Sort by", selection: $sort, options: [Choice("modified", "Last edited"), Choice("created", "Created"), Choice("title", "Title")]).fixedSize()
        Segments("View", selection: $asList, options: [Choice(false, "Grid", icon: "square.grid.2x2"), Choice(true, "List", icon: "list.bullet")], iconsOnly: true)
    }
    private func act(_ d: Doc) -> DocActions { DocActions(doc: d, state: state) { confirm = [d] } }
    private func row(_ d: Doc) -> some View {
        HStack(spacing: 12) {
            Text(d.icon ?? "📄").opacity(d.icon == nil ? 0.5 : 1)
            Text(d.displayTitle).fontWeight(.medium)
            ForEach(d.tags.prefix(3), id: \.self) { Text("#" + $0).font(.caption).foregroundStyle(Ink.dim) }
            Spacer(); Text(d.modified.formatted(.relative(presentation: .named))).foregroundStyle(Ink.dim).font(.callout)
        }.padding(.vertical, 8).contentShape(Rectangle()).modifier(act(d))
    }
}

struct DocActions: ViewModifier {
    let doc: Doc
    @ObservedObject var state: AppState
    let deleteForever: () -> Void
    func body(content: Content) -> some View {
        content.onTapGesture { state.go(.doc(doc.id)) }.draggable(doc.id.uuidString)
            .contextMenu {
                if doc.isTemplate { Button("New page from template") { state.go(.doc(state.duplicate(doc, fromTemplate: true).id)) } }
                if doc.trashedAt == nil { Button(doc.starred ? "Unstar" : "Star") { state.mutate(doc.id) { $0.starred.toggle() } } }
                DocMenu(doc: doc, state: state)
                if doc.trashedAt != nil { Button("Delete permanently…", role: .destructive, action: deleteForever) }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { state.go(.doc(doc.id)) }
    }
}

struct DocCard: View {
    let doc: Doc
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(style: doc.style).frame(height: doc.style.cover == .none ? 6 : 54)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let i = doc.icon { Text(i) } else if doc.kind != .note { Image(systemName: doc.kind == .whiteboard ? "scribble.variable" : "tablecells").foregroundStyle(doc.style.tint) }
                    Text(doc.displayTitle).font(Font(doc.style.nsFont(15, .semibold))).lineLimit(2)
                    Spacer(minLength: 0)
                    if doc.starred { Image(systemName: "star.fill").font(.caption).foregroundStyle(doc.style.tint) }
                }
                Text(doc.plainText.prefix(260)).font(Font(doc.style.nsFont(11))).foregroundStyle(Ink.dim).lineSpacing(2)
                Spacer(minLength: 0)
                Text(doc.modified.formatted(.relative(presentation: .named))).font(.caption2).foregroundStyle(Ink.dim)
            }.padding(16)
        }
        .frame(height: 220).background(doc.style.paperColor).clipShape(RoundedRectangle(cornerRadius: Ink.outer))
        .overlay(RoundedRectangle(cornerRadius: Ink.outer).strokeBorder(.primary.opacity(0.09)))
        .shadow(color: .black.opacity(hover ? 0.1 : 0.04), radius: hover ? 8 : 4, y: 2)
        .contentShape(Rectangle()).onHover { hover = $0 }
    }
}

struct SearchView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIService
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var hitsQuery = ""
    @State private var index = 0
    /// Return was pressed before the results were there.
    @State private var opening: Task<Void, Never>?
    @FocusState private var focus: Bool

    private var rows: [SearchHit] { query.isEmpty ? state.live.sorted { $0.modified > $1.modified }.prefix(8).map { SearchHit.recent($0) } : hits.filter { state.docs[$0.docID] != nil } }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim)
                TextField("Search pages, tags and contents", text: $query, prompt: Text("")).hint("Search pages, tags and contents", query.isEmpty).textFieldStyle(.plain).font(.title3).focused($focus)
                    .onKeyPress(.downArrow) { index = min(index + 1, max(rows.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                    .onSubmit(submit)
                Button("Close") { dismiss() }.buttonStyle(.kSmall).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, h in
                        if let d = state.docs[h.docID] {
                            HStack(alignment: .top, spacing: 12) {
                                Text(d.icon ?? "📄")
                                VStack(alignment: .leading, spacing: 2) { Text(d.displayTitle).fontWeight(.medium); if !h.snippet.isEmpty { Text(h.snippet).font(.caption).foregroundStyle(Ink.dim).lineLimit(2) } }
                                Spacer()
                            }.padding(8).background(RoundedRectangle(cornerRadius: Ink.radius).fill(i == index ? Ink.hover : .clear)).contentShape(Rectangle()).onTapGesture { open(h) }.accessibilityElement(children: .combine).accessibilityAddTraits(i == index ? [.isButton, .isSelected] : .isButton).accessibilityAction { open(h) }
                        }
                    }
                    if rows.isEmpty { Text("No matches").foregroundStyle(Ink.dim).padding() }
                }.padding(10)
            }
            Divider()
            Text(ai.embedModel != nil ? (ai.indexing ? "Updating the meaning index…" : ai.away(ai.embedModel) == nil ? "Matches words and meaning, on this Mac" : "Matches words and meaning") : "Matches words. Add an embedding model in Settings → AI to search by meaning.").font(.caption).foregroundStyle(Ink.dim).padding(8)
        }
        .frame(width: 620, height: 460).onAppear { focus = true }
        .onDisappear { opening?.cancel() }
        .task(id: query) {
            index = 0; opening?.cancel()
            try? await Task.sleep(for: .milliseconds(180))
            if Task.isCancelled || query.isEmpty { return }
            let words = await ai.keyword(query)
            if Task.isCancelled { return }
            hits = words; hitsQuery = query
            let r = await ai.search(query, words: words)
            if Task.isCancelled { return }
            // A row the user moved to stays selected when better results arrive.
            let chosen = index > 0 && rows.indices.contains(index) ? rows[index].docID : nil
            hits = r
            index = chosen.flatMap { c in rows.firstIndex { $0.docID == c } } ?? 0
        }
    }
    private func submit() {
        if !query.isEmpty, hitsQuery != query { opening?.cancel(); opening = Task { if let h = await ai.keyword(query).first, !Task.isCancelled { open(h) } } }
        else if rows.indices.contains(index) { open(rows[index]) }
    }
    private func open(_ h: SearchHit) { dismiss(); state.go(.doc(h.docID)) }
}
