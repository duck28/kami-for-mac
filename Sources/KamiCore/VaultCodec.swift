import Foundation

/// How links in one note lead to other files of the vault.
public struct VaultNames {
    /// Link target without fragment -> page.
    public var note: (String) -> UUID?
    /// Link target -> path of an attachment. The flag tells a Markdown link from a wikilink.
    public var file: (String, Bool) -> String?
    /// Shortest link target that leads to a page.
    public var link: (UUID) -> String?
    /// Shortest link target that leads to an attachment.
    public var embed: (String) -> String
    public init(note: @escaping (String) -> UUID? = { _ in nil }, file: @escaping (String, Bool) -> String? = { _, _ in nil },
                link: @escaping (UUID) -> String? = { _ in nil }, embed: @escaping (String) -> String = { $0 }) {
        self.note = note; self.file = file; self.link = link; self.embed = embed
    }
}

/// One block, its exact source, and everything between it and the block before it.
struct Segment: Equatable {
    var gap = "", raw = ""
    var block: Block
    var lead = ""
    /// The parts of the source around the text; nil when only the raw source is known.
    var shape: Shape?
    /// Line that ends an unclosed code fence, needed as soon as something follows it.
    var closer: String?
    /// Links and tags in code don't count.
    var isCode = false
    /// The segment as it was read, so that undoing an edit brings back its exact source. Holds one element at most.
    var first: [Segment] = []
}
/// What left a note since it was opened, so that undo and paste can bring back the exact source.
struct Memory {
    struct Pair: Hashable { let a: UUID?, kindA: BlockKind?, indentA: Int, b: UUID, kindB: BlockKind, indentB: Int }
    var segs: [UUID: Segment] = [:], gaps: [Pair: String] = [:]
    static func pair(_ a: Block?, _ b: Block) -> Pair { Pair(a: a?.id, kindA: a?.kind, indentA: a?.indent ?? 0, b: b.id, kindB: b.kind, indentB: b.indent) }
    mutating func remember(_ old: VaultNote, now: VaultNote) {
        let ids = Set(now.segs.map(\.block.id))
        for (i, s) in old.segs.enumerated() {
            if !ids.contains(s.block.id) { segs[s.block.id] = s }
            let k = Self.pair(i > 0 ? old.segs[i - 1].block : nil, s.block)
            if gaps[k] == nil { gaps[k] = s.gap }
        }
    }
}
struct Shape: Equatable { var pre = "", leads: [String] = [], post = "", source = "" }

public struct VaultNote: Equatable {
    var bom = false, front = "", segs: [Segment] = [], tail = "", eol = "\n"
    public init() {}
    public var text: String { (bom ? "\u{FEFF}" : "") + front + segs.reduce(into: "") { $0 += $1.gap; $0 += $1.raw } + tail }
    public var data: Data { Data(text.utf8) }
    public var blocks: [Block] { segs.map(\.block) }
}

struct SourceLine {
    let text: String, eol: String, lead: String, rest: String, col: Int
    var blank: Bool { rest.isEmpty }
}

/// Reads and writes the Markdown of Obsidian. Text the editor can't show stays in the file exactly as it is.
public enum VaultCodec {
    /// Language of code blocks that hold verbatim source instead of code.
    public static let verbatim = "obsidian"
    static let limit = 1_000_000
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "svg", "tiff", "tif", "avif"]

    /// Text of a file, or nil if it isn't valid UTF-8 and so couldn't be written back unchanged.
    public static func decode(_ data: Data) -> String? {
        let s = String(decoding: data, as: UTF8.self)
        return s.utf8.count == data.count && s.utf8.elementsEqual(data) ? s : nil
    }

    // MARK: Lines

    static func lines(_ s: String) -> [SourceLine] {
        var s = s, out: [SourceLine] = []
        s.withUTF8 { b in
            func str(_ a: Int, _ z: Int) -> String { String(decoding: UnsafeBufferPointer(rebasing: b[a..<z]), as: UTF8.self) }
            var start = 0
            while start < b.count {
                var e = start
                while e < b.count, b[e] != 10 { e += 1 }
                let end = min(e + 1, b.count), stop = e < b.count && e > start && b[e - 1] == 13 ? e - 1 : e
                var k = start, col = 0
                while k < stop, b[k] == 32 || b[k] == 9 { col += b[k] == 9 ? 4 - col % 4 : 1; k += 1 }
                out.append(SourceLine(text: str(start, stop), eol: str(stop, end), lead: str(start, k), rest: str(k, stop), col: col))
                start = end
            }
        }
        return out
    }
    static func column(_ lead: String) -> Int { lead.utf8.reduce(0) { $1 == 9 ? $0 + 4 - $0 % 4 : $0 + 1 } }
    static func newlines(_ s: String) -> Int { s.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
    private static func isSpace(_ s: some StringProtocol) -> Bool { s.utf8.allSatisfy { $0 == 32 || $0 == 9 } }
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
    /// Splits text of the editor, where a line may also end with a carriage return.
    static func rows(_ s: String) -> [String] { let l = lines(s); return l.map(\.text) + (l.isEmpty || l.last!.eol != "" ? [""] : []) }

    // MARK: Line kinds

    struct Item { var mark: String, space: String, box: Character?, after: String, body: String }
    static func item(_ r: String) -> Item? {
        let u = r.utf8
        guard let c = u.first else { return nil }
        var i = u.startIndex
        if c == 45 || c == 42 || c == 43 { i = u.index(after: i) } else if (48...57).contains(c) {
            var n = 0
            while i < u.endIndex, (48...57).contains(u[i]) { i = u.index(after: i); n += 1 }
            guard n < 10, i < u.endIndex, u[i] == 46 || u[i] == 41 else { return nil }
            i = u.index(after: i)
        } else { return nil }
        let mark = String(r[..<i])
        if i == u.endIndex { return Item(mark: mark, space: "", box: nil, after: "", body: "") }
        guard u[i] == 32 || u[i] == 9 else { return nil }
        var j = i
        while j < u.endIndex, u[j] == 32 || u[j] == 9 { j = u.index(after: j) }
        let space = String(r[i..<j]), body = r[j...]
        if body.first == "[", let box = body.dropFirst().first, body.dropFirst(2).first == "]", box != "\n" {
            let rest = body.dropFirst(3), after = rest.utf8.prefix { $0 == 32 || $0 == 9 }
            if rest.isEmpty || !after.isEmpty { return Item(mark: mark, space: space, box: box, after: String(after) ?? "", body: String(rest.utf8.dropFirst(after.count)) ?? "") }
        }
        return Item(mark: mark, space: space, box: nil, after: "", body: String(body))
    }

    static func isRule(_ r: String) -> Bool {
        guard let c = r.utf8.first, c == 45 || c == 42 || c == 95 else { return false }
        var n = 0
        for x in r.utf8 { if x == c { n += 1 } else if x != 32 && x != 9 { return false } }
        return n >= 3
    }
    struct Fence { var char: UInt8, count: Int, info: String }
    static func fence(_ r: String) -> Fence? {
        guard let c = r.utf8.first, c == 96 || c == 126 else { return nil }
        let n = r.utf8.prefix { $0 == c }.count
        guard n >= 3 else { return nil }
        let info = String(r.dropFirst(n))
        return c == 96 && info.contains("`") ? nil : Fence(char: c, count: n, info: info)
    }
    static func closes(_ r: String, _ f: Fence) -> Bool {
        let n = r.utf8.prefix { $0 == f.char }.count
        return n >= f.count && r.utf8.dropFirst(n).allSatisfy { $0 == 32 || $0 == 9 }
    }
    static func heading(_ r: String) -> (level: Int, pre: String, body: String)? {
        let n = r.utf8.prefix { $0 == 35 }.count
        guard (1...6).contains(n) else { return nil }
        let rest = r.utf8.dropFirst(n)
        guard let c = rest.first else { return (n, r, "") }
        guard c == 32 || c == 9 else { return nil }
        let s = n + rest.prefix { $0 == 32 || $0 == 9 }.count
        return (n, String(r.utf8.prefix(s))!, String(r.utf8.dropFirst(s))!)
    }
    private static let blockTags: Set<String> = ["address", "article", "aside", "blockquote", "body", "center", "details", "dialog", "dd", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul"]
    /// Kind of HTML block that starts here: the text that ends it, or "" for a blank line.
    static func html(_ r: String, alone: Bool) -> String? {
        guard r.utf8.first == 60, r.utf8.count > 1 else { return nil }
        if r.hasPrefix("<!--") { return "-->" }
        if r.hasPrefix("<?") { return "?>" }
        if r.hasPrefix("<!") { return ">" }
        let s = r.dropFirst(), closing = s.first == "/", name = (closing ? s.dropFirst() : s).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.lowercased()
        guard !name.isEmpty else { return nil }
        let next = (closing ? s.dropFirst() : s).dropFirst(name.count).first
        guard next == nil || next == " " || next == "\t" || next == ">" || next == "/" else { return nil }
        if !closing, ["script", "pre", "style", "textarea"].contains(name) { return "</" + name }
        if blockTags.contains(name) { return "" }
        return alone && trimmed(r).hasSuffix(">") && r.filter({ $0 == ">" }).count == 1 ? "" : nil
    }
    static func footnote(_ r: String) -> Bool { r.hasPrefix("[^") && r.range(of: "]:").map { !r[..<$0.lowerBound].dropFirst(2).contains(where: { $0 == "]" || $0 == " " }) } == true }
    static func reference(_ r: String) -> Bool {
        guard r.utf8.first == 91, !r.hasPrefix("[^"), !r.hasPrefix("[["), let m = r.range(of: "]:") else { return false }
        let label = r[..<m.lowerBound].dropFirst(), rest = r[m.upperBound...]
        return !label.isEmpty && !label.contains("[") && !label.contains("]") && !trimmed(String(rest)).isEmpty
    }

    /// Takes a trailing " ^block-id" and spaces off a line.
    static func splitPost(_ s: String) -> (String, String) {
        let u = s.utf8
        var e = u.endIndex
        while e > u.startIndex, let p = Optional(u.index(before: e)), u[p] == 32 || u[p] == 9 { e = p }
        var k = e
        while k > u.startIndex, let p = Optional(u.index(before: k)), (48...57).contains(u[p]) || (65...90).contains(u[p]) || (97...122).contains(u[p]) || u[p] == 45 { k = p }
        if k < e, k > u.startIndex, u[u.index(before: k)] == 94 {
            var c = u.index(before: k)
            if c > u.startIndex, [32, 9].contains(u[u.index(before: c)]) {
                while c > u.startIndex, [32, 9].contains(u[u.index(before: c)]) { c = u.index(before: c) }
                if c > u.startIndex { return (String(s[..<c]), String(s[c...])) }
            }
        }
        return (String(s[..<e]), String(s[e...]))
    }

    // MARK: Tables

    struct Row { var open = false, cells: [String] = [], close = false }
    static func row(_ r: String) -> Row {
        var out = Row(), cur: [UInt8] = [], cells: [[UInt8]] = [], esc = false
        let b = Array(trimmed(r).utf8)
        for (i, c) in b.enumerated() {
            if c == 124, !esc {
                if i == 0 { out.open = true; continue }
                cells.append(cur); cur = []
                if i == b.count - 1 { out.close = true }
                continue
            }
            esc = c == 92 && !esc
            cur.append(c)
        }
        if !out.close { cells.append(cur) }
        out.cells = cells.map { String(decoding: $0, as: UTF8.self) }
        return out
    }
    static func value(_ cell: String) -> String { trimmed(cell).replacingOccurrences(of: "\\|", with: "|") }
    static func isSeparator(_ r: String) -> Bool {
        guard r.utf8.contains(45), r.utf8.allSatisfy({ [45, 58, 124, 32, 9].contains($0) }) else { return false }
        return row(r).cells.allSatisfy { let t = trimmed($0); let d = t.drop { $0 == ":" }; return !d.isEmpty && d.first == "-" && t.filter { $0 == ":" }.count <= 2 && !t.contains(" ") }
    }
    static func isTable(_ head: String, _ sep: String) -> Bool {
        guard head.utf8.contains(124), let c = sep.utf8.first, c == 124 || c == 45 || c == 58, isSeparator(sep) else { return false }
        return row(head).cells.count == row(sep).cells.count
    }

    // MARK: Links

    struct Link {
        var range: Range<Int>, wiki: Bool, embed: Bool
        /// Decoded target without fragment, and where the whole destination stands in the text.
        var target: String, fragment: String?, alias: String?, dest: Range<Int>
        /// A pipe in a table is escaped.
        var escaped = false, angled = false
    }

    /// Finds wikilinks and Markdown links, skipping code. Ranges count UTF-8 bytes.
    static func links(_ s: String) -> [Link] {
        guard s.contains("[[") || s.contains("](") else { return [] }
        let b = Array(s.utf8), n = b.count
        var out: [Link] = [], i = 0, lineStart = true, fence: (UInt8, Int)?
        func str(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }
        while i < n {
            if lineStart {
                lineStart = false
                var k = i
                while k < n, b[k] == 32 || b[k] == 9 || b[k] == 62 { k += 1 }
                if k < n, b[k] == 96 || b[k] == 126 {
                    let c = b[k]; var e = k
                    while e < n, b[e] == c { e += 1 }
                    var z = e, tick = false, plain = true
                    while z < n, b[z] != 10 { if b[z] == 96 { tick = true }; if ![32, 9, 13].contains(b[z]) { plain = false }; z += 1 }
                    if let f = fence { if c == f.0, e - k >= f.1, plain { fence = nil } } else if e - k >= 3, !(c == 96 && tick) { fence = (c, e - k) } else { z = i }
                    if z > i { i = z; continue }
                }
                if fence != nil { while i < n, b[i] != 10 { i += 1 }; if i >= n { break } }
            }
            let c = b[i]
            if c == 10 { lineStart = true; i += 1; continue }
            if c == 92 { i += i + 1 < n && b[i + 1] == 10 ? 1 : 2; continue }
            if c == 96 {
                var e = i
                while e < n, b[e] == 96 { e += 1 }
                var k = e, hit = false
                while k < n {
                    if b[k] != 96 { if b[k] == 10, k + 1 < n, b[k + 1] == 10 { break }; k += 1; continue }
                    var z = k
                    while z < n, b[z] == 96 { z += 1 }
                    if z - k == e - i { i = z; hit = true; break }
                    k = z
                }
                if !hit { i = e }
                continue
            }
            guard c == 91 else { i += 1; continue }
            let embed = i > 0 && b[i - 1] == 33 && !(i > 1 && b[i - 2] == 92)
            if i + 1 < n, b[i + 1] == 91 {
                var k = i + 2, pipe: Int?, hash: Int?, end: Int?
                while k + 1 < n, b[k] != 10 {
                    if b[k] == 91, b[k + 1] == 91 { break }
                    if b[k] == 93, b[k + 1] == 93 { end = k; break }
                    if b[k] == 124, pipe == nil { pipe = k } else if b[k] == 35, hash == nil, pipe == nil { hash = k }
                    k += 1
                }
                guard let end else { i += 2; continue }
                let esc = pipe.map { b[$0 - 1] == 92 } ?? false, stop = pipe.map { esc ? $0 - 1 : $0 } ?? end
                out.append(Link(range: (embed ? i - 1 : i)..<(end + 2), wiki: true, embed: embed, target: trimmed(str((i + 2)..<(hash ?? stop))),
                                fragment: hash.map { str(($0 + 1)..<max($0 + 1, stop)) }, alias: pipe.map { str(($0 + 1)..<end) }, dest: (i + 2)..<stop, escaped: esc))
                i = end + 2; continue
            }
            // [label](destination "title")
            var k = i + 1, depth = 1
            while k < n, depth > 0 {
                if b[k] == 92 { k += 2; continue }
                if b[k] == 10, k + 1 < n, b[k + 1] == 10 { break }
                if b[k] == 91 { depth += 1 } else if b[k] == 93 { depth -= 1 }
                k += 1
            }
            guard depth == 0, k < n, b[k] == 40 else { i += 1; continue }
            let label = (i + 1)..<(k - 1)
            var d = k + 1
            while d < n, b[d] == 32 { d += 1 }
            let angled = d < n && b[d] == 60
            if angled { d += 1 }
            var e = d, open = 0
            while e < n, b[e] != 10 {
                if angled ? b[e] == 62 : b[e] == 32 { break }
                if !angled { if b[e] == 40 { open += 1 } else if b[e] == 41 { if open == 0 { break }; open -= 1 } }
                e += 1
            }
            var z = angled ? e + 1 : e
            if z < n, b[z] == 32 { while z < n, b[z] != 41, b[z] != 10 { z += 1 } }
            guard e < n, z < n, b[z] == 41 else { i += 1; continue }
            let dest = str(d..<e)
            if dest.isEmpty || dest.hasPrefix("#") { i = z + 1; continue }
            let cut = dest.range(of: "#"), path = String(dest[..<(cut?.lowerBound ?? dest.endIndex)])
            out.append(Link(range: (embed ? i - 1 : i)..<(z + 1), wiki: false, embed: embed, target: path.removingPercentEncoding ?? path,
                            fragment: cut.map { String(dest[$0.upperBound...]) }, alias: str(label), dest: d..<e, angled: angled))
            i = z + 1
        }
        return out
    }
    static func isExternal(_ target: String) -> Bool { target.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil || target.hasPrefix("//") }
    static let page = "kami://doc/"
    private static let safe = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7F}")).union(CharacterSet(charactersIn: "-_^"))

    private static func replace(_ s: String, _ l: [Link], _ f: (Link, String) -> String?) -> String {
        guard !l.isEmpty else { return s }
        let b = Array(s.utf8)
        var out: [UInt8] = [], at = 0
        for x in l {
            guard let new = f(x, String(decoding: b[x.range], as: UTF8.self)) else { continue }
            out += b[at..<x.range.lowerBound]; out += new.utf8; at = x.range.upperBound
        }
        out += b[at...]
        return String(decoding: out, as: UTF8.self)
    }

    private static func shown(_ l: Link, _ names: VaultNames) -> String? {
        guard l.wiki, !l.embed, !l.target.isEmpty else { return nil }
        let label = l.alias ?? (l.target as NSString).lastPathComponent
        guard !label.isEmpty, !label.contains(where: { "[]\n".contains($0) }), let id = names.note(l.target) else { return nil }
        let frag = l.fragment.flatMap { $0.addingPercentEncoding(withAllowedCharacters: safe) }.map { "#" + $0 } ?? ""
        return "[\(label)](\(page)\(id.uuidString)\(frag))"
    }
    /// Source -> text for the editor.
    static func display(_ s: String, _ names: VaultNames) -> String { replace(s, links(s)) { l, _ in shown(l, names) } }

    /// Text of the editor -> source. Links that were already in `source` keep their exact spelling.
    static func undisplay(_ text: String, source: String = "", _ names: VaultNames) -> String {
        guard text.contains(page) else { return text }
        var known: [String: [String]] = [:]
        let b = Array(source.utf8)
        for l in links(source) {
            let raw = String(decoding: b[l.range], as: UTF8.self)
            known[shown(l, names) ?? raw, default: []].append(raw)
        }
        let out = replace(text, links(text).filter { !$0.wiki && $0.target.hasPrefix(page) }) { l, s in
            let s = l.embed ? String(s.dropFirst()) : s, bang = l.embed ? "!" : ""
            if var k = known[s], !k.isEmpty { let r = k.count > 1 ? k.removeFirst() : k[0]; known[s] = k; return bang + r }
            guard let id = UUID(uuidString: String(l.target.dropFirst(page.count))) else { return bang + (l.alias ?? "") }
            return bang + wiki(id, l.fragment, l.alias ?? "", names)
        }
        return scrub(out, keeping: source, names)
    }
    /// The page may have a new name since the text was shown, but the link in the file can still be the old one.
    private static func wiki(_ id: UUID, _ fragment: String?, _ label: String, _ names: VaultNames) -> String {
        let frag = fragment.map { "#" + ($0.removingPercentEncoding ?? $0) } ?? ""
        // Without a known name, the shown text is the best one there is.
        guard let name = names.link(id) else { return label.isEmpty ? "" : "[[" + label.filter { !"[]".contains($0) } + "]]" }
        return "[[" + name + frag + (label == (name as NSString).lastPathComponent || label.isEmpty ? "" : "|" + label) + "]]"
    }
    private static let address = try! NSRegularExpression(pattern: #"\[([^\[\]\n]*)\]\(kami://doc/([0-9A-Fa-f-]{36})(?:#([^)\s]*))?\)|kami://doc/([0-9A-Fa-f-]{36})(?:#([^)\s`]*))?"#)
    /// Takes the app's own addresses out of places where `links` sees none, such as code. Those that are in the file already stay.
    private static func scrub(_ text: String, keeping source: String, _ names: VaultNames, plain: Bool = false) -> String {
        guard text.contains(page) else { return text }
        let t = text as NSString
        var out = "", at = 0
        for m in address.matches(in: text, range: NSRange(location: 0, length: t.length)) {
            func part(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : t.substring(with: m.range(at: i)) }
            guard !source.contains(t.substring(with: m.range)), let id = (part(2) ?? part(4)).flatMap(UUID.init(uuidString:)), part(1) != nil || names.link(id) != nil else { continue }
            out += t.substring(with: NSRange(location: at, length: m.range.location - at)) + (plain ? part(1) ?? names.link(id).map { ($0 as NSString).lastPathComponent } ?? "" : wiki(id, part(3) ?? part(5), part(1) ?? "", names))
            at = NSMaxRange(m.range)
        }
        return out + t.substring(from: at)
    }
    /// Code and captions show their text as it is, so links in them turn into what the file will hold. `s` is the block's source so far.
    static func settle(_ b: Block, _ s: Segment?, _ names: VaultNames) -> Block {
        guard b.text.contains(page), b.text != s?.block.text || b.kind != s?.block.kind else { return b }
        var b = b
        switch b.kind {
        case .code: b.text = undisplay(b.text, source: s.map { $0.block.kind == .code ? $0.block.text : $0.shape?.source ?? $0.raw } ?? "", names)
        case .image, .file, .bookmark: // no place for a link: its text has to do
            b.text = scrub(replace(b.text, links(b.text).filter { !$0.wiki && $0.target.hasPrefix(page) }) { l, _ in l.alias ?? "" }, keeping: "", names, plain: true)
        default: break
        }
        return b
    }
    static func settle(_ blocks: [Block], _ old: VaultNote, _ mem: Memory, _ names: VaultNames) -> [Block] {
        guard blocks.contains(where: { $0.text.contains(page) && [.code, .image, .file, .bookmark].contains($0.kind) }) else { return blocks }
        let at = Dictionary(old.segs.map { ($0.block.id, $0) }, uniquingKeysWith: { a, _ in a })
        return blocks.map { settle($0, at[$0.id] ?? mem.segs[$0.id], names) }
    }

    // MARK: Tasks

    enum Mark { case due, scheduled, repeats, done, reminder }
    struct TaskPart { var mark: Mark? = nil; var raw: String }
    struct TaskLine { var body: String, parts: [TaskPart]; var others: String { parts.filter { $0.mark == nil }.map(\.raw).joined() } }

    private static let marks: [Unicode.Scalar: Mark] = ["📅": .due, "📆": .due, "🗓": .due, "⏳": .scheduled, "⌛": .scheduled, "🔁": .repeats, "✅": .done, "⏰": .reminder]
    private static let other: Set<Unicode.Scalar> = ["➕", "🛫", "❌", "🔺", "⏫", "🔼", "🔽", "⏬", "🆔", "⛔", "🏁"]
    static let rules: [String: RepeatRule] = ["every day": .daily, "every weekday": .weekdays, "every week": .weekly, "every month": .monthly, "every year": .yearly]
    static func ruleText(_ r: RepeatRule) -> String { rules.first { $0.value == r }!.key }

    static let minute: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()
    private static func day(_ s: String) -> Date? { s.utf8.count == 10 ? Day.date(s).flatMap { Day.key($0) == s ? $0 : nil } : nil }

    /// Splits a task into its text and the dates behind it. Only marks after the text count, as in the Tasks plugin.
    static func task(_ s: String) -> (TaskLine, TaskInfo) {
        var info = TaskInfo()
        let u = Array(s.unicodeScalars)
        guard let first = u.firstIndex(where: { marks[$0] != nil || other.contains($0) }) else { return (TaskLine(body: s, parts: []), info) }
        func str(_ r: Range<Int>) -> String { var v = String.UnicodeScalarView(); v.append(contentsOf: u[r]); return String(v) }
        var cuts: [Int] = []
        for i in first..<u.count where marks[u[i]] != nil || other.contains(u[i]) || u[i].properties.isEmojiPresentation {
            if i > 0, u[i - 1].value == 0x200D { continue }
            var k = i
            while k > 0, u[k - 1] == " " || u[k - 1] == "\t" { k -= 1 }
            cuts.append(k)
        }
        var parts: [TaskPart] = [], from = u.count, seen: Set<Mark> = []
        // From the end, as long as each piece is a mark with a value.
        scan: for (n, a) in cuts.enumerated().reversed() {
            let z = n + 1 < cuts.count ? cuts[n + 1] : u.count
            var k = a
            while u[k] == " " || u[k] == "\t" { k += 1 }
            let sign = u[k]
            var v = k + 1
            if v < z, u[v].value == 0xFE0F { v += 1 }
            let whole = str(v..<z)
            // Tags may stand between the marks.
            let cut = whole.range(of: #"(\s+#\S+)+\s*$"#, options: .regularExpression)?.lowerBound ?? whole.endIndex
            let value = trimmed(String(whole[..<cut])), tags = String(whole[cut...])
            let split = z - tags.unicodeScalars.count
            var piece = [TaskPart(mark: nil, raw: str(a..<z))]
            if let m = marks[sign] {
                var ok = false
                if !seen.contains(m) {
                    switch m {
                    case .due: if let d = day(value) { info.deadline = d; ok = true }
                    case .scheduled: if let d = day(value) { info.schedule = d; ok = true }
                    case .done: if let d = day(value) { info.completedAt = d; ok = true }
                    case .reminder: if let d = minute.date(from: value), minute.string(from: d) == value { info.reminder = d; ok = true }
                    case .repeats: if let r = rules[value.lowercased()] { info.repeats = r; ok = true }
                    }
                }
                if ok { seen.insert(m); piece = [TaskPart(mark: m, raw: str(a..<split))] + (tags.isEmpty ? [] : [TaskPart(mark: nil, raw: tags)]) }
                else if m != .repeats, value.range(of: #"^\d{4}-\d\d-\d\d \S"#, options: .regularExpression) != nil { break scan } // words after a date: still the task's text
            }
            parts = piece + parts
            from = a
        }
        return (TaskLine(body: str(0..<from), parts: parts), info)
    }

    private static func raw(_ m: Mark, _ t: TaskInfo) -> String? {
        switch m {
        case .due: return t.deadline.map { " 📅 " + Day.key($0) }
        case .scheduled: return t.schedule.map { " ⏳ " + Day.key($0) }
        case .repeats: return t.repeats.map { " 🔁 " + ruleText($0) }
        case .done: return t.state == .done ? t.completedAt.map { " ✅ " + Day.key($0) } : nil
        case .reminder: return t.reminder.map { " ⏰ " + minute.string(from: $0) }
        }
    }
    /// Writes a task's first line. Marks whose value didn't change keep their place and spelling.
    static func task(_ text: String, _ t: TaskInfo, old: TaskLine, was: TaskInfo) -> String {
        let others = old.others
        var body = text, parts = old.parts
        if !others.isEmpty { if text.hasSuffix(others) { body = String(text.dropLast(others.count)) } else { parts = parts.filter { $0.mark != nil } } }
        var has: Set<Mark> = []
        var out: [TaskPart] = []
        for p in parts {
            guard let m = p.mark else { out.append(p); continue }
            has.insert(m)
            let same: Bool
            switch m {
            case .due: same = t.deadline.map(Day.key) == was.deadline.map(Day.key)
            case .scheduled: same = t.schedule.map(Day.key) == was.schedule.map(Day.key)
            case .repeats: same = t.repeats == was.repeats
            case .done: same = t.completedAt.map(Day.key) == was.completedAt.map(Day.key)
            case .reminder: same = t.reminder.map(minute.string) == was.reminder.map(minute.string)
            }
            if same { out.append(p) } else if let r = raw(m, t) { out.append(TaskPart(mark: m, raw: r)) }
        }
        // The Tasks plugin reads from the end and stops at a reminder, so that one goes first.
        if !has.contains(.reminder), let r = raw(.reminder, t) { out.insert(TaskPart(mark: .reminder, raw: r), at: 0) }
        for m in [Mark.repeats, .scheduled, .due, .done] where !has.contains(m) { if let r = raw(m, t) { out.append(TaskPart(mark: m, raw: r)) } }
        let tail = out.map(\.raw).joined()
        return body.isEmpty ? String(tail.drop { $0 == " " }) : body + tail
    }
    static func state(_ box: Character) -> TaskState { box == "x" || box == "X" ? .done : box == "/" ? .doing : box == "-" ? .cancelled : .todo }
    static func box(_ s: TaskState) -> Character { switch s { case .todo: return " "; case .doing: return "/"; case .done: return "x"; case .cancelled: return "-" } }

    // MARK: Blocks that stand alone on a line

    private static func size(_ s: String) -> Double? {
        let p = s.split(separator: "x", omittingEmptySubsequences: false)
        guard p.count <= 2, let w = p.first, !w.isEmpty, p.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }), let n = Double(w), n > 0 else { return nil }
        return n
    }
    /// Full page width in points; Kami stores image widths as a share of it.
    static let fullWidth = 680.0
    static func card(_ r: String, _ names: VaultNames) -> (Block, Shape)? {
        guard r.utf8.first == 33 || r.hasPrefix("[[") else { return nil }
        let (body, post) = splitPost(r)
        let l = links(body)
        guard l.count == 1, let x = l.first, x.range == 0..<body.utf8.count else { return nil }
        let shape = Shape(post: post, source: body)
        func image(_ path: String, _ alias: String?) -> Block {
            var b = Block(.image), p = (alias ?? "").replacingOccurrences(of: "\\|", with: "|").components(separatedBy: "|")
            if x.wiki || p.count > 1, let w = p.last.flatMap(size) { b.width = w / fullWidth; p.removeLast() }
            b.text = p.joined(separator: "|"); b.asset = path
            return b
        }
        func isImage(_ p: String) -> Bool { imageTypes.contains((p as NSString).pathExtension.lowercased()) }
        if x.wiki {
            if x.target.isEmpty { return nil }
            if !x.embed {
                guard x.alias == nil, x.fragment == nil, let id = names.note(x.target) else { return nil }
                var b = Block(.page); b.ref = id; return (b, shape)
            }
            if let p = names.file(x.target, false) {
                if isImage(p) { return (image(p, x.alias), shape) }
                var b = Block(.file, x.alias ?? (p as NSString).lastPathComponent); b.asset = p; return (b, shape)
            }
            guard x.alias == nil, let id = names.note(x.target) else { return nil }
            var b = Block(.page); b.ref = id; return (b, shape)
        }
        guard x.embed, !isExternal(x.target), let p = names.file(x.target, true), isImage(p) else { return nil }
        return (image(p, x.alias), shape)
    }

    // MARK: Tags

    /// Tags written in the text, in order.
    static func inlineTags(_ s: String) -> [String] {
        guard s.utf8.contains(35) else { return [] }
        let u = Array(s.unicodeScalars)
        var out: [String] = [], i = 0
        while i < u.count {
            if u[i] == "`" {
                var e = i
                while e < u.count, u[e] == "`" { e += 1 }
                var k = e, end = e
                while k < u.count {
                    guard u[k] == "`" else { k += 1; continue }
                    var z = k
                    while z < u.count, u[z] == "`" { z += 1 }
                    if z - k == e - i { end = z; break }
                    k = z
                }
                i = end; continue
            }
            guard u[i] == "#", i == 0 || u[i - 1].properties.isWhitespace else { i += 1; continue }
            var k = i + 1
            while k < u.count, isTag(u[k]) { k += 1 }
            var v = String.UnicodeScalarView(); v.append(contentsOf: u[(i + 1)..<k])
            let t = String(v).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if t.contains(where: { !$0.isNumber }) { out.append(t) }
            i = max(k, i + 1)
        }
        return out
    }
    private static func isTag(_ c: Unicode.Scalar) -> Bool {
        c == "-" || c == "_" || c == "/" || c.properties.isAlphabetic || c.properties.numericType != nil || c.value > 0x7F && (c.properties.isEmoji || c.properties.generalCategory == .nonspacingMark || c.value == 0x200D)
    }
    public static func cleanTag(_ t: String) -> String {
        var v = String.UnicodeScalarView()
        for c in t.trimmingCharacters(in: CharacterSet(charactersIn: " #/")).unicodeScalars { v.append(isTag(c) ? c : "-") }
        return String(v)
    }

    private struct TagKey { var line: Int, end: Int, head: String, value: String, note: String, items: [(line: Int, pre: String, tag: String)] }
    private static func unquote(_ s: String) -> String {
        var t = trimmed(s)
        if t.count > 1, let q = t.first, q == "\"" || q == "'", t.last == q { t = String(t.dropFirst().dropLast()) }
        return trimmed(t.hasPrefix("#") ? String(t.dropFirst()) : t)
    }
    /// Cuts a YAML comment off a value.
    private static func comment(_ s: String) -> (String, String) {
        var quote: Character?, before: Character = " ", i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if let q = quote { if c == q { quote = nil } } else if (c == "\"" || c == "'") && " \t[,".contains(before) { quote = c } else if c == "#", before == " " || before == "\t" {
                // "tags: #a" is a comment for YAML, but a tag for everyone who writes it.
                let rest = s[s.index(after: i)...]
                if let f = rest.first, f != " " { before = c; i = s.index(after: i); continue }
                var e = i
                while e > s.startIndex, " \t".contains(s[s.index(before: e)]) { e = s.index(before: e) }
                return (String(s[..<e]), String(s[e...]))
            }
            before = c; i = s.index(after: i)
        }
        return (s, "")
    }
    private static func tagKeys(_ l: [SourceLine]) -> [TagKey] {
        var out: [TagKey] = [], i = 1
        while i < l.count - 1 {
            guard l[i].col == 0, let m = l[i].text.range(of: #"^["']?tags?["']?\s*:(?=\s|$)"#, options: [.regularExpression, .caseInsensitive]) else { i += 1; continue }
            let head = String(l[i].text[..<m.upperBound]), (value, note) = comment(String(l[i].text[m.upperBound...]))
            var k = TagKey(line: i, end: i + 1, head: head, value: value, note: note, items: [])
            if trimmed(value).hasPrefix("[") {
                while !k.value.contains("]"), k.end < l.count - 1 { k.value += l[k.end].eol.isEmpty ? "" : "\n" + l[k.end].text; k.end += 1 }
            } else if trimmed(value).isEmpty {
                var j = i + 1
                while j < l.count - 1 {
                    if l[j].blank || l[j].rest.hasPrefix("#") { j += 1; continue }
                    guard let it = item(l[j].rest), it.mark == "-", it.box == nil else { break }
                    k.items.append((j, l[j].lead + it.mark + it.space, unquote(comment(it.body).0))); j += 1; k.end = j
                }
            }
            out.append(k); i = k.end
        }
        return out
    }
    private static func values(_ k: TagKey) -> [String] {
        if !k.items.isEmpty { return k.items.map(\.tag) }
        let v = trimmed(k.value)
        if v.hasPrefix("[") { return flow(v).map(unquote).filter { !$0.isEmpty } }
        if v == "null" || v == "~" || v.hasPrefix("|") || v.hasPrefix(">") || v.hasPrefix("&") || v.hasPrefix("*") || v.hasPrefix("{") { return [] }
        return unquote(v).components(separatedBy: CharacterSet(charactersIn: ", \t")).map(unquote).filter { !$0.isEmpty }
    }
    private static func flow(_ v: String) -> [String] {
        let inner = v.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().prefix { $0 != "]" }
        var out: [String] = [], cur = "", quote: Character?
        for c in inner {
            if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == "," { out.append(cur); cur = ""; continue }
            cur.append(c)
        }
        return (out + [cur]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    static func frontTags(_ front: String) -> [String] { front.isEmpty ? [] : tagKeys(lines(front)).flatMap(values) }

    /// Changes only the tags key of the frontmatter. nil means the key has a form that can't be edited safely.
    static func setTags(_ front: String, add: [String], remove: [String], eol: String) -> String? {
        func quoted(_ t: String) -> String { t.allSatisfy(\.isNumber) || ["true", "false", "null", "yes", "no", "on", "off"].contains(t.lowercased()) ? "\"\(t)\"" : t }
        let gone = Set(remove.map { $0.lowercased() })
        if front.isEmpty { return add.isEmpty ? front : "---" + eol + "tags:" + eol + add.map { "  - " + quoted($0) + eol }.joined() + "---" + eol }
        let l = lines(front), keys = tagKeys(l)
        var text = l.map { $0.text + $0.eol }
        guard !keys.isEmpty else {
            if !add.isEmpty { text[l.count - 1] = "tags:" + eol + add.map { "  - " + quoted($0) + eol }.joined() + text[l.count - 1] }
            return text.joined()
        }
        for (n, k) in keys.enumerated() {
            let new = n == 0 ? add : [], had = values(k), left = had.filter { !gone.contains($0.lowercased()) }, v = trimmed(k.value)
            if left.count == had.count, new.isEmpty { continue }
            if had.isEmpty, !v.isEmpty, !v.hasPrefix("[") { return nil }
            let end = l[k.end - 1].eol
            if v.isEmpty {
                for i in k.items where gone.contains(i.tag.lowercased()) { text[i.line] = "" }
                if left.isEmpty, new.isEmpty { text[k.line] = k.head + " []" + k.note + l[k.line].eol; continue }
                let kept = k.items.last { !gone.contains($0.tag.lowercased()) }
                let pre = k.items.last?.pre ?? "  - ", at = kept?.line ?? k.line
                text[at] += new.map { pre + quoted($0) + eol }.joined()
            } else if v.hasPrefix("[") {
                let parts = flow(v).filter { !gone.contains(unquote($0).lowercased()) } + new.map(quoted)
                for j in k.line..<k.end { text[j] = "" }
                let rest = v.range(of: "]").map { String(v[$0.upperBound...]) } ?? ""
                text[k.line] = k.head + " [" + parts.joined(separator: ", ") + "]" + rest + k.note + end
            } else {
                text[k.line] = k.head + (left.isEmpty && new.isEmpty ? " []" : " [" + (left + new).map(quoted).joined(separator: ", ") + "]") + k.note + end
            }
        }
        return text.joined()
    }

    /// Tags of the whole note: those of the frontmatter first, then those in the text.
    static func tags(_ n: VaultNote) -> [String] {
        var seen = Set<String>()
        return (frontTags(n.front) + n.segs.filter { !$0.isCode && $0.block.language != verbatim }.flatMap { inlineTags($0.raw) }).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: Reading

    public static func parse(_ s: String, _ names: VaultNames = VaultNames()) -> VaultNote { var r = Reader(s, names, snippet: false); return r.note() }
    static func snippet(_ s: String, _ names: VaultNames) -> VaultNote { var r = Reader(s, names, snippet: true); return r.note() }

    /// Gives the blocks of a note that was read again the ids they had before, so the caret and undo keep working.
    static func adopt(_ old: VaultNote, into new: inout VaultNote) {
        func take(_ o: Block, _ i: Int) {
            new.segs[i].block.id = o.id; new.segs[i].block.collapsed = o.collapsed; new.segs[i].block.tint = o.tint
            if o.kind == .toggle, new.segs[i].block.kind == .bullet { new.segs[i].block.kind = .toggle }
        }
        let a = old.segs
        var lo = 0, hi = 0
        while lo < min(a.count, new.segs.count), a[lo].raw == new.segs[lo].raw { take(a[lo].block, lo); lo += 1 }
        while hi < min(a.count, new.segs.count) - lo, a[a.count - 1 - hi].raw == new.segs[new.segs.count - 1 - hi].raw { take(a[a.count - 1 - hi].block, new.segs.count - 1 - hi); hi += 1 }
        var left = Array(lo..<(a.count - hi)), open = Array(lo..<(new.segs.count - hi))
        var byRaw = Dictionary(grouping: left) { a[$0].raw }
        open.removeAll { i in
            guard var q = byRaw[new.segs[i].raw], !q.isEmpty else { return false }
            let j = q.removeFirst(); byRaw[new.segs[i].raw] = q
            take(a[j].block, i); left.removeAll { $0 == j }; return true
        }
        for i in open { if let n = left.firstIndex(where: { a[$0].block.kind == new.segs[i].block.kind || a[$0].block.kind == .toggle && new.segs[i].block.kind == .bullet }) { take(a[left.remove(at: n)].block, i) } }
    }

    private struct Reader {
        let l: [SourceLine], names: VaultNames, snippet: Bool
        var out = VaultNote(), i = 0, gap = "", blank = true
        var stack: [(mark: Int, content: Int)] = []

        init(_ s: String, _ names: VaultNames, snippet: Bool) {
            var s = s
            if !snippet, s.utf8.starts(with: [0xEF, 0xBB, 0xBF]) { out.bom = true; s = String(decoding: s.utf8.dropFirst(3), as: UTF8.self) }
            l = VaultCodec.lines(s); self.names = names; self.snippet = snippet
            if let e = l.first?.eol, !e.isEmpty { out.eol = e }
        }

        mutating func note() -> VaultNote {
            var whole = false
            if !snippet, let f = l.first, f.text.hasPrefix("---"), isSpace(f.text.dropFirst(3)), let e = l.dropFirst().firstIndex(where: { $0.text.hasPrefix("---") && isSpace($0.text.dropFirst(3)) }) {
                out.front = l[...e].map { $0.text + $0.eol }.joined(); i = e + 1
                whole = l[...e].contains { $0.text.hasPrefix("excalidraw-plugin:") }
            }
            if whole || !snippet && l.reduce(0, { $0 + $1.text.utf8.count + $1.eol.utf8.count }) > limit {
                while i < l.count, l[i].blank { gap += l[i].text + l[i].eol; i += 1 }
                if i < l.count { source(l.count - i) }
            }
            while i < l.count {
                if l[i].blank { gap += l[i].text + l[i].eol; blank = true; i += 1 } else { step() }
            }
            out.tail = gap
            return out
        }

        private func join(_ a: Int, _ z: Int, _ eol: String? = nil) -> String {
            var s = ""
            for k in a..<z { s += l[k].text; if k < z - 1 { s += eol ?? l[k].eol } }
            return s
        }
        private mutating func add(_ b: Block, _ n: Int, _ shape: Shape? = nil, indent: Int = 0, closer: String? = nil, code: Bool = false) {
            var b = b; b.indent = indent
            out.segs.append(Segment(gap: gap, raw: join(i, i + n), block: b, lead: l[i].lead, shape: shape, closer: closer, isCode: code))
            gap = l[i + n - 1].eol; i += n; blank = false
        }
        /// Blocks the editor can't express.
        private mutating func source(_ n: Int, indent: Int = 0, code: Bool = false, closer: String? = nil) {
            var n = n
            while n > 1, l[i + n - 1].blank { n -= 1 }
            var b = Block(.code, join(i, i + n, "\n")); b.language = verbatim
            add(b, n, indent: indent, closer: closer, code: code)
        }

        private func math(_ k: Int) -> Int? { pair(k, "$$") }
        private func remark(_ k: Int) -> Int? { pair(k, "%%") }
        /// Number of lines of a block between two marks, or nil if it isn't one.
        private func pair(_ k: Int, _ m: String) -> Int? {
            guard l[k].rest.hasPrefix(m) else { return nil }
            let r = l[k].rest.dropFirst(2)
            if let e = r.range(of: m) { return isSpace(r[e.upperBound...]) ? 1 : nil }
            return l[(k + 1)...].firstIndex { $0.text.contains(m) }.map { $0 - k + 1 }
        }
        private func isTableAt(_ k: Int) -> Bool { k + 1 < l.count && VaultCodec.isTable(l[k].rest, l[k + 1].rest) }

        /// Whether a line starts a block of its own inside a paragraph or list item.
        private func starts(_ k: Int, inList: Bool) -> Bool {
            let r = l[k].rest
            guard let c = r.utf8.first else { return true }
            switch c {
            case 35: return heading(r) != nil && (inList || l[k].col < 4)
            case 62: return true
            case 96, 126: return fence(r) != nil
            case 45, 42, 43, 95:
                if isRule(r) { return true }
                return VaultCodec.item(r).map { inList || !($0.body.isEmpty && $0.box == nil) } ?? false
            case 48...57: return VaultCodec.item(r).map { inList || $0.mark.dropLast() == "1" } ?? isTableAt(k)
            case 60: return html(r, alone: false) != nil
            case 36: return math(k) != nil
            case 37: return remark(k) != nil
            case 33, 91: return card(r, names) != nil || footnote(r) || isTableAt(k)
            default: return isTableAt(k)
            }
        }

        private mutating func step() {
            let x = l[i], r = x.rest
            if blank, x.col == 0 { stack = [] }
            while let t = stack.last, x.col < t.mark + 2 { stack.removeLast() }
            let depth = stack.count, it = isRule(r) ? nil : VaultCodec.item(r), base = stack.last?.content ?? 0

            if blank, !snippet, x.col >= base + 4, it == nil || stack.isEmpty {
                var n = 1
                while i + n < l.count, l[i + n].blank || l[i + n].col >= base + 4 { n += 1 }
                return source(n, indent: depth, code: true)
            }
            if let f = fence(r) { return code(f, depth) }
            if isRule(r) { return add(Block(.divider), 1, indent: depth) }
            if let h = heading(r) {
                var (body, post) = splitPost(h.body)
                if let m = body.range(of: #"(^|[ \t]+)#+$"#, options: .regularExpression) { post = String(body[m]) + post; body = String(body[..<m.lowerBound]) }
                return add(Block(h.level == 1 ? .h1 : h.level == 2 ? .h2 : .h3, display(body, names)), 1, Shape(pre: x.lead + h.pre, post: post, source: body), indent: depth)
            }
            if let n = math(i) { return source(n, indent: depth, code: true) }
            if let n = remark(i) { return source(n, indent: depth) }
            if let end = html(r, alone: true) {
                var n = 1
                if end.isEmpty { while i + n < l.count, !l[i + n].blank { n += 1 } }
                else if let e = l[i...].firstIndex(where: { $0.text.range(of: end, options: .caseInsensitive) != nil }) { n = e - i + 1 }
                else { while i + n < l.count, !l[i + n].blank { n += 1 } }
                return source(n, indent: depth)
            }
            if footnote(r) {
                var n = 1
                while i + n < l.count {
                    if l[i + n].blank {
                        guard let k = l[(i + n)...].firstIndex(where: { !$0.blank }), l[k].col >= 2 else { break }
                        n = k - i + 1
                    } else if l[i + n].col > 0 || !starts(i + n, inList: true) { n += 1 } else { break }
                }
                return source(n, indent: depth)
            }
            if reference(r) {
                var n = 1
                while i + n < l.count, reference(l[i + n].rest) { n += 1 }
                return source(n, indent: depth, code: true)
            }
            if r.utf8.first == 62 { return quote(depth) }
            if let (b, s) = card(r, names) { var s = s; s.pre = x.lead; return add(b, 1, s, indent: depth) }
            if isTableAt(i) {
                var n = 2
                while i + n < l.count, !l[i + n].blank, l[i + n].rest.utf8.contains(124) { n += 1 }
                let rows = [i] + ((i + 2)..<(i + n)), cells = rows.map { row(l[$0].rest).cells.map(value) }, cols = cells.map(\.count).max() ?? 1
                var b = Block(.table)
                b.table = cells.map { $0 + Array(repeating: "", count: cols - $0.count) }
                return add(b, n, Shape(pre: x.lead), indent: depth)
            }
            if let it { return list(it, depth) }

            var n = 1
            while i + n < l.count, !l[i + n].blank {
                let u = l[i + n].rest
                if depth == 0, l[i + n].col < 4, let c = u.utf8.first, c == 61 || c == 45, trimmed(u).utf8.allSatisfy({ $0 == c }), c == 61 || trimmed(u).utf8.count > 1 {
                    // A line of = or - below text makes it a heading.
                    let body = join(i, i + n, "\n"), text = String(body.dropFirst(x.lead.count)), leads = (1..<max(1, n)).map { _ in "" }
                    return add(Block(c == 61 ? .h1 : .h2, display(text, names)), n + 1, Shape(pre: x.lead, leads: leads, post: l[i + n - 1].eol + l[i + n].text, source: text))
                }
                if starts(i + n, inList: depth > 0) { break }
                n += 1
            }
            text(.text, n, pre: x.lead, first: r, indent: depth)
        }

        /// A block of one or more lines of running text.
        private mutating func text(_ kind: BlockKind, _ n: Int, pre: String, first: String, indent: Int, box: Character? = nil) {
            var c = [first] + ((i + 1)..<max(i + 1, i + n)).map { l[$0].rest }
            let (last, post) = splitPost(c[n - 1])
            c[n - 1] = last
            let shape = Shape(pre: pre, leads: ((i + 1)..<max(i + 1, i + n)).map { l[$0].lead }, post: post, source: c.joined(separator: "\n"))
            var b = Block(kind)
            if let box {
                let (t, info) = VaultCodec.task(c[0])
                c[0] = t.body + t.others
                b.task = info; b.task?.state = state(box)
            }
            b.text = display(c.joined(separator: "\n"), names)
            add(b, n, shape, indent: indent)
        }

        private mutating func list(_ it: Item, _ depth: Int) {
            let x = l[i], content = x.col + it.mark.utf8.count + max(1, min(4, it.space.utf8.count))
            if let f = fence(it.body) {
                var n = 1
                while i + n < l.count {
                    if !l[i + n].blank, l[i + n].col < x.col + 2 { break }
                    n += 1
                    if closes(l[i + n - 1].rest, f) { break }
                }
                source(n, indent: depth, code: true)
            } else {
                var n = 1
                while i + n < l.count, !l[i + n].blank, !starts(i + n, inList: true) { n += 1 }
                let kind: BlockKind = it.box != nil ? .task : it.mark.utf8.count > 1 ? .numbered : .bullet
                text(kind, n, pre: x.lead + it.mark + it.space + (it.box.map { "[\($0)]" } ?? "") + it.after, first: it.body, indent: depth, box: it.box)
            }
            stack.append((x.col, content))
        }

        private mutating func code(_ f: Fence, _ depth: Int) {
            let x = l[i]
            var n = 1, closed = false
            while i + n < l.count {
                let y = l[i + n]
                if closes(y.rest, f) { closed = true; n += 1; break }
                if let t = stack.last, !y.blank, y.col < t.mark + 2 { break }
                n += 1
            }
            let close = x.lead + String(repeating: f.char == 96 ? "`" : "~", count: f.count)
            if !closed { while n > 1, l[i + n - 1].blank { n -= 1 } }
            let info = trimmed(f.info)
            if info.lowercased() == verbatim { return source(n, indent: depth, code: true, closer: closed ? nil : close) }
            let body = ((i + 1)..<max(i + 1, i + n - (closed ? 1 : 0))).map { k -> String in
                if l[k].text.hasPrefix(x.lead) { return String(l[k].text.dropFirst(x.lead.count)) }
                return l[k].blank ? "" : l[k].rest
            }
            var b = Block(.code, body.joined(separator: "\n")); b.language = info.isEmpty ? nil : info
            add(b, n, Shape(pre: x.text, leads: [x.lead], post: closed ? l[i + n - 1].text : "", source: b.text), indent: depth, closer: closed ? nil : close, code: true)
        }

        private mutating func quote(_ depth: Int) {
            var n = 1
            while i + n < l.count, l[i + n].rest.utf8.first == 62 { n += 1 }
            var pre: [String] = [], c: [String] = []
            for k in i..<(i + n) {
                let t = l[k].rest.dropFirst(), sp = t.first == " " || t.first == "\t"
                pre.append(l[k].lead + ">" + (sp ? String(t.first!) : "")); c.append(String(sp ? t.dropFirst() : t))
            }
            let (last, post) = splitPost(c[n - 1])
            c[n - 1] = last
            guard c[0].hasPrefix("[!"), let e = c[0].firstIndex(of: "]") else {
                let source = c.joined(separator: "\n")
                return add(Block(.quote, display(source, names)), n, Shape(pre: pre[0], leads: Array(pre.dropFirst()), post: post, source: source), indent: depth)
            }
            var h = c[0].index(after: e)
            if h < c[0].endIndex, c[0][h] == "+" || c[0][h] == "-" { h = c[0].index(after: h) }
            while h < c[0].endIndex, c[0][h] == " " || c[0][h] == "\t" { h = c[0].index(after: h) }
            var s = Shape(pre: pre[0] + String(c[0][..<h]), leads: Array(pre.dropFirst()), post: post)
            if h < c[0].endIndex { s.source = ([String(c[0][h...])] + c.dropFirst()).joined(separator: "\n") }
            else if n > 1 { s.pre = l[i].text + l[i].eol + pre[1]; s.leads = Array(pre.dropFirst(2)); s.source = c.dropFirst().joined(separator: "\n") }
            else if !s.pre.hasSuffix(" ") { s.pre += " " }
            var b = Block(.callout, display(s.source, names)); b.language = String(c[0][..<e].dropFirst(2))
            add(b, n, s, indent: depth)
        }
    }

    // MARK: Writing

    private static let lists: Set<BlockKind> = [.bullet, .numbered, .task, .toggle]
    private static func plain(_ k: BlockKind) -> BlockKind { k == .toggle ? .bullet : k }

    /// Whether two blocks have the same content in the file. `indent` can be left out.
    static func same(_ a: Block, _ b: Block, indent: Bool = true) -> Bool {
        guard plain(a.kind) == plain(b.kind), a.text.utf8.elementsEqual(b.text.utf8), !indent || a.indent == b.indent else { return false }
        switch a.kind {
        case .code: return a.language ?? "" == b.language ?? ""
        case .callout: return a.language == b.language
        case .table: return a.table == b.table
        case .image, .file: return a.asset == b.asset && a.width == b.width
        case .page: return a.ref == b.ref
        case .bookmark: return a.url == b.url
        case .task:
            let x = a.task ?? TaskInfo(), y = b.task ?? TaskInfo()
            return x.state == y.state && x.deadline.map(Day.key) == y.deadline.map(Day.key) && x.schedule.map(Day.key) == y.schedule.map(Day.key) && x.repeats == y.repeats
                && x.reminder.map(minute.string) == y.reminder.map(minute.string) && (x.state != .done || x.completedAt.map(Day.key) == y.completedAt.map(Day.key))
        default: return true
        }
    }

    private struct Level { var indent: Int, id: UUID, lead: String, mark: String }
    private static func level(_ s: Segment, lead: String? = nil) -> Level {
        Level(indent: s.block.indent, id: s.block.id, lead: lead ?? s.lead, mark: lines(s.raw).first.flatMap { item($0.rest)?.mark } ?? "-")
    }
    private static func step(_ levels: inout [Level], _ indent: Int) -> Level? {
        var sibling: Level?
        while let t = levels.last, t.indent >= indent { sibling = t.indent == indent ? t : nil; levels.removeLast() }
        return sibling
    }

    /// The blocks that have a place in the file.
    static func live(_ b: [Block]) -> [Block] { b.filter { !($0.kind == .text && isSpace($0.text) || $0.kind == .code && $0.language == verbatim && $0.text.isEmpty) } }

    /// Puts new content into a note. Blocks that didn't change keep their exact source.
    static func write(_ old: VaultNote, _ blocks: [Block], _ names: VaultNames, _ mem: Memory = Memory()) -> VaultNote {
        // Empty lines of the editor have no place in Markdown.
        let live = live(settle(blocks, old, mem, names))
        var out = old
        if live.count == old.segs.count, zip(live, old.segs).allSatisfy({ $0.id == $1.block.id && same($0, $1.block) }) {
            for i in live.indices { out.segs[i].block = live[i] }
            return out
        }
        let at = Dictionary(old.segs.indices.map { (old.segs[$0].block.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The list item each block was nested in.
        var origin: [Level?] = [], levels: [Level] = []
        for s in old.segs { _ = step(&levels, s.block.indent); origin.append(levels.last); if lists.contains(s.block.kind) { levels.append(level(s)) } }
        let unit = zip(old.segs, origin).lazy.compactMap { s, p -> String? in
            guard let p, lists.contains(s.block.kind), s.lead.hasPrefix(p.lead), s.lead.count > p.lead.count else { return nil }
            return String(s.lead.dropFirst(p.lead.count))
        }.first ?? "\t"
        let bullet = old.segs.lazy.filter { lists.contains($0.block.kind) }.map { level($0).mark }.first { $0.count == 1 } ?? "-"

        out.segs = []; levels = []
        /// Links in an older source may have lost their target since.
        func alive(_ s: Segment) -> Bool {
            if s.isCode || !s.raw.contains("[[") && !s.raw.contains("](") { return true }
            let p = snippet(s.raw, names)
            return p.segs.count == 1 && same(p.segs[0].block, s.block, indent: false)
        }
        var used = Set<UUID>(), last: Int?, lastSame = false
        for b in live {
            let sibling = step(&levels, b.indent), parent = levels.last
            let twice = !used.insert(b.id).inserted, o = twice ? nil : at[b.id], gone = twice ? nil : mem.segs[b.id], source = o.map { old.segs[$0] } ?? gone
            let want = sibling?.lead ?? parent.map { p in p.lead + (unit.contains("\t") ? unit : String(repeating: " ", count: max(unit.count, p.mark.utf8.count + 1))) } ?? ""
            func fits(_ lead: String) -> Bool {
                let c = column(lead)
                guard let p = parent else { return c < 4 }
                let m = column(p.lead); return c >= m + 2 && c < m + p.mark.utf8.count + 5
            }
            var seg: Segment
            if let s = source {
                let stay = s.block.indent == b.indent && (o.map { origin[$0]?.id == parent?.id && origin[$0]?.lead == parent?.lead } == true || fits(s.lead))
                let fixed = s.block.language == verbatim && s.block.kind == .code && b.kind == .code && b.language == verbatim
                let kept = same(b, s.block, indent: false) && (o != nil || alive(s))
                if kept, stay || fixed { seg = s; seg.block = b; seg.gap = "" }
                else if let f = (s.first + (gone.map { [$0] } ?? [])).first(where: { same(b, $0.block) && fits($0.lead) && alive($0) }) { seg = f; seg.block = b; seg.gap = ""; seg.first = s.first }
                else {
                    let lead = stay ? s.lead : want
                    // A heading marked by a line below it doesn't work inside a list.
                    let below = parent != nil && [.h1, .h2].contains(s.block.kind) && newlines(s.shape?.post ?? "") > 0 && b.kind == s.block.kind
                    let raw = below ? fresh(b, lead, out.eol, names, nil, bullet, source: s.raw) : kept ? relead(s.raw, s.lead, lead) : rewrite(s, b, lead, out.eol, names, sibling?.mark, bullet)
                    if let raw {
                        seg = piece(raw, b, lead, names)
                        if b.kind == .code { seg.closer = s.closer }
                        seg.first = s.first.isEmpty ? [s] : s.first
                    } else if b.kind == .page, b.ref != nil { seg = s; seg.block = b; seg.gap = "" } // a page nobody knows: its line stays as it was
                    else { continue }
                }
            } else {
                // Two lines of dashes with the first at the very top would read as frontmatter.
                let rule = !old.front.isEmpty || out.segs.first.map { !$0.raw.hasPrefix("---") } ?? false
                guard let raw = fresh(b, want, out.eol, names, sibling?.mark, bullet, rule: rule) else { continue }
                seg = piece(raw, b, want, names)
            }
            let keeps = source.map { plain($0.block.kind) == plain(b.kind) } ?? false
            let own = (o == 0 ? nil : source?.gap).flatMap { newlines($0) > 0 ? $0 : nil }
            if let prev = out.segs.last {
                if let o, last == o - 1, keeps, lastSame { seg.gap = old.segs[o].gap }
                else if prev.closer == nil, let g = mem.gaps[Memory.pair(prev.block, b)] { seg.gap = g }
                else {
                    if let c = prev.closer { out.segs[out.segs.count - 1].raw += out.eol + c; out.segs[out.segs.count - 1].closer = nil }
                    if lists.contains(prev.block.kind), lists.contains(b.kind) { seg.gap = own ?? out.eol }
                    else {
                        let done = prev.block.kind == .divider || prev.block.kind == .code && prev.block.language != verbatim || prev.shape?.pre.drop { $0 == " " }.first == "#"
                        seg.gap = own.flatMap { done || newlines($0) > 1 ? $0 : nil } ?? out.eol + out.eol
                    }
                }
            } else {
                seg.gap = (o == 0 ? nil : mem.gaps[Memory.pair(nil, b)]) ?? old.segs.first?.gap ?? ""
                if !old.front.isEmpty, old.front.utf8.last != 10, newlines(seg.gap) == 0 { seg.gap = out.eol + seg.gap }
                if old.front.isEmpty, seg.gap.isEmpty, o != 0, seg.raw.hasPrefix("---") { seg.gap = out.eol }
            }
            // Verbatim source keeps its place on the line, which can end the list around it.
            if parent != nil, b.kind == .code, b.language == verbatim, !fits(lines(seg.raw).first?.lead ?? "") { levels = [] }
            out.segs.append(seg)
            if lists.contains(b.kind) { levels.append(level(seg)) }
            last = o; lastSame = keeps
        }
        if old.segs.isEmpty, old.front.isEmpty, old.tail.isEmpty, !out.segs.isEmpty { out.tail = out.eol }
        return out
    }

    private static func piece(_ raw: String, _ b: Block, _ lead: String, _ names: VaultNames) -> Segment {
        let p = snippet(raw, names)
        if p.segs.count == 1, p.tail.isEmpty, p.segs[0].gap.isEmpty, same(p.segs[0].block, b, indent: false) { var s = p.segs[0]; s.block = b; return s }
        return Segment(raw: raw, block: b, lead: lead, isCode: b.kind == .code)
    }
    private static func relead(_ raw: String, _ from: String, _ to: String) -> String {
        lines(raw).map { ($0.blank && from.isEmpty ? "" : $0.text.hasPrefix(from) ? to + $0.text.dropFirst(from.count) : $0.text) + $0.eol }.joined()
    }
    private static func compose(_ s: Shape, _ content: String, _ eol: String, more: String) -> String {
        let l = rows(content)
        var out = s.pre + l[0]
        for k in l.indices.dropFirst() {
            let p = k - 1 < s.leads.count ? s.leads[k - 1] : s.leads.last ?? more
            out += eol + (l[k].isEmpty && isSpace(p) ? "" : p) + l[k]
        }
        return out + s.post
    }
    private static func mark(_ b: Block, _ sibling: String?, _ bullet: String) -> String {
        if b.kind == .numbered {
            guard let s = sibling, s.count > 1, let n = Int(s.dropLast()) else { return "1." }
            return "\(n + 1)\(s.last!)"
        }
        return sibling.flatMap { $0.count == 1 ? $0 : nil } ?? bullet
    }

    /// Source of a block that has none yet. nil: there is nothing to write.
    private static func fresh(_ b: Block, _ lead: String, _ eol: String, _ names: VaultNames, _ sibling: String?, _ bullet: String, post: String = "", rule: Bool = true, source: String = "") -> String? {
        func text(_ pre: String, more: String) -> String { compose(Shape(pre: lead + pre, post: post), undisplay(b.text, source: source, names), eol, more: lead + more) }
        switch b.kind {
        case .text: return text("", more: "")
        case .h1, .h2, .h3:
            return lead + (b.kind == .h1 ? "# " : b.kind == .h2 ? "## " : "### ") + undisplay(b.text, source: source, names).replacingOccurrences(of: "\n", with: " ") + post
        case .bullet, .toggle, .numbered: let m = mark(b, sibling, bullet) + " "; return text(m, more: String(repeating: " ", count: m.utf8.count))
        case .task:
            let t = b.task ?? TaskInfo(), m = mark(b, sibling, bullet) + " "
            var l = rows(undisplay(b.text, source: source, names)); l[0] = task(l[0], t, old: TaskLine(body: "", parts: []), was: TaskInfo())
            return compose(Shape(pre: lead + m + "[\(box(t.state))] ", post: post), l.joined(separator: "\n"), eol, more: lead + String(repeating: " ", count: m.utf8.count))
        case .quote: return text("> ", more: "> ")
        case .callout: return lead + "> [!\(b.language ?? "note")]" + (b.text.isEmpty ? "" : eol + text("> ", more: "> "))
        case .code:
            if b.language == verbatim { return rows(b.text).joined(separator: eol) }
            let n = max(3, (rows(b.text).map { $0.drop { $0 == " " || $0 == "\t" }.prefix { $0 == "`" }.count }.max() ?? 0) + 1), f = String(repeating: "`", count: n)
            let body = b.text.isEmpty ? [] : rows(b.text).map { $0.isEmpty ? "" : lead + $0 }
            return ([lead + f + (b.language ?? "")] + body + [lead + f]).joined(separator: eol)
        case .divider: return lead + (rule ? "---" : "***")
        case .image, .file:
            guard let a = b.asset, !a.isEmpty else { return nil }
            var s = lead + "![[" + names.embed(a)
            if b.kind == .image {
                if !b.text.isEmpty { s += "|" + label(b.text) }
                if let w = b.width { s += "|\(Int((w * fullWidth).rounded()))" }
            } else if !b.text.isEmpty, b.text != (a as NSString).lastPathComponent { s += "|" + label(b.text) }
            return s + "]]" + post
        case .bookmark:
            let u = b.url ?? ""
            if u.isEmpty { return b.text.isEmpty ? nil : lead + b.text }
            return lead + undisplay(b.text.isEmpty ? u : "[\(b.text)](\(u))", names)
        case .page: return b.ref.flatMap(names.link).map { lead + "[[" + $0 + "]]" + post }
        case .table:
            let t = b.table ?? [[""]], cols = t.map(\.count).max() ?? 1
            let l = t.map { line($0 + Array(repeating: "", count: cols - $0.count), names) }
            return ([l[0], "|" + String(repeating: " --- |", count: cols)] + l.dropFirst()).map { lead + $0 }.joined(separator: eol)
        }
    }
    private static func label(_ s: String) -> String { s.replacingOccurrences(of: "]]", with: "] ]").replacingOccurrences(of: "\n", with: " ") }
    private static func cell(_ s: String, was: String = "", _ names: VaultNames) -> String {
        undisplay(s, source: was, names).replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
    }
    private static func line(_ r: [String], _ names: VaultNames) -> String { "| " + r.map { cell($0, names) }.joined(separator: " | ") + " |" }

    /// New source for a changed block, keeping everything around the changed part.
    private static func rewrite(_ s: Segment, _ b: Block, _ lead: String, _ eol: String, _ names: VaultNames, _ sibling: String?, _ bullet: String) -> String? {
        let was = s.block
        guard var h = s.shape, plain(was.kind) == plain(b.kind) || lists.contains(was.kind) && lists.contains(b.kind) else {
            return fresh(b, lead, eol, names, sibling, bullet, post: b.kind.isTextual && b.kind != .code && s.shape?.post.contains("\n") != true ? s.shape?.post ?? "" : "", source: s.raw)
        }
        if lead != s.lead { h.pre = relead(h.pre, s.lead, lead); h.leads = h.leads.map { relead($0, s.lead, lead) } }
        func content() -> String { undisplay(b.text, source: h.source, names) }
        switch b.kind {
        case .text, .quote, .callout: return compose(h, content(), eol, more: b.kind == .text ? lead : lead + "> ")
        case .h1, .h2, .h3:
            if !h.pre.isEmpty, h.pre.last == "#" { h.pre += " " }
            // Without text the line below would turn into a divider.
            return b.text.isEmpty && newlines(h.post) > 0 ? fresh(b, lead, eol, names, sibling, bullet, source: s.raw) : compose(h, content(), eol, more: lead)
        case .bullet, .toggle, .numbered, .task:
            guard let l = lines(h.pre).first, let it = item(l.rest) else { return fresh(b, lead, eol, names, sibling, bullet, source: s.raw) }
            var m = it.mark
            if b.kind == .numbered, was.kind != .numbered, m.count == 1 { m = mark(b, sibling, bullet) }
            if b.kind == .bullet || b.kind == .toggle, was.kind == .numbered || was.kind == .task, m.count > 1 { m = mark(b, sibling, bullet) }
            h.pre = lead + m + (it.space.isEmpty ? " " : it.space)
            let more = lead + String(repeating: " ", count: m.utf8.count + 1)
            guard b.kind == .task else { return compose(h, was.kind == .task ? undisplay(b.text, source: h.source, names) : content(), eol, more: more) }
            let t = b.task ?? TaskInfo(), box = it.box.flatMap { state($0) == t.state ? $0 : nil } ?? box(t.state)
            h.pre += "[\(box)]" + (it.after.isEmpty ? " " : it.after)
            var c = rows(content())
            c[0] = was.kind == .task ? task(c[0], t, old: task(rows(h.source)[0]).0, was: was.task ?? TaskInfo()) : task(c[0], t, old: TaskLine(body: "", parts: []), was: TaskInfo())
            return compose(h, c.joined(separator: "\n"), eol, more: more)
        case .code:
            guard let f = fence(String(h.pre.dropFirst(lead.count))), b.language != verbatim else { return fresh(b, lead, eol, names, sibling, bullet, source: s.raw) }
            var open = h.pre, close = h.post
            let sign: Character = f.char == 96 ? "`" : "~"
            if (b.language ?? "") != (was.language ?? "") { open = lead + String(repeating: sign, count: f.count) + (b.language ?? "") }
            let most = rows(b.text).map { $0.drop { $0 == " " || $0 == "\t" }.prefix { $0 == sign }.count }.max() ?? 0
            if most >= f.count { open = lead + String(repeating: sign, count: most + 1) + (b.language ?? ""); if !close.isEmpty { close = lead + String(repeating: sign, count: most + 1) } }
            let body = b.text.isEmpty ? [] : rows(b.text).map { $0.isEmpty ? "" : lead + $0 }
            return ([open] + body + (close.isEmpty ? [] : [lead == s.lead || most >= f.count ? close : relead(close, s.lead, lead)])).joined(separator: eol)
        case .image:
            let l = links(h.source)
            guard let x = l.first, let a = b.asset else { return fresh(b, lead, eol, names, sibling, bullet, post: h.post, source: s.raw) }
            let u = Array(h.source.utf8)
            var p = (x.alias ?? "").components(separatedBy: "|"), old: String?
            if x.wiki || p.count > 1, p.last.flatMap(size) != nil { old = p.removeLast() }
            let width = b.width == was.width ? old : b.width.map { "\(Int(($0 * fullWidth).rounded()))" }
            let caption = b.text == was.text ? p.joined(separator: "|") : label(b.text)
            let parts = (caption.isEmpty ? [] : [caption]) + (width.map { [$0] } ?? [])
            if x.wiki {
                let dest = a == was.asset ? String(decoding: u[x.dest], as: UTF8.self) : names.embed(a)
                return h.pre + "![[" + ([dest] + parts).joined(separator: "|") + "]]" + h.post
            }
            guard a == was.asset else { return fresh(b, lead, eol, names, sibling, bullet, post: h.post, source: s.raw) }
            let after = String(decoding: u[(x.range.lowerBound + 2 + (x.alias ?? "").utf8.count)...], as: UTF8.self)
            return h.pre + "![" + (width != nil && caption.isEmpty ? "|" : "") + parts.joined(separator: "|") + after + h.post
        case .table: return table(s, b, lead, eol, names)
        case .file, .page, .bookmark, .divider: return fresh(b, lead, eol, names, sibling, bullet, post: h.post, source: s.raw)
        }
    }

    /// Rewrites only the cells that changed.
    private static func table(_ s: Segment, _ b: Block, _ lead: String, _ eol: String, _ names: VaultNames) -> String {
        let l = lines(s.raw), a = s.block.table ?? [], t = b.table ?? [[""]]
        let raws = [l[0]] + l.dropFirst(2)
        guard a.first?.count == t.first?.count, a.count == raws.count else {
            // Columns came or went: each one that is still there keeps its alignment.
            let sep = row(l[1].rest).cells.map(trimmed), head = a.first ?? []
            var used = Set<Int>()
            let n = t.first?.count ?? 1
            let marks = (0..<n).map { c -> String in
                let hit = head.indices.first { !used.contains($0) && head[$0] == t[0][c] && (!t[0][c].isEmpty || $0 == c) && $0 < sep.count }
                if let hit { used.insert(hit); return sep[hit] }
                return "---"
            }
            let rows = t.map { line($0, names) }
            return ([rows[0], "| " + marks.joined(separator: " | ") + " |"] + rows.dropFirst()).map { lead + $0 }.joined(separator: eol)
        }
        var lo = 0, hi = 0
        while lo < min(a.count, t.count), a[lo] == t[lo] { lo += 1 }
        while hi < min(a.count, t.count) - lo, a[a.count - 1 - hi] == t[t.count - 1 - hi] { hi += 1 }
        func keep(_ x: SourceLine) -> String { x.lead == s.lead ? lead + x.rest : x.text }
        func edit(_ x: SourceLine, _ was: [String], _ new: [String]) -> String {
            var r = row(x.rest)
            let end = String(x.rest.reversed().prefix { $0 == " " || $0 == "\t" })
            for c in new.indices where c >= was.count || was[c] != new[c] || c >= r.cells.count {
                while r.cells.count <= c { r.cells.append("  ") }
                if new[c] == was[c] { continue }
                let blank = isSpace(r.cells[c]), pad = { (s: Substring) in String(s.prefix { $0 == " " || $0 == "\t" }) }
                r.cells[c] = (blank ? " " : pad(r.cells[c][...])) + cell(new[c], was: was[c], names) + (blank ? " " : pad(String(r.cells[c].reversed())[...]))
            }
            if !r.open, r.cells.first.map({ trimmed($0).isEmpty }) == true { r.open = true }
            if r.cells.last.map({ trimmed($0).isEmpty }) == true { r.close = true }
            return (x.lead == s.lead ? lead : x.lead) + (r.open ? "|" : "") + r.cells.joined(separator: "|") + (r.close ? "|" : "") + end
        }
        let paired = a.count == t.count
        let rows = t.indices.map { k -> String in
            if k < lo { return keep(raws[k]) }
            if k >= t.count - hi { return keep(raws[a.count - (t.count - k)]) }
            return paired || k == 0 ? edit(raws[k], a[k], t[k]) : lead + line(t[k], names)
        }
        return ([rows[0], keep(l[1])] + rows.dropFirst()).joined(separator: eol)
    }

    // MARK: Relinking

    /// Link targets of a note, for finding out which ones a move would break.
    static func targets(_ n: VaultNote) -> [(target: String, wiki: Bool)] {
        var seen = Set<String>(), out: [(String, Bool)] = []
        for x in links(n.front).filter(\.wiki) + n.segs.filter({ !$0.isCode }).flatMap({ links($0.raw) }) where !x.target.isEmpty && (x.wiki || !isExternal(x.target)) {
            if seen.insert((x.wiki ? "w" : "m") + x.target).inserted { out.append((x.target, x.wiki)) }
        }
        return out
    }
    static func relink(_ s: String, wikiOnly: Bool = false, _ target: (String, Bool) -> String?) -> String {
        let l = links(s).filter { !$0.target.isEmpty && ($0.wiki || !wikiOnly && !isExternal($0.target)) }
        guard !l.isEmpty else { return s }
        let b = Array(s.utf8)
        var out: [UInt8] = [], at = 0
        for x in l {
            guard let new = target(x.target, x.wiki) else { continue }
            let frag = x.wiki ? x.fragment.map { "#" + $0 } : String(decoding: b[x.dest], as: UTF8.self).range(of: "#").map { "#" + String(String(decoding: b[x.dest], as: UTF8.self)[$0.upperBound...]) }
            out += b[at..<x.dest.lowerBound]
            out += (x.wiki || x.angled ? new : encode(new)).utf8; out += (frag ?? "").utf8
            at = x.dest.upperBound
        }
        out += b[at...]
        return String(decoding: out, as: UTF8.self)
    }
    /// The note's text with other link targets. Everything else, including alias and heading, stays.
    static func relink(_ n: VaultNote, _ target: (String, Bool) -> String?) -> String {
        var m = n
        m.front = relink(n.front, wikiOnly: true, target)
        for i in m.segs.indices where !m.segs[i].isCode { m.segs[i].raw = relink(m.segs[i].raw, target) }
        return m.text
    }
    /// The same for a block of the editor, whose links to pages show a label instead of the target.
    static func relink(_ b: Block, _ target: (String, Bool) -> String?, asset: (String) -> String, label: (UUID, String) -> String?) -> Block {
        var b = b
        b.asset = b.asset.map(asset)
        b.table = b.table?.map { $0.map { relink($0, target) } }
        if b.kind == .code { if b.language == verbatim { b.text = relink(parse(b.text), target) }; return b }
        guard b.text.contains("[[") || b.text.contains("](") else { return b }
        b.text = replace(relink(b.text, target), links(relink(b.text, target)).filter { !$0.wiki && $0.target.hasPrefix(page) }) { l, s in
            guard let old = l.alias, let id = UUID(uuidString: String(l.target.dropFirst(page.count))), let new = label(id, old) else { return nil }
            let open = l.embed ? "![" : "["
            return open + new + s.dropFirst(open.count + old.count)
        }
        return b
    }
    /// The same for an older source that undo may bring back.
    static func relink(_ s: Segment, _ names: VaultNames, _ target: (String, Bool) -> String?, _ block: (Block) -> Block) -> Segment {
        var s = s
        s.block = block(s.block)
        s.first = s.first.map { relink($0, names, target, block) }
        let raw = s.isCode ? s.raw : relink(s.raw, target)
        if raw != s.raw { let p = snippet(raw, names); s.raw = raw; s.shape = p.segs.count == 1 ? p.segs[0].shape : nil }
        return s
    }
    private static let path = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))
    static func encode(_ p: String) -> String { p.addingPercentEncoding(withAllowedCharacters: path) ?? p }
}
