import CoreServices
import CryptoKit
import Foundation

/// Free functions, because the store has methods of the same names.
private func fileInfo(_ p: String, link: Bool = false) -> stat? { var s = stat(); return (link ? lstat(p, &s) : stat(p, &s)) == 0 ? s : nil }
private func moveItem(_ a: String, _ b: String) -> Bool { rename(a, b) == 0 }

struct Stamp: Equatable, Sendable {
    var inode: UInt64, size: Int64, sec: Int, nsec: Int
    var date: Date { Date(timeIntervalSince1970: Double(sec) + Double(nsec) / 1e9) }
    init(_ s: stat) { inode = s.st_ino; size = s.st_size; sec = s.st_mtimespec.tv_sec; nsec = s.st_mtimespec.tv_nsec }
}

/// What a vault folder holds, read without opening any file.
public struct VaultScan: Sendable {
    struct Item: Sendable { var path: String, stamp: Stamp, created: Date, dataless: Bool }
    var notes: [Item] = [], files: [String] = [], folders: [(path: String, inode: UInt64)] = []
    /// Folders that couldn't be read. Nothing below them counts as deleted.
    var failed: [String] = []
}

/// Finds files by the names used in links, with Obsidian's rules.
struct VaultIndex: Equatable, Sendable {
    private var all: [String: String] = [:], notes: [String: [String]] = [:], files: [String: [String]] = [:]
    /// Boards and collections live outside the vault; a link reaches them by title. Their "path" starts with \0.
    private(set) var boards: [String: String] = [:]

    init() {}
    init(notes n: [String], files f: [String], boards b: [String: UUID]) {
        for p in n { let k = p.lowercased(); all[k] = p; notes[Self.name(Self.stem(k)), default: []].append(p) }
        for p in f { let k = p.lowercased(); all[k] = p; files[Self.name(k), default: []].append(p) }
        func short(_ a: String, _ b: String) -> Bool { (a.utf8.count, a) < (b.utf8.count, b) }
        for (k, v) in notes where v.count > 1 { notes[k] = v.sorted(by: short) }
        for (k, v) in files where v.count > 1 { files[k] = v.sorted(by: short) }
        for (t, id) in b { boards[t.lowercased()] = "\0" + id.uuidString }
    }
    static func name(_ p: String) -> String { p.lastIndex(of: "/").map { String(p[p.index(after: $0)...]) } ?? p }
    static func dir(_ p: String) -> String { p.lastIndex(of: "/").map { String(p[..<$0]) } ?? "" }
    static func stem(_ p: String) -> String { isNote(p) ? String(p.dropLast(3)) : p }
    static func isNote(_ p: String) -> Bool { p.lowercased().hasSuffix(".md") }
    /// Where `p` is after a file or folder went from `a` to `b`.
    static func moved(_ p: String, _ a: String, _ b: String) -> String { a.isEmpty ? p : p == a ? b : p.hasPrefix(a + "/") ? b + p.dropFirst(a.count) : p }
    static func join(_ d: String, _ n: String) -> String { d.isEmpty ? n : d + "/" + n }
    /// Resolves "." and "..", or nil if the path leaves the vault.
    static func normal(_ d: String, _ p: String) -> String? {
        var out = d.split(separator: "/").map(String.init)
        for c in p.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { if out.isEmpty { return nil }; out.removeLast() } else { out.append(String(c)) }
        }
        return out.joined(separator: "/")
    }
    func has(_ p: String) -> Bool { all[p.lowercased()] != nil }
    /// Where an attachment is now: if it is gone, the only file of the same name.
    func located(_ p: String) -> String {
        guard !has(p), let n = files[Self.name(p).lowercased()], n.count == 1 else { return p }
        return n[0]
    }
    func isBoard(_ t: String) -> Bool { boards[t.lowercased()] != nil }

    /// A link target -> path. Wikilinks count from the vault's root first, Markdown links from the note's folder.
    func find(_ target: String, from dir: String, wiki: Bool, note: Bool) -> String? {
        let abs = target.hasPrefix("/"), t = abs ? String(target.dropFirst()) : target
        guard !t.isEmpty else { return nil }
        func hit(_ p: String) -> String? {
            let k = p.lowercased(), md = k.hasSuffix(".md")
            return note ? all[k + ".md"] ?? (md ? all[k] : nil) : md ? nil : all[k]
        }
        if abs { return hit(t) }
        if t.hasPrefix("./") || t.hasPrefix("../") { return Self.normal(dir, t).flatMap(hit) }
        let key = note ? Self.stem(t.lowercased()) : t.lowercased(), named = (note ? notes : files)[Self.name(key)] ?? []
        if t.contains("/") {
            let a = hit(t), b = Self.normal(dir, t).flatMap(hit)
            return (wiki ? a ?? b : b ?? a) ?? named.first { (note ? Self.stem($0) : $0).lowercased().hasSuffix("/" + key) }
        }
        if let p = hit(Self.join(dir, t)) { return p }
        return named.first ?? (note ? notes[t.lowercased()]?.first ?? boards[t.lowercased()] : nil)
    }
    func any(_ t: String, from dir: String, wiki: Bool) -> String? {
        wiki ? find(t, from: dir, wiki: true, note: true) ?? find(t, from: dir, wiki: true, note: false)
            : find(t, from: dir, wiki: false, note: false) ?? find(t, from: dir, wiki: false, note: true)
    }
    /// Shortest target that leads to `path` from a note in `dir`.
    func link(_ path: String, from dir: String) -> String {
        let note = Self.isNote(path), s = Self.stem(path)
        for t in [Self.name(s), s] where find(t, from: dir, wiki: true, note: note) == path && (note || find(t, from: dir, wiki: true, note: true) == nil) { return t }
        return "/" + s
    }
    /// Target of a Markdown link, relative to the note's folder.
    func relative(_ path: String, from dir: String) -> String {
        var a = dir.split(separator: "/"), b = path.split(separator: "/")
        while let x = a.first, x == b.first, b.count > 1 { a.removeFirst(); b.removeFirst() }
        return (Array(repeating: "..", count: a.count) + b.map(String.init)).joined(separator: "/")
    }
}

/// Settings of Obsidian's daily notes, with the date formats of moment.js.
struct DailyNotes {
    var folder = "", format = "YYYY-MM-DD", template = ""
    private var pattern: NSRegularExpression?, groups: [Character] = []

    init(_ json: [String: Any] = [:]) {
        folder = (json["folder"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if let f = json["format"] as? String, !f.trimmingCharacters(in: .whitespaces).isEmpty { format = f }
        template = (json["template"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var p = "^"
        func names(_ n: [String]) -> String { "(" + n.map(NSRegularExpression.escapedPattern).joined(separator: "|") + ")" }
        for (t, isToken) in Self.tokens(format) {
            guard isToken else { p += NSRegularExpression.escapedPattern(for: t); continue }
            func take(_ r: String, _ g: Character) { p += r; groups.append(g) }
            switch t {
            case "YYYY": take("(\\d{4})", "y")
            case "YY": take("(\\d\\d)", "Y")
            case "MM", "M": take("(\\d{1,2})", "m")
            case "MMMM": take(names(Self.english.monthSymbols), "n")
            case "MMM": take(names(Self.english.shortMonthSymbols), "s")
            case "DD", "D": take("(\\d{1,2})", "d")
            case "Do": take("(\\d{1,2})(?:st|nd|rd|th)", "d")
            case "DDDD", "DDD": take("(\\d{1,3})", "j")
            case "dddd", "ddd", "dd", "a", "A": p += "\\p{L}+"
            default: p += "\\d+(?:st|nd|rd|th)?"
            }
        }
        pattern = try? NSRegularExpression(pattern: p + "$", options: .caseInsensitive)
    }

    /// Only for names; a calendar that is kept also keeps the time zone it was made in.
    private static let english: Calendar = { var c = Calendar(identifier: .gregorian); c.locale = Locale(identifier: "en_US_POSIX"); c.firstWeekday = 1; c.minimumDaysInFirstWeek = 1; return c }()
    private static let iso = Calendar(identifier: .iso8601)
    private static func here(_ c: Calendar, _ zone: TimeZone = Calendar.current.timeZone) -> Calendar { var c = c; c.timeZone = zone; return c }
    private static let known = ["YYYY", "GGGG", "gggg", "MMMM", "DDDD", "dddd", "MMM", "DDD", "ddd", "SSS", "YY", "GG", "gg", "MM", "Mo", "DD", "Do", "dd", "WW", "Wo", "ww", "wo", "HH", "hh", "mm", "ss", "Q", "M", "D", "d", "E", "e", "W", "w", "H", "h", "m", "s", "A", "a", "X", "x"]
    static func tokens(_ f: String) -> [(String, Bool)] {
        var out: [(String, Bool)] = [], r = f[...]
        while let c = r.first {
            if c == "[", let e = r.firstIndex(of: "]") { out.append((String(r[r.index(after: r.startIndex)..<e]), false)); r = r[r.index(after: e)...]; continue }
            if let t = known.first(where: { r.hasPrefix($0) }) { out.append((t, true)); r = r.dropFirst(t.count) } else { out.append((String(c), false)); r = r.dropFirst() }
        }
        return out
    }
    static func text(_ format: String, _ d: Date, zone: TimeZone = Calendar.current.timeZone) -> String {
        let english = here(Self.english, zone), iso = here(Self.iso, zone)
        let c = english.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second, .weekOfYear, .yearForWeekOfYear], from: d)
        let w = iso.dateComponents([.weekOfYear, .yearForWeekOfYear], from: d)
        func pad(_ n: Int, _ w: Int = 2) -> String { let s = String(n); return String(repeating: "0", count: max(0, w - s.count)) + s }
        func nth(_ n: Int) -> String { "\(n)" + ((11...13).contains(n % 100) ? "th" : n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th") }
        let y = c.year!, m = c.month!, day = c.day!, wd = c.weekday! - 1, h = c.hour!, h12 = h % 12 == 0 ? 12 : h % 12, nr = english.ordinality(of: .day, in: .year, for: d) ?? 1
        return tokens(format).map { t, isToken in
            guard isToken else { return t }
            switch t {
            case "YYYY": return pad(y, 4)
            case "YY": return pad(y % 100)
            case "GGGG": return pad(w.yearForWeekOfYear!, 4)
            case "GG": return pad(w.yearForWeekOfYear! % 100)
            case "gggg": return pad(c.yearForWeekOfYear!, 4)
            case "gg": return pad(c.yearForWeekOfYear! % 100)
            case "Q": return "\((m + 2) / 3)"
            case "MMMM": return english.monthSymbols[m - 1]
            case "MMM": return english.shortMonthSymbols[m - 1]
            case "MM": return pad(m)
            case "Mo": return nth(m)
            case "M": return "\(m)"
            case "DDDD": return pad(nr, 3)
            case "DDD": return "\(nr)"
            case "DD": return pad(day)
            case "Do": return nth(day)
            case "D": return "\(day)"
            case "dddd": return english.weekdaySymbols[wd]
            case "ddd": return english.shortWeekdaySymbols[wd]
            case "dd": return String(english.shortWeekdaySymbols[wd].prefix(2))
            case "d", "e": return "\(wd)"
            case "E": return "\(wd == 0 ? 7 : wd)"
            case "WW": return pad(w.weekOfYear!)
            case "W": return "\(w.weekOfYear!)"
            case "Wo": return nth(w.weekOfYear!)
            case "ww": return pad(c.weekOfYear!)
            case "w": return "\(c.weekOfYear!)"
            case "wo": return nth(c.weekOfYear!)
            case "HH": return pad(h)
            case "H": return "\(h)"
            case "hh": return pad(h12)
            case "h": return "\(h12)"
            case "mm": return pad(c.minute!)
            case "m": return "\(c.minute!)"
            case "ss": return pad(c.second!)
            case "s": return "\(c.second!)"
            case "SSS": return "000"
            case "A": return h < 12 ? "AM" : "PM"
            case "a": return h < 12 ? "am" : "pm"
            case "X": return "\(Int(d.timeIntervalSince1970))"
            case "x": return "\(Int(d.timeIntervalSince1970 * 1000))"
            default: return t
            }
        }.joined()
    }

    func path(_ d: Date) -> String { VaultIndex.join(folder, Self.text(format, d) + ".md") }
    /// The day a note belongs to, or nil if it isn't a daily note.
    func day(_ path: String) -> String? {
        var s = VaultIndex.stem(path)
        if !folder.isEmpty { guard s.lowercased().hasPrefix(folder.lowercased() + "/") else { return nil }; s = String(s.dropFirst(folder.count + 1)) }
        guard let m = pattern?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        var y: Int?, mo: Int?, d: Int?, j: Int?
        for (i, g) in groups.enumerated() {
            guard let r = Range(m.range(at: i + 1), in: s) else { continue }
            let t = String(s[r]), n = Int(t)
            switch g {
            case "y": y = y ?? n
            case "Y": y = y ?? n.map { 2000 + $0 }
            case "m": mo = mo ?? n
            case "n": mo = mo ?? Self.english.monthSymbols.firstIndex { $0.caseInsensitiveCompare(t) == .orderedSame }.map { $0 + 1 }
            case "s": mo = mo ?? Self.english.shortMonthSymbols.firstIndex { $0.caseInsensitiveCompare(t) == .orderedSame }.map { $0 + 1 }
            case "d": d = d ?? n
            default: j = j ?? n
            }
        }
        guard let y else { return nil }
        let c = mo != nil && d != nil ? DateComponents(year: y, month: mo, day: d) : j.map { DateComponents(year: y, month: 1, day: $0) }
        guard let c, let date = Self.here(Self.english).date(from: c), Self.text(format, date).caseInsensitiveCompare(s) == .orderedSame else { return nil }
        return Day.key(date)
    }
}

/// What changed in the vault since the app last asked.
public struct VaultChanges {
    public var docs: [Doc] = [], removed: [UUID] = [], folders: [Folder]?, messages: [(text: String, isError: Bool)] = []
    /// Pages in which only links changed because something else got a new name or place. That is nothing to undo.
    public var relinked: Set<UUID> = []
    /// Brings a block that isn't saved, such as one kept for undo, up to date with those names.
    public var relinks: [(UUID, Block) -> Block] = []
}

/// Opens an Obsidian vault and edits its files in place. Everything that is Kami's own lives in `support`.
public final class VaultStore: WorkspaceStore {
    private final class Entry {
        let id: UUID
        var path: String, stamp: Stamp?, note = VaultNote(), doc: Doc
        /// Still in iCloud and never read.
        var waiting = false
        var trashed: Date?
        /// Read from disk since Kami last wrote it, so its version belongs in the history.
        var fromDisk = false
        /// What another program wrote, already copied next to the note, while Kami's own version still couldn't be saved.
        var aside: Data?
        var mem = Memory()
        lazy var targets = VaultCodec.targets(note)
        init(_ id: UUID, _ path: String, _ doc: Doc) { self.id = id; self.path = path; self.doc = doc; self.doc.id = id }
        func set(_ n: VaultNote) { note = n; targets = VaultCodec.targets(n) }
    }
    /// What Kami remembers about a note, by path.
    private struct Extra: Codable, Equatable {
        var id: UUID, path: String, inode: UInt64?, created: Date?, icon: String?, style: PageStyle?, starred: Bool?, trashed: Date?
        var gone: Date?
    }
    private struct SavedFolder: Codable, Equatable { var id: UUID, path: String, inode: UInt64? }
    private struct Saved: Codable, Equatable { var root: String, folder: Identity?, notes: [Extra] = [], folders: [SavedFolder] = [] }
    /// Tells the vault's folder from others, wherever it is moved on its volume.
    private struct Identity: Codable, Equatable {
        var inode: UInt64, volume: String?, created: Double
        init?(_ p: String) {
            guard let s = fileInfo(p) else { return nil }
            inode = s.st_ino; created = Double(s.st_birthtimespec.tv_sec)
            volume = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        }
    }
    /// A new name or place whose links still have to be updated in some notes. Kept on disk until that is done.
    private struct Job: Codable, Equatable {
        var from = "", to = ""
        /// Set instead of the paths when a board or collection had another title.
        var board: UUID?, title: String?
        /// The notes to rewrite, with the link targets in question. Of an unread note they aren't known yet.
        var notes: [UUID: Set<String>] = [:], unread: Set<UUID> = [], date = Date()
        var done: Bool { notes.isEmpty && unread.isEmpty }
    }
    /// Where links led before a change, and where they have to lead now.
    private struct Shift {
        var before: VaultIndex, after: VaultIndex, had: [UUID: String], now: [UUID: String]
        /// Titles of boards, which links use as their names.
        var hadTitles: [UUID: String], titles: [UUID: String]
        var forth: (String) -> String

        /// New target for a link in a note, or nil if the old one is still right.
        func fix(_ id: UUID) -> (String, Bool) -> String? {
            let a = VaultIndex.dir(had[id] ?? now[id] ?? ""), b = VaultIndex.dir(now[id] ?? "")
            return { t, wiki in
                guard let old = before.any(t, from: a, wiki: wiki) else { return nil }
                let want = forth(old)
                if after.any(t, from: b, wiki: wiki) == want { return nil }
                if want.hasPrefix("\0") { return UUID(uuidString: String(want.dropFirst())).flatMap { titles[$0] } }
                guard after.has(want) else { return nil }
                if !wiki { return after.relative(want, from: b) }
                let n = after.link(want, from: b)
                return VaultIndex.isNote(want) && t.lowercased().hasSuffix(".md") ? n + ".md" : n
            }
        }
        /// Whether a link that led nowhere now leads somewhere.
        func opens(_ t: String, _ wiki: Bool, in id: UUID) -> Bool {
            before.any(t, from: VaultIndex.dir(had[id] ?? now[id] ?? ""), wiki: wiki) == nil && after.any(t, from: VaultIndex.dir(now[id] ?? ""), wiki: wiki) != nil
        }
        func block(_ id: UUID, _ b: Block) -> Block {
            func name(_ p: String?) -> String? { p.map { VaultIndex.name(VaultIndex.stem($0)) } }
            return VaultCodec.relink(b, fix(id), asset: forth) { page, label in
                let old = name(had[page]) ?? hadTitles[page], new = name(now[page]) ?? titles[page]
                return old == label && new != old ? new : nil
            }
        }
    }

    private var entries: [UUID: Entry] = [:]
    private var ids: [String: UUID] = [:]
    private var index = VaultIndex()
    /// Notes still in iCloud: links to them stay as they are until they arrive.
    private var hidden: Set<UUID> = []
    private var files: [String] = []
    private var folderList: [SavedFolder] = [] { didSet { folderIDs = Dictionary(folderList.map { ($0.path.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a }) } }
    private var folderIDs: [String: UUID] = [:]
    private var boards: [UUID: Doc] = [:]
    /// Notes that are no longer in the vault. One that comes back at the same path is the same page.
    private var pool: [Extra] = []
    /// Last known paths of pages that are gone, so that links to them keep their target.
    private var lost: [UUID: String] = [:]
    private var jobs: [Job] = []
    private var relinks: [(UUID, Block) -> Block] = [], relinked: Set<UUID> = []
    /// Pages that lost a link for good, as already reported.
    private var told: Set<UUID> = []
    /// Copied blocks that got the block id of the original.
    private var heirs: [UUID: UUID] = [:]
    private var saved: Saved?
    private var stateRead = false
    /// Files that aren't valid text, so that they aren't read again on every change.
    private var blocked: [String: Stamp] = [:]
    private var asked: Set<UUID> = []
    private var changed: Set<UUID> = [], removed: [UUID] = [], foldersChanged = false, messages: [(text: String, isError: Bool)] = []
    private var daily = DailyNotes()
    /// Counts Kami's own changes. A scan that began before the last one is out of date.
    public private(set) var generation = 0

    // Replaced in tests.
    /// Runs between a move and the update of the links to it.
    var afterMove: () -> Void = {}
    var trashFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var isDataless: @Sendable (String, UInt32) -> Bool = { $1 & 0x4000_0000 != 0 } // SF_DATALESS
    var download: (URL) -> Void = { u in
        VaultStore.downloads.async {
            if (try? FileManager.default.startDownloadingUbiquitousItem(at: u)) == nil, let h = try? FileHandle(forReadingFrom: u) { _ = try? h.read(upToCount: 1) } // other cloud drives load on read
        }
    }
    /// Runs right before a file is replaced.
    var beforeSwap: () -> Void = {}
    /// Pages with edits that aren't saved yet.
    public var busy: () -> Set<UUID> = { [] }
    private static let downloads = DispatchQueue(label: "dev.rollando.kami.downloads", qos: .utility)

    // MARK: Finding vaults

    public static let pathsKey = "vaultPaths"
    /// Whether a folder is opened as a vault: one the user opened as such before, or a folder of Obsidian. A Kami workspace never is.
    public static func isVault(_ url: URL, known: [String]? = nil) -> Bool {
        if isWorkspace(url) { return false }
        let known = known ?? UserDefaults.standard.stringArray(forKey: pathsKey) ?? []
        if known.contains(url.standardizedFileURL.path) { return true }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.appendingPathComponent(".obsidian").path, isDirectory: &dir) && dir.boolValue
    }
    public static var home: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kami/Vaults") }
    static func real(_ p: String) -> String? { realpath(p, nil).map { c in defer { free(c) }; return String(cString: c) } }

    private let base: String

    public init(vault: URL, home: URL? = nil) {
        let p = vault.standardizedFileURL.path
        base = Self.real(p) ?? p
        let key = SHA256.hash(data: Data(base.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        super.init(root: vault, support: (home ?? Self.home).appendingPathComponent(key))
    }

    private var stateURL: URL { support.appendingPathComponent("vault.json") }
    private var jobsURL: URL { support.appendingPathComponent("links.json") }
    private func trashURL(_ id: UUID) -> URL { support.appendingPathComponent("Trash/" + id.uuidString + ".md") }
    private func disk(_ path: String) -> URL { URL(fileURLWithPath: base).appendingPathComponent(path) }
    private func url(_ e: Entry) -> URL { e.trashed == nil ? disk(e.path) : trashURL(e.id) }
    private func say(_ s: String, error: Bool = false) { messages.append((s, error)) }
    private var live: [Entry] { entries.values.filter { $0.trashed == nil } }
    public var isNew: Bool { !fm.fileExists(atPath: metaURL.path) }
    /// Notes that are still in iCloud.
    public var waiting: Int { entries.values.reduce(0) { $0 + ($1.waiting ? 1 : 0) } }
    /// Whether a note with this title is still in iCloud.
    public func isWaiting(title: String) -> Bool { entries.values.contains { $0.waiting && VaultIndex.name(VaultIndex.stem($0.path)).lowercased() == title.lowercased() } }
    public func isWaiting(_ id: UUID) -> Bool { entries[id]?.waiting == true }
    /// Every page of the vault, also those that can't be shown yet.
    public var pages: Set<UUID> { Set(entries.keys).union(boards.keys) }
    public func contains(_ id: UUID) -> Bool { entries[id] != nil }
    public static func isBoard(_ d: Doc) -> Bool { d.kind != .note || d.isTemplate }

    // MARK: Scanning

    /// Lists the vault. nil if the folder itself can't be read, so a missing drive never looks like deleted notes.
    public func scan() -> VaultScan? { Self.scan(base, isDataless) }
    /// The same, for use on another thread.
    public var scanner: @Sendable () -> VaultScan? { { [base, isDataless] in Self.scan(base, isDataless) } }

    static func scan(_ base: String, _ dataless: (String, UInt32) -> Bool) -> VaultScan? {
        var out = VaultScan()
        func walk(_ dir: String) -> Bool {
            guard let d = opendir(dir.isEmpty ? base : base + "/" + dir) else { return false }
            defer { closedir(d) }
            errno = 0
            while let e = readdir(d) {
                var name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                let full = (dir.isEmpty ? base : base + "/" + dir) + "/" + name
                var cloud = false
                if name.hasPrefix(".") {
                    // Older systems keep a file that is only in iCloud as ".name.icloud".
                    guard name.hasSuffix(".icloud"), name.count > 8 else { errno = 0; continue }
                    name = String(name.dropFirst().dropLast(7)); cloud = true
                }
                guard var s = fileInfo(full, link: true) else { errno = 0; continue }
                if s.st_mode & S_IFMT == S_IFLNK { guard let t = fileInfo(full), t.st_mode & S_IFMT == S_IFREG else { errno = 0; continue }; s = t } // linked folders could lead in circles
                let path = VaultIndex.join(dir, name)
                if s.st_mode & S_IFMT == S_IFDIR { out.folders.append((path, s.st_ino)); if !walk(path) { out.failed.append(path) } }
                else if s.st_mode & S_IFMT == S_IFREG {
                    if VaultIndex.isNote(name) {
                        let b = s.st_birthtimespec
                        out.notes.append(.init(path: path, stamp: Stamp(s), created: Date(timeIntervalSince1970: Double(b.tv_sec) + Double(b.tv_nsec) / 1e9), dataless: cloud || dataless(path, s.st_flags)))
                    } else { out.files.append(path) }
                }
                errno = 0
            }
            return errno == 0
        }
        return walk("") ? out : nil
    }

    private func rebuild() {
        ids = Dictionary(live.map { ($0.path.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        index = Self.index(live.map(\.path), files, titles)
        hidden = Set(entries.values.filter(\.waiting).map(\.id))
        generation += 1
    }

    private static func index(_ notes: [String], _ files: [String], _ titles: [UUID: String]) -> VaultIndex {
        VaultIndex(notes: notes, files: files, boards: Dictionary(titles.map { ($1, $0) }, uniquingKeysWith: { a, _ in a }))
    }
    private var titles: [UUID: String] { boards.compactMapValues { $0.isTemplate || $0.trashedAt != nil || $0.title.isEmpty ? nil : $0.title } }
    private var paths: [UUID: String] { Dictionary(live.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a }) }

    private func names(_ path: String) -> VaultNames {
        let dir = VaultIndex.dir(path), index = index, ids = ids, lost = lost
        let hidden = hidden, entries = entries, boards = boards
        return VaultNames(
            note: { t in
                guard let p = index.find(t, from: dir, wiki: true, note: true) else { return nil }
                if p.hasPrefix("\0") { return UUID(uuidString: String(p.dropFirst())) }
                return ids[p.lowercased()].flatMap { hidden.contains($0) ? nil : $0 }
            },
            file: { t, md in index.find(t, from: dir, wiki: !md, note: false) },
            link: { id in
                if let b = boards[id] { return b.title.isEmpty || b.isTemplate ? nil : b.title }
                if let e = entries[id], e.trashed == nil { return index.link(e.path, from: dir) }
                // A page that is gone keeps its name in links, as long as no other page has taken it.
                guard let s = (entries[id]?.path ?? lost[id]).map(VaultIndex.stem) else { return nil }
                let n = VaultIndex.name(s)
                return index.find(n, from: dir, wiki: true, note: true) == nil ? n : s == n ? "/" + n : s
            },
            embed: { p in let p = index.located(p); return index.has(p) ? index.link(p, from: dir) : p })
    }

    // MARK: Documents of the app

    private func folderID(_ dir: String) -> UUID? { dir.isEmpty ? nil : folderIDs[dir.lowercased()] }
    private func folderPath(_ id: UUID?) -> String { id.flatMap { i in folderList.first { $0.id == i }?.path } ?? "" }

    @discardableResult private func refreshDoc(_ e: Entry) -> Doc {
        var d = e.doc
        d.title = VaultIndex.name(VaultIndex.stem(e.path))
        // Empty lines exist only in the editor. They stay as long as the rest is the same, because the caret may be in one.
        let blocks = e.note.blocks
        if d.blocks.isEmpty || VaultCodec.live(d.blocks) != blocks { d.blocks = blocks.isEmpty ? [Block()] : blocks }
        d.folderID = folderID(VaultIndex.dir(e.path)); d.parentID = nil
        d.tags = VaultCodec.tags(e.note)
        d.daily = daily.day(e.path)
        d.trashedAt = e.trashed
        if let s = e.stamp { d.modified = s.date }
        e.doc = d
        return d
    }

    private func apply(_ x: Extra, to e: Entry) {
        e.doc.icon = x.icon; e.doc.style = x.style ?? PageStyle(); e.doc.starred = x.starred ?? false
        if let c = x.created { e.doc.created = c }
    }
    private func extra(_ e: Entry) -> Extra {
        let d = e.doc
        return Extra(id: e.id, path: e.path, inode: e.stamp?.inode, created: d.created, icon: d.icon, style: d.style == PageStyle() ? nil : d.style, starred: d.starred ? true : nil, trashed: e.trashed)
    }

    /// Writes ids and page settings, which live outside the vault.
    public func saveState() throws {
        let limit = Date().addingTimeInterval(-60 * 86400)
        let s = Saved(root: base, folder: Identity(base) ?? saved?.folder, notes: (entries.values.map(extra) + pool.filter { $0.gone.map { $0 > limit } ?? true }).sorted { $0.path < $1.path }, folders: folderList)
        if s == saved { return }
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try e.encode(s).write(to: stateURL, options: .atomic)
        saved = s
    }
    private func readState() {
        guard let d = try? Data(contentsOf: stateURL) else { return }
        guard let s = try? JSONDecoder().decode(Saved.self, from: d) else {
            try? fm.moveItem(at: stateURL, to: support.appendingPathComponent("vault-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            return
        }
        folderList = s.folders; saved = s
        jobs = ((try? Data(contentsOf: jobsURL)).flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? []).filter { $0.date > Date().addingTimeInterval(-60 * 86400) }
        for x in s.notes {
            guard let t = x.trashed else { pool.append(x); lost[x.id] = x.path; continue }
            guard let b = try? Data(contentsOf: trashURL(x.id)), let text = VaultCodec.decode(b) else { continue }
            let e = Entry(x.id, x.path, Doc())
            apply(x, to: e); e.trashed = t; e.set(VaultCodec.parse(text)); entries[x.id] = e
        }
    }

    // MARK: Moved vaults

    /// Finds what Kami kept for this vault while its folder was somewhere else, and takes it over. `ask` decides
    /// when only the notes look the same, as after moving a vault to another drive. Returns the old place.
    @discardableResult public func claim(ask: (String) -> Bool = { _ in false }) throws -> String? {
        guard isNew, !fm.fileExists(atPath: stateURL.path), let me = Identity(base) else { return nil }
        var alike: [(share: Double, dir: URL, root: String)] = []
        for d in (try? fm.contentsOfDirectory(at: support.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [] {
            guard let s = (try? Data(contentsOf: d.appendingPathComponent("vault.json"))).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }), s.root != base else { continue }
            if s.folder == me { return try take(d, s.root) }
            let notes = s.notes.filter { $0.trashed == nil && $0.gone == nil }
            if fm.fileExists(atPath: s.root) || notes.isEmpty { continue }
            let share = Double(notes.filter { fileInfo(disk($0.path).path) != nil }.count) / Double(notes.count)
            if share >= 0.5 { alike.append((share, d, s.root)) }
        }
        guard let best = alike.max(by: { $0.share < $1.share }), ask(best.root) else { return nil }
        return try take(best.dir, best.root)
    }
    private func take(_ dir: URL, _ root: String) throws -> String {
        if fm.fileExists(atPath: support.path) { try fm.moveItem(at: support, to: support.appendingPathExtension("old-\(Int(Date().timeIntervalSince1970))")) }
        try fm.moveItem(at: dir, to: support)
        return root
    }

    // MARK: Opening

    private func checkRoot() throws {
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: base, isDirectory: &dir), dir.boolValue else { throw WorkspaceError.folderMissing(root.path) }
    }

    /// Reads the vault's folders. Never creates anything inside the vault.
    @discardableResult
    public override func createIfNeeded(name: String) throws -> WorkspaceMeta {
        try checkRoot()
        try claim()
        for d in [docs, history, indexDir, support.appendingPathComponent("Trash")] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        if isNew { try super.save(WorkspaceMeta(name: root.lastPathComponent)) }
        return try loadMeta()
    }

    public override func loadMeta() throws -> WorkspaceMeta {
        try checkRoot()
        var m = isNew ? WorkspaceMeta(name: root.lastPathComponent) : try super.loadMeta()
        if !stateRead { stateRead = true; readState() }
        guard let s = scan() else { throw WorkspaceError.folderMissing(root.path) }
        matchFolders(s); foldersChanged = false
        m.folders = folders(keeping: m.folders)
        shown = m.folders
        return m
    }
    /// The folders as the app last saw them.
    private var shown: [Folder] = []

    private func matchFolders(_ s: VaultScan) {
        var left = folderList, out: [SavedFolder] = []
        let paths = Set(s.folders.map { $0.path.lowercased() })
        for (p, inode) in s.folders.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
            let i = left.firstIndex { $0.path.lowercased() == p.lowercased() } ?? left.firstIndex { $0.inode == inode && !paths.contains($0.path.lowercased()) }
            out.append(SavedFolder(id: i.map { left.remove(at: $0).id } ?? UUID(), path: p, inode: inode))
        }
        // Folders that couldn't be read stay known.
        out += left.filter { f in s.failed.contains { f.path.hasPrefix($0 + "/") } }
        if out != folderList { folderList = out; foldersChanged = true }
    }
    private func folders(keeping old: [Folder]) -> [Folder] {
        let byID = Dictionary(folderList.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func make(_ f: SavedFolder, _ o: Folder?) -> Folder {
            var x = o ?? Folder(name: ""); x.id = f.id; x.name = VaultIndex.name(f.path); x.parentID = folderID(VaultIndex.dir(f.path)); return x
        }
        let kept = old.compactMap { o in byID[o.id].map { make($0, o) } }, have = Set(kept.map(\.id))
        return kept + folderList.filter { !have.contains($0.id) }.map { make($0, nil) }
    }

    public override func loadDocs() throws -> (docs: [Doc], unreadable: [String], stray: [(doc: Doc, file: URL)]) {
        let own = try super.loadDocs()
        boards = Dictionary(own.docs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let s = scan() else { throw WorkspaceError.folderMissing(root.path) }
        dropUnstarted()
        let trashedOnly = entries.values.filter { $0.trashed != nil }
        update(s, busy: [])
        for e in trashedOnly { let n = VaultCodec.parse(e.note.text, names(e.path)); e.set(n); refreshDoc(e) }
        for i in pool.indices where pool[i].gone == nil { pool[i].gone = Date() }
        changed = []; removed = []; foldersChanged = false; relinks = []; relinked = []
        try? saveState()
        return (entries.values.filter { !$0.waiting }.map(\.doc) + own.docs, own.unreadable + blocked.keys.sorted(), own.stray)
    }

    // MARK: Reading

    /// Reads files on all cores. nil: the file couldn't be read, or isn't text.
    private func read(_ list: [(Entry, VaultScan.Item)]) {
        guard !list.isEmpty else { return }
        let all = names(""), index = index, base = base
        var out = [VaultNote?](repeating: nil, count: list.count)
        let old = list.map { $0.0.note }, paths = list.map { $0.1.path }
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            nonisolated(unsafe) let all = all
            DispatchQueue.concurrentPerform(iterations: paths.count) { i in
                guard let d = try? Data(contentsOf: URL(fileURLWithPath: base + "/" + paths[i])), let t = VaultCodec.decode(d) else { return }
                var n = VaultCodec.parse(t, Self.moved(all, index, VaultIndex.dir(paths[i])))
                if !old[i].segs.isEmpty { VaultCodec.adopt(old[i], into: &n) }
                o[i] = n
            }
        }
        for (i, (e, item)) in list.enumerated() {
            if let n = out[i] {
                if !e.note.segs.isEmpty { e.mem.remember(e.note, now: n) }
                relinked.remove(e.id)
                e.set(n); e.stamp = item.stamp; e.waiting = false; e.fromDisk = true; e.doc.created = item.created; blocked[item.path.lowercased()] = nil
                refreshDoc(e); changed.insert(e.id)
            } else if e.stamp == nil {
                // Never read: the page doesn't exist for Kami, and its file is never touched.
                entries[e.id] = nil; blocked[item.path.lowercased()] = item.stamp
            } else { say("“\(VaultIndex.name(item.path))” was changed by another app, but can't be read as text. Kami shows the version from before.", error: true); e.stamp = item.stamp }
        }
    }
    /// The same names, seen from another folder. Cheaper than building them for every note.
    private static func moved(_ n: VaultNames, _ index: VaultIndex, _ dir: String) -> VaultNames {
        if dir.isEmpty { return n }
        var m = n
        m.note = { t in
            guard let p = index.find(t, from: dir, wiki: true, note: true) else { return nil }
            return n.note(p.hasPrefix("\0") ? t : "/" + p)
        }
        m.file = { t, md in index.find(t, from: dir, wiki: !md, note: false) }
        return m
    }

    /// Takes over what other programs changed. Pages in `busy` have edits that aren't saved yet: their
    /// text is left alone, and saving them finds the conflict.
    public func update(_ s: VaultScan, busy: Set<UUID>) {
        let before = index, had = Dictionary(live.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        loadSettings()
        let newFiles = s.files + files.filter { f in s.failed.contains { f.hasPrefix($0 + "/") } }
        files = newFiles
        matchFolders(s)

        var byPath = Dictionary(s.notes.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var lost: [Entry] = [], load: [(Entry, VaultScan.Item)] = []
        func check(_ e: Entry, _ i: VaultScan.Item) {
            if e.path != i.path { follow(e.path, i.path); e.path = i.path; changed.insert(e.id); refreshDoc(e) }
            if i.dataless { if e.waiting, asked.insert(e.id).inserted { download(disk(i.path)) }; return }
            if e.waiting || e.stamp != i.stamp, !busy.contains(e.id) { load.append((e, i)) }
        }
        for e in live {
            if let i = byPath.removeValue(forKey: e.path.lowercased()) { check(e, i) }
            else if e.stamp != nil || e.waiting, !s.failed.contains(where: { e.path.hasPrefix($0 + "/") }) { lost.append(e) }
        }
        // Files at new paths: moved ones first, by file number, then by a name that occurs only once.
        var fresh = byPath.values.filter { blocked[$0.path.lowercased()] != $0.stamp }.sorted { $0.path < $1.path }
        blocked = blocked.filter { byPath[$0.key]?.stamp == $0.value }
        func name(_ p: String) -> String { VaultIndex.name(p).lowercased() }
        func claim(_ match: (VaultScan.Item) -> Entry?) {
            fresh.removeAll { i in guard let e = match(i) else { return false }; lost.removeAll { $0 === e }; check(e, i); return true }
        }
        claim { i in lost.first { $0.stamp?.inode == i.stamp.inode && ($0.doc.created == i.created || name($0.path) == name(i.path)) } }
        let many = Dictionary(grouping: fresh) { name($0.path) }
        claim { i in let c = lost.filter { name($0.path) == name(i.path) }; return c.count == 1 && many[name(i.path)]!.count == 1 ? c[0] : nil }

        for e in lost where !busy.contains(e.id) {
            var x = extra(e); x.gone = Date()
            pool.append(x); self.lost[e.id] = e.path; entries[e.id] = nil; asked.remove(e.id); removed.append(e.id); changed.remove(e.id)
        }
        // What is left is new to this session, but may be known from an earlier one.
        if !fresh.isEmpty {
            let path = Dictionary(pool.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { a, b in (a.gone ?? .distantFuture) > (b.gone ?? .distantFuture) ? a : b })
            let taken = Set(fresh.compactMap { path[$0.path.lowercased()]?.id })
            let inode = Dictionary(pool.filter { $0.inode != nil && !taken.contains($0.id) }.map { ($0.inode!, $0) }, uniquingKeysWith: { a, _ in a })
            let named = Dictionary(grouping: pool.filter { $0.gone == nil && !taken.contains($0.id) }) { name($0.path) }
            var used = Set<UUID>()
            for i in fresh {
                var x = path[i.path.lowercased()]
                if x == nil, let y = inode[i.stamp.inode], y.created.map({ abs($0.timeIntervalSince(i.created)) < 1 }) == true || name(y.path) == name(i.path) { x = y }
                if x == nil, let c = named[name(i.path)], c.count == 1, many[name(i.path)]?.count == 1 { x = c[0] }
                if let y = x, !used.insert(y.id).inserted || entries[y.id] != nil { x = nil }
                let e = Entry(x?.id ?? UUID(), i.path, Doc())
                if let x { apply(x, to: e); if x.path != i.path { follow(x.path, i.path) } }
                e.doc.created = i.created
                entries[e.id] = e
                if i.dataless { e.waiting = true; asked.insert(e.id); download(disk(i.path)) } else { load.append((e, i)) }
            }
            pool.removeAll { used.contains($0.id) }
        }
        rebuild()
        let reading = Set(load.map(\.0.id)), arrived = Set(load.filter(\.0.waiting).map(\.0.id)), count = entries.count
        read(load)
        if entries.count != count || !arrived.isEmpty { rebuild() }
        if before != index || !arrived.isEmpty { showLinks(before, had, except: busy.union(reading), arrived: arrived) }
        for e in live where !e.waiting && e.doc.folderID != folderID(VaultIndex.dir(e.path)) { refreshDoc(e); changed.insert(e.id) }
        finishJobs(busy)
    }
    /// Scans and updates at once.
    @discardableResult public func refresh(busy: Set<UUID> = []) -> Bool { guard let s = scan() else { return false }; update(s, busy: busy); return true }

    /// Reads notes again in which a link now leads somewhere else, or somewhere at all.
    private func showLinks(_ before: VaultIndex, _ had: [UUID: String], except: Set<UUID>, arrived: Set<UUID> = []) {
        for e in live where !e.waiting && !except.contains(e.id) {
            let a = VaultIndex.dir(had[e.id] ?? e.path), b = VaultIndex.dir(e.path)
            if e.targets.contains(where: {
                let now = index.any($0.target, from: b, wiki: $0.wiki)
                return before.any($0.target, from: a, wiki: $0.wiki) != now || !arrived.isEmpty && now.flatMap { ids[$0.lowercased()] }.map(arrived.contains) == true
            }) { render(e, e.note.text) }
        }
    }
    private func render(_ e: Entry, _ text: String, moved: Bool = false) {
        if !changed.contains(e.id) { relinked.insert(e.id) }
        var n = VaultCodec.parse(text, names(e.path))
        VaultCodec.adopt(e.note, into: &n)
        // Undo should still bring back the exact source.
        let old = Dictionary(e.note.segs.map { ($0.block.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in n.segs.indices { if let o = old[n.segs[i].block.id], moved || o.raw == n.segs[i].raw { n.segs[i].first = o.first } }
        e.set(n); refreshDoc(e); changed.insert(e.id)
    }

    /// Changes since the last call. The app copies them into its own state.
    public func takeChanges() -> VaultChanges {
        defer { changed = []; removed = []; foldersChanged = false; messages = []; relinks = []; relinked = [] }
        if foldersChanged { shown = folders(keeping: shown) }
        let gone = Set(removed).filter { entries[$0] == nil }
        return VaultChanges(docs: changed.compactMap { entries[$0] ?? nil }.filter { !$0.waiting }.map(\.doc) + changed.compactMap { boards[$0] }, removed: Array(gone), folders: foldersChanged ? shown : nil, messages: messages, relinked: relinked, relinks: relinks)
    }

    public override func modificationDates() -> [UUID: Date] { Dictionary(uniqueKeysWithValues: entries.values.compactMap { e in e.stamp.map { (e.id, $0.date) } }) }
    public override func load(_ id: UUID) -> Doc? { entries[id].flatMap { $0.waiting ? nil : $0.doc } ?? super.load(id) }

    // MARK: Writing files

    private func info(_ u: URL) -> stat? { fileInfo(u.path) }

    /// Reads a note's file, or throws if it would have to come from the cloud first.
    private func current(_ e: Entry) throws -> (Data, Stamp)? {
        let u = url(e)
        guard let s = info(u) else {
            if fm.fileExists(atPath: u.deletingLastPathComponent().appendingPathComponent("." + u.lastPathComponent + ".icloud").path) { download(u); throw WorkspaceError.notDownloaded(e.doc.displayTitle) }
            return nil
        }
        if e.waiting || e.trashed == nil && isDataless(e.path, s.st_flags) { download(u); throw WorkspaceError.notDownloaded(e.doc.displayTitle) }
        return (try Data(contentsOf: u), Stamp(s))
    }

    /// Creates a file, never replacing one that exists.
    private func create(_ data: Data, at path: String) throws -> Stamp {
        try checkRoot()
        let u = disk(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(u.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw WorkspaceError.io(VaultIndex.name(path), errno) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try h.write(contentsOf: data); try h.synchronize(); try h.close() } catch { unlink(u.path); throw error }
        generation += 1
        guard let s = info(u) else { throw WorkspaceError.io(VaultIndex.name(path), errno) }
        return Stamp(s)
    }

    private func checkWritable(_ e: Entry) throws {
        let p = url(e).path
        guard access(Self.real(p) ?? p, W_OK) == 0 else { throw WorkspaceError.readOnly(e.doc.displayTitle) }
    }

    /// Exchanges a note's file for a new version in one step, so that nothing written by another program in the
    /// meantime can get lost: if the file no longer holds `known`, that version is put next to the note.
    private func swap(_ data: Data, _ e: Entry, known: Data) throws {
        let u = url(e)
        // A linked note is written where it really is.
        let target = URL(fileURLWithPath: Self.real(u.path) ?? u.path)
        try checkWritable(e)
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: dir) } }
        let tmp = dir.appendingPathComponent(target.lastPathComponent)
        let created = (try? fm.attributesOfItem(atPath: target.path))?[.creationDate] as? Date
        try data.write(to: tmp)
        // Permissions, tags and other attributes come along; the time is new.
        copyfile(target.path, tmp.path, nil, copyfile_flags_t(COPYFILE_METADATA))
        utimes(tmp.path, nil)
        if let created { try? fm.setAttributes([.creationDate: created], ofItemAtPath: tmp.path) }
        if let h = try? FileHandle(forUpdating: tmp) { try? h.synchronize(); try? h.close() }
        guard let s = info(tmp), s.st_size == data.count else { throw CocoaError(.fileWriteUnknown) }
        beforeSwap()
        if renamex_np(tmp.path, target.path, UInt32(RENAME_SWAP)) == 0 {
            keep = true // until it is certain that the old version isn't needed
            generation += 1
            do { let old = try Data(contentsOf: tmp); if old != known { try conflict(old, e) } } catch {
                // It has no other copy, so it goes back to its place.
                // What comes out must be Kami's own text; if a third version arrived just now, that one stays in the temporary folder.
                keep = renamex_np(tmp.path, target.path, UInt32(RENAME_SWAP)) != 0 || (try? Data(contentsOf: tmp)) != data
                throw error
            }
            keep = false
        } else {
            let code = errno
            guard [ENOTSUP, EINVAL, ENOSYS, EXDEV].contains(code) else { throw WorkspaceError.io(target.lastPathComponent, code) }
            let old = try Data(contentsOf: target)
            if old != known { try conflict(old, e) }
            if !moveItem(tmp.path, target.path) { try data.write(to: target, options: .atomic) }
        }
        generation += 1
        guard let n = info(target) else { throw WorkspaceError.io(target.lastPathComponent, errno) }
        e.stamp = Stamp(n); e.aside = nil
    }

    /// Stores the version from before an editing session, as Kami sees it and byte by byte.
    private func keep(_ e: Entry, _ bytes: Data, minInterval: TimeInterval) throws {
        let now = Date()
        // A save that failed is tried again and again.
        if let last = snapshots(e.id).first, (try? Data(contentsOf: last.url.deletingPathExtension().appendingPathExtension("md"))) == bytes { return }
        guard try super.snapshot(e.doc, minInterval: minInterval, now: now) else { return }
        try bytes.write(to: history.appendingPathComponent("\(e.id.uuidString)/\(Int(now.timeIntervalSince1970 * 1000)).md"), options: .atomic)
    }

    @discardableResult
    public override func snapshot(_ doc: Doc, minInterval: TimeInterval = 600, now: Date = Date()) throws -> Bool {
        guard try super.snapshot(doc, minInterval: minInterval, now: now) else { return false }
        if let e = entries[doc.id], !e.waiting {
            let n = VaultCodec.write(e.note, doc.blocks, names(e.path), e.mem)
            try n.data.write(to: history.appendingPathComponent("\(doc.id.uuidString)/\(Int(now.timeIntervalSince1970 * 1000)).md"), options: .atomic)
        }
        return true
    }

    // MARK: Versions

    /// A version with its exact source. Its links lead to the pages they led to then, whatever those are called now.
    private func version(_ s: Snapshot, _ d: Doc) -> (Entry, VaultNote)? {
        guard let e = UUID(uuidString: s.url.deletingLastPathComponent().lastPathComponent).flatMap({ entries[$0] }), !e.waiting else { return nil }
        guard let b = try? Data(contentsOf: s.url.deletingPathExtension().appendingPathExtension("md")), let t = VaultCodec.decode(b) else { return nil }
        let names = names(e.path)
        var n = VaultCodec.parse(t, names)
        let old = VaultCodec.live(d.blocks)
        guard old.count == n.segs.count else { VaultCodec.adopt(e.note, into: &n); return (e, n) }
        for i in old.indices { n.segs[i].block.id = old[i].id }
        // A file that is gone can't be written any better than it is.
        return (e, VaultCodec.write(n, zip(old, n.segs).map { o, s in o.asset.map { !index.has($0) } == true ? s.block : o }, names))
    }
    public override func read(_ s: Snapshot) throws -> Doc {
        var d = try super.read(s)
        guard let (e, n) = version(s, d) else { return d }
        // Remembered, so that saving these blocks brings back their source.
        for x in n.segs { e.mem.segs[x.block.id] = x }
        d.blocks = n.segs.isEmpty ? [Block()] : n.blocks; d.tags = VaultCodec.tags(n)
        return d
    }
    /// Brings back a version of a note, byte by byte. The current one goes into the history.
    public func restoreVersion(_ id: UUID, _ s: Snapshot) throws {
        guard let e = entries[id], e.trashed == nil else { return }
        if e.waiting { throw WorkspaceError.notDownloaded(e.doc.displayTitle) }
        let d = try super.read(s)
        try snapshot(e.doc, minInterval: 0); e.fromDisk = false
        if let (_, n) = version(s, d) {
            if n.data != e.note.data { try write(n.data, e) }
            e.mem.remember(e.note, now: n); e.set(n)
            e.doc.icon = d.icon; e.doc.style = d.style
            relinked.remove(id); refreshDoc(e); changed.insert(id)
        } else { var x = e.doc; x.blocks = d.blocks; x.tags = d.tags; x.icon = d.icon; x.style = d.style; try store(x); relinked.remove(id); changed.insert(id) }
        try saveState()
    }
    /// Makes a new note of a version.
    public func copyVersion(_ id: UUID, _ s: Snapshot) throws -> Doc? {
        guard let e = entries[id] else { return nil }
        let d = try super.read(s), n = version(s, d)?.1 ?? VaultCodec.write(VaultNote(), d.blocks, names(e.path))
        return try add(n.data, at: unique(VaultIndex.dir(e.path), VaultIndex.name(VaultIndex.stem(e.path)), " (earlier version)")) { $0.icon = d.icon; $0.style = d.style }
    }

    /// Lets copied blocks keep the source of their originals. `used` tells whether a block is still on some page:
    /// then its copy can't have the same Obsidian block id.
    public func carry(_ pairs: [(from: UUID, to: UUID)], into note: UUID, used: (UUID) -> Bool) {
        guard let e = entries[note] else { return }
        let want = Set(pairs.map(\.from))
        var found: [UUID: Segment] = [:]
        for x in entries.values {
            for id in want { if let s = x.mem.segs[id] { found[id] = s } }
            for s in x.note.segs where want.contains(s.block.id) { found[s.block.id] = s }
        }
        for (from, to) in pairs {
            guard var s = found[from] else { continue }
            if used(from) || heirs[from].map(used) == true {
                if let p = s.shape?.post, p.contains("^"), !p.contains("\n"), s.raw.hasSuffix(p) { s.raw = String(s.raw.dropLast(p.count)); s.shape?.post = "" }
            } else { heirs[from] = to }
            s.block.id = to; s.first = []
            e.mem.segs[to] = s
        }
    }

    private static let conflictDate: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"; return f }()
    /// Puts a version written by another program next to the note.
    private func conflict(_ data: Data, _ e: Entry) throws {
        let dir = e.trashed == nil ? VaultIndex.dir(e.path) : "", name = VaultIndex.name(VaultIndex.stem(e.path))
        let path = unique(dir, name, " (conflict \(Self.conflictDate.string(from: Date())))")
        let stamp = try create(data, at: path)
        say("“\(name)” was also changed by another app. Your version is saved, and the other one is next to it as “\(VaultIndex.name(VaultIndex.stem(path)))”.", error: true)
        guard let t = VaultCodec.decode(data) else { return }
        let c = Entry(UUID(), path, Doc())
        entries[c.id] = c; c.stamp = stamp; c.doc.created = Date()
        rebuild()
        c.set(VaultCodec.parse(t, names(path))); refreshDoc(c); changed.insert(c.id)
    }

    /// Writes new contents over a note, checking first what is there now.
    private func write(_ data: Data, _ e: Entry) throws {
        if e.trashed == nil { try checkRoot() }
        var now = try current(e)
        if now == nil, e.stamp != nil, e.trashed == nil {
            // Another program moved or deleted it. A moved note is written at its new place.
            refresh(busy: Set(entries.keys))
            now = try current(e)
        }
        guard let (bytes, _) = now else {
            if e.stamp != nil { say("“\(e.doc.displayTitle)” was deleted by another app. Kami saved your version again.") }
            e.stamp = try create(data, at: e.path)
            return
        }
        let known = e.note.data
        if bytes == data { e.stamp = info(url(e)).map(Stamp.init); e.aside = nil; return }
        try checkWritable(e) // before anything is put aside, or every new try would do it again
        try keep(e, known, minInterval: bytes == known && !e.fromDisk ? 600 : 0)
        e.fromDisk = false
        if bytes != known, bytes != e.aside { try conflict(bytes, e); e.aside = bytes }
        try swap(data, e, known: bytes)
    }

    // MARK: Saving pages

    /// Characters Obsidian doesn't allow in names or can't link to.
    public static func clean(_ title: String) -> String {
        var s = ""
        for c in title.unicodeScalars {
            switch c {
            case "/", "\\", ":", "|": s += "-"
            case "[": s += "("
            case "]": s += ")"
            case "#", "^": continue
            case _ where c.value < 32 || c.value == 127: s += " "
            default: s.unicodeScalars.append(c)
            }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        while s.utf8.count > 200 { s.removeLast() }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Untitled" : s
    }
    /// A free path, "Name 1.md" if "Name.md" is taken. A name that gets too long with its ending is cut. `own` is a path that may be taken over.
    private func unique(_ dir: String, _ name: String, _ suffix: String = "", ext: String = ".md", own: String? = nil) -> String {
        var n = 0
        while true {
            let end = suffix + (n == 0 ? "" : " \(n)") + ext
            var name = name
            while (name + end).utf8.count > 255, !name.isEmpty { name.removeLast() }
            let p = VaultIndex.join(dir, name + end)
            if let own, p.lowercased() == own.lowercased() { return p }
            if !index.has(p), fileInfo(disk(p).path, link: true) == nil, ext != ".md" || !index.isBoard(VaultIndex.name(VaultIndex.stem(p))) { return p }
            n += 1
        }
    }

    /// Gives new pages their file name, so that other new pages can link to them before they are written.
    public func reserve(_ d: Doc) {
        guard entries[d.id] == nil, !Self.isBoard(d) else { return }
        let e = Entry(d.id, unique(folderPath(d.folderID), Self.clean(d.title)), Doc())
        e.doc.created = d.created
        entries[d.id] = e
        rebuild()
    }

    public override func save(_ doc: Doc) throws { _ = try store(doc) }

    /// Saves a page and returns it as it is now in the vault. The title only names a new file; `rename` changes it later.
    @discardableResult
    public func store(_ d: Doc) throws -> Doc {
        if Self.isBoard(d) { return try storeBoard(d) }
        reserve(d)
        let e = entries[d.id]!, isNew = e.stamp == nil
        if e.waiting { throw WorkspaceError.notDownloaded(e.doc.displayTitle) }
        e.doc.icon = d.icon; e.doc.style = d.style; e.doc.starred = d.starred
        let names = names(e.path)
        var d = d
        d.blocks = VaultCodec.settle(d.blocks, e.note, e.mem, names)
        var n = VaultCodec.write(e.note, d.blocks, names, e.mem)
        // Tags from the file stay as they are written there; only new ones have to fit Kami's rules.
        let had = Set(e.doc.tags.map { $0.lowercased() }), tags = d.tags.map { had.contains($0.lowercased()) ? $0 : VaultCodec.cleanTag($0) }, want = Set(tags.map { $0.lowercased() })
        let inText = Set(VaultCodec.tags(n).map { $0.lowercased() })
        let add = tags.filter { !$0.isEmpty && !had.contains($0.lowercased()) && !inText.contains($0.lowercased()) }, gone = e.doc.tags.filter { !want.contains($0.lowercased()) }
        if !add.isEmpty || !gone.isEmpty {
            if let f = VaultCodec.setTags(n.front, add: add, remove: gone, eol: n.eol) { n.front = f }
            else { say("The tags of “\(e.doc.displayTitle)” are written in a way Kami can't change safely. Edit them in Obsidian.", error: true) }
            let still = Set(VaultCodec.tags(n).map { $0.lowercased() })
            if let t = gone.first(where: { still.contains($0.lowercased()) }) { say("#\(t) is written in the text, so it stays until you remove it there.") }
        }
        let data = n.data
        if e.stamp == nil || data != e.note.data { try write(data, e) }
        if d.blocks.contains(where: { b in b.kind == .page && b.ref.map { names.link($0) == nil } == true && !n.segs.contains { $0.block.id == b.id } }), told.insert(d.id).inserted {
            say("“\(e.doc.displayTitle)” has a link to a page that Kami doesn't know. It has no name, so it was left out of the file.", error: true)
        }
        e.mem.remember(e.note, now: n)
        e.set(n)
        e.doc.blocks = d.blocks
        refreshDoc(e)
        e.doc.blocks = d.blocks // with the empty lines the file has no place for
        var out = e.doc
        // A new title waits for `rename`. A new file may have got another name than asked for.
        if !isNew || d.title.isEmpty { out.title = d.title }
        return out
    }

    /// A new title waits for `rename`, as with notes.
    private func storeBoard(_ d: Doc) throws -> Doc {
        guard let old = boards[d.id], !old.isTemplate, !d.isTemplate else { return try saveBoard(d) }
        var x = d; x.title = old.title
        var out = try saveBoard(x)
        if d.title != old.title { out.title = d.title }
        return out
    }
    private func saveBoard(_ d: Doc) throws -> Doc {
        var d = d
        let before = index
        if !d.isTemplate, d.trashedAt == nil {
            // Links reach it by title, so the title has to be its own.
            let name = d.title.isEmpty ? (d.kind == .whiteboard ? "Whiteboard" : "Collection") : Self.clean(d.title)
            var t = name, n = 0
            while boards.values.contains(where: { $0.id != d.id && !$0.isTemplate && $0.trashedAt == nil && $0.title.lowercased() == t.lowercased() }) || index.find(t, from: "", wiki: true, note: true).map({ !$0.hasPrefix("\0") }) == true { n += 1; t = "\(name) \(n)" }
            if t != d.title { d.title = t; changed.insert(d.id) }
        }
        let old = boards[d.id]
        // The version from before this editing session.
        if let old, old != d { try snapshot(old) }
        guard old?.title != d.title || old?.trashedAt != d.trashedAt else { try super.save(d); boards[d.id] = d; return d }
        let paths = paths, was = titles
        boards[d.id] = d
        let shift = Shift(before: before, after: Self.index(Array(paths.values), files, titles), had: paths, now: paths, hadTitles: was, titles: titles) { $0 }
        do {
            try plan(Job(board: d.id, title: was[d.id]), shift, needed: was[d.id] != nil)
            do { try super.save(d) } catch { dropLast(); throw error }
        } catch { boards[d.id] = old; throw error }
        rebuild()
        relink(shift)
        return d
    }

    /// Whether a page's title differs from the name of its file, or from the title links to a board use.
    public func needsRename(_ d: Doc) -> Bool {
        if let b = boards[d.id] { return !d.title.isEmpty && !b.isTemplate && b.trashedAt == nil && Self.clean(d.title) != b.title }
        return !d.title.isEmpty && entries[d.id].map { $0.trashed == nil && !$0.waiting && $0.stamp != nil && Self.clean(d.title) != VaultIndex.name(VaultIndex.stem($0.path)) } == true
    }

    /// Renames a note's file or a board and updates the links to it.
    public func rename(_ id: UUID, to title: String) throws {
        if var b = boards[id], !b.isTemplate { b.title = title; _ = try saveBoard(b); return }
        guard let e = entries[id], e.trashed == nil else { return }
        try move(e, to: unique(VaultIndex.dir(e.path), Self.clean(title), own: e.path))
    }
    public func needsMove(_ d: Doc) -> Bool { (d.folderID == nil || folderList.contains { $0.id == d.folderID }) && entries[d.id].map { $0.trashed == nil && !$0.waiting && $0.stamp != nil && folderPath(d.folderID).lowercased() != VaultIndex.dir($0.path).lowercased() } == true }
    public func move(_ id: UUID, to folder: UUID?) throws {
        guard let e = entries[id], e.trashed == nil else { return }
        try move(e, to: unique(folderPath(folder), VaultIndex.name(VaultIndex.stem(e.path)), own: e.path))
    }
    private func move(_ e: Entry, to path: String) throws {
        if e.path == path { return }
        if try current(e) == nil { refresh(busy: Set(entries.keys)) }
        try relocate(e.path, path)
    }
    /// Renames or moves an attachment.
    public func moveFile(_ path: String, to: String) throws { try relocate(path, to) }

    // MARK: Moving

    private func relocate(_ from: String, _ to: String) throws {
        try checkRoot()
        let a = disk(from).path, b = disk(to).path
        guard let s = fileInfo(a, link: true) else { throw WorkspaceError.io(VaultIndex.name(from), errno) }
        try fm.createDirectory(atPath: (b as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let before = index, had = paths, m = { VaultIndex.moved($0, from, to) }, now = had.mapValues(m)
        let shift = Shift(before: before, after: Self.index(Array(now.values), files.map(m), titles), had: had, now: now, hadTitles: titles, titles: titles, forth: m)
        try plan(Job(from: from, to: to), shift)
        // Another spelling of the same name leads to the file itself.
        let same = fileInfo(b, link: true).map { $0.st_ino == s.st_ino && $0.st_dev == s.st_dev } == true
        if same ? !moveItem(a, b) : renamex_np(a, b, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            guard !same, [ENOTSUP, EINVAL, ENOSYS].contains(code), fileInfo(b, link: true) == nil, moveItem(a, b) else { dropLast(); throw WorkspaceError.io(VaultIndex.name(to), code) }
        }
        for e in live where m(e.path) != e.path { e.path = m(e.path); changed.insert(e.id) }
        files = files.map(m)
        let moved = folderList.map { SavedFolder(id: $0.id, path: m($0.path), inode: $0.inode) }
        if moved != folderList { folderList = moved; foldersChanged = true }
        rebuild()
        for e in live where had[e.id] != e.path { refreshDoc(e) }
        moveAssets(m)
        afterMove()
        relink(shift)
    }

    /// Whiteboards and templates hold paths of attachments too.
    private func moveAssets(_ m: (String) -> String) {
        for (id, old) in boards {
            var d = old
            for i in d.blocks.indices { d.blocks[i].asset = d.blocks[i].asset.map(m) }
            d.board = d.board?.map { var i = $0; i.asset = i.asset.map(m); return i }
            guard d != old else { continue }
            boards[id] = d; changed.insert(id); relinked.insert(id)
            try? super.save(d) // if this fails, the file is still found by its name
        }
    }

    // MARK: Links after a move

    private static func key(_ t: String, _ wiki: Bool) -> String { (wiki ? "w" : "m") + t }
    private func saveJobs() throws {
        if jobs.isEmpty { try? fm.removeItem(at: jobsURL); return }
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: jobsURL, options: .atomic)
    }
    /// Notes down which links a change will break, before it is made, so that a crash can't leave them broken.
    private func plan(_ job: Job, _ shift: Shift, needed: Bool = true) throws {
        var job = job
        if needed {
            for e in live {
                if e.waiting { job.unread.insert(e.id); continue }
                let fix = shift.fix(e.id), t = e.targets.filter { fix($0.target, $0.wiki) != nil }
                if !t.isEmpty { job.notes[e.id] = Set(t.map { Self.key($0.target, $0.wiki) }) }
            }
        }
        jobs.append(job)
        if jobs.count > 1 || !job.done { try saveJobs() }
    }
    private func dropLast() { jobs.removeLast(); try? saveJobs() }
    /// A later move has to be known as long as links to an earlier place are left.
    private func follow(_ from: String, _ to: String) { if !jobs.isEmpty { jobs.append(Job(from: from, to: to)) } }
    private func finished(_ ids: Set<UUID>) {
        let old = jobs
        for i in jobs.indices { for id in ids { jobs[i].notes[id] = nil; jobs[i].unread.remove(id) } }
        while jobs.first?.done == true { jobs.removeFirst() }
        if jobs != old, FileManager.default.fileExists(atPath: jobsURL.path) || !jobs.isEmpty { try? saveJobs() }
    }
    /// A change that was planned right before a crash may never have been made.
    private func dropUnstarted() {
        guard let j = jobs.last else { return }
        if j.board.map({ boards[$0]?.title == j.title }) ?? (fileInfo(disk(j.to).path, link: true) == nil && fileInfo(disk(j.from).path, link: true) != nil) { dropLast() }
    }

    /// Updates links in notes that couldn't be changed when something was renamed: locked, still in iCloud, or cut off by a crash.
    private func finishJobs(_ busy: Set<UUID>) {
        let open = Set(jobs.flatMap { Array($0.notes.keys) + $0.unread }).compactMap { entries[$0] }.filter { $0.trashed == nil && !$0.waiting && !busy.contains($0.id) && !isLocked($0) }
        guard !open.isEmpty else { return }
        var shifts: [Int: Shift] = [:], done: Set<UUID> = [], fixed: [String] = []
        for e in open.sorted(by: { $0.path < $1.path }) {
            let own = jobs.indices.filter { jobs[$0].notes[e.id] != nil || jobs[$0].unread.contains(e.id) }, k = own[0]
            if shifts[k] == nil {
                // The way back to when the first of these changes was made.
                let chain = Array(jobs[k...]), back = { (p: String) in chain.reversed().reduce(p) { VaultIndex.moved($0, $1.to, $1.from) } }
                var was = titles
                for j in chain.reversed() { if let b = j.board, let t = j.title { was[b] = t } }
                let now = paths, had = now.mapValues(back)
                shifts[k] = Shift(before: Self.index(Array(had.values), files.map(back), was), after: index, had: had, now: now, hadTitles: was, titles: titles) { p in chain.reduce(p) { VaultIndex.moved($0, $1.from, $1.to) } }
            }
            let shift = shifts[k]!, fix = shift.fix(e.id), all = own.contains { jobs[$0].unread.contains(e.id) }, keys = own.reduce(into: Set<String>()) { $0.formUnion(jobs[$1].notes[e.id] ?? []) }
            func only(_ t: String, _ wiki: Bool) -> String? { all || keys.contains(Self.key(t, wiki)) ? fix(t, wiki) : nil }
            if e.targets.contains(where: { only($0.target, $0.wiki) != nil }) {
                guard (try? rewriteLinks(e, only)) == true else { continue }
                fixed.append(e.doc.displayTitle)
                relinks.append { id, b in id == e.id ? shift.block(id, b) : b }
            }
            done.insert(e.id)
        }
        if !done.isEmpty { finished(done) }
        if !fixed.isEmpty { say("Links in \(Self.list(fixed)) now lead to the right pages again.") }
    }
    private static func list(_ n: [String]) -> String { n.prefix(3).map { "“\($0)”" }.joined(separator: ", ") + (n.count > 3 ? " and \(n.count - 3) more" : "") }
    private func isLocked(_ e: Entry) -> Bool {
        guard let p = Self.real(disk(e.path).path), let s = fileInfo(p) else { return true }
        return s.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 || access(p, W_OK) != 0
    }

    /// Writes a note with other link targets. False: not now, because its file can't be changed or has unsaved edits.
    private func rewriteLinks(_ e: Entry, _ fix: (String, Bool) -> String?) throws -> Bool {
        guard !isLocked(e), let (bytes, _) = try current(e) else { return false }
        var n = e.note
        if bytes != n.data {
            // The app holds unsaved edits of the old text; saving those finds the conflict first.
            if busy().contains(e.id) { return false }
            guard let t = VaultCodec.decode(bytes) else { return false }
            n = VaultCodec.parse(t, names(e.path)); VaultCodec.adopt(e.note, into: &n); e.mem.remember(e.note, now: n); e.set(n); refreshDoc(e)
        }
        let text = VaultCodec.relink(n, fix), data = Data(text.utf8)
        if data != bytes {
            try keep(e, bytes, minInterval: 600)
            try swap(data, e, known: bytes)
        }
        render(e, text, moved: true)
        return true
    }

    /// Rewrites every link that would lead somewhere else after a change, and shows the ones that now lead somewhere.
    private func relink(_ shift: Shift) {
        var failed: [String] = [], done: Set<UUID> = [], unread = 0
        for e in live {
            if e.waiting { unread += 1; continue }
            let fix = shift.fix(e.id)
            // Sources kept for undo would bring the old names back.
            if !e.mem.gaps.isEmpty || !e.mem.segs.isEmpty {
                let names = names(e.path), f = { (b: Block) in shift.block(e.id, b) }
                e.mem.segs = e.mem.segs.mapValues { VaultCodec.relink($0, names, fix, f) }
                for i in e.note.segs.indices where !e.note.segs[i].first.isEmpty { e.note.segs[i].first = e.note.segs[i].first.map { VaultCodec.relink($0, names, fix, f) } }
            }
            if e.targets.contains(where: { fix($0.target, $0.wiki) != nil }) {
                if (try? rewriteLinks(e, fix)) == true { done.insert(e.id) } else { failed.append(e.doc.displayTitle) }
            } else if e.targets.contains(where: { shift.opens($0.target, $0.wiki, in: e.id) }) { render(e, e.note.text) }
        }
        relinks.append(shift.block)
        finished(done)
        if !failed.isEmpty { say("Links in \(Self.list(failed.sorted())) couldn't be updated yet. Kami does it as soon as the \(failed.count == 1 ? "file" : "files") can be changed.", error: true) }
        if unread > 0, jobs.last?.unread.isEmpty == false { say("\(unread) note\(unread == 1 ? " is" : "s are") still in iCloud. Links in \(unread == 1 ? "it" : "them") are updated on arrival.") }
    }

    // MARK: Folders

    public override func save(_ meta: WorkspaceMeta) throws { _ = try apply(meta) }

    /// Brings the vault's folders in line with those of the app. Returns them as they are afterwards.
    public func apply(_ meta: WorkspaceMeta) throws -> WorkspaceMeta {
        try checkRoot()
        var m = meta, trouble: Error?
        func attempt(_ f: () throws -> Void) { do { try f() } catch { trouble = trouble ?? error } }
        // Only folders the app knew about can have been deleted there.
        let kept = Set(m.folders.map(\.id)), gone = folderList.filter { f in !kept.contains(f.id) && shown.contains { $0.id == f.id } }
        func arrange() {
            var todo = m.folders, moved = true
            while moved, !todo.isEmpty {
                moved = false
                for f in todo where f.parentID == nil || !todo.contains(where: { $0.id == f.parentID }) {
                    todo.removeAll { $0.id == f.id }; moved = true
                    attempt {
                        let dir = folderPath(f.parentID)
                        guard let old = folderList.first(where: { $0.id == f.id }) else {
                            let p = unique(dir, Self.clean(f.name), ext: "")
                            try fm.createDirectory(at: disk(p), withIntermediateDirectories: true)
                            folderList.append(SavedFolder(id: f.id, path: p, inode: info(disk(p))?.st_ino)); foldersChanged = true; generation += 1
                            return
                        }
                        let want = VaultIndex.join(dir, VaultIndex.name(old.path) == f.name ? f.name : Self.clean(f.name))
                        if want == old.path || dir == old.path || dir.hasPrefix(old.path + "/") { return }
                        let to = unique(dir, VaultIndex.name(want), ext: "", own: old.path)
                        if to != old.path { try relocate(old.path, to) }
                    }
                }
            }
        }
        // Subfolders leave a deleted folder first. One of them may then take over its name.
        arrange()
        for f in gone.sorted(by: { $0.path.utf8.count > $1.path.utf8.count }) { attempt { try deleteFolder(f.id) } }
        if !gone.isEmpty { arrange() }
        m.folders = folders(keeping: m.folders)
        shown = m.folders
        try super.save(m)
        try saveState()
        if let trouble { say(trouble.localizedDescription, error: true) }
        return m
    }

    /// Files in a folder that Kami doesn't show, which keep it from being deleted.
    public func holdsOtherFiles(_ id: UUID) -> Bool {
        guard let p = folderList.first(where: { $0.id == id })?.path, let c = try? fm.contentsOfDirectory(atPath: disk(p).path) else { return false }
        return c.contains { n in n != ".DS_Store" && ids[(p + "/" + n).lowercased()].map(isWaiting) != false && !folderList.contains { $0.path == p + "/" + n } }
    }
    private func deleteFolder(_ id: UUID) throws {
        guard let f = folderList.first(where: { $0.id == id }) else { return }
        let u = disk(f.path), left = try fm.contentsOfDirectory(atPath: u.path).filter { $0 != ".DS_Store" }
        guard left.isEmpty else { throw WorkspaceError.folderInUse(VaultIndex.name(f.path)) }
        try? fm.removeItem(at: u.appendingPathComponent(".DS_Store"))
        guard rmdir(u.path) == 0 else { throw WorkspaceError.io(VaultIndex.name(f.path), errno) }
        folderList.removeAll { $0.id == id }; foldersChanged = true; generation += 1
    }

    // MARK: Trash

    /// Moves a note to the macOS Trash. An exact copy stays with Kami, for restoring it from Kami's own Trash.
    public func trash(_ id: UUID) throws {
        guard let e = entries[id], e.trashed == nil else { return }
        guard let (bytes, _) = try current(e) else { return }
        if bytes != e.note.data, let t = VaultCodec.decode(bytes) { render(e, t) }
        let copy = trashURL(id)
        try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: copy, options: .atomic)
        guard try Data(contentsOf: copy) == bytes else { throw WorkspaceError.copyMismatch }
        do { try trashFile(disk(e.path)) } catch let x as CocoaError where x.code == .featureUnsupported { try fm.removeItem(at: disk(e.path)) } // no Trash on this drive
        let before = index, had = Dictionary(live.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        e.trashed = Date(); refreshDoc(e); changed.insert(id)
        rebuild()
        showLinks(before, had, except: [])
        try saveState()
    }

    /// Puts a deleted note back, byte by byte, where it was.
    public func restore(_ id: UUID) throws {
        guard let e = entries[id], e.trashed != nil else { return }
        try checkRoot()
        let bytes = try Data(contentsOf: trashURL(id)), path = unique(VaultIndex.dir(e.path), VaultIndex.name(VaultIndex.stem(e.path)))
        _ = try create(bytes, at: path)
        try? fm.setAttributes([.creationDate: e.doc.created, .modificationDate: e.doc.modified], ofItemAtPath: disk(path).path)
        let before = index, had = Dictionary(live.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        e.trashed = nil; e.path = path; e.stamp = info(disk(path)).map(Stamp.init)
        if let s = scan() { matchFolders(s) }
        rebuild(); refreshDoc(e); changed.insert(id)
        showLinks(before, had, except: [])
        try? fm.removeItem(at: trashURL(id))
        try saveState()
    }

    public override func deletePermanently(_ id: UUID) throws {
        guard let e = entries[id] else { if let t = boards[id]?.title, !t.isEmpty { lost[id] = Self.clean(t) + ".md" }; boards[id] = nil; try super.deletePermanently(id); rebuild(); return }
        guard e.trashed != nil else { return try trash(id) } // never deletes a note that is still in the vault
        try fm.removeItem(at: trashURL(id))
        try? fm.removeItem(at: history.appendingPathComponent(id.uuidString))
        try? fm.removeItem(at: indexURL(id))
        lost[id] = entries[id]?.path; entries[id] = nil
        try saveState()
    }

    // MARK: New notes from files

    /// Copies a note's file as it is.
    public func duplicate(_ id: UUID) throws -> Doc? {
        guard let e = entries[id], e.trashed == nil, let (bytes, _) = try current(e) else { return nil }
        return try add(bytes, at: unique(VaultIndex.dir(e.path), VaultIndex.name(VaultIndex.stem(e.path)), " copy")) { $0.icon = e.doc.icon; $0.style = e.doc.style }
    }
    /// Makes a note of a text file from outside the vault, byte by byte.
    public func importNote(_ source: URL, to folder: UUID?, style: PageStyle = PageStyle()) throws -> Doc? {
        try add(Data(contentsOf: source), at: unique(folderPath(folder), Self.clean(source.deletingPathExtension().lastPathComponent))) { $0.style = style }
    }
    private func add(_ data: Data, at path: String, _ f: (inout Doc) -> Void = { _ in }) throws -> Doc? {
        guard let t = VaultCodec.decode(data) else { throw WorkspaceError.unreadable(VaultIndex.name(path)) }
        let e = Entry(UUID(), path, Doc())
        e.stamp = try create(data, at: path)
        f(&e.doc); entries[e.id] = e
        if !VaultIndex.dir(path).isEmpty, folderID(VaultIndex.dir(path)) == nil, let s = scan() { matchFolders(s) }
        let before = index, had = Dictionary(live.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        rebuild()
        e.set(VaultCodec.parse(t, names(path))); refreshDoc(e); changed.insert(e.id)
        showLinks(before, had, except: [e.id])
        return e.doc
    }

    private func json(_ name: String) -> [String: Any] {
        (try? Data(contentsOf: disk(".obsidian/" + name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    private func loadSettings() {
        let old = daily
        daily = DailyNotes(json("daily-notes.json"))
        if old.folder == daily.folder, old.format == daily.format { return }
        for e in live where !e.waiting && e.doc.daily != daily.day(e.path) { refreshDoc(e); changed.insert(e.id) }
    }

    /// Opens or creates the daily note of a day, as Obsidian would.
    public func dailyNote(_ date: Date, now: Date = Date()) throws -> Doc? {
        loadSettings()
        let path = daily.path(date)
        guard VaultIndex.normal("", path) == path, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { throw WorkspaceError.io(path, EINVAL) }
        if let id = ids[path.lowercased()], let e = entries[id] { if e.waiting { throw WorkspaceError.notDownloaded(VaultIndex.name(path)) }; return e.doc }
        var text = ""
        if !daily.template.isEmpty {
            let t = VaultIndex.isNote(daily.template) ? daily.template : daily.template + ".md"
            if let d = try? Data(contentsOf: disk(t)), let s = VaultCodec.decode(d) { text = Self.fill(s, date, now, title: VaultIndex.name(VaultIndex.stem(path))) }
            else { say("The template “\(daily.template)” for daily notes wasn't found.", error: true) }
        }
        return try add(Data(text.utf8), at: path)
    }
    static func fill(_ s: String, _ date: Date, _ now: Date, title: String) -> String {
        var out = "", rest = s[...]
        while let r = rest.range(of: #"\{\{\s*(date|time|title)\s*(:[^}]*)?\}\}"#, options: [.regularExpression, .caseInsensitive]) {
            let inner = rest[r].dropFirst(2).dropLast(2), cut = inner.firstIndex(of: ":")
            let key = inner[..<(cut ?? inner.endIndex)].trimmingCharacters(in: .whitespaces).lowercased(), format = cut.map { String(inner[inner.index(after: $0)...]) }
            let c = Calendar.current, t = c.dateComponents([.hour, .minute, .second], from: now)
            let when = c.date(bySettingHour: t.hour!, minute: t.minute!, second: t.second!, of: date) ?? date
            out += rest[..<r.lowerBound]
            out += key == "title" ? title : DailyNotes.text(format ?? (key == "date" ? "YYYY-MM-DD" : "HH:mm"), when)
            rest = rest[r.upperBound...]
        }
        return out + rest
    }

    // MARK: Attachments

    /// Resolves a path inside the vault, refusing anything that leads out of it.
    public override func asset(_ name: String) -> URL? {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.isEmpty, !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return nil }
        let u = disk(index.located(name))
        guard let r = Self.real(u.path) ?? Self.real(u.deletingLastPathComponent().path), r == base || r.hasPrefix(base + "/") else { return nil }
        return u
    }

    private func attachmentDir(_ note: UUID?) -> String {
        let s = json("app.json")["attachmentFolderPath"] as? String ?? "/", dir = note.flatMap { entries[$0] }.map { VaultIndex.dir($0.path) } ?? ""
        let p = s == "." || s == "./" ? dir : s.hasPrefix("./") ? VaultIndex.normal(dir, s) ?? "" : VaultIndex.normal("", s) ?? ""
        return p.split(separator: "/").contains { $0.hasPrefix(".") } ? "" : p
    }
    private func place(_ file: String, _ note: UUID?) -> String {
        let n = file as NSString, ext = n.pathExtension
        return unique(attachmentDir(note), Self.clean(n.deletingPathExtension), ext: ext.isEmpty ? "" : "." + ext)
    }
    public override func importAsset(_ source: URL, for note: UUID? = nil) throws -> String {
        try checkRoot()
        // A file that is already in the vault is used where it is.
        if let r = Self.real(source.path), r.hasPrefix(base + "/") { let p = String(r.dropFirst(base.count + 1)); if index.has(p), asset(p) != nil { return p } }
        let p = place(source.lastPathComponent, note), u = disk(p)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: u)
        return added(p)
    }
    public override func importAsset(_ data: Data, ext: String, for note: UUID? = nil) throws -> String {
        let f = "Pasted image " + DailyNotes.text("YYYYMMDDHHmmss", Date()) + (ext.isEmpty ? "" : "." + ext.lowercased())
        let p = place(f, note)
        _ = try create(data, at: p)
        return added(p)
    }
    private func added(_ p: String) -> String {
        files.append(p)
        if !VaultIndex.dir(p).isEmpty, folderID(VaultIndex.dir(p)) == nil, let s = scan() { matchFolders(s) }
        rebuild()
        return p
    }

    /// Path of the file or id of the page a Markdown link in a note leads to.
    public func resolve(_ link: String, from note: UUID?) -> (page: UUID?, file: URL?) {
        let dir = note.flatMap { entries[$0] }.map { VaultIndex.dir($0.path) } ?? ""
        let path = link.range(of: "#").map { String(link[..<$0.lowerBound]) } ?? link, t = path.removingPercentEncoding ?? path
        guard !VaultCodec.isExternal(t), let p = index.any(t, from: dir, wiki: false) else { return (nil, nil) }
        if VaultIndex.isNote(p) { return (ids[p.lowercased()], nil) }
        return (nil, asset(p))
    }

    // MARK: Never for a vault

    public override func copy(to destination: URL) throws { throw WorkspaceError.vaultStays }
    public override func trashFiles() throws { throw WorkspaceError.vaultStays }
}

/// Reports changes below a folder, at most once a second.
public final class VaultWatcher {
    private var stream: FSEventStreamRef?
    private final class Box { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }

    public init?(_ root: URL, _ changed: @escaping () -> Void) {
        let box = Unmanaged.passRetained(Box(changed))
        var c = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: { Unmanaged<Box>.fromOpaque($0!).release() }, copyDescription: nil)
        let f: FSEventStreamCallback = { _, info, n, paths, _, _ in
            let p = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Obsidian saves its own window layout all the time.
            if p.count == n, p.allSatisfy({ $0.contains("/.obsidian/") || $0.contains("/.trash/") || $0.contains("/.git/") }) { return }
            Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().f()
        }
        guard let s = FSEventStreamCreate(nil, f, &c, [VaultStore.real(root.path) ?? root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
                                          UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)) else { box.release(); return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}
