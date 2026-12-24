import Foundation
import Testing
@testable import KamiCore

let noteID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, otherID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
let names = VaultNames(
    note: { ["note": noteID, "folder/note": noteID, "other": otherID][$0.lowercased()] },
    file: { t, _ in ["x.png": "Files/x.png", "doc.pdf": "Files/doc.pdf", "Files/x.png": "Files/x.png", "a b.png": "Files/a b.png"][t] },
    link: { [noteID: "Note", otherID: "Other"][$0] }, embed: { ($0 as NSString).lastPathComponent })

let corpus: [String] = [
    "", "\n", "\n\n\n", "text", "text\n", "text\r\nmore\r\n\r\nlast", "\u{FEFF}# BOM\n\ntext\n", "---\ntags: [a, b]\n---\n", "---\ntags: a\n---", "---\nnot closed\n",
    "---\ntitle: x\naliases:\n  - y\ntags:\n- a\n- b/c # note\nempty:\n---\n\n\n# T\n",
    "# One\n## Two ##\n#### Four ^h4\n###### Six\n#nospace\n#\n####### seven\n",
    "Title\n===\n\nSub title\nin two lines\n---\n\n---\n***\n_ _ _\n",
    "- a\n\t- b\n\t\t- c\n- d\n* star\n+ plus\n1. one\n2) two\n   continued\nlazy\n10. ten\n    - nested\n",
    "- a\n  - b\n    - c\n\n      paragraph in c\n\n  back in a\n\n\n- loose\n\n- items\n",
    "- [ ] todo\n- [x] done ✅ 2024-01-02\n- [/] doing 📅 2024-02-03\n* [-] cancelled\n1. [>] forwarded ⏳ 2024-01-01 🔁 every week ^task1\n- [?] odd\n- [ ]\n- [x](link)\n",
    "> quote\n> more\n>\n> last\nlazy line\n\n> [!warning]- Title here\n> body\n>> nested\n\n> [!note]\n> no title\n\n> [!tip]\n\n>[!info] tight\n>body\n",
    "```swift title=\"x\"\nlet a = 1\n\n\t// tab\n```\n\n~~~~\n```\ninner\n```\n~~~~\n\n- item\n\n  ```js\n  code\n  ```\n\n- ```inline fence\n  body\n  ```\n",
    "text\n```\nunclosed\n\n- still code\n\n\n",
    "| A | B |\n|:--|--:|\n| 1 | 2 |\n| a \\| b | [[Note\\|x]] |\n| short |\n\nA | B\n--- | ---\n1 | 2\n\n  | in | dent |\n  |---|---|\n  | 1 | 2 | 3 |\n",
    "$$\nx [[Note]] = 1\n$$\n\n$$inline$$\n\n%% comment %%\n\n%%\nlong [[Note]]\n\ncomment\n%%\n\n<div>\n**html**\n</div>\n\n<!-- a\n\nb -->\n\n<u>under</u> text\n",
    "[^1]: note\n    more\n\n    para\n\n[ref]: https://a.b\n[two]: <x y>\n\ntext [^1] and ^caret\n",
    "\tindented code\n\n    four\n\n    five\n\ntext\n\n    after\nend\n",
    "![[x.png]]\n![[x.png|300]]\n![[x.png|cap|300x200]] ^img\n![alt](Files/x.png)\n![alt|50](<a b.png> \"t\")\n![ext](https://a.b/c.png)\n![[doc.pdf#page=2]]\n![[missing.png]]\n",
    "[[Note]]\n![[Note]]\n![[Note#Head]]\n[[Note|alias]]\n[[folder/Note]]\n[[Missing]]\n\nsee [[Note]] and [[Note|al]] `[[Note]]` [[Note#A b#c|x]] [md](Note.md)\n",
    "a  \nb\\\nc   \n\n   lead\n trailing \t\n\t\n \nz",
    "- a\r\n\t- b\r\n\r\n> q\r\n> r\r\n\r\n```\r\nx\r\ny\r\n```\r\n| a | b |\r\n| - | - |\r\n| 1 | 2 |\r\n",
    "mixed\r\nends\nhere\r\n\n- e\u{301}\n- é\n- 👩‍👩‍👧 #tag/ü\n", "a\rb\rc\n", "\u{0}zero\u{0}\n\u{200B}\n",
    "* * *\n- - -\n-\n- \n\ntext\n-\n+\n1.\n\ntext\n2. not a list\n", "%% open\n\ntext\n\n$$ open\n\nmore $$\n",
    "---\nexcalidraw-plugin: parsed\ntags: [excalidraw]\n---\n\n==⚠ Switch ⚠==\n\n# Text\n[[Note]] ^abc\n%%\n```compressed-json\nN4Ig\n```\n%%",
    "```obsidian\nnot ours\n```\n\n````\n```\n````\n", "- [ ] a\n\n\t![[x.png]]\n\n\t> quote\n\t> two\n\n- b\n\t| a | b |\n\t| - | - |\n",
    "#tag at start #two/three (#no) a#no #123 `#no` #über-tag\n", "[[]] [[ ]] [[Note [[Note]] ]] [a](b [c](d)\n", "```\na\n```\ntext right after\n## head\ntext\n- list\ntext lazy\n\n\ttext\n"
]

@Suite struct VaultCodecTests {
    /// Range of a segment in the note's text.
    func parts(_ n: VaultNote, _ i: Int) -> (String, String) {
        ((n.bom ? "\u{FEFF}" : "") + n.front + n.segs[..<i].map { $0.gap + $0.raw }.joined() + n.segs[i].gap, n.segs[(i + 1)...].map { $0.gap + $0.raw }.joined() + n.tail)
    }

    @Test func untouchedNotesAreIdentical() {
        for s in corpus {
            let n = VaultCodec.parse(s, names)
            #expect(Array(n.text.utf8) == Array(s.utf8), "\(s.debugDescription)")
            let w = VaultCodec.write(n, n.blocks + [Block()], names)
            #expect(Array(w.text.utf8) == Array(s.utf8), "\(s.debugDescription)")
        }
    }

    @Test func editsStayInTheirBlock() {
        for s in corpus {
            let n = VaultCodec.parse(s, names)
            for i in n.segs.indices {
                var b = n.blocks
                switch b[i].kind {
                case .table: b[i].table![b[i].table!.count - 1][0] += "Z"
                case .image: b[i].width = 0.25
                case .divider, .page, .file: continue
                default: b[i].text += "Z"
                }
                let w = VaultCodec.write(n, b, names), (pre, post) = parts(n, i)
                #expect(w.text.hasPrefix(pre) && w.text.hasSuffix(post) && w.text != s, "\(s.debugDescription) block \(i): \(w.text.debugDescription)")
                // Undoing the edit gives the first bytes back.
                #expect(Array(VaultCodec.write(w, n.blocks, names).text.utf8) == Array(s.utf8), "\(s.debugDescription) block \(i) undo: \(VaultCodec.write(w, n.blocks, names).text.debugDescription)")
                // Read again, the note has the same blocks.
                if b[i].language == VaultCodec.verbatim { continue }
                let r = VaultCodec.parse(w.text, names)
                #expect(r.blocks.map(\.kind) == w.blocks.map(\.kind), "\(s.debugDescription) block \(i): \(w.text.debugDescription)")
            }
        }
    }

    /// Moves, removals and insertions never change the source of other blocks, and never glue two blocks together.
    @Test func structureFuzz() {
        var g = SystemRandomNumberGenerator()
        for s in corpus where !s.contains("excalidraw") && !s.contains("\n-\n+") {
            for _ in 0..<60 {
                let n = VaultCodec.parse(s, names)
                var b = n.blocks
                for _ in 0..<Int.random(in: 1...3, using: &g) {
                    switch Int.random(in: 0...3, using: &g) {
                    case 0 where !b.isEmpty: b.remove(at: .random(in: b.indices, using: &g))
                    case 1 where b.count > 1: let x = b.remove(at: .random(in: b.indices, using: &g)); b.insert(x, at: .random(in: 0...b.count, using: &g))
                    case 2: b.insert(Block([.text, .bullet, .h2, .task, .quote, .code, .numbered, .divider].randomElement(using: &g)!, "new"), at: .random(in: 0...b.count, using: &g))
                    default: if let i = b.indices.randomElement(using: &g) { b[i].indent = max(0, b[i].indent + (Bool.random(using: &g) ? 1 : -1)) }
                    }
                }
                for i in b.indices where b[i].kind == .divider || b[i].kind == .code { if b[i].kind == .divider { b[i].text = "" } }
                let w = VaultCodec.write(n, b, names), r = VaultCodec.parse(w.text, names)
                let known = Dictionary(uniqueKeysWithValues: n.segs.map { ($0.block.id, $0) })
                for x in w.segs where x.raw != known[x.block.id]?.raw { if let o = known[x.block.id], VaultCodec.same(o.block, x.block, indent: false) {
                    let f = { (s: String) in VaultCodec.lines(s).map(\.rest) }
                    // A heading marked by a line below it becomes "# " inside a list, on one line.
                    if x.block.indent > 0, f(o.raw).last?.allSatisfy({ "=-".contains($0) }) == true, [.h1, .h2].contains(x.block.kind) { continue }
                    #expect(f(x.raw).starts(with: f(o.raw)), "\(s.debugDescription) -> \(w.text.debugDescription)")
                } }
                #expect(r.text == w.text)
                let line = { (b: Block) in "\(b.kind)" + ([.h1, .h2].contains(b.kind) ? b.text.replacingOccurrences(of: "\n", with: " ") : b.text) }
                let a = w.blocks.map(line), c = r.blocks.map(line)
                // Two blocks of indented code next to each other are one block when read again.
                if s.hasPrefix("\tindented") { continue }
                #expect(a == c, "\(s.debugDescription) -> \(w.text.debugDescription)")
            }
        }
    }
}

@Suite struct VaultSyntaxTests {
    func one(_ s: String) -> Block { VaultCodec.parse(s, names).blocks[0] }
    /// Changes the first block and returns the new text.
    func edit(_ s: String, block i: Int = 0, _ f: (inout Block) -> Void) -> String {
        let n = VaultCodec.parse(s, names); var b = n.blocks; f(&b[i]); return VaultCodec.write(n, b, names).text
    }
    func day(_ s: String) -> Date { Day.date(s)! }

    @Test func kinds() {
        #expect(VaultCodec.parse("#### a\n- b\n  1) c\n- [/] d\n> e\n\n> [!tip]+ f\n> g\n\n~~~js\nh\n~~~\n***", names).blocks.map(\.kind) == [.h3, .bullet, .numbered, .task, .quote, .callout, .code, .divider])
        #expect(VaultCodec.parse("- a\n  - b\n\t\t- c\n- d", names).blocks.map(\.indent) == [0, 1, 2, 0])
        #expect(one("> [!tip]+ f\n> g").text == "f\ng"); #expect(one("> [!tip]+ f\n> g").language == "tip")
        #expect(one("a\nb  ").text == "a\nb")
        #expect(one("| a \\| b |\n| --- |").table == [["a | b"]])
        for s in ["$$\nx\n$$", "%% x %%", "<div>\nx\n</div>", "[^1]: x", "[a]: https://b.c", "\tcode"] { #expect(one(s).language == VaultCodec.verbatim, "\(s)"); #expect(one(s).text == s) }
    }
    @Test func cards() {
        let i = one("![[x.png|cap|340]]")
        #expect(i.kind == .image && i.asset == "Files/x.png" && i.width == 0.5 && i.text == "cap")
        #expect(one("![alt](Files/x.png)").kind == .image); #expect(one("![alt](https://a.b/x.png)").kind == .text)
        #expect(one("![[doc.pdf#page=2]]").kind == .file); #expect(one("[[Note]]").ref == noteID); #expect(one("![[Note]]").ref == noteID)
        #expect(one("[[Missing]]").kind == .text)
        #expect(edit("![[x.png|cap|340]] ^i") { $0.width = 1 } == "![[x.png|cap|680]] ^i")
        #expect(edit("![[x.png|cap|340]]") { $0.text = "" } == "![[x.png|340]]")
        #expect(edit("![alt](Files/x.png \"t\")") { $0.width = 0.5 } == "![alt|340](Files/x.png \"t\")")
    }
    @Test func markersStay() {
        #expect(edit("#### a ##  ^id\n") { $0.text = "b" } == "#### b ##  ^id\n")
        #expect(edit("* a ^id\n- b") { $0.text = "c" } == "* c ^id\n- b")
        #expect(edit("  3)  a\n") { $0.text = "b" } == "  3)  b\n")
        #expect(edit("- [>] a") { $0.text = "b" } == "- [>] b"); #expect(edit("- [X] a") { $0.text = "b" } == "- [X] b")
        #expect(edit("- [/] a") { $0.task!.state = .cancelled } == "- [-] a")
        #expect(edit("> [!warning]- T\n> a") { $0.text = "T\nb" } == "> [!warning]- T\n> b")
        #expect(edit("~~~~js x\na\n~~~~") { $0.text = "b" } == "~~~~js x\nb\n~~~~")
        #expect(edit("```\na\n```") { $0.text = "```\nb\n```" } == "````\n```\nb\n```\n````")
        #expect(edit("a\r\nb\r\n\r\nc") { $0.text = "x\ny\nz" } == "x\r\ny\r\nz\r\n\r\nc")
        #expect(edit("Title\n===\n") { $0.text = "New" } == "New\n===\n")
    }
    @Test func tables() {
        let t = "|A|  B  |\n|:-:|--:|\n|1|2|\n| 3 | 4 |\n"
        #expect(edit(t) { $0.table![2][1] = "x|y" } == "|A|  B  |\n|:-:|--:|\n|1|2|\n| 3 | x\\|y |\n")
        #expect(edit(t) { $0.table!.insert(["n", ""], at: 2) } == "|A|  B  |\n|:-:|--:|\n|1|2|\n| n |  |\n| 3 | 4 |\n")
        #expect(edit(t) { for i in $0.table!.indices { $0.table![i].insert("", at: 1) } }.contains("| :-: | --- | --: |"))
    }
    @Test func lists() {
        let n = VaultCodec.parse("- a\n\t- b\n- c\n", names); var b = n.blocks
        b.insert(Block(.bullet, "new", indent: 2), at: 2); b.append(Block(.task, "t"))
        #expect(VaultCodec.write(n, b, names).text == "- a\n\t- b\n\t\t- new\n- c\n- [ ] t\n")
        let m = VaultCodec.parse("* a\n    * b\n", names); b = m.blocks
        b.append(Block(.bullet, "c", indent: 1)); b.append(Block(.numbered, "d")); b.append(Block(.numbered, "e"))
        #expect(VaultCodec.write(m, b, names).text == "* a\n    * b\n    * c\n1. d\n2. e\n")
        #expect(edit("- a\n- b\n", block: 1) { $0.indent = 1 } == "- a\n\t- b\n")
        #expect(edit("- a\n\t- b\n\t\t- c\n", block: 1) { $0.indent = 0 } == "- a\n- b\n\t- c\n" || edit("- a\n\t- b\n\t\t- c\n", block: 1) { $0.indent = 0 } == "- a\n- b\n\t\t- c\n")
    }
    @Test func closesAnOpenFence() {
        let n = VaultCodec.parse("```js\na\n", names)
        #expect(VaultCodec.write(n, n.blocks + [Block(.text, "b")], names).text == "```js\na\n```\n\nb\n")
    }
    @Test func dividerNeverMakesFrontmatter() {
        let n = VaultCodec.parse("---\n\ntext\n", names)
        #expect(VaultCodec.parse(VaultCodec.write(n, n.blocks + [Block(.divider)], names).text, names).front.isEmpty)
    }

    @Test func tasks() {
        let s = "- [ ] Pay ➕ 2024-01-01 🔁 every month ⏳ 2024-02-01 📅 2024-02-03 #home ^t"
        let b = one(s)
        #expect(b.text == "Pay ➕ 2024-01-01 #home")
        #expect(b.task?.deadline == day("2024-02-03") && b.task?.schedule == day("2024-02-01") && b.task?.repeats == .monthly)
        #expect(edit(s) { $0.text = "Pay rent ➕ 2024-01-01 #home" } == "- [ ] Pay rent ➕ 2024-01-01 🔁 every month ⏳ 2024-02-01 📅 2024-02-03 #home ^t")
        #expect(edit(s) { $0.task!.deadline = self.day("2024-03-03") } == s.replacingOccurrences(of: "2024-02-03", with: "2024-03-03"))
        #expect(edit(s) { $0.task!.schedule = nil } == s.replacingOccurrences(of: " ⏳ 2024-02-01", with: ""))
        let u = one("- [ ] a 📅 2024-01-02 🔁 every 3 days when done ⏳ 2024-01-01")
        #expect(u.text == "a 🔁 every 3 days when done" && u.task?.repeats == nil && u.task?.deadline != nil && u.task?.schedule != nil)
        #expect(one("- [ ] on 📅 2024-01-02 we meet").task?.deadline == nil)
        #expect(one("- [ ] bad 📅 2024-02-31").text == "bad 📅 2024-02-31")
        #expect(one("- [x] a ✅ 2024-01-02").task?.completedAt == day("2024-01-02"))
        #expect(one("- [ ] a ⏰ 2024-01-02 09:30").task?.reminder != nil)
        #expect(edit("- [ ] a 📅 2024-01-02") { $0.task!.state = .done; $0.task!.completedAt = self.day("2024-01-05") } == "- [x] a 📅 2024-01-02 ✅ 2024-01-05")
        #expect(edit("- [ ] a 📅 2024-01-02") { $0.task!.reminder = self.day("2024-01-05") } == "- [ ] a ⏰ 2024-01-05 00:00 📅 2024-01-02")
        for r in RepeatRule.allCases { #expect(one("- [ ] a 🔁 \(VaultCodec.ruleText(r))").task?.repeats == r) }
        #expect(one("- [ ] multi 📅 2024-01-02\n  line").text == "multi\nline")
    }

    @Test func wikilinks() {
        let id = noteID.uuidString
        #expect(one("a [[Note]] b").text == "a [Note](kami://doc/\(id)) b")
        #expect(one("[[folder/Note#My head|al]] x").text == "[al](kami://doc/\(id)#My%20head) x")
        #expect(one("`[[Note]]` [[Nope]] \\[[Note]]").text == "`[[Note]]` [[Nope]] \\[[Note]]")
        #expect(edit("a [[folder/Note#My head|al]] and [[note]]") { $0.text += "!" } == "a [[folder/Note#My head|al]] and [[note]]!")
        #expect(edit("a") { $0.text = "a [Note](kami://doc/\(id)) [x](kami://doc/\(id)#h%20i) [gone](kami://doc/\(UUID().uuidString))" } == "a [[Note]] [[Note#h i|x]] [[gone]]")
        var d = Doc(blocks: [Block(.text, "[x](kami://doc/\(id)#h)")]); d.title = "t"
        #expect(d.references == [noteID])
        #expect(!edit("x") { $0.kind = .page; $0.ref = noteID; $0.text = "" }.contains("kami:"))
    }

    @Test func tags() {
        func t(_ s: String) -> [String] { VaultCodec.tags(VaultCodec.parse(s, names)) }
        #expect(t("---\ntags: [a, \"b c\", '#d']\n---\n#e `#f` x#g #1 #a/b") == ["a", "b c", "d", "e", "a/b"])
        #expect(t("---\ntags: a, b\n---\n") == ["a", "b"]); #expect(t("---\ntags:\n- a\n  # c\n- b # note\nx: 1\n---\n") == ["a", "b"])
        #expect(t("---\ntag: a\n---\n") == ["a"]); #expect(t("---\ntags: [a,\n  b]\n---\n") == ["a", "b"]); #expect(t("---\ntags:\n---\n").isEmpty)
        func set(_ f: String, _ add: [String], _ rm: [String]) -> String? { VaultCodec.setTags(f, add: add, remove: rm, eol: "\n") }
        #expect(set("---\nx: 1 # c\ntags:\n  - a\n  - b\ny: 2\n---\n", ["c"], ["a"]) == "---\nx: 1 # c\ntags:\n  - b\n  - c\ny: 2\n---\n")
        #expect(set("---\ntags: [a, 'b']\n---\n", ["c"], ["a"]) == "---\ntags: ['b', c]\n---\n")
        #expect(set("---\ntags: a # c\n---\n", ["2024"], []) == "---\ntags: [a, \"2024\"] # c\n---\n")
        #expect(set("---\nx: 1\n---\n", ["a"], []) == "---\nx: 1\ntags:\n  - a\n---\n"); #expect(set("", ["a"], []) == "---\ntags:\n  - a\n---\n")
        #expect(set("---\ntags:\n  - a\n---\n", [], ["a"]) == "---\ntags: []\n---\n"); #expect(set("---\ntags: |\n  a\n---\n", ["b"], []) == nil)
    }

    @Test func dailyFormats() {
        let d = day("2024-03-04")
        for (f, s) in [("YYYY-MM-DD", "2024-03-04"), ("DD.MM.YY", "04.03.24"), ("dddd, MMMM Do YYYY", "Monday, March 4th 2024"), ("YYYY/MM-MMMM/YYYY-MM-DD-ddd", "2024/03-March/2024-03-04-Mon"), ("[Day] D MMM YYYY", "Day 4 Mar 2024"), ("gggg-[W]ww-E YYYYDDDD", "2024-W10-1 2024064"), ("GGGG-[W]WW YYYY-MM-DD", "2024-W10 2024-03-04")] {
            #expect(DailyNotes.text(f, d) == s)
            #expect(DailyNotes(["format": f, "folder": "Daily/"]).day("Daily/" + s + ".md") == "2024-03-04", "\(f)")
        }
        // A trip changes the time zone while the app runs.
        let noon = ISO8601DateFormatter().date(from: "2026-12-23T15:00:00Z")!
        for (z, s) in [("Europe/Zurich", "2026-12-23 W52"), ("Asia/Tokyo", "2026-12-24 W52"), ("America/New_York", "2026-12-23 W52")] { #expect(DailyNotes.text("YYYY-MM-DD [W]WW", noon, zone: TimeZone(identifier: z)!) == s) }
        #expect(DailyNotes().day("2024-03-04 x.md") == nil); #expect(DailyNotes().day("2024-13-04.md") == nil)
    }
}

/// A vault in a temporary folder, with its own support and trash folders.
final class TempVault {
    let dir = tempDir()
    var root: URL { dir.appendingPathComponent("Vault") }
    var bin: URL { dir.appendingPathComponent("Bin") }
    var s: VaultStore!
    var docs: [UUID: Doc] = [:]
    init(_ files: [String: String]) throws {
        for d in [root.appendingPathComponent(".obsidian"), bin] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        for (p, t) in files { try put(p, t) }
        try open()
    }
    deinit { try? FileManager.default.removeItem(at: dir) }
    func open(_ prepare: (VaultStore) -> Void = { _ in }) throws {
        s = VaultStore(vault: root, home: dir.appendingPathComponent("Support"))
        let bin = bin
        s.trashFile = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString + ".md")) }
        s.download = { _ in }
        prepare(s)
        try s.createIfNeeded(name: "V")
        docs = Dictionary(uniqueKeysWithValues: try s.loadDocs().docs.map { ($0.id, $0) })
    }
    func url(_ p: String) -> URL { root.appendingPathComponent(p) }
    func put(_ p: String, _ t: String) throws {
        try FileManager.default.createDirectory(at: url(p).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(t.utf8).write(to: url(p))
    }
    func text(_ p: String) -> String? { (try? Data(contentsOf: url(p))).map { String(decoding: $0, as: UTF8.self) } }
    func names(_ sub: String = "") -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url(sub).path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    subscript(_ title: String) -> Doc { docs.values.first { $0.title == title }! }
    @discardableResult func sync() -> VaultChanges { let c = s.takeChanges(); for d in c.docs { docs[d.id] = d }; for i in c.removed { docs[i] = nil }; return c }
    func edit(_ title: String, _ f: (inout Doc) -> Void) throws { var d = self[title]; f(&d); docs[d.id] = try s.store(d); sync() }
}

@Suite struct VaultStoreTests {
    @Test func opensWithoutWriting() throws {
        let v = try TempVault(["A.md": "x", "Sub/Deep/B.md": "[[A]]", ".trash/C.md": "no", ".obsidian/app.json": "{}", "f.canvas": "{}"])
        func all() -> [String] { (FileManager.default.enumerator(atPath: v.root.path)!.allObjects as! [String]).sorted() }
        let before = all()
        #expect(v.docs.count == 2 && before == all() && v.names() == ["A.md", "Sub", "f.canvas"])
        #expect(v["B"].blocks[0].ref == v["A"].id)
        #expect(try v.s.loadMeta().folders.map(\.name) == ["Sub", "Deep"])
        #expect(VaultStore.isVault(v.root, known: [])); #expect(!VaultStore.isVault(v.bin, known: [])); #expect(VaultStore.isVault(v.bin, known: [v.bin.path]))
        // A workspace stays one, even if it was taken for a vault while its workspace.json was missing.
        let kami = v.dir.appendingPathComponent("W"); try WorkspaceStore(root: kami).createIfNeeded(name: "W"); #expect(!VaultStore.isVault(kami, known: [kami.path]))
        // A workspace never goes into a vault's own folder.
        #expect(WorkspaceStore.resolve(v.root) == v.root.appendingPathComponent("Kami"))
        let w = WorkspaceStore(root: v.dir.appendingPathComponent("W")); try w.createIfNeeded(name: "W")
        #expect(throws: WorkspaceError.self) { try w.copy(to: v.root) }
        for d in v.docs.values { try v.s.save(d) }
        #expect(before == all())
        #expect(throws: WorkspaceError.self) { try v.s.trashFiles() }; #expect(throws: WorkspaceError.self) { try v.s.copy(to: v.bin) }
    }

    @Test func corpusSurvivesOpeningAndSaving() throws {
        let v = try TempVault(Dictionary(uniqueKeysWithValues: corpus.enumerated().map { ("n\($0).md", $1) } + [("Note.md", ""), ("Other.md", ""), ("Files/x.png", "")]))
        for d in v.docs.values { var d = d; d.starred = true; d.icon = "x"; try v.s.store(d) }
        for (i, c) in corpus.enumerated() { #expect(try Data(contentsOf: v.url("n\(i).md")) == Data(c.utf8)) }
        try v.s.saveState(); try v.open()
        #expect(v["n3"].starred && v["n3"].icon == "x")
    }

    @Test func invalidTextIsLeftAlone() throws {
        let v = try TempVault(["A.md": "x"])
        let bad = Data([0x66, 0xFF, 0xFE, 0x0A]); try bad.write(to: v.url("Bad.md"))
        try v.open()
        #expect(v.docs.count == 1); #expect(try v.s.loadDocs().unreadable == ["bad.md"])
        let d = try v.s.store(Doc(title: "Bad", blocks: [Block(.text, "mine")]))
        #expect(d.title == "Bad 1"); #expect(try Data(contentsOf: v.url("Bad.md")) == bad)
    }

    @Test func editCreateReopen() throws {
        let v = try TempVault(["A.md": "one\n\ntwo\n"])
        let id = v["A"].id
        try v.edit("A") { $0.blocks[1].text = "2"; $0.style.wide = true }
        #expect(v.text("A.md") == "one\n\n2\n")
        #expect(v.s.snapshots(id).count == 1)
        let copy = v.s.snapshots(id)[0].url.deletingPathExtension().appendingPathExtension("md")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "one\n\ntwo\n")
        var n = Doc(title: "a/b: [x]", blocks: [Block(.text, "hi")]); n.tags = ["t"]
        let made = try v.s.store(n)
        #expect(made.title == "a-b- (x)" && v.text("a-b- (x).md") == "---\ntags:\n  - t\n---\nhi\n")
        #expect(try v.s.store(Doc(title: "a", blocks: [])).title == "a 1") // "A.md" is the same name on this disk
        #expect(try v.s.store(Doc(title: "", blocks: [Block()])).title == ""); #expect(v.text("Untitled.md") == "")
        try v.s.saveState(); try v.open()
        #expect(v["A"].id == id && v["A"].style.wide && v.docs[n.id]?.title == "a-b- (x)")
    }

    @Test func tagsOfANote() throws {
        let v = try TempVault(["A.md": "---\ntags: [x, y]\n---\nhi #z\n"])
        #expect(v["A"].tags == ["x", "y", "z"])
        var d = v["A"]; d.tags = ["y", "new"]
        let r = try v.s.store(d)
        #expect(v.text("A.md") == "---\ntags: [y, new]\n---\nhi #z\n"); #expect(r.tags == ["y", "new", "z"])
        #expect(v.s.takeChanges().messages.count == 1)
    }

    @Test func renameUpdatesLinks() throws {
        let links = "[[Old]] [[old|al]] [[Sub/Old#H|x]] `[[Old]]` ![[Old]]\n\n```\n[[Old]]\n```\n\n| a |\n| - |\n| [[Old\\|b]] |\n\n[m](Sub/Old.md#h) [n](<Sub/Old.md>)\n\n[[Old]]\n"
        let v = try TempVault(["Sub/Old.md": "self [[Old]] [[#H]]", "L.md": links, "P.md": "---\nup: \"[[Old]]\"\n---\n[[Older]]", "Other.md": "x"])
        let id = v["Old"].id, page = v["L"].blocks.last!.id
        try v.s.rename(id, to: "New name"); v.sync()
        #expect(v.names("Sub") == ["New name.md"])
        #expect(v.text("L.md") == "[[New name]] [[New name|al]] [[New name#H|x]] `[[Old]]` ![[New name]]\n\n```\n[[Old]]\n```\n\n| a |\n| - |\n| [[New name\\|b]] |\n\n[m](Sub/New%20name.md#h) [n](<Sub/New name.md>)\n\n[[New name]]\n")
        #expect(v.text("P.md") == "---\nup: \"[[New name]]\"\n---\n[[Older]]"); #expect(v.text("Sub/New name.md") == "self [[New name]] [[#H]]")
        #expect(v.docs[id]?.title == "New name"); #expect(v["L"].blocks.last!.id == page && v["L"].blocks.last!.ref == id)
        // Only the letter case changes.
        try v.s.rename(id, to: "new Name"); v.sync()
        #expect(v.names("Sub") == ["new Name.md"] && v.docs[id]?.title == "new Name")
        try v.s.rename(v["Other"].id, to: "L"); v.sync()
        #expect(v.names() == ["L 1.md", "L.md", "P.md", "Sub"])
    }

    @Test func sameNamesInTwoFolders() throws {
        let v = try TempVault(["a/N.md": "A", "b/N.md": "B", "a/x.md": "[[N]]", "b/x2.md": "[[N]]", "top.md": "[[b/N]] [[N]]"])
        let a = v.docs.values.first { $0.title == "N" && $0.blocks[0].text == "A" }!.id
        #expect(v["x"].blocks[0].ref == a)
        // The other note of that name must not take over the link.
        try v.s.move(v["x"].id, to: v["x2"].folderID); v.sync()
        #expect(v.text("b/x.md") == "[[a/N]]" && v.text("b/x2.md") == "[[N]]")
        try v.s.rename(a, to: "M"); v.sync()
        #expect(v.text("b/x.md") == "[[M]]" && v.text("top.md") == "[[b/N]] [[M]]")
    }

    @Test func foldersFollowTheApp() throws {
        let v = try TempVault(["Work/A.md": "![[Work/files/p.png]] ![i](files/p.png) [b](../B.md)", "Work/files/p.png": "png", "B.md": "[[Work/A]] [[A]]", "Work/.keep": ""])
        var m = try v.s.loadMeta()
        #expect(m.folders.map(\.name) == ["Work", "files"])
        let work = m.folders[0].id
        m.folders.append(Folder(name: "Top")); m = try v.s.apply(m)
        let top = m.folders.last!.id
        #expect(v.names() == ["B.md", "Top", "Work"])
        m.folders[0].name = "Job"; m.folders[0].parentID = top; m = try v.s.apply(m); v.sync()
        #expect(v.names("Top/Job") == ["A.md", "files"])
        #expect(v.text("B.md") == "[[A]] [[A]]" && v.text("Top/Job/A.md") == "![[p.png]] ![i](files/p.png) [b](../../B.md)")
        #expect(v["A"].folderID == work && v["A"].blocks[0].text.contains("p.png"))
        #expect(v.s.holdsOtherFiles(work))
        m.folders.removeAll { $0.id == work }; m = try v.s.apply(m)
        #expect(m.folders.contains { $0.id == work } && v.names("Top/Job") == ["A.md", "files"]); #expect(v.sync().messages.first?.isError == true)
        m.folders.append(Folder(name: "Empty")); m = try v.s.apply(m); m.folders.removeLast(); m = try v.s.apply(m)
        #expect(v.names() == ["B.md", "Top"])
        try v.s.saveState(); try v.open(); #expect(try v.s.loadMeta().folders.first { $0.name == "Job" }?.id == work)
    }

    @Test func attachmentsMoveWithTheirLinks() throws {
        let v = try TempVault(["A.md": "![[p.png|200]]\n\n![x](img/p.png)", "img/p.png": "1"])
        try v.s.moveFile("img/p.png", to: "media/q r.png"); v.sync()
        #expect(v.text("A.md") == "![[q r.png|200]]\n\n![x](media/q%20r.png)" && v["A"].blocks.map(\.asset) == ["media/q r.png", "media/q r.png"])
    }

    @Test func conflictKeepsBoth() throws {
        let v = try TempVault(["A.md": "one\n"])
        try v.put("A.md", "outside\n")
        try v.edit("A") { $0.blocks[0].text = "mine" }
        #expect(v.text("A.md") == "mine\n")
        let c = v.names().first { $0.hasPrefix("A (conflict ") }
        #expect(c.flatMap(v.text) == "outside\n" && v.docs.count == 2)
        // A program that writes in the very last moment.
        v.s.beforeSwap = { try? v.put("A.md", "late\n") }
        try v.edit("A") { $0.blocks[0].text = "mine again" }
        #expect(v.text("A.md") == "mine again\n" && v.names().compactMap(v.text).contains("late\n"))
        v.s.beforeSwap = {}
        // Same contents, only a new date: no conflict.
        let n = v.names().count
        try v.put("A.md", "mine again\n"); try v.edit("A") { $0.blocks[0].text = "3" }
        #expect(v.names().count == n)
    }

    @Test func outsideChanges() throws {
        let v = try TempVault(["A.md": "one\n\ntwo\n", "B.md": "[[Later]] x", "C.md": "c"])
        let a = v["A"], c = v["C"]
        try v.put("A.md", "one\n\n2\n\nthree\n"); try v.put("Later.md", "l")
        try FileManager.default.createDirectory(at: v.url("D"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: v.url("C.md"), to: v.url("D/C2.md"))
        v.s.refresh(); let r = v.sync()
        #expect(v.docs[a.id]!.blocks.map(\.text) == ["one", "2", "three"]); #expect(v.docs[a.id]!.blocks[0].id == a.blocks[0].id && v.docs[a.id]!.blocks[1].id == a.blocks[1].id)
        #expect(v["B"].blocks[0].text.contains("kami://doc/")); #expect(v.docs[c.id]?.title == "C2" && r.folders?.map(\.name) == ["D"])
        // Pages with unsaved edits are left alone, and saving them finds the conflict.
        try v.put("A.md", "again"); v.s.refresh(busy: [a.id]); #expect(!v.sync().docs.contains { $0.id == a.id })
        try FileManager.default.removeItem(at: v.url("D/C2.md")); v.s.refresh(); #expect(v.sync().removed == [c.id])
        try v.put("D/C2.md", "back"); v.s.refresh(); v.sync(); #expect(v["C2"].id == c.id)
        // Deleted by another app while it is being edited here.
        var d = v.docs[a.id]!; try FileManager.default.removeItem(at: v.url("A.md")); d.blocks[0].text = "kept"; try v.s.store(d)
        #expect(v.text("A.md")?.hasPrefix("kept") == true)
        // Moved by another app while it is being edited here.
        try FileManager.default.moveItem(at: v.url("A.md"), to: v.url("D/A.md")); d.blocks[0].text = "moved"; try v.s.store(d)
        #expect(v.text("A.md") == nil && v.text("D/A.md")?.hasPrefix("moved") == true)
    }

    @Test func aMissingVaultIsNotEmpty() throws {
        let v = try TempVault(["A.md": "x"])
        try FileManager.default.moveItem(at: v.root, to: v.dir.appendingPathComponent("away"))
        #expect(!v.s.refresh()); #expect(v.sync().removed.isEmpty)
        var d = v["A"]; d.blocks[0].text = "y"
        #expect(throws: WorkspaceError.self) { try v.s.store(d) }; #expect(!FileManager.default.fileExists(atPath: v.root.path))
        #expect(throws: WorkspaceError.self) { try v.open() }
    }

    @Test func trashAndRestore() throws {
        let raw = "\u{FEFF}* x \r\n\r\n\r\ny"
        let v = try TempVault(["S/A.md": raw, "B.md": "[[A]]"])
        let id = v["A"].id
        try v.s.trash(id); v.sync()
        #expect(v.names("S").isEmpty && v.docs[id]?.trashedAt != nil && v["B"].blocks[0].kind == .text)
        #expect(try FileManager.default.contentsOfDirectory(atPath: v.bin.path).count == 1)
        try FileManager.default.removeItem(at: v.url("S")); try v.open()
        #expect(v.docs[id]?.trashedAt != nil)
        try v.s.restore(id); v.sync()
        #expect(v.text("S/A.md") == raw && v.docs[id]?.trashedAt == nil && v["B"].blocks[0].ref == id)
        try v.s.trash(id); try v.put("S/A.md", "other"); v.s.refresh(); try v.s.restore(id); v.sync()
        #expect(v.text("S/A.md") == "other" && v.text("S/A 1.md") == raw)
        try v.s.trash(id); try v.s.deletePermanently(id); #expect(v.s.load(id) == nil)
    }

    @Test func attachments() throws {
        let v = try TempVault(["N/A.md": "x", ".obsidian/app.json": "{\"attachmentFolderPath\":\"./files\"}"])
        let src = v.dir.appendingPathComponent("My pic#1.png"); try Data([1]).write(to: src)
        let id = v["A"].id, p = try v.s.importAsset(src, for: id), q = try v.s.importAsset(src, for: id)
        #expect(p == "N/files/My pic1.png" && q == "N/files/My pic1 1.png")
        try v.edit("A") { var b = Block(.image, "cap"); b.asset = p; b.width = 0.5; $0.blocks.append(b) }
        #expect(v.text("N/A.md") == "x\n\n![[My pic1.png|cap|340]]")
        #expect(try v.s.importAsset(v.url(p), for: nil) == p)
        try FileManager.default.createSymbolicLink(at: v.url("out"), withDestinationURL: v.bin); try Data([2]).write(to: v.bin.appendingPathComponent("s.png"))
        for bad in ["../x", "/etc/hosts", "a/../../b", ".obsidian/app.json", "out/s.png", ""] { #expect(v.s.asset(bad) == nil, "\(bad)") }
        #expect(v.s.asset(p) != nil)
        #expect(v.s.resolve("files/My%20pic1.png", from: id).file != nil); #expect(v.s.resolve("A.md#x", from: id).page == id); #expect(v.s.resolve("../../x", from: id).file == nil)
    }

    @Test func dailyNotes() throws {
        let v = try TempVault([".obsidian/daily-notes.json": "{\"folder\":\"Days\",\"format\":\"YYYY/YYYY-MM-DD\",\"template\":\"T/Day\"}", "T/Day.md": "# {{title}}\r\n{{date:DD.MM}} {{ date }}\r\n- [ ] ", "Days/2024/2024-01-01.md": "old"])
        #expect(v["2024-01-01"].daily == "2024-01-01")
        let d = try v.s.dailyNote(Day.date("2024-05-06")!)!; v.sync()
        #expect(v.text("Days/2024/2024-05-06.md") == "# 2024-05-06\r\n06.05 2024-05-06\r\n- [ ] " && d.daily == "2024-05-06" && v.docs[d.id]?.folderID != nil)
        #expect(try v.s.dailyNote(Day.date("2024-05-06")!)?.id == d.id)
        let w = try TempVault([:]); #expect(try w.s.dailyNote(Day.date("2024-05-06")!)?.title == "2024-05-06"); #expect(w.names() == ["2024-05-06.md"])
    }

    @Test func boardsStayOutside() throws {
        let v = try TempVault(["A.md": "x"])
        let b = try v.s.store(Doc(title: "A", kind: .whiteboard)); #expect(b.title == "A 1" && v.names() == ["A.md"])
        try v.edit("A") { var p = Block(.page); p.ref = b.id; $0.blocks.append(p) }
        #expect(v.text("A.md") == "x\n\n[[A 1]]")
        var r = b; r.title = "Map"; try v.s.store(r); try v.s.rename(b.id, to: r.title); v.sync()
        #expect(v.text("A.md") == "x\n\n[[Map]]")
        try v.s.saveState(); try v.open(); #expect(v["A"].blocks[1].ref == b.id)
    }

    @Test func aBoardKeepsItsNameWhileTyping() throws {
        let v = try TempVault(["Plan.md": "x", "L.md": ""]), b = try v.s.store(Doc(title: "Map", kind: .whiteboard)); v.docs[b.id] = b
        try v.edit("L") { var p = Block(.page); p.ref = b.id; $0.blocks = [p] }
        for t in ["My ", "", "Plan"] {
            var d = b; d.title = t; d.starred = true
            let r = try v.s.store(d); v.sync()
            #expect(r.title == t && v.s.load(b.id)?.title == "Map" && v.s.load(b.id)?.starred == true && v.text("L.md") == "[[Map]]\n")
            #expect(v.s.needsRename(d) == !t.isEmpty)
        }
        try v.s.rename(b.id, to: "Plan"); v.sync()
        #expect(v.docs[b.id]?.title == "Plan 1" && v.text("L.md") == "[[Plan 1]]\n")
        // Templates have no name that has to be free.
        var t = Doc(title: "T"); t.isTemplate = true; try v.s.store(t); t.title = "Plan"; #expect(try v.s.store(t).title == "Plan" && v.s.load(t.id)?.title == "Plan")
    }

    @Test func boardsHaveVersions() throws {
        let v = try TempVault([:])
        var d = Doc(title: "C", kind: .collection); d.collection?.items = [CollectionItem(title: "one")]
        try v.s.store(d); #expect(v.s.snapshots(d.id).isEmpty)
        d.collection?.items = []; try v.s.store(d); try v.s.store(d)
        #expect(v.s.snapshots(d.id).count == 1); #expect(try v.s.read(v.s.snapshots(d.id)[0]).collection?.items.count == 1)
    }

    @Test func attachmentsOfBoardsMoveToo() throws {
        let v = try TempVault(["img/a.png": "1"])
        var b = Doc(title: "B", kind: .whiteboard), i = BoardItem(.image, x: 0, y: 0); i.asset = "img/a.png"; b.board = [i]
        var t = Doc(title: "T"), k = Block(.image); k.asset = "img/a.png"; t.isTemplate = true; t.blocks = [k]
        try v.s.store(b); try v.s.store(t)
        var m = try v.s.loadMeta(); m.folders[0].name = "pics"; _ = try v.s.apply(m); v.sync()
        #expect(v.docs[b.id]?.board?[0].asset == "pics/a.png" && v.docs[t.id]?.blocks[0].asset == "pics/a.png"); #expect(v.s.load(b.id)?.board?[0].asset == "pics/a.png")
        // Moved by another program, it is found by its name.
        try FileManager.default.moveItem(at: v.url("pics"), to: v.url("else")); v.s.refresh()
        #expect(v.s.asset("pics/a.png")?.path.hasSuffix("else/a.png") == true)
        var n = Doc(title: "New"); n.blocks = [v.docs[t.id]!.blocks[0]]; try v.s.store(n); #expect(v.text("New.md") == "![[a.png]]\n")
        try v.put("two/a.png", "2"); v.s.refresh(); #expect(v.s.asset("pics/a.png") == nil) // could be either
    }

    @Test func deletingAFolderMovesItsSubfolders() throws {
        let v = try TempVault(["S/x/B.md": "b", "S/S/C.md": "c"])
        var m = try v.s.loadMeta()
        let s = m.folders.first { $0.name == "S" && $0.parentID == nil }!.id
        for i in m.folders.indices where m.folders[i].parentID == s { m.folders[i].parentID = nil }
        m.folders.removeAll { $0.id == s }; m = try v.s.apply(m)
        #expect(v.names() == ["S", "x"] && v.names("S") == ["C.md"] && v.names("x") == ["B.md"]); #expect(Set(m.folders.map(\.name)) == ["S", "x"] && v.sync().messages.isEmpty)
    }

    @Test func tagsKeepTheirSpelling() throws {
        for f in ["---\ntags:\n  - Node.js # keep me\n  - R&D\n  - my project\n---\n", "---\ntags: [C++, v1.2, \"b c\"]\n---\n"] {
            let v = try TempVault(["A.md": f + "x\n"]), n = v["A"].tags.count
            try v.edit("A") { $0.blocks[0].text = "y" }; #expect(v.text("A.md") == f + "y\n")
            try v.edit("A") { $0.tags.append("new one") }
            #expect(v["A"].tags.count == n + 1 && v["A"].tags.last == "new-one"); #expect(v.text("A.md")?.contains(n == 3 && f.contains("#") ? "- Node.js # keep me" : "C++, v1.2, \"b c\"") == true)
            try v.edit("A") { $0.tags.removeFirst() }; #expect(v["A"].tags.count == n)
        }
    }

    @Test func newDailySettingsApplyAtOnce() throws {
        let v = try TempVault(["Journal/2024-01-01.md": "x", "2024-01-02.md": "y"]), id = v["2024-01-01"].id
        #expect(v.docs[id]?.daily == nil && v["2024-01-02"].daily != nil)
        try v.put(".obsidian/daily-notes.json", "{\"folder\":\"Journal\"}"); v.s.refresh(); v.sync()
        #expect(v.docs[id]?.daily == "2024-01-01" && v["2024-01-02"].daily == nil)
        #expect(try v.s.dailyNote(Day.date("2024-01-01")!)?.daily == "2024-01-01")
    }

    @Test func importedNotesStayExact() throws {
        let v = try TempVault(["Sub/A.md": "a", "Note.md": "n"]), text = "---\ntags: [x]\nstatus: open\n---\n#### Four\r\n- [ ] t 📅 2024-01-02\n[[A]]\n"
        let u = v.dir.appendingPathComponent("Note.txt"); try Data(text.utf8).write(to: u)
        let d = try v.s.importNote(u, to: v["A"].folderID)!; v.sync()
        #expect(v.text("Sub/Note.md") == text && d.tags == ["x"] && d.folderID == v["A"].folderID && d.references == [v["A"].id]); #expect(d.blocks.contains { $0.task?.deadline != nil })
        #expect(try v.s.importNote(u, to: nil)?.title == "Note 1")
    }

    @Test func readOnlyNotesAreNotOverwritten() throws {
        let v = try TempVault(["A.md": "see [[B]]", "B.md": "b"]); chmod(v.url("A.md").path, 0o444)
        #expect(throws: WorkspaceError.self) { try v.edit("A") { $0.blocks[0].text = "new" } }
        try v.s.rename(v["B"].id, to: "C"); #expect(v.text("A.md") == "see [[B]]"); #expect(v.sync().messages.contains { $0.isError })
        chmod(v.url("A.md").path, 0o644); v.s.refresh(); #expect(v.text("A.md") == "see [[C]]")
    }

    @Test func aLateChangeIsNeverLost() throws {
        // The name leaves no room for "(conflict …)".
        let long = String(repeating: "n", count: 250), v = try TempVault([long + ".md": "one"])
        v.s.beforeSwap = { try? v.put(long + ".md", "late") }
        try v.edit(long) { $0.blocks[0].text = "mine" }
        #expect(v.text(long + ".md") == "mine" && v.names().count == 2 && v.names().compactMap(v.text).contains("late"))
        #expect(try v.s.duplicate(v[long].id) != nil)
        // Nowhere to put the copy, because its path would be too long: the note goes back as it was.
        var deep = ""; while (v.s.root.path + "/" + deep).utf8.count < 930 { deep += String(repeating: "d", count: 40) + "/" }
        let room = 1010 - (VaultStore.real(v.root.path)! + "/" + deep).utf8.count, name = String(repeating: "z", count: room) + ".md"
        v.s.beforeSwap = {}; try v.put(deep + name, "one"); v.s.refresh(); v.sync()
        v.s.beforeSwap = { try? v.put(deep + name, "late") }
        #expect(throws: (any Error).self) { try v.edit(String(name.dropLast(3))) { $0.blocks[0].text = "mine" } }
        #expect(v.text(deep + name) == "late")
    }

    @Test func aFailedSaveMakesNoCopies() throws {
        // Changed by another program, but not writable: every try to save would leave one more conflict file.
        let v = try TempVault(["A.md": "one"]), id = v["A"].id; try v.put("A.md", "theirs"); chmod(v.url("A.md").path, 0o444)
        for t in ["m", "mi", "mine"] { #expect(throws: WorkspaceError.self) { try v.edit("A") { $0.blocks[0].text = t } } }
        #expect(v.names() == ["A.md"] && v.text("A.md") == "theirs" && v.s.snapshots(id).isEmpty)
        // The copy can be made, but not the exchange.
        chmod(v.url("A.md").path, 0o644); v.s.beforeSwap = { chflags(v.url("A.md").path, UInt32(UF_IMMUTABLE)) }
        for t in ["m", "mi", "mine"] { #expect(throws: (any Error).self) { try v.edit("A") { $0.blocks[0].text = t } }; chflags(v.url("A.md").path, 0) }
        #expect(v.names().count == 2 && v.s.snapshots(id).count == 1)
        v.s.beforeSwap = {}; try v.edit("A") { $0.blocks[0].text = "mine" }
        #expect(v.text("A.md") == "mine" && Set(v.names().compactMap(v.text)) == ["mine", "theirs"] && v.names().count == 2)
        // A later change is a new conflict, even with the same text.
        try v.put("A.md", "theirs"); try v.edit("A") { $0.blocks[0].text = "again" }; #expect(v.names().count == 3)
    }

    @Test func emptyLinesStayWhileTheNoteIsOpen() throws {
        // The editor's empty lines have no place in the file, but the caret may be in one.
        let v = try TempVault(["A.md": "x", "2024-01-02.md": "y"])
        for n in ["A", "2024-01-02"] { try v.edit(n) { $0.blocks.append(Block()) } }
        let a = v["A"], d = v["2024-01-02"]
        try v.s.rename(a.id, to: "B"); v.sync(); #expect(v.docs[a.id]?.title == "B" && v.docs[a.id]?.blocks == a.blocks)
        try v.put(".obsidian/daily-notes.json", "{\"folder\":\"J\"}"); v.s.refresh(); v.sync()
        #expect(v.docs[d.id]?.daily == nil && v.docs[d.id]?.blocks == d.blocks)
        try v.put("B.md", "z"); v.s.refresh(); v.sync(); #expect(v.docs[a.id]?.blocks.map(\.text) == ["z"])
    }

    @Test func symlinksAndAttributes() throws {
        let v = try TempVault(["A.md": "a"])
        try Data("far".utf8).write(to: v.bin.appendingPathComponent("far.md"))
        try FileManager.default.createSymbolicLink(at: v.url("L.md"), withDestinationURL: v.bin.appendingPathComponent("far.md"))
        let born = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o600, .creationDate: born], ofItemAtPath: v.url("A.md").path)
        try v.open()
        try v.edit("L") { $0.blocks[0].text = "near" }; try v.edit("A") { $0.blocks[0].text = "b" }
        #expect(try String(contentsOf: v.bin.appendingPathComponent("far.md"), encoding: .utf8) == "near")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: v.url("L.md").path).hasSuffix("far.md"))
        let a = try FileManager.default.attributesOfItem(atPath: v.url("A.md").path)
        #expect(a[.posixPermissions] as? Int == 0o600 && a[.creationDate] as? Date == born && abs((a[.modificationDate] as! Date).timeIntervalSinceNow) < 60)
    }

    @Test func notesStillInTheCloud() throws {
        let v = try TempVault(["Cloud.md": "real", "B.md": "[[Cloud]]"])
        final class Flag: @unchecked Sendable { var on = true }
        let f = Flag(); var asked: [String] = []
        try v.open { $0.isDataless = { p, _ in f.on && p == "Cloud.md" }; $0.download = { asked.append($0.lastPathComponent) } }
        #expect(v.docs.count == 1 && v.s.waiting == 1 && asked == ["Cloud.md"] && v["B"].blocks[0].text == "[[Cloud]]")
        #expect(try v.s.store(Doc(title: "Cloud", blocks: [Block(.text, "mine")])).title == "Cloud 1"); #expect(v.text("Cloud.md") == "real")
        v.s.refresh(); #expect(v.sync().removed.isEmpty && v.s.waiting == 1)
        f.on = false; v.s.refresh(); v.sync()
        #expect(v["Cloud"].blocks[0].text == "real" && v.s.waiting == 0 && v["B"].blocks[0].ref == v["Cloud"].id)
        // A note that macOS moved back to the cloud keeps its text here and can't be overwritten or deleted.
        f.on = true; v.s.refresh(); #expect(v.sync().removed.isEmpty)
        var d = v["Cloud"]; d.blocks[0].text = "new"
        #expect(throws: WorkspaceError.self) { try v.s.store(d) }; #expect(throws: WorkspaceError.self) { try v.s.trash(d.id) }
        #expect(v.text("Cloud.md") == "real")
        f.on = false; try v.s.store(d); #expect(v.text("Cloud.md") == "new")
    }

    @Test func duplicateIsExact() throws {
        let v = try TempVault(["A.md": "*  a  \r\n\r\n\r\n"])
        #expect(try v.s.duplicate(v["A"].id)?.title == "A copy"); #expect(v.text("A copy.md") == v.text("A.md"))
    }

    @Test func aLinkHasNoAppAddress() throws {
        let v = try TempVault(["A.md": "a", "B.md": "b"])
        let b = v["B"].id
        var n = Doc(title: "New one"); v.s.reserve(n)
        try v.edit("A") { $0.blocks[0].text = "[B](kami://doc/\(b.uuidString)) [New one](kami://doc/\(n.id.uuidString))" }
        #expect(v.text("A.md") == "[[B]] [[New one]]")
        n.blocks = [Block(.text, "x")]; try v.s.store(n); #expect(v.names() == ["A.md", "B.md", "New one.md"])
    }

    static let rich = "#### Deep ^h\n> [!tip]- T\n\n| a | b |\n|:-:|--:|\n| 1 | [[B]] |\n- [>] fwd ^t\n\t* sub\n\n~~~js\nx\n~~~\n1) one\n\n![alt](p.png \"title\")\nsee [[S/B|my friend]] #foo\nTitle\n===\n"

    @Test func undoAfterSavingADeletion() throws {
        let v = try TempVault(["A.md": Self.rich, "S/B.md": "b", "p.png": "1"]), a = v["A"].blocks
        for i in a.indices { for n in 1...(a.count - i) {
            try v.edit("A") { $0.blocks.removeSubrange(i..<(i + n)); if $0.blocks.isEmpty { $0.blocks = [Block()] } }
            #expect(v.text("A.md") != Self.rich)
            try v.edit("A") { $0.blocks = a }
            #expect(v.text("A.md") == Self.rich, "\(i) \(n) \(v.text("A.md")!.debugDescription)")
        } }
        // Changed after it came back: the marker still is the old one.
        try v.edit("A") { $0.blocks.removeFirst() }; try v.edit("A") { $0.blocks = a; $0.blocks[0].text = "Deeper" }
        #expect(v.text("A.md")?.hasPrefix("#### Deeper ^h\n> [!tip]- T") == true)
    }

    @Test func pastedBlocksKeepTheirSource() throws {
        let v = try TempVault(["A.md": Self.rich, "S/B.md": "b", "p.png": "1", "N.md": "n"]), a = v["A"], n = v["N"].id
        func copy() -> [(old: Block, new: Block)] { a.blocks.map { var b = $0; b.id = UUID(); return ($0, b) } }
        // Cut from one note, pasted into another one.
        try v.edit("A") { $0.blocks = [Block()] }
        let c = copy()
        v.s.carry(c.map { ($0.old.id, $0.new.id) }, into: n) { id in v.docs.values.contains { $0.blocks.contains { $0.id == id } } }
        try v.edit("N") { $0.blocks = c.map(\.new) }
        let t = v.text("N.md")!
        for x in ["#### Deep ^h\n", "> [!tip]- T\n", "|:-:|--:|", "- [>] fwd ^t\n\t* sub", "~~~js\nx\n~~~", "1) one", "![alt](p.png \"title\")", "Title\n==="] { #expect(t.contains(x), "\(x) in \(t)") }
        // A second copy is not the block that other notes link to.
        let d = copy()
        v.s.carry(d.map { ($0.old.id, $0.new.id) }, into: n) { id in v.docs.values.contains { $0.blocks.contains { $0.id == id } } }
        try v.edit("N") { $0.blocks += d.map(\.new) }
        #expect(v.text("N.md")!.components(separatedBy: "^h").count == 2 && v.text("N.md")!.components(separatedBy: "#### Deep").count == 3)
    }

    @Test func versionsComeBackExactly() throws {
        let raw = "\u{FEFF}---\nx: 1\n---\n" + Self.rich
        let v = try TempVault(["A.md": raw, "S/B.md": "b", "p.png": "1", "L.md": "hi #foo\n"]), id = v["A"].id, l = v["L"].id
        try v.edit("A") { $0.blocks = [Block(.text, "all new")] }; try v.edit("L") { $0.blocks[0].text = "hi" }
        try v.s.saveState(); try v.open()
        #expect(v["A"].id == id)
        try v.s.restoreVersion(id, v.s.snapshots(id).last!); v.sync()
        #expect(v.text("A.md") == raw); #expect(v.s.snapshots(id).count == 2)
        #expect(try String(contentsOf: v.s.snapshots(id)[0].url.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8).hasSuffix("all new\n"))
        #expect(try v.s.copyVersion(id, v.s.snapshots(id).last!)?.title == "A (earlier version)"); #expect(v.text("A (earlier version).md") == raw)
        // The same through an ordinary save, as `mutate` does it.
        let p = try v.s.read(v.s.snapshots(l).last!)
        try v.edit("L") { $0.blocks = p.blocks; $0.tags = p.tags }; #expect(v.text("L.md") == "hi #foo\n")
        try v.edit("L") { $0.blocks[0].text = "hi"; $0.tags = [] }; try v.edit("L") { $0.blocks[0].text = "hi #foo"; $0.tags = ["foo"] }
        #expect(v.text("L.md") == "hi #foo\n")
        // Without the exact copy, the blocks have to do.
        let s = v.s.snapshots(l).last!; try FileManager.default.removeItem(at: s.url.deletingPathExtension().appendingPathExtension("md"))
        try v.edit("L") { $0.blocks[0].text = "x" }; try v.s.restoreVersion(l, s); #expect(v.text("L.md") == "hi #foo\n")
    }
    @Test func aVersionFollowsRenames() throws {
        let v = try TempVault(["A.md": "see [[B]] `[[B]]`\n\n[[B]]\n", "B.md": "b"]), id = v["A"].id
        try v.edit("A") { $0.blocks = [Block(.text, "x")] }
        try v.s.rename(v["B"].id, to: "C"); try v.s.saveState(); try v.open()
        try v.s.restoreVersion(id, v.s.snapshots(id).last!)
        #expect(v.text("A.md") == "see [[C|B]] `[[B]]`\n\n[[C]]\n")
    }

    @Test func linksToVanishedNotesStay() throws {
        let v = try TempVault(["A.md": "see [[B|my friend]] x\n\n[[B]]\n\n[[S/Foo#H|al]] and [[Foo]]\n", "B.md": "b", "S/Foo.md": "f"])
        let a = v["A"], b = v["B"].id
        for p in ["B.md", "S/Foo.md"] { try FileManager.default.removeItem(at: v.url(p)) }
        v.s.refresh(); v.sync()
        #expect(v["A"].blocks[1].kind == .text)
        try v.edit("A") { $0.blocks = a.blocks; $0.blocks[2].text += " more" }
        #expect(v.text("A.md") == "see [[B|my friend]] x\n\n[[B]]\n\n[[S/Foo#H|al]] and [[Foo]] more\n" || v.text("A.md") == "see [[B|my friend]] x\n\n[[B]]\n\n[[Foo#H|al]] and [[Foo]] more\n", "\(v.text("A.md")!)")
        // Also after a restart, and once the note is back the links lead to it again.
        try v.s.saveState(); try v.open()
        try v.edit("A") { $0.blocks[1] = a.blocks[1]; $0.blocks[0].text = "[x](kami://doc/\(b.uuidString))" }
        #expect(v.text("A.md")?.hasPrefix("[[B|x]]\n\n[[B]]\n") == true)
        try v.put("B.md", "b"); v.s.refresh(); v.sync(); #expect(v["A"].references.contains(b))
        // A page nobody knows is reported.
        try v.s.store({ var d = v["A"]; var p = Block(.page); p.ref = UUID(); d.blocks.append(p); return d }()); #expect(v.sync().messages.contains { $0.isError })
    }

    @Test func undoAfterARenameKeepsNewNames() throws {
        let t = "see [[B]] #1\n\n[m](B.md)\n\n| x |\n| - |\n| [[B]] |\n\n%% [[B]] %%\n\n![[f/p.png]]\n"
        let v = try TempVault(["A.md": t, "B.md": "b", "f/p.png": "1"]), before = v["A"]
        try v.edit("A") { $0.blocks[0].text += "!"; $0.blocks.removeSubrange(1...4) }
        try v.s.rename(v["B"].id, to: "C"); try v.s.moveFile("f/p.png", to: "g/q.png")
        let c = v.sync()
        #expect(c.relinked == [before.id] && c.relinks.count == 2)
        try v.edit("A") { $0.blocks = before.blocks.map { b in c.relinks.reduce(b) { $1(before.id, $0) } } }
        #expect(v.text("A.md") == t.replacingOccurrences(of: "B", with: "C").replacingOccurrences(of: "f/p.png", with: "q.png"), "\(v.text("A.md")!)")
    }

    @Test func aLockedNoteIsUpdatedLater() throws {
        let v = try TempVault(["S/L.md": "[[Old]] [m](../Old.md)\n", "Old.md": "o", "K.md": "[[Old]]"]), old = v["Old"].id
        #expect(chflags(v.url("S/L.md").path, UInt32(UF_IMMUTABLE)) == 0); defer { chflags(v.url("S/L.md").path, 0) }
        try v.s.rename(old, to: "New")
        #expect(v.sync().messages.contains { $0.isError && $0.text.contains("“L”") }); #expect(v.text("K.md") == "[[New]]")
        // Another rename and a restart in between.
        try v.s.rename(old, to: "Newer"); try v.s.saveState(); try v.open(); v.s.refresh(); v.sync()
        #expect(v.text("S/L.md") == "[[Old]] [m](../Old.md)\n")
        chflags(v.url("S/L.md").path, 0)
        v.s.refresh(); #expect(v.text("S/L.md") == "[[Newer]] [m](../Newer.md)\n"); #expect(v.sync().messages.count == 1)
        #expect(!FileManager.default.fileExists(atPath: v.s.support.appendingPathComponent("links.json").path))
        #expect(v["L"].references == [old])
    }

    @Test func aRenameSurvivesACrash() throws {
        let v = try TempVault(["L.md": "[[Old]] [[Board]]\n", "F/Old.md": "o", "P.md": "[m](F/Old.md)", "Q.md": "[[New]]"])
        struct Crash: Error {}
        let links = v.s.support.appendingPathComponent("links.json"), saved = v.dir.appendingPathComponent("saved.json")
        // The state of the disk right after the move, before any note is rewritten.
        var notes: [String: String] = [:]
        v.s.afterMove = { try? FileManager.default.copyItem(at: links, to: saved); for n in ["L.md", "P.md"] { notes[n] = v.text(n) } }
        try v.s.rename(v["Old"].id, to: "New"); #expect(v.text("L.md") == "[[New]] [[Board]]\n" && !FileManager.default.fileExists(atPath: links.path))
        for (n, t) in notes { try v.put(n, t) }; try FileManager.default.copyItem(at: saved, to: links)
        try v.open()
        #expect(v.text("L.md") == "[[New]] [[Board]]\n" && v.text("P.md") == "[m](F/New.md)" && v.text("Q.md") == "[[New]]")
        #expect(!FileManager.default.fileExists(atPath: links.path))
        // Cut off before the move: nothing happened, so nothing is changed.
        try FileManager.default.moveItem(at: v.url("F/New.md"), to: v.url("F/Old.md")); for (n, t) in notes { try v.put(n, t) }; try FileManager.default.copyItem(at: saved, to: links)
        try v.open(); #expect(v.text("L.md") == notes["L.md"] && v.text("P.md") == notes["P.md"] && !FileManager.default.fileExists(atPath: links.path))
    }

    @Test func aNoteFromTheCloudIsUpdatedOnArrival() throws {
        let v = try TempVault(["Cloud.md": "[[Old]] [[Old#H|x]]", "Old.md": "o"])
        final class Flag: @unchecked Sendable { var on = true }
        let f = Flag()
        try v.open { $0.isDataless = { p, _ in f.on && p == "Cloud.md" } }
        try v.s.rename(v["Old"].id, to: "New"); v.sync(); #expect(v.text("Cloud.md") == "[[Old]] [[Old#H|x]]")
        f.on = false; v.s.refresh(); v.sync()
        #expect(v.text("Cloud.md") == "[[New]] [[New#H|x]]" && v["Cloud"].references == [v["New"].id])
    }

    @Test func noAppAddressInAnyFile() throws {
        let v = try TempVault(["A.md": "see [[S/B|b]] x\n\ntwo\n", "S/B.md": "b", "p.png": "1", "Doc.md": "```\n[x](kami://doc/00000000-0000-0000-0000-000000000001)\n```\n"]), b = v["B"].id.uuidString
        let link = "[B](kami://doc/\(b)#Two%20words)"
        try v.edit("A") { $0.blocks[0].turn(into: .code) }
        #expect(v.text("A.md") == "```\nsee [[S/B|b]] x\n```\n\ntwo\n" && v["A"].blocks[0].text == "see [[S/B|b]] x", "\(v.text("A.md")!.debugDescription)")
        for k in BlockKind.allCases where ![.divider, .page].contains(k) {
            try v.edit("A") {
                var x = Block(k, "t \(link) `\(link)` kami://doc/\(b)"); x.asset = "p.png"; x.url = k == .bookmark ? "kami://doc/\(b)" : nil
                if k == .table { x.text = ""; x.table = [["h"], [link + " `" + link + "`"]] }
                $0.blocks = [x]
            }
            #expect(v.text("A.md")?.contains("kami:") == false, "\(k): \(v.text("A.md")!)")
        }
        // What the user wrote about the app stays.
        try v.edit("Doc") { $0.blocks[0].text += "\nmore" }; #expect(v.text("Doc.md") == "```\n[x](kami://doc/00000000-0000-0000-0000-000000000001)\nmore\n```\n")
    }

    @Test func aMovedVaultKeepsItsData() throws {
        let v = try TempVault(["A.md": "[[Board]]", "B.md": "b"])
        try v.s.store(Doc(title: "Board", kind: .whiteboard)); try v.edit("A") { $0.starred = true }; try v.s.trash(v["B"].id); try v.s.saveState()
        func open(_ u: URL, ask: (String) -> Bool = { _ in false }) throws -> [Doc] {
            let s = VaultStore(vault: u, home: v.dir.appendingPathComponent("Support")); s.trashFile = { _ in }
            _ = try s.claim(ask: ask); try s.createIfNeeded(name: "V"); return try s.loadDocs().docs
        }
        let there = v.dir.appendingPathComponent("Elsewhere"); try FileManager.default.moveItem(at: v.root, to: there)
        let d = try open(there)
        #expect(d.count == 3 && d.contains { $0.title == "Board" } && d.contains { $0.trashedAt != nil } && d.first { $0.title == "A" }?.starred == true)
        // On another drive it is a new folder: only the user can tell.
        let far = v.dir.appendingPathComponent("Far"); try FileManager.default.copyItem(at: there, to: far); try FileManager.default.removeItem(at: there)
        var asked: String?
        #expect(try open(far) { asked = $0; return true }.count == 3); #expect(asked?.hasSuffix("Elsewhere") == true)
        // A copy next to the original is a vault of its own.
        let twin = v.dir.appendingPathComponent("Twin"); try FileManager.default.copyItem(at: far, to: twin)
        #expect(try open(twin) { _ in Issue.record("asked"); return true }.count == 1); #expect(try open(far).count == 3)
    }

    @Test func performance() throws {
        let body = (0..<12).map { "## Part \($0)\n\nSome text with **bold** and [[Note \($0 * 7)]] and a [link](https://a.b).\n\n- one\n\t- two #tag\n- [ ] task 📅 2024-01-0\($0 % 9 + 1)\n\n" }.joined()
        let v = try TempVault(Dictionary(uniqueKeysWithValues: (0..<2000).map { ("F\($0 % 40)/Note \($0).md", "---\ntags: [a]\n---\n" + body) }))
        func time(_ f: () throws -> Void) rethrows -> Double { let t = Date(); try f(); return -t.timeIntervalSinceNow }
        try v.s.saveState()
        let open = try time { try v.open() }, scan = time { v.s.refresh() }
        let save = try time { try v.edit("Note 7") { $0.blocks[0].text += "!" } }, rename = try time { try v.s.rename(v["Note 9"].id, to: "X"); v.sync() }
        print("PERF open \(open) refresh \(scan) save \(save) rename \(rename)")
        #expect(v.docs.count == 2000 && open < 15 && scan < 3 && save < 1)
    }
}
