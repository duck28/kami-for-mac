import Foundation

// MARK: Blocks

public enum BlockKind: String, Codable, CaseIterable, Sendable {
    case text, h1, h2, h3, bullet, numbered, toggle, task, quote, callout, code
    case divider, image, file, bookmark, table, page

    /// Kinds whose content is edited in a text view.
    public var isTextual: Bool {
        switch self {
        case .divider, .image, .file, .bookmark, .table, .page: return false
        default: return true
        }
    }
    /// Kinds that continue with the same kind after Return.
    public var continues: Bool { [.bullet, .numbered, .task].contains(self) }
}

public enum TaskState: String, Codable, CaseIterable, Sendable { case todo, doing, done, cancelled }

public enum RepeatRule: String, Codable, CaseIterable, Sendable {
    case daily, weekdays, weekly, monthly, yearly

    public func next(after date: Date, calendar: Calendar = .current) -> Date {
        func add(_ c: Calendar.Component, _ n: Int) -> Date { calendar.date(byAdding: c, value: n, to: date) ?? date }
        switch self {
        case .daily: return add(.day, 1)
        case .weekly: return add(.day, 7)
        case .monthly: return add(.month, 1)
        case .yearly: return add(.year, 1)
        case .weekdays:
            var d = add(.day, 1)
            while calendar.isDateInWeekend(d) { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
            return d
        }
    }
}

public struct TaskInfo: Codable, Equatable, Sendable {
    public var state: TaskState = .todo
    public var schedule: Date?
    public var deadline: Date?
    public var reminder: Date?
    public var repeats: RepeatRule?
    public var completedAt: Date?
    public init() {}

    /// Completes the task. A repeating task moves to its next date instead of closing.
    public mutating func complete(now: Date = Date(), calendar: Calendar = .current) {
        guard let rule = repeats else { state = .done; completedAt = now; return }
        let today = calendar.startOfDay(for: now)
        let base = schedule ?? deadline ?? today
        var next = rule.next(after: base, calendar: calendar)
        while next < today { next = rule.next(after: next, calendar: calendar) }
        let shift = next.timeIntervalSince(base)
        if let d = deadline, schedule != nil { deadline = d.addingTimeInterval(shift) } else if deadline != nil { deadline = next }
        if schedule != nil || deadline == nil { schedule = next }
        if let r = reminder { reminder = r.addingTimeInterval(shift) }
        state = .todo
        completedAt = now
    }
}

public struct Block: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: BlockKind
    /// Inline Markdown source.
    public var text: String
    public var indent: Int
    public var collapsed: Bool
    public var task: TaskInfo?
    public var language: String?
    public var table: [[String]]?
    public var asset: String?
    public var url: String?
    public var ref: UUID?
    public var tint: String?
    public var width: Double?

    public init(_ kind: BlockKind = .text, _ text: String = "", indent: Int = 0) {
        id = UUID(); self.kind = kind; self.text = text; self.indent = indent; collapsed = false
        if kind == .task { task = TaskInfo() }
        if kind == .table { table = [["", ""], ["", ""]] }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = BlockKind(rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? "text") ?? .text
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        indent = max(0, try c.decodeIfPresent(Int.self, forKey: .indent) ?? 0)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        task = try c.decodeIfPresent(TaskInfo.self, forKey: .task)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        table = try c.decodeIfPresent([[String]].self, forKey: .table)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        ref = try c.decodeIfPresent(UUID.self, forKey: .ref)
        tint = try c.decodeIfPresent(String.self, forKey: .tint)
        width = try c.decodeIfPresent(Double.self, forKey: .width)
        if kind == .task, task == nil { task = TaskInfo() }
    }

    public mutating func turn(into new: BlockKind) {
        if new != kind { language = nil }
        kind = new
        if new == .task, task == nil { task = TaskInfo() }
        if new != .task { task = nil }
        if new == .table, table == nil { table = [[text, ""], ["", ""]]; text = "" }
    }
}

public extension [Block] {
    /// Brings these blocks, kept for undo, up to date with a change made elsewhere from `old` to `new`. Undoing them
    /// then takes back only what was done here.
    func rebased(from old: [Block], to new: [Block]) -> [Block] {
        func byID(_ l: [Block]) -> [UUID: Block] { Dictionary(l.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        let was = byID(old), now = byID(new), mine = Set(map(\.id))
        var out = compactMap { b -> Block? in
            guard let w = was[b.id] else { return b }
            guard let n = now[b.id] else { return b == w ? nil : b }
            return n == w ? b : n
        }
        var before: UUID?, have = Set(out.map(\.id))
        for b in new {
            if was[b.id] == nil, !mine.contains(b.id), have.insert(b.id).inserted { out.insert(b, at: before.flatMap { p in out.firstIndex { $0.id == p } }.map { $0 + 1 } ?? 0) }
            if have.contains(b.id) { before = b.id }
        }
        return out
    }
}

// MARK: Page style

public enum PageFont: String, Codable, CaseIterable, Sendable { case system, serif, rounded, mono }
public enum CoverPattern: String, Codable, CaseIterable, Sendable { case none, folds, ripples, grid, dunes, dots }
public enum CardLook: String, Codable, CaseIterable, Sendable { case plain, tinted, bordered, bold }
public enum DividerLook: String, Codable, CaseIterable, Sendable { case line, dots, wave, space }

public struct PageStyle: Codable, Hashable, Sendable {
    public var accent = "3A5488"
    public var paper = "FFFFFF"
    public var paperDark = "1D1F24"
    public var font = PageFont.system
    public var cover = CoverPattern.none
    public var card = CardLook.tinted
    public var divider = DividerLook.line
    public var wide = false
    public init() {}
    public init(accent: String, paper: String, dark: String, font: PageFont = .system, cover: CoverPattern = .none,
                card: CardLook = .tinted, divider: DividerLook = .line) {
        self.accent = accent; self.paper = paper; paperDark = dark; self.font = font
        self.cover = cover; self.card = card; self.divider = divider
    }
}

public struct SavedStyle: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var style: PageStyle
    public init(name: String, style: PageStyle) { self.name = name; self.style = style }
}

// MARK: Whiteboard

public enum BoardItemKind: String, Codable, CaseIterable, Sendable { case sticky, text, rect, ellipse, ink, connector, image, page }

public struct BoardItem: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var kind: BoardItemKind
    public var x: Double, y: Double, w: Double, h: Double
    public var text = ""
    public var color: String
    public var points: [[Double]] = []
    public var from: UUID?
    public var to: UUID?
    public var ref: UUID?
    public var asset: String?
    public init(_ kind: BoardItemKind, x: Double, y: Double, w: Double = 180, h: Double = 120, color: String = "F3D98B") {
        self.kind = kind; self.x = x; self.y = y; self.w = w; self.h = h; self.color = color
    }
}

// MARK: Collections

public enum PropertyType: String, Codable, CaseIterable, Sendable { case text, number, select, date, checkbox, url }

public struct Property: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var type: PropertyType
    public var options: [String] = []
    public init(_ name: String, _ type: PropertyType, options: [String] = []) { self.name = name; self.type = type; self.options = options }
}

public struct CollectionItem: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    /// Property id -> value. Dates are ISO days, checkboxes "true".
    public var values: [String: String] = [:]
    public var docID: UUID?
    public init(title: String = "") { self.title = title }
    public func value(_ p: Property) -> String { values[p.id.uuidString] ?? "" }
}

public enum CollectionLayout: String, Codable, CaseIterable, Sendable { case table, board, gallery, list }

public struct CollectionData: Codable, Equatable, Sendable {
    public var properties: [Property]
    public var items: [CollectionItem] = []
    public var layout = CollectionLayout.table
    public var groupBy: UUID?
    public var sortBy: UUID?
    public var ascending = true
    public var filterBy: UUID?
    public var filterText = ""

    public init() {
        let status = Property("Status", .select, options: ["Not started", "In progress", "Done"])
        properties = [status, Property("Date", .date)]
        groupBy = status.id
    }

    public var visibleItems: [CollectionItem] {
        var out = items
        if !filterText.isEmpty {
            out = out.filter { item in
                if let f = filterBy, let p = properties.first(where: { $0.id == f }) {
                    return item.value(p).localizedCaseInsensitiveContains(filterText)
                }
                return item.title.localizedCaseInsensitiveContains(filterText)
                    || item.values.values.contains { $0.localizedCaseInsensitiveContains(filterText) }
            }
        }
        if let s = sortBy {
            let p = properties.first { $0.id == s }
            func key(_ i: CollectionItem) -> String { p.map { i.value($0) } ?? i.title }
            out.sort { a, b in
                let (x, y) = (key(a), key(b))
                if x.isEmpty != y.isEmpty { return y.isEmpty } // empty values always last
                let less: Bool
                if p?.type == .number { less = (Double(x) ?? 0) < (Double(y) ?? 0) }
                else { less = x.localizedStandardCompare(y) == .orderedAscending }
                return x == y ? false : (ascending ? less : !less)
            }
        }
        return out
    }
}

// MARK: Documents and workspace

public enum DocKind: String, Codable, Sendable { case note, whiteboard, collection }

public struct Doc: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var kind = DocKind.note
    public var title = ""
    public var icon: String?
    public var blocks: [Block] = []
    public var board: [BoardItem]?
    public var collection: CollectionData?
    public var folderID: UUID?
    public var parentID: UUID?
    public var tags: [String] = []
    public var starred = false
    public var isTemplate = false
    /// "yyyy-MM-dd" for daily notes.
    public var daily: String?
    public var style = PageStyle()
    public var created = Date()
    public var modified = Date()
    public var trashedAt: Date?

    public init(title: String = "", kind: DocKind = .note, blocks: [Block] = [Block()]) {
        self.title = title; self.kind = kind; self.blocks = blocks
        if kind == .whiteboard { board = [] }
        if kind == .collection { collection = CollectionData() }
    }

    /// Combines edits made in the app since `base` with a version that was changed elsewhere.
    public static func merge(base: Doc, local: Doc, new: Doc) -> Doc {
        var d = new
        func keep<T: Equatable>(_ k: WritableKeyPath<Doc, T>) { if local[keyPath: k] != base[keyPath: k] { d[keyPath: k] = local[keyPath: k] } }
        keep(\.title); keep(\.icon); keep(\.style); keep(\.starred); keep(\.tags); keep(\.folderID); keep(\.trashedAt)
        keep(\.board); keep(\.collection)
        if local.blocks != base.blocks {
            let was = Dictionary(base.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), now = Dictionary(new.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            d.blocks = local.blocks.map { b in was[b.id] == b ? now[b.id] ?? b : b }
        }
        return d
    }

    public var displayTitle: String { title.isEmpty ? "Untitled" : title }

    /// Searchable text of the whole document.
    public var plainText: String {
        var parts = blocks.map { b -> String in
            if let t = b.table { return t.map { $0.joined(separator: " | ") }.joined(separator: "\n") }
            return InlineMarkdown.plain(b.text)
        }
        parts += (board ?? []).map(\.text)
        for item in collection?.items ?? [] { parts.append(([item.title] + item.values.values.sorted()).joined(separator: " ")) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Documents this one links to, embeds or places on its board.
    public var references: Set<UUID> {
        var out = Set(blocks.compactMap(\.ref)).union((board ?? []).compactMap(\.ref))
        out.formUnion((collection?.items ?? []).compactMap(\.docID))
        for b in blocks where b.text.contains("kami://doc/") {
            for part in b.text.components(separatedBy: "kami://doc/").dropFirst() {
                if let id = UUID(uuidString: String(part.prefix(36))) { out.insert(id) } // a heading may follow
            }
        }
        return out
    }
}

public extension Sequence where Element == Doc {
    /// The daily note of each day. If a day has several, for example from two Macs, every Mac picks the oldest one.
    var dailies: [String: Doc] {
        Dictionary(compactMap { d in d.daily.map { ($0, d) } }, uniquingKeysWith: { a, b in (a.created, a.id.uuidString) < (b.created, b.id.uuidString) ? a : b })
    }
}

/// What each page links to, read again only for pages whose content changed. Arrays that nobody touched compare at once.
public struct LinkCache {
    private var known: [UUID: (blocks: [Block], board: [BoardItem]?, collection: CollectionData?, links: Set<UUID>)] = [:]
    public init() {}
    public mutating func references(_ d: Doc) -> Set<UUID> {
        if let k = known[d.id], k.blocks == d.blocks, k.board == d.board, k.collection == d.collection { return k.links }
        let l = d.references
        known[d.id] = (d.blocks, d.board, d.collection, l)
        return l
    }
}

public struct Folder: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var icon = "folder"
    public var parentID: UUID?
    public init(name: String, parentID: UUID? = nil) { self.name = name; self.parentID = parentID }
}

public struct SavedPrompt: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var prompt: String
    public init(name: String, prompt: String) { self.name = name; self.prompt = prompt }
}

public struct WorkspaceMeta: Codable, Equatable, Sendable {
    public var format = 1
    public var name: String
    public var folders: [Folder] = []
    public var styles: [SavedStyle] = []
    public var prompts: [SavedPrompt] = []
    public var defaultStyle = PageStyle()
    public init(name: String) { self.name = name }

    /// Combines local changes with a file that changed on disk since `base` was read.
    public static func merge(base: WorkspaceMeta, local: WorkspaceMeta, disk: WorkspaceMeta) -> WorkspaceMeta {
        func list<T: Identifiable & Equatable>(_ k: KeyPath<WorkspaceMeta, [T]>) -> [T] {
            let b = base[keyPath: k], l = local[keyPath: k]
            let removed = Set(b.map(\.id)).subtracting(l.map(\.id))
            var out = disk[keyPath: k].filter { !removed.contains($0.id) }
            for x in l where !b.contains(x) {
                if let i = out.firstIndex(where: { $0.id == x.id }) { out[i] = x } else { out.append(x) }
            }
            return out
        }
        var out = disk
        out.folders = list(\.folders); out.styles = list(\.styles); out.prompts = list(\.prompts)
        if local.name != base.name { out.name = local.name }
        if local.defaultStyle != base.defaultStyle { out.defaultStyle = local.defaultStyle }
        return out
    }
}

public enum Day {
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    public static func key(_ d: Date) -> String { formatter.string(from: d) }
    public static func date(_ s: String) -> Date? { formatter.date(from: s) }
}
