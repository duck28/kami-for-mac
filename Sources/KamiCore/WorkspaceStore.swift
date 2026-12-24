import Foundation

public enum WorkspaceError: LocalizedError {
    case destinationHasWorkspace, destinationInsideSource, copyMismatch, newerFormat, folderMissing(String)
    case vaultStays, destinationIsVault, readOnly(String), notDownloaded(String), unreadable(String), folderInUse(String), io(String, Int32)
    public var errorDescription: String? {
        switch self {
        case .destinationHasWorkspace: return "That folder already holds a Kami workspace. Open it instead, or pick another folder."
        case .destinationInsideSource: return "The new location is inside the current workspace. Pick a folder outside it."
        case .copyMismatch: return "Some files did not copy correctly. The workspace stays where it was."
        case .newerFormat: return "This workspace was made by a newer version of Kami."
        case .vaultStays: return "A vault stays where Obsidian expects it. To move it, move the folder in Finder and open it again here."
        case .destinationIsVault: return "That folder is an Obsidian vault. Pick another folder, so that the workspace's files don't end up between your notes."
        case .readOnly(let n): return "“\(n)” is read-only. Kami keeps your changes until the file can be changed."
        case .notDownloaded(let n): return "“\(n)” is still in iCloud. Kami is downloading it and keeps your changes until then."
        case .unreadable(let n): return "“\(n)” isn't plain text that Kami can read, so it was left untouched."
        case .folderInUse(let n): return "The folder “\(n)” still holds other files, so it was not deleted."
        case .io(let n, let e): return "\(n): \(String(cString: strerror(e)))"
        case .folderMissing(let p): return "The workspace folder can't be found: \(p). If it is on an external drive, connect it and try again."
        }
    }
}

public struct Snapshot: Identifiable, Equatable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let date: Date
}

/// Reads and writes one workspace folder. Every document is its own JSON file.
open class WorkspaceStore {
    public let root: URL
    /// Holds everything that is Kami's own. The same folder, except for a vault.
    public let support: URL
    static let entries = ["workspace.json", "Documents", "Assets", "History", "Index"]
    let fm = FileManager.default

    public init(root: URL, support: URL? = nil) { self.root = root; self.support = support ?? root }

    var metaURL: URL { support.appendingPathComponent("workspace.json") }
    var docs: URL { support.appendingPathComponent("Documents") }
    public var assets: URL { support.appendingPathComponent("Assets") }
    var history: URL { support.appendingPathComponent("History") }
    var indexDir: URL { support.appendingPathComponent("Index") }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }
    static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    public static func isWorkspace(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("workspace.json").path)
    }

    /// Where a workspace goes when the user picks `folder`: the folder itself if it is empty or already a
    /// workspace, otherwise a "Kami" subfolder, so files are never mixed with the user's own. A vault is never used itself.
    public static func resolve(_ folder: URL) -> URL {
        if isWorkspace(folder) { return folder }
        let content = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
        return content.isEmpty && !VaultStore.isVault(folder) ? folder : resolve(folder.appendingPathComponent("Kami"))
    }

    @discardableResult
    open func createIfNeeded(name: String) throws -> WorkspaceMeta {
        for d in [docs, assets, history, indexDir] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        if fm.fileExists(atPath: metaURL.path) { return try loadMeta() }
        let meta = WorkspaceMeta(name: name)
        try save(meta)
        return meta
    }

    open func loadMeta() throws -> WorkspaceMeta {
        guard fm.fileExists(atPath: metaURL.path) else { throw WorkspaceError.folderMissing(root.path) }
        let meta = try Self.decoder().decode(WorkspaceMeta.self, from: Data(contentsOf: metaURL))
        if meta.format > 1 { throw WorkspaceError.newerFormat }
        return meta
    }

    open func save(_ meta: WorkspaceMeta) throws { try Self.encoder().encode(meta).write(to: metaURL, options: .atomic) }

    func url(_ id: UUID) -> URL { docs.appendingPathComponent(id.uuidString + ".json") }

    public func metaDate() -> Date? { (try? fm.attributesOfItem(atPath: metaURL.path))?[.modificationDate] as? Date }

    /// Loads every document. Unreadable files are reported and left untouched on disk. `stray` holds documents
    /// whose file name doesn't match their id, such as the conflict copies made by sync services.
    open func loadDocs() throws -> (docs: [Doc], unreadable: [String], stray: [(doc: Doc, file: URL)]) {
        var out: [Doc] = [], bad: [String] = [], stray: [(doc: Doc, file: URL)] = []
        for f in try fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) where f.pathExtension == "json" {
            guard let d = try? Self.decoder().decode(Doc.self, from: Data(contentsOf: f)) else { bad.append(f.lastPathComponent); continue }
            if UUID(uuidString: f.deletingPathExtension().lastPathComponent) == d.id { out.append(d) } else { stray.append((d, f)) }
        }
        return (out, bad, stray)
    }

    open func modificationDates() -> [UUID: Date] {
        var out: [UUID: Date] = [:]
        for f in (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent) {
                out[id] = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
        }
        return out
    }

    open func load(_ id: UUID) -> Doc? { (try? Data(contentsOf: url(id))).flatMap { try? Self.decoder().decode(Doc.self, from: $0) } }

    open func save(_ doc: Doc) throws { try Self.encoder().encode(doc).write(to: url(doc.id), options: .atomic) }

    open func deletePermanently(_ id: UUID) throws {
        try fm.removeItem(at: url(id))
        try? fm.removeItem(at: history.appendingPathComponent(id.uuidString))
        try? fm.removeItem(at: indexURL(id))
    }

    // MARK: Assets

    /// `note` is the page that gets the file; a vault can keep attachments next to it.
    open func importAsset(_ source: URL, for note: UUID? = nil) throws -> String { try importAsset(Data(contentsOf: source), ext: source.pathExtension) }

    open func importAsset(_ data: Data, ext: String, for note: UUID? = nil) throws -> String {
        let name = UUID().uuidString + (ext.isEmpty ? "" : "." + ext.lowercased())
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        try data.write(to: assets.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// Resolves an asset name, refusing anything that would leave the Assets folder.
    open func asset(_ name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        return assets.appendingPathComponent(name)
    }

    // MARK: Version history

    public func snapshots(_ id: UUID) -> [Snapshot] {
        let dir = history.appendingPathComponent(id.uuidString)
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.compactMap { u in Double(u.deletingPathExtension().lastPathComponent).map { Snapshot(url: u, date: Date(timeIntervalSince1970: $0 / 1000)) } }
            .sorted { $0.date > $1.date }
    }

    /// Stores a version unless one was stored less than `minInterval` seconds ago.
    @discardableResult
    open func snapshot(_ doc: Doc, minInterval: TimeInterval = 600, now: Date = Date()) throws -> Bool {
        if let last = snapshots(doc.id).first, now.timeIntervalSince(last.date) < minInterval { return false }
        let dir = history.appendingPathComponent(doc.id.uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.encoder().encode(doc).write(to: dir.appendingPathComponent("\(Int(now.timeIntervalSince1970 * 1000)).json"), options: .atomic)
        return true
    }

    open func read(_ s: Snapshot) throws -> Doc { try Self.decoder().decode(Doc.self, from: Data(contentsOf: s.url)) }

    /// Removes versions older than `days`; 0 keeps everything.
    public func pruneHistory(days: Int, now: Date = Date()) {
        guard days > 0 else { return }
        let limit = now.addingTimeInterval(-Double(days) * 86400)
        for dir in (try? fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            for s in snapshots(id) where s.date < limit { try? fm.removeItem(at: s.url); try? fm.removeItem(at: s.url.deletingPathExtension().appendingPathExtension("md")) }
        }
    }

    // MARK: Search index

    func indexURL(_ id: UUID) -> URL { indexDir.appendingPathComponent(id.uuidString + ".json") }
    public func saveIndex(_ e: IndexEntry) throws {
        try fm.createDirectory(at: indexDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(e).write(to: indexURL(e.docID), options: .atomic)
    }
    public func loadIndex() -> [IndexEntry] { indexLoader()() }
    /// The same, for use on another thread. With `pages`, the entries of all other pages are deleted.
    public func indexLoader(pages: Set<UUID>? = nil) -> @Sendable () -> [IndexEntry] {
        { [indexDir] in
            ((try? FileManager.default.contentsOfDirectory(at: indexDir, includingPropertiesForKeys: nil)) ?? []).compactMap { u in
                if let pages, let id = UUID(uuidString: u.deletingPathExtension().lastPathComponent), !pages.contains(id) { try? FileManager.default.removeItem(at: u); return nil }
                return try? JSONDecoder().decode(IndexEntry.self, from: Data(contentsOf: u))
            }
        }
    }

    // MARK: Moving

    /// Copies the workspace to `destination` and checks the copy. The original is not touched.
    open func copy(to destination: URL) throws {
        let src = root.standardizedFileURL.path, dst = destination.standardizedFileURL.path
        if dst == src || dst.hasPrefix(src + "/") { throw WorkspaceError.destinationInsideSource }
        if Self.isWorkspace(destination) { throw WorkspaceError.destinationHasWorkspace }
        if VaultStore.isVault(destination) { throw WorkspaceError.destinationIsVault }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for e in Self.entries where e != "workspace.json" && fm.fileExists(atPath: root.appendingPathComponent(e).path) {
            try fm.copyItem(at: root.appendingPathComponent(e), to: destination.appendingPathComponent(e))
        }
        guard Self.inventory(root) == Self.inventory(destination) else { throw WorkspaceError.copyMismatch }
        // Written last, so an interrupted copy is never mistaken for a workspace.
        try fm.copyItem(at: metaURL, to: destination.appendingPathComponent("workspace.json"))
    }

    /// Moves this workspace's own files to the Trash, leaving anything else in the folder.
    open func trashFiles() throws {
        for e in Self.entries {
            let u = root.appendingPathComponent(e)
            if fm.fileExists(atPath: u.path) { try fm.trashItem(at: u, resultingItemURL: nil) }
        }
        if ((try? fm.contentsOfDirectory(atPath: root.path)) ?? ["x"]).filter({ $0 != ".DS_Store" }).isEmpty { try? fm.trashItem(at: root, resultingItemURL: nil) }
    }

    static func inventory(_ root: URL) -> [String: Int] {
        var out: [String: Int] = [:]
        for e in entries where e != "workspace.json" {
            let base = root.appendingPathComponent(e)
            for case let p as String in FileManager.default.enumerator(atPath: base.path) ?? .init() {
                let a = try? FileManager.default.attributesOfItem(atPath: base.appendingPathComponent(p).path)
                if a?[.type] as? FileAttributeType == .typeRegular { out[e + "/" + p] = (a?[.size] as? Int) ?? -1 }
            }
        }
        return out
    }
}
