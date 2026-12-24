import AppKit
import KamiCore
import SwiftUI

enum Route: Hashable {
    case home, starred, calendar, tasks, templates, trash, folder(UUID), tag(String), doc(UUID)
}

struct TaskRef: Identifiable {
    var id: UUID { block.id }
    let doc: Doc
    let block: Block
    var info: TaskInfo { block.task ?? TaskInfo() }
    var day: Date? { info.schedule ?? info.deadline }
}

struct Notice: Identifiable, Equatable { let id = UUID(); let text: String; var isError = false }

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var store: WorkspaceStore?
    @Published var docs: [UUID: Doc] = [:]
    @Published var meta = WorkspaceMeta(name: "Kami") { didSet { if meta != oldValue, !loading { saveMeta() } } }
    @Published private(set) var route: Route = .home
    @Published private(set) var back: [Route] = []
    @Published private(set) var forward: [Route] = []
    @Published var showSearch = false
    @Published var showAssistant = false
    @Published var focusMode = false
    @Published var notice: Notice?
    /// The event being edited. The window shows it, so it stays when the page or the workspace changes.
    @Published var event: EventEdit?
    @Published var settingsPage = SettingsView.Page.workspace
    @Published private(set) var openError: String?
    @Published private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: Pref.recent) ?? []

    let ai = AIService()
    var loading = false
    var dirty: Set<UUID> = []
    private var saved: [UUID: Date] = [:]
    /// workspace.json as last read or written, for noticing and merging changes made elsewhere.
    var baseMeta = WorkspaceMeta(name: "Kami")
    private var metaDate: Date?
    private var saveTask: Task<Void, Never>?
    private var links = LinkCache()
    var editors: [UUID: () -> EditorModel?] = [:]
    weak var activeEditor: EditorModel?
    /// What an open vault needs on top; see Vaults.swift.
    var vaultLink = VaultLink()

    private init() {
        Pref.register()
        ai.state = self
        if UserDefaults.standard.bool(forKey: Pref.onboarded), let p = UserDefaults.standard.string(forKey: Pref.path) { open(URL(fileURLWithPath: p)) }
    }

    func say(_ text: String, error: Bool = false) { notice = Notice(text: text, isError: error) }

    // MARK: Workspace

    /// Opens an existing workspace. A missing folder is an error, never silently recreated.
    @discardableResult
    func open(_ url: URL, create: Bool = false, name: String = "My workspace", keepChat: Bool = false) -> Bool {
        flush()
        guard store == nil || !hasUnsaved || confirmLoss("Switch and lose changes") else { return false }
        let v = VaultStore.isVault(url) ? VaultStore(vault: url) : nil, s = v ?? WorkspaceStore(root: url)
        do {
            let moved = try v?.claim { Self.sameVault($0, url) }
            let isNew = v?.isNew ?? (create && !WorkspaceStore.isWorkspace(url))
            if !create, v == nil { _ = try s.loadMeta() }
            let m = try s.createIfNeeded(name: name)
            var (list, bad, stray) = try s.loadDocs()
            for (found, file) in stray {
                var d = found
                if list.contains(where: { $0.id == d.id }) || bad.contains(where: { UUID(uuidString: ($0 as NSString).deletingPathExtension) == d.id }) {
                    for i in d.blocks.indices { d.blocks[i].id = UUID() }
                    d.id = UUID(); d.title = d.displayTitle + " (conflicting copy)"; d.daily = nil; d.parentID = nil
                    for i in (d.collection?.items ?? []).indices { d.collection?.items[i].docID = nil }
                }
                try s.save(d); list.append(d)
                do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) } catch { try? FileManager.default.removeItem(at: file) } // no Trash on this drive
            }
            // A vault gets the templates, which stay outside of it, but no welcome page.
            if isNew { for d in Starter.documents() where v == nil || d.isTemplate { try s.save(d); list.append(d) } }
            loading = true
            store = s; meta = m; baseMeta = m; metaDate = s.metaDate()
            docs = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            loading = false
            vaultLink = VaultLink(); links = LinkCache()
            saved = v != nil ? [:] : s.modificationDates().filter { docs[$0.key] != nil }; dirty = []; back = []; forward = []; route = .home; openError = nil
            UserDefaults.standard.set(url.path, forKey: Pref.path)
            if v == nil { Self.forgetVault(url) }
            recent = [url.path] + recent.filter { $0 != url.path && $0 != moved }.prefix(9)
            UserDefaults.standard.set(recent, forKey: Pref.recent)
            s.pruneHistory(days: UserDefaults.standard.integer(forKey: Pref.historyDays))
            if !keepChat { ai.clearChat() }
            ai.loadIndex()
            Reminders.sync(tasks)
            if let v { follow(v) }
            if !bad.isEmpty { say("\(bad.count) document file\(bad.count == 1 ? "" : "s") couldn't be read and \(bad.count == 1 ? "was" : "were") left untouched: \(bad.joined(separator: ", "))", error: true) }
            return true
        } catch {
            if store == nil { openError = error.localizedDescription } else { say(error.localizedDescription, error: true) }
            return false
        }
    }

    func moveWorkspace(to picked: URL) {
        guard let s = store else { return }
        if isVault { return say(WorkspaceError.vaultStays.localizedDescription, error: true) }
        flush()
        guard !hasUnsaved else { return say("Some changes couldn't be saved, so the workspace was not moved.", error: true) }
        let target = WorkspaceStore.resolve(picked)
        do {
            try s.copy(to: target)
            guard open(target, keepChat: true) else { return }
            recent.removeAll { $0 == s.root.path }
            UserDefaults.standard.set(recent, forKey: Pref.recent)
            do { try s.trashFiles(); say("Workspace moved to \(target.path). The old copy is in the Trash.") }
            catch { say("Workspace moved to \(target.path). The old copy is still at \(s.root.path).") }
        } catch { say(error.localizedDescription, error: true) }
    }

    static func pickFolder(_ prompt: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = prompt
        return p.runModal() == .OK ? p.url : nil
    }

    var metaDirty: Bool { store != nil && meta != baseMeta }
    var hasUnsaved: Bool { !dirty.isEmpty || metaDirty || !vaultLink.renames.isEmpty }

    /// Asks before unsaved pages are given up, for example when their drive is gone.
    func confirmLoss(_ action: String) -> Bool {
        let a = NSAlert(), names = dirty.union(vaultLink.renames).compactMap { docs[$0]?.displayTitle }.sorted() + (metaDirty ? ["workspace settings"] : [])
        a.messageText = "Some changes couldn't be saved"
        a.informativeText = "Not saved: \(names.prefix(6).joined(separator: ", "))\(names.count > 6 ? " and \(names.count - 6) more" : ""). Check that the workspace folder is available."
        a.addButton(withTitle: "Cancel"); a.addButton(withTitle: action)
        return a.runModal() == .alertSecondButtonReturn
    }

    private func adopt(_ m: WorkspaceMeta, from s: WorkspaceStore) {
        baseMeta = m; metaDate = s.metaDate()
        if m != meta { loading = true; meta = m; loading = false }
    }

    private func saveMeta() {
        guard let store else { return }
        if let vault { return saveVaultMeta(vault) }
        do {
            let m = store.metaDate() == metaDate ? meta : WorkspaceMeta.merge(base: baseMeta, local: meta, disk: try store.loadMeta())
            try store.save(m)
            adopt(m, from: store)
        } catch { say("Couldn't save workspace settings: \(error.localizedDescription)", error: true) }
    }

    // MARK: Documents

    var live: [Doc] { docs.values.filter { $0.trashedAt == nil && !$0.isTemplate } }
    /// Pages outside any other page, plus subpages that nothing in their parent points to any more.
    var topLevel: [Doc] {
        var linked: [UUID: Set<UUID>] = [:]
        if isVault { return live } // every note stands in its folder, daily ones too
        let live = live, days = live.dailies
        return live.filter { d in
            if let k = d.daily { return days[k]?.id != d.id } // a second note for a day is only found here
            guard let p = d.parentID else { return true }
            if linked[p] == nil { linked[p] = docs[p].flatMap { $0.trashedAt == nil ? $0.references : nil } ?? [] }
            return !linked[p]!.contains(d.id)
        }
    }
    var trashed: [Doc] { docs.values.filter { $0.trashedAt != nil }.sorted { $0.trashedAt! > $1.trashedAt! } }
    var templates: [Doc] { docs.values.filter { $0.isTemplate && $0.trashedAt == nil }.sorted { $0.title < $1.title } }
    var tags: [String] {
        var all = Set<String>()
        for d in live { for t in d.tags { let p = t.split(separator: "/"); for i in p.indices { all.insert(p[...i].joined(separator: "/")) } } }
        return all.sorted()
    }

    func documents(_ r: Route) -> [Doc] {
        let list: [Doc]
        switch r {
        case .starred: list = live.filter(\.starred)
        case .folder(let f): list = topLevel.filter { $0.folderID == f }
        case .tag(let t): list = live.filter { $0.tags.contains { $0 == t || $0.hasPrefix(t + "/") } }
        case .trash: return trashed
        case .templates: return templates
        default: list = topLevel
        }
        return list.sorted { $0.modified > $1.modified }
    }

    func put(_ doc: Doc, touch: Bool = true) {
        var d = doc
        if touch { d.modified = Date() }
        if isVault, let old = docs[d.id], old.title != d.title, !d.isTemplate { renameLater(d.id) }
        docs[d.id] = d
        dirty.insert(d.id)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { self?.saveDirty() }
        }
    }

    func saveDirty() {
        guard let store, !dirty.isEmpty else { return }
        if let vault { return saveVault(vault) }
        let disk = store.modificationDates()
        var written: [UUID] = []
        for id in dirty {
            guard let d = docs[id] else { dirty.remove(id); continue }
            do {
                // Keeps the version from before this editing session, including one written by a sync service.
                // A file changed elsewhere since it was read always gets its own version.
                if let old = store.load(id) { try store.snapshot(old, minInterval: disk[id] == saved[id] ? 600 : 0) }
                try store.save(d)
                dirty.remove(id); written.append(id)
            } catch { say("Couldn't save “\(d.displayTitle)”: \(error.localizedDescription)", error: true) }
        }
        // Only these: a newer date on another file means it changed elsewhere and still has to be read.
        let now = store.modificationDates()
        for id in written { saved[id] = now[id] }
        Reminders.sync(tasks)
        ai.scheduleIndexing()
    }

    func flush() {
        for e in editors.values { e()?.commit() }
        saveTask?.cancel()
        saveDirty()
        if let vault { renameNow(vault) }
        if metaDirty { saveMeta() }
        if let vault { do { try vault.saveState() } catch { say("Couldn't save what Kami keeps about this vault: \(error.localizedDescription)", error: true) } }
    }

    /// Picks up files changed outside the app, for example by iCloud Drive.
    func reloadChanged() {
        guard let store else { return }
        if isVault { return refreshVault() }
        flush()
        if !metaDirty, let d = store.metaDate(), d != metaDate, let m = try? store.loadMeta() { adopt(m, from: store) }
        let now = store.modificationDates()
        guard now != saved else { return }
        for (id, date) in now where saved[id] != date && !dirty.contains(id) {
            guard let d = store.load(id) else { continue } // still being synced; tried again next time
            saved[id] = date
            if d != docs[id] { docs[id] = d; editors[id]?()?.reload(d) }
        }
        // Only an existing Documents folder counts, so an unmounted drive never looks like deletions.
        if WorkspaceStore.isWorkspace(store.root) { for id in Array(saved.keys) where now[id] == nil && !dirty.contains(id) { docs[id] = nil; saved[id] = nil } }
        ai.scheduleIndexing()
    }

    func register(_ e: EditorModel) { editors[e.doc.id] = { [weak e] in e }; activeEditor = e }

    /// Changes a document from outside its editor. `keepVersion` stores the current state first.
    func mutate(_ id: UUID, keepVersion: Bool = false, _ change: (inout Doc) -> Void) {
        let editor = editors[id]?()
        editor?.commit()
        guard var d = docs[id] else { return }
        if keepVersion { _ = try? store?.snapshot(d, minInterval: 0) }
        change(&d)
        put(d)
        editor?.reload(d)
    }

    @discardableResult
    func create(_ kind: DocKind = .note, title: String = "", blocks: [Block] = [Block()], folder: UUID? = nil, parent: UUID? = nil, open: Bool = true) -> Doc {
        var d = Doc(title: title, kind: kind, blocks: blocks.isEmpty ? [Block()] : blocks)
        d.style = meta.defaultStyle
        d.parentID = isVault ? nil : parent
        guard store != nil else { return d } // nothing could save it
        if isVault, VaultStore.isBoard(d), title.isEmpty { d.title = freeTitle(kind == .whiteboard ? "Whiteboard" : "Collection") }
        if let folder { d.folderID = folder } else if isVault, let p = parent.flatMap({ docs[$0] }) { d.folderID = p.folderID } else if parent == nil, case .folder(let f) = route { d.folderID = f }
        if parent == nil, case .tag(let t) = route { d.tags = [t] }
        put(d)
        if open { go(.doc(d.id)) }
        return d
    }

    /// Copies a document and its subpages.
    @discardableResult
    func duplicate(_ doc: Doc, asTemplate: Bool = false, fromTemplate: Bool = false, parent: UUID? = nil, depth: Int = 0) -> Doc {
        if depth == 0 { editors[doc.id]?()?.commit() }
        if !asTemplate, !fromTemplate, let vault, !VaultStore.isBoard(doc) { return duplicateNote(doc, vault) }
        var d = docs[doc.id] ?? doc
        d.id = UUID(); d.created = Date(); d.isTemplate = asTemplate; d.starred = false; d.daily = nil; d.trashedAt = nil
        d.parentID = depth > 0 ? parent : nil
        if depth == 0, !asTemplate, !fromTemplate { d.title = doc.displayTitle + " copy" }
        for i in d.blocks.indices {
            d.blocks[i].id = UUID()
            if d.blocks[i].kind == .page, depth < 8, let r = d.blocks[i].ref, let sub = docs[r], sub.parentID == doc.id, sub.trashedAt == nil {
                d.blocks[i].ref = duplicate(sub, asTemplate: asTemplate, parent: d.id, depth: depth + 1).id
            }
        }
        for i in (d.collection?.items ?? []).indices {
            guard let r = d.collection?.items[i].docID else { continue }
            // Notes in a vault know no parent, but a page that an item opens belongs to that item.
            if depth < 8, let sub = docs[r], isVault || sub.parentID == doc.id, sub.trashedAt == nil {
                let copy = duplicate(sub, asTemplate: asTemplate, parent: d.id, depth: depth + 1).id
                d.collection?.items[i].docID = copy == r ? nil : copy
            } else { d.collection?.items[i].docID = nil }
        }
        put(d)
        return d
    }

    func trash(_ id: UUID) {
        editors[id]?()?.commit()
        if let vault, vault.contains(id) || dirty.contains(id), docs[id].map(VaultStore.isBoard) == false {
            guard trashNote(id, vault) else { return }
        } else {
        if let vault, vaultLink.renames.contains(id) { saveDirty(); renameNow(vault) } // a board in the Trash can't be renamed
        let linked = docs[id]?.references ?? []
        for c in docs.values where c.parentID == id && c.trashedAt == nil && linked.contains(c.id) { trash(c.id) }
        mutate(id) { $0.trashedAt = Date() }
        }
        if route == .doc(id) { goBack() }
        back.removeAll { $0 == .doc(id) }; forward.removeAll { $0 == .doc(id) }
    }

    func restore(_ id: UUID) {
        if let vault, vault.contains(id) {
            editors[id]?()?.commit(); saveDirty()
            do { try vault.restore(id) } catch { say("Couldn't restore “\(docs[id]?.displayTitle ?? "")”: \(error.localizedDescription)", error: true) }
            return adopt(vault)
        }
        mutate(id) { $0.trashedAt = nil }
        if let p = docs[id]?.parentID, docs[p]?.trashedAt != nil || docs[p] == nil { mutate(id) { $0.parentID = nil } }
        let linked = docs[id]?.references ?? []
        for c in docs.values where c.parentID == id && c.trashedAt != nil && linked.contains(c.id) { restore(c.id) }
    }

    func deleteForever(_ ids: [UUID]) {
        for id in ids {
            do { try store?.deletePermanently(id); docs[id] = nil; dirty.remove(id); saved[id] = nil; vaultLink.drop(id); ai.forget(id) }
            catch { say(error.localizedDescription, error: true) }
        }
    }

    func dailyNote(_ date: Date) -> Doc? { let k = Day.key(date); return live.filter { $0.daily == k }.dailies[k] }
    func openDaily(_ date: Date) -> Doc {
        if let d = dailyNote(date) { return d }
        if let vault { return openVaultDaily(date, vault) }
        let d = create(title: date.formatted(date: .complete, time: .omitted), parent: nil, open: false)
        mutate(d.id) { $0.daily = Day.key(date); $0.folderID = nil; $0.tags = [] }
        return docs[d.id] ?? d
    }

    func backlinks(_ id: UUID) -> [Doc] { docs.values.filter { $0.trashedAt == nil && !$0.isTemplate && $0.id != id && links.references($0).contains(id) } }

    func trail(_ doc: Doc) -> [Doc] {
        var out: [Doc] = [], cur = doc.parentID
        while let id = cur, let d = docs[id], !out.contains(where: { $0.id == id }) { out.insert(d, at: 0); cur = d.parentID }
        return out
    }

    // MARK: Tasks

    var tasks: [TaskRef] { live.flatMap { d in d.blocks.filter { $0.kind == .task && !$0.text.isEmpty }.map { TaskRef(doc: d, block: $0) } } }

    func updateTask(_ t: TaskRef, _ change: (inout TaskInfo) -> Void) {
        mutate(t.doc.id) { d in
            guard let i = d.blocks.firstIndex(where: { $0.id == t.block.id }) else { return }
            var info = d.blocks[i].task ?? TaskInfo(); change(&info); d.blocks[i].task = info
        }
    }

    /// The note for new tasks: "Inbox" in any spelling, first the one outside of folders. In a vault its name can have
    /// a number, if something else is called "Inbox".
    private var inbox: Doc? {
        func rank(_ d: Doc) -> Int? {
            guard d.kind == .note else { return nil }
            let exact = d.title.caseInsensitiveCompare("Inbox") == .orderedSame
            guard exact || isVault && d.title.range(of: #"^inbox \d{1,2}$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            return (exact ? 0 : 2) + (d.folderID == nil ? 0 : 1)
        }
        return topLevel.compactMap { d in rank(d).map { ($0, d) } }.min { ($0.0, $0.1.created, $0.1.id.uuidString) < ($1.0, $1.1.created, $1.1.id.uuidString) }?.1
    }

    /// Adds a task to the inbox. False if that is still in iCloud.
    @discardableResult
    func addTask(_ text: String, schedule: Date? = nil, deadline: Date? = nil) -> Bool {
        var b = Block(.task, text); b.task?.schedule = schedule; b.task?.deadline = deadline
        let found = inbox
        if vault?.isWaiting(title: "Inbox") == true, found.map({ $0.folderID != nil || $0.title.count > 5 }) ?? true {
            say("Your inbox is still in iCloud, so the task was not added. Try again in a moment.", error: true)
            return false
        }
        let inbox = found ?? create(title: "Inbox", open: false)
        mutate(inbox.id) { d in
            if d.blocks.count == 1, d.blocks[0].kind == .text, d.blocks[0].text.isEmpty { d.blocks = [b] } else { d.blocks.append(b) }
        }
        return true
    }

    // MARK: Folders

    func addFolder(parent: UUID? = nil) { meta.folders.append(Folder(name: "New folder", parentID: parent)) }

    /// Removes a folder; its documents and subfolders move up one level.
    func deleteFolder(_ f: Folder) {
        if let vault, !canDelete(f, vault) { return }
        for d in docs.values where d.folderID == f.id && !(isVault && d.trashedAt != nil) { mutate(d.id) { $0.folderID = f.parentID } }
        if isVault { saveDirty(); if docs.values.contains(where: { $0.folderID == f.id && $0.trashedAt == nil }) { return } } // a page that couldn't move keeps its folder
        var m = meta
        for i in m.folders.indices where m.folders[i].parentID == f.id { m.folders[i].parentID = f.parentID }
        m.folders.removeAll { $0.id == f.id }
        meta = m
        if route == .folder(f.id) { go(.home) }
    }

    // MARK: Navigation

    func go(_ r: Route) {
        guard r != route else { return }
        activeEditor?.commit()
        if case .doc(let id) = r, docs[id] == nil {
            if id == vaultLink.failed { return } // the reason has just been shown
            return say(vault?.isWaiting(id) == true ? "That note is still in iCloud. Try again in a moment." : "That page no longer exists.", error: true)
        }
        back.append(route); forward = []; route = r
    }
    func goBack() { guard let r = back.popLast() else { return go(.home) }; activeEditor?.commit(); forward.append(route); route = r }
    func goForward() { guard let r = forward.popLast() else { return }; activeEditor?.commit(); back.append(route); route = r }

    /// Follows a link. `from` is the page it stands on, for links relative to its file.
    func openLink(_ s: String, from: UUID? = nil) {
        if s.hasPrefix("kami://doc/"), let id = UUID(uuidString: String(s.dropFirst(11).prefix(36))) { return open(id, heading: String(s.dropFirst(47).drop { $0 == "#" })) }
        if let u = URL(string: s), ["http", "https", "mailto", "tel"].contains(u.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(u); return }
        if let vault {
            let hit = vault.resolve(s, from: from)
            if let id = hit.page { return open(id, heading: s.range(of: "#").map { String(s[$0.upperBound...]) } ?? "") }
            if let f = hit.file { return Self.openFile(f) }
        }
        if URL(string: s)?.scheme == nil { say("Nothing was found for the link “\(s.removingPercentEncoding ?? s)”.", error: true) }
    }

    private func open(_ id: UUID, heading: String) {
        let h = heading.removingPercentEncoding ?? heading
        vaultLink.heading = h.isEmpty ? nil : h
        if route == .doc(id) { editors[id]?()?.showHeading() } else { go(.doc(id)) }
        if route != .doc(id) { vaultLink.heading = nil }
    }

    func importMarkdown() {
        guard store != nil else { return }
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.allowedContentTypes = [.init(filenameExtension: "md")!, .plainText]
        guard p.runModal() == .OK else { return }
        importMarkdown(p.urls)
    }
    func importMarkdown(_ urls: [URL]) {
        guard store != nil else { return }
        for u in urls {
            if let vault { if let d = importNote(u, vault), urls.count == 1 { go(.doc(d.id)) }; continue }
            guard let t = try? String(contentsOf: u, encoding: .utf8) else { say("\(u.lastPathComponent) isn't readable text.", error: true); continue }
            var b = MarkdownCodec.blocks(from: t)
            var title = u.deletingPathExtension().lastPathComponent
            if let f = b.first, f.kind == .h1 { title = InlineMarkdown.plain(f.text); b.removeFirst() }
            create(title: title, blocks: b, open: urls.count == 1)
        }
    }
}

enum Starter {
    static func documents() -> [Doc] {
        var welcome = Doc(title: "Welcome to Kami", blocks: MarkdownCodec.blocks(from: """
        Everything on a page is a **block**. Press Return for a new one, or type `/` to choose what it becomes.

        ## Try it here
        - [ ] Tick this task
        - [ ] Hover a block and drag its handle to move it
        - [ ] Select some words and press ⌘J to ask the local AI
        - [ ] Type `[[` to link another page

        ## Good to know
        > Your pages are plain files in a folder you chose. You can move that folder in Settings.

        - ==Highlight==, **bold**, *italic* and `code` use ordinary Markdown marks
        - Tab and Shift-Tab nest blocks
        - ⌘K searches everything, ⌘⇧A opens the assistant
        """))
        welcome.icon = "👋"; welcome.style = PageStyle.presets[1].style; welcome.starred = true
        func template(_ title: String, _ icon: String, _ style: Int, _ md: String) -> Doc {
            var d = Doc(title: title, blocks: MarkdownCodec.blocks(from: md)); d.isTemplate = true; d.icon = icon; d.style = PageStyle.presets[style].style; return d
        }
        return [
            welcome,
            template("Meeting notes", "🗣️", 2, "**Date:**\n\n**People:**\n\n## Agenda\n- \n\n## Notes\n- \n\n## Decisions\n- \n\n## Next steps\n- [ ] First action"),
            template("Project plan", "🧭", 3, "## Goal\nWhat will be true when this is finished?\n\n## Milestones\n\n| Milestone | Owner | Date |\n| --- | --- | --- |\n|  |  |  |\n\n## Tasks\n- [ ] First step\n\n## Risks\n- "),
            template("Weekly review", "🔁", 4, "## What went well\n- \n\n## What got stuck\n- \n\n## Next week\n- [ ] Most important thing")
        ]
    }
}
