import AppKit
import KamiCore
import UniformTypeIdentifiers

/// What the app keeps for an open vault, next to its store.
struct VaultLink {
    /// Pages as the store last gave them, for telling edits made here from changes made elsewhere.
    var base: [UUID: Doc] = [:]
    /// Pages whose file still has the old name.
    var renames: Set<UUID> = []
    var renameTask: Task<Void, Never>?
    /// The page whose title has the caret. What was typed there stays, even if the file had to get another name.
    var titling: UUID?
    var watcher: VaultWatcher?
    var poll: Task<Void, Never>?
    var scanning = false, again = false
    /// A daily note that couldn't be opened.
    var failed: UUID?
    /// Heading to show when the next page opens.
    var heading: String?
    mutating func drop(_ id: UUID) { base[id] = nil; renames.remove(id) }
}

/// Opening Obsidian vaults. The views only use what is declared here.
extension AppState {
    /// The open workspace, if it is an Obsidian vault.
    var vault: VaultStore? { store as? VaultStore }
    /// True while the open workspace is an Obsidian vault, edited in place.
    var isVault: Bool { store is VaultStore }

    /// Vaults Obsidian knows on this Mac, the last used first.
    static var knownVaults: [URL] {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("obsidian/obsidian.json")
        return vaults(in: f)
    }
    static func vaults(in file: URL) -> [URL] {
        guard let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let v = j["vaults"] as? [String: [String: Any]] else { return [] }
        return v.values.compactMap { x in (x["path"] as? String).map { ($0, x["ts"] as? Double ?? 0) } }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
            .map { URL(fileURLWithPath: $0.0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    @discardableResult func openVault(_ url: URL) -> Bool {
        if WorkspaceStore.isWorkspace(url) { return open(url) }
        let d = UserDefaults.standard, path = url.standardizedFileURL.path, old = d.stringArray(forKey: VaultStore.pathsKey) ?? []
        d.set([path] + old.filter { $0 != path }, forKey: VaultStore.pathsKey)
        let ok = open(url)
        if !ok { d.set(old, forKey: VaultStore.pathsKey) }
        return ok
    }

    /// A folder that holds a workspace is not a vault, even if it was opened as one while its workspace.json was missing.
    static func forgetVault(_ url: URL) {
        let d = UserDefaults.standard, old = d.stringArray(forKey: VaultStore.pathsKey) ?? [], path = url.standardizedFileURL.path
        if old.contains(path) { d.set(old.filter { $0 != path }, forKey: VaultStore.pathsKey) }
    }

    /// Lets the user pick a vault folder and opens it.
    @discardableResult func pickVault() -> Bool {
        guard let u = Self.pickFolder("Open vault") else { return false }
        if WorkspaceStore.isWorkspace(u) { return open(u) }
        if !FileManager.default.fileExists(atPath: u.appendingPathComponent(".obsidian").path) {
            let a = NSAlert()
            a.messageText = "Open “\(u.lastPathComponent)” as a vault?"
            a.informativeText = "Obsidian hasn't used this folder yet. Kami will show every Markdown file in it and its subfolders, and edit those files in place."
            a.addButton(withTitle: "Open"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return false }
        }
        return openVault(u)
    }

    /// Lets the user pick a folder: opens a vault or workspace found there, or creates a workspace.
    func pickWorkspace() {
        guard let u = Self.pickFolder("Open") else { return }
        if VaultStore.isVault(u) { openVault(u) } else { let t = WorkspaceStore.resolve(u); open(t, create: true, name: t.lastPathComponent) }
    }

    /// Opens a file with its app. Programs and scripts are only shown in Finder.
    static func openFile(_ u: URL) {
        let v = try? u.resourceValues(forKeys: [.contentTypeKey, .isExecutableKey, .isDirectoryKey]), t = v?.contentType
        let runs = t.map { $0.conforms(to: .executable) || $0.conforms(to: .application) || $0.conforms(to: .script) || $0.conforms(to: .shellScript) } == true || v?.isDirectory != true && v?.isExecutable == true
        if runs || ["command", "tool", "workflow", "terminal", "scpt", "applescript", "pkg", "webloc", "inetloc", "fileloc"].contains(u.pathExtension.lowercased()) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        else { NSWorkspace.shared.open(u) }
    }

    func freeTitle(_ name: String) -> String {
        var t = name, n = 0
        while live.contains(where: { $0.title.caseInsensitiveCompare(t) == .orderedSame }) { n += 1; t = "\(name) \(n)" }
        return t
    }

    // MARK: Following the vault

    /// Called once a vault is open: watches it for changes by other programs.
    func follow(_ v: VaultStore) {
        vaultLink.base = docs
        v.busy = { [weak self] in self?.busyPages ?? [] }
        vaultLink.watcher = VaultWatcher(v.root) { [weak self] in MainActor.assumeIsolated { self?.refreshVault() } }
        if v.waiting > 0 {
            say("\(v.waiting) note\(v.waiting == 1 ? " is" : "s are") still in iCloud. Kami shows \(v.waiting == 1 ? "it" : "them") as soon as \(v.waiting == 1 ? "it arrives" : "they arrive").")
            // Not every cloud drive reports a finished download as a change.
            vaultLink.poll = Task { [weak self, weak v] in
                while !Task.isCancelled, let v, v.waiting > 0, self?.store === v { try? await Task.sleep(for: .seconds(5)); self?.refreshVault() }
            }
        }
    }

    /// Pages with edits that aren't in their file yet.
    private var busyPages: Set<UUID> { dirty.union(editors.compactMap { $0.value()?.hasEdits == true ? $0.key : nil }) }

    /// Looks for changes made by other programs. Listing the files happens on another thread.
    func refreshVault() {
        guard let v = vault else { return }
        if vaultLink.scanning { vaultLink.again = true; return }
        vaultLink.scanning = true
        let scan = v.scanner, generation = v.generation
        Task.detached(priority: .userInitiated) {
            let s = scan()
            await MainActor.run { [weak self] in
                guard let self, self.store === v else { return }
                self.vaultLink.scanning = false
                // Kami changed something itself in the meantime, so this list is out of date.
                if v.generation != generation { self.vaultLink.again = true } else if let s { v.update(s, busy: self.busyPages); self.adopt(v); try? v.saveState() }
                if self.vaultLink.again { self.vaultLink.again = false; self.refreshVault() }
            }
        }
    }

    /// Copies what changed in the store into the app. Edits that aren't saved yet stay. `undoable` is a page the user changed.
    func adopt(_ v: VaultStore, undoable: UUID? = nil) {
        let c = v.takeChanges(), news = Dictionary(c.docs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if !c.relinks.isEmpty || !c.relinked.isEmpty {
            // Edits and undo steps still hold links with the old names.
            for (id, e) in editors where v.contains(id) { e()?.relink(vaultLink.base[id], news[id]) { b in c.relinks.reduce(b) { $1(id, $0) } } }
            for id in dirty {
                guard var d = docs[id], v.contains(id) else { continue }
                let was = Dictionary((vaultLink.base[id]?.blocks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                d.blocks = d.blocks.map { b in was[b.id] == b ? b : c.relinks.reduce(b) { $1(id, $0) } }
                if d != docs[id] { docs[id] = d }
            }
        }
        for n in c.docs {
            let old = docs[n.id], d = old.flatMap { l in vaultLink.base[n.id].map { Doc.merge(base: $0, local: l, new: n) } } ?? n
            vaultLink.base[n.id] = n
            if d != old { docs[n.id] = d; if let old { editors[n.id]?()?.absorb(old, d, quiet: c.relinked.contains(n.id), undoable: n.id == undoable) } }
        }
        for id in c.removed where !dirty.contains(id) { docs[id] = nil; vaultLink.drop(id); ai.forget(id) }
        if let f = c.folders, f != meta.folders || f != baseMeta.folders { loading = true; meta.folders = f; baseMeta.folders = f; loading = false }
        if !c.messages.isEmpty { say(c.messages.map(\.text).joined(separator: " "), error: c.messages.contains { $0.isError }) }
        if !c.docs.isEmpty || !c.removed.isEmpty { Reminders.sync(tasks); ai.scheduleIndexing() }
    }

    func saveVault(_ v: VaultStore) {
        // New pages get their names first, so that pages saved before them can link to them.
        for id in dirty { if let d = docs[id], d.trashedAt == nil { v.reserve(d) } }
        var moves: [Doc] = []
        // Boards too: a note can only link to one that has its title.
        for id in dirty.sorted(by: { a, b in docs[a].map(VaultStore.isBoard) == true && docs[b].map(VaultStore.isBoard) != true }) {
            guard let d = docs[id] else { dirty.remove(id); continue }
            do {
                var r = try v.store(d)
                dirty.remove(id)
                vaultLink.base[id] = v.load(id) ?? r
                if id == vaultLink.titling { r.title = d.title }
                if r != d { docs[id] = r; editors[id]?()?.absorb(d, r, quiet: true) }
                if v.needsMove(d) { moves.append(d) }
            } catch { say("Couldn't save “\(d.displayTitle)”: \(error.localizedDescription)", error: true) }
        }
        // A move changes links in other notes, so all of them are stored first.
        for d in moves {
            do { try v.move(d.id, to: d.folderID) } catch { say("Couldn't move “\(d.displayTitle)”: \(error.localizedDescription)", error: true) }
        }
        adopt(v)
        do { try v.saveState() } catch { say("Couldn't save what Kami keeps about this vault: \(error.localizedDescription)", error: true) }
        Reminders.sync(tasks); ai.scheduleIndexing()
    }

    func saveVaultMeta(_ v: VaultStore) {
        if meta.folders != baseMeta.folders { for e in editors.values { e()?.commit() }; saveDirty() }
        do {
            let m = try v.apply(meta)
            loading = true; meta = m; baseMeta = m; loading = false
        } catch { say("Couldn't save workspace settings: \(error.localizedDescription)", error: true) }
        adopt(v)
    }

    // MARK: Names

    /// Renames the file or board once the title has been left alone for a while: a rename can touch many other notes.
    func renameLater(_ id: UUID) {
        vaultLink.renames.insert(id)
        vaultLink.renameTask?.cancel()
        vaultLink.renameTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, let self, let v = self.vault else { return }
            for e in self.editors.values { e()?.commit() }
            self.saveDirty(); self.renameNow(v)
        }
    }
    func renameNow(_ v: VaultStore) {
        vaultLink.renameTask?.cancel()
        for id in vaultLink.renames where !dirty.contains(id) {
            guard let d = docs[id] else { vaultLink.renames.remove(id); continue }
            do {
                if v.needsRename(d) { try v.rename(id, to: d.title) }
                vaultLink.renames.remove(id)
                // The file's name can differ from what was typed: some characters aren't allowed, or the name was taken.
                guard let n = v.load(id) else { continue }
                vaultLink.base[id]?.title = n.title
                if id != vaultLink.titling, !d.title.isEmpty || VaultStore.isBoard(d) { var x = d; x.title = n.title; if x != d { docs[id] = x; editors[id]?()?.absorb(d, x) } }
            } catch { say("Couldn't rename “\(d.displayTitle)”: \(error.localizedDescription)", error: true) }
        }
        adopt(v)
    }

    /// Called when the caret enters or leaves a page's title. The name the file really has is shown afterwards.
    func editsTitle(_ id: UUID, _ on: Bool) {
        guard let v = vault else { return }
        if on { vaultLink.titling = id; return }
        if vaultLink.titling == id { vaultLink.titling = nil }
        editors[id]?()?.commit()
        guard let d = docs[id], !d.isTemplate, d.trashedAt == nil, !d.title.isEmpty || VaultStore.isBoard(d), d.title != v.load(id)?.title else { return }
        vaultLink.renames.insert(id)
        saveDirty(); renameNow(v)
    }

    // MARK: Versions

    /// Whether this is the vault that was open at another place before.
    static func sameVault(_ old: String, _ url: URL) -> Bool {
        let a = NSAlert()
        a.messageText = "Is “\(url.lastPathComponent)” the vault that was at “\(old)”?"
        a.informativeText = "Kami keeps whiteboards, collections, page styles and earlier versions outside the vault. If it is the same vault, they come along."
        a.addButton(withTitle: "Same vault"); a.addButton(withTitle: "Different vault")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Brings back an earlier version of a page. A note of a vault gets back its exact file.
    func restoreVersion(_ id: UUID, _ s: Snapshot) {
        do {
            guard let p = try store?.read(s) else { return }
            guard let v = vault, v.contains(id) else {
                return mutate(id, keepVersion: true) { $0.title = p.title; $0.blocks = p.blocks; $0.board = p.board; $0.collection = p.collection; $0.style = p.style; $0.icon = p.icon; $0.tags = p.tags }
            }
            editors[id]?()?.commit(); saveDirty()
            guard !dirty.contains(id) else { return } // the reason has just been shown
            try v.restoreVersion(id, s)
            adopt(v, undoable: id)
            if !p.title.isEmpty, p.title != docs[id]?.title { mutate(id) { $0.title = p.title } }
        } catch { say("Couldn't restore this version: \(error.localizedDescription)", error: true) }
    }
    /// Makes a new page of an earlier version and opens it.
    func copyVersion(_ id: UUID, _ s: Snapshot) {
        do {
            if let v = vault, v.contains(id) {
                saveDirty()
                if let d = try v.copyVersion(id, s) { adopt(v); go(.doc(d.id)) }
                return
            }
            guard var p = try store?.read(s) else { return }
            p.id = UUID(); p.title = p.displayTitle + " (earlier version)"; p.daily = nil; p.trashedAt = nil; p.parentID = nil
            for i in p.blocks.indices { p.blocks[i].id = UUID() }
            for i in (p.collection?.items ?? []).indices { p.collection?.items[i].docID = nil }
            put(p); go(.doc(p.id))
        } catch { say("Couldn't restore this version: \(error.localizedDescription)", error: true) }
    }

    /// Lets blocks that were copied within the vault keep how they are written in the file.
    func carry(_ pairs: [(from: UUID, to: UUID)], into id: UUID, now: [Block]) {
        guard let v = vault, let d = docs[id] else { return }
        v.reserve(d)
        v.carry(pairs, into: id) { b in now.contains { $0.id == b } || docs.values.contains { $0.id != id && $0.trashedAt == nil && $0.blocks.contains { $0.id == b } } }
    }

    // MARK: Pages

    func duplicateNote(_ doc: Doc, _ v: VaultStore) -> Doc {
        saveDirty()
        do { if let d = try v.duplicate(doc.id) { adopt(v); return docs[d.id] ?? d } } catch { say("Couldn't duplicate “\(doc.displayTitle)”: \(error.localizedDescription)", error: true) }
        return doc
    }

    /// Copies a text file into the vault as it is.
    func importNote(_ u: URL, _ v: VaultStore) -> Doc? {
        saveDirty()
        var folder: UUID?
        if case .folder(let f) = route { folder = f }
        do { if let d = try v.importNote(u, to: folder, style: meta.defaultStyle) { adopt(v); return docs[d.id] ?? d } } catch { say("Couldn't import \(u.lastPathComponent): \(error.localizedDescription)", error: true) }
        return nil
    }

    func trashNote(_ id: UUID, _ v: VaultStore) -> Bool {
        saveDirty()
        guard !dirty.contains(id) else { return false } // the reason has just been shown
        do { try v.trash(id) } catch { say("Couldn't delete “\(docs[id]?.displayTitle ?? "")”: \(error.localizedDescription)", error: true); return false }
        vaultLink.renames.remove(id)
        adopt(v)
        return true
    }

    func openVaultDaily(_ date: Date, _ v: VaultStore) -> Doc {
        saveDirty()
        do { if let d = try v.dailyNote(date) { adopt(v); return docs[d.id] ?? d } } catch { say("Couldn't open the daily note: \(error.localizedDescription)", error: true) }
        let d = Doc(title: Day.key(date))
        vaultLink.failed = d.id
        return d
    }

    func canDelete(_ f: Folder, _ v: VaultStore) -> Bool {
        guard v.holdsOtherFiles(f.id) else { return true }
        say("“\(f.name)” also holds files that Kami doesn't show as pages, so the folder was not deleted. Move them in Finder first.", error: true)
        return false
    }

    /// Adds a file for a page. In a vault its place can depend on the page's folder.
    func importAsset(_ u: URL, for id: UUID) throws -> String {
        if let v = vault, let d = docs[id] { v.reserve(d) }
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        return try store.importAsset(u, for: id)
    }
    func importAsset(_ data: Data, ext: String, for id: UUID) throws -> String {
        if let v = vault, let d = docs[id] { v.reserve(d) }
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        return try store.importAsset(data, ext: ext, for: id)
    }
}
