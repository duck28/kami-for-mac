import Foundation
import Testing
@testable import KamiCore

func tempDir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("kami-test-" + UUID().uuidString) }

@Suite struct InlineTests {
    @Test func nested() {
        let runs = InlineMarkdown.runs("a **b *c* d** `x**y**`")
        #expect(runs.map(\.0) == ["a ", "b ", "c", " d", " ", "x**y**"])
        #expect(runs[2].1 == [.bold, .italic])
    }
    @Test func leavesPlainTextAlone() {
        for s in ["2 * 3 * 4", "snake_case_name", "**open", "a ` b", "[x] y", "🙂 ok"] { #expect(InlineMarkdown.plain(s) == s) }
    }
    @Test func link() { #expect(InlineMarkdown.runs("see [it](https://a.b)").last?.1 == [.link("https://a.b")]) }
    @Test func toggleRoundTrip() {
        let (t, r) = InlineMarkdown.toggle("**", in: "one two", range: NSRange(location: 4, length: 3))
        #expect(t == "one **two**")
        #expect(InlineMarkdown.toggle("**", in: t, range: r).0 == "one two")
        #expect(InlineMarkdown.toggle("*", in: t, range: r).0 == "one ***two***")
    }
}

@Suite struct MarkdownTests {
    @Test func roundTrip() {
        let md = "# One\n\ntext\n\n- a\n  - b\n1. x\n2. y\n- [ ] open\n- [x] done\n\n> q\n\n```swift\nlet a = 1\n\n// b\n```\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n---"
        let b = MarkdownCodec.blocks(from: md)
        #expect(b.map(\.kind) == [.h1, .text, .bullet, .bullet, .numbered, .numbered, .task, .task, .quote, .code, .table, .divider])
        #expect(b[3].indent == 1)
        #expect(MarkdownCodec.markdown(b) == md)
    }
    @Test func filesAndPagesRoundTrip() {
        var f = Block(.file, "a.pdf"); f.asset = "X.pdf"; var p = Block(.page); p.ref = UUID()
        let b = MarkdownCodec.blocks(from: MarkdownCodec.markdown([f, p]))
        #expect(b.map(\.kind) == [.file, .page]); #expect(b[0].asset == "X.pdf"); #expect(b[1].ref == p.ref)
    }
    @Test func fileNamesAreEscaped() {
        for n in ["Pasted image 1.png", "a (b) 100%.png", "ü#?.png", "img/a b.png", "%20.png"] {
            var i = Block(.image, "cap"), f = Block(.file, "x"); i.asset = n; f.asset = n
            let md = MarkdownCodec.markdown([i, f])
            #expect(!md.contains(where: { $0 == " " }) && md.filter { $0 == "(" }.count == 2, "\(md)")
            #expect(MarkdownCodec.blocks(from: md).map(\.asset) == [n, n], "\(md)")
        }
        #expect(MarkdownCodec.blocks(from: "![](assets/a b.png)")[0].asset == "a b.png")
    }
    @Test func unevenTable() { #expect(MarkdownCodec.blocks(from: "|a|b|\n|-|-|\n|1|")[0].table == [["a", "b"], ["1", ""]]) }
}

@Suite struct StoreTests {
    @Test func saveLoadHistory() throws {
        let s = WorkspaceStore(root: tempDir()); defer { try? FileManager.default.removeItem(at: s.root) }
        try s.createIfNeeded(name: "T")
        let d = Doc(title: "Hello", blocks: [Block(.task, "t")])
        try s.save(d)
        try Data("{".utf8).write(to: s.docs.appendingPathComponent("broken.json"))
        let r = try s.loadDocs()
        #expect(r.docs.first?.blocks == d.blocks)
        #expect(r.unreadable == ["broken.json"])
        #expect(try s.snapshot(d)); #expect(try !s.snapshot(d))
        #expect(try s.read(s.snapshots(d.id)[0]).title == "Hello")
        s.pruneHistory(days: 1, now: Date().addingTimeInterval(3 * 86400))
        #expect(s.snapshots(d.id).isEmpty)
    }
    @Test func moving() throws {
        let base = tempDir(); defer { try? FileManager.default.removeItem(at: base) }
        let s = WorkspaceStore(root: base.appendingPathComponent("a")); try s.createIfNeeded(name: "T")
        try s.save(Doc(title: "X")); _ = try s.importAsset(Data([1, 2]), ext: "png")
        #expect(throws: WorkspaceError.self) { try s.copy(to: s.root.appendingPathComponent("in")) }
        let to = base.appendingPathComponent("b"); try s.copy(to: to)
        #expect(try WorkspaceStore(root: to).loadDocs().docs.count == 1)
        #expect(throws: WorkspaceError.self) { try s.copy(to: to) }
    }
    @Test func strayFilesAreReported() throws {
        let s = WorkspaceStore(root: tempDir()); defer { try? FileManager.default.removeItem(at: s.root) }
        try s.createIfNeeded(name: "T")
        let d = Doc(title: "Real"); try s.save(d)
        try FileManager.default.copyItem(at: s.url(d.id), to: s.docs.appendingPathComponent("\(d.id) 2.json"))
        let r = try s.loadDocs()
        #expect(r.docs.count == 1); #expect(r.stray.map(\.doc.id) == [d.id])
    }
    @Test func metaMerge() {
        var base = WorkspaceMeta(name: "A"); base.folders = [Folder(name: "x"), Folder(name: "y")]
        var local = base; local.folders.removeFirst(); local.folders.append(Folder(name: "mine"))
        var disk = base; disk.name = "B"; disk.folders[1].name = "y2"; disk.folders.append(Folder(name: "theirs"))
        let m = WorkspaceMeta.merge(base: base, local: local, disk: disk)
        #expect(m.name == "B"); #expect(m.folders.map(\.name) == ["y2", "theirs", "mine"])
    }
    @Test func resolve() throws {
        let d = tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        #expect(WorkspaceStore.resolve(d) == d)
        try Data().write(to: d.appendingPathComponent("mine.txt"))
        #expect(WorkspaceStore.resolve(d).lastPathComponent == "Kami")
        // Notes that happen to be in a folder of that name stay alone as well.
        try FileManager.default.createDirectory(at: d.appendingPathComponent("Kami"), withIntermediateDirectories: true); try Data().write(to: d.appendingPathComponent("Kami/a.txt"))
        #expect(WorkspaceStore.resolve(d).path.hasSuffix("Kami/Kami"))
    }
    @Test func assetNamesStayInside() {
        let s = WorkspaceStore(root: tempDir())
        #expect(s.asset("../x") == nil); #expect(s.asset("a.png") != nil)
    }
}

@Suite struct LogicTests {
    @Test func repeatingTask() {
        var t = TaskInfo(); t.repeats = .weekly; t.schedule = Day.date("2026-01-01")
        t.complete(now: Day.date("2026-01-20")!)
        #expect(t.state == .todo); #expect(Day.key(t.schedule!) == "2026-01-22")
        var w = TaskInfo(); w.repeats = .weekdays; w.schedule = Day.date("2026-12-25")
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        w.complete(now: Day.date("2026-12-25")!, calendar: c)
        #expect(Day.key(w.schedule!) == "2026-12-28")
    }
    @Test func search() {
        let a = Doc(title: "Zürich trip", blocks: [Block(.text, "pack **bags**")]), b = Doc(title: "Other", blocks: [Block(.text, "zurich bags")])
        #expect(Search.keyword("zurich bags", in: [b, a]).map(\.docID) == [a.id, b.id])
        #expect(Search.keyword("nope", in: [a, b]).isEmpty)
        #expect(Search.chunks(String(repeating: "x", count: 2000)).count == 3)
        #expect(abs(Search.cosine([1, 0], [1, 0]) - 1) < 1e-6)
    }
    @Test func searchCacheFollowsChanges() async {
        var a = Doc(title: "A", blocks: [Block(.text, "pack **bags**")]); let b = Doc(title: "B", blocks: [Block(.text, "Zürich bags")]), c = SearchCache()
        #expect(await c.keyword("BAGS", in: [a, b]) == Search.keyword("BAGS", in: [a, b])); #expect(await c.keyword("zurich", in: [a, b]).map(\.docID) == [b.id])
        a.blocks[0].text = "shoes" // the date stays the same
        #expect(await c.keyword("bags", in: [a, b]).map(\.docID) == [b.id]); #expect(await c.keyword("shoes", in: [a]).map(\.docID) == [a.id])
        let docs = [a, b], stopped = Task { while !Task.isCancelled { await Task.yield() }; return await c.keyword("bags", in: docs) }
        stopped.cancel(); #expect(await stopped.value.isEmpty)
    }
    @Test func oldestDailyNoteWins() {
        var a = Doc(title: "a"), b = Doc(title: "b"), c = Doc(title: "c")
        a.daily = "2026-12-24"; b.daily = a.daily; a.created = Date(timeIntervalSince1970: 2); b.created = Date(timeIntervalSince1970: 1)
        #expect([a, b, c].dailies == ["2026-12-24": b] && [c, b, a].dailies == ["2026-12-24": b])
        c.daily = a.daily; c.created = b.created
        #expect([a, b, c].dailies == [c, a, b].dailies)
    }
    @Test func semanticThresholdAndMerge() {
        let a = UUID(), b = UUID()
        func e(_ id: UUID, _ v: [Float]) -> IndexEntry { IndexEntry(docID: id, model: "m", modified: Date(), chunks: [IndexChunk(text: "t", vector: [0, 1]), IndexChunk(text: "best", vector: v)]) }
        let hits = Search.semantic([1, 0], in: [e(a, [1, 0.1]), e(b, [0.3, 1])], threshold: 0.5)
        #expect(hits.map(\.docID) == [a]); #expect(hits[0].snippet == "best")
        #expect(Search.semantic([1, 0, 0], in: [e(a, [1, 0])], threshold: 0.5).isEmpty)
        #expect(Search.merge([[SearchHit(docID: b, score: 1, snippet: "")], hits, hits]).first?.docID == a)
        #expect(EmbeddingProfile.of("nomic-embed-text:latest").query == "search_query: ")
    }
    @Test func indexFiles() throws {
        let s = WorkspaceStore(root: tempDir()); defer { try? FileManager.default.removeItem(at: s.root) }
        let e = IndexEntry(docID: UUID(), model: "m", modified: Date(timeIntervalSinceReferenceDate: 5), chunks: [IndexChunk(text: "t", vector: [0, -1.5, .pi])]), old = UUID()
        try s.saveIndex(e)
        try Data(#"{"docID":"\#(old.uuidString)","model":"m","modified":1,"chunks":[{"text":"o","vector":[1,0.5]}]}"#.utf8).write(to: s.indexURL(old))
        #expect(s.loadIndex().first { $0.docID == e.docID } == e && s.loadIndex().first { $0.docID == old }?.chunks[0].vector == [1, 0.5])
        #expect(s.indexLoader(pages: [e.docID])() == [e]); #expect(!FileManager.default.fileExists(atPath: s.indexURL(old).path))
    }
    @Test func undoKeepsChangesFromElsewhere() {
        let a = Block(.text, "a"), b = Block(.text, "b"), mine = Block(.text, "mine"), theirs = Block(.text, "theirs")
        func t(_ b: Block, _ s: String) -> Block { var x = b; x.text = s; return x }
        // Typed "a!", deleted `mine`; then another program added a block and changed `b`.
        let old = [t(a, "a!"), b], new = [t(a, "a!"), theirs, t(b, "B")]
        #expect([a, b, mine].rebased(from: old, to: new) == [a, theirs, t(b, "B"), mine])
        #expect([a, b].rebased(from: old, to: [t(a, "a!")]) == [a]); #expect([b].rebased(from: old, to: [theirs] + old) == [theirs, b])
        #expect(old.rebased(from: old, to: new) == new)
    }
    @Test func undoOfALongPageIsUpdatedQuickly() {
        let old = (0..<2000).map { Block(.text, "\($0)") }; var new = old; new.insert(Block(.text, "theirs"), at: 1000)
        let t = Date(); for _ in 0..<20 { #expect(old.rebased(from: old, to: new).count == 2001) }
        print("PERF rebase", Date().timeIntervalSince(t)); #expect(Date().timeIntervalSince(t) < 3)
    }
    @Test func linksAreReadAgainAfterAChange() {
        var c = LinkCache(), p = Block(.page); p.ref = UUID()
        var d = Doc(title: "x", blocks: [p]); #expect(c.references(d) == [p.ref!])
        d.blocks.append(Block(.text, "[a](kami://doc/\(d.id.uuidString))")); #expect(c.references(d) == [p.ref!, d.id])
        d.blocks = []; var i = BoardItem(.page, x: 0, y: 0); i.ref = d.id; d.board = [i]; #expect(c.references(d) == [d.id])
        var data = CollectionData(), item = CollectionItem(); item.docID = p.ref; data.items = [item]; d.collection = data; #expect(c.references(d) == [d.id, p.ref!])
    }
    @Test func collectionSortKeepsEmptyLast() {
        var c = CollectionData(); let p = Property("N", .number); c.properties = [p]
        c.items = ["10", "", "9"].map { v in var i = CollectionItem(title: v); i.values[p.id.uuidString] = v; return i }
        c.sortBy = p.id
        #expect(c.visibleItems.map(\.title) == ["9", "10", ""])
        c.ascending = false
        #expect(c.visibleItems.map(\.title) == ["10", "9", ""])
    }
    @Test func stream() throws {
        #expect(try OllamaClient.events(line: #"{"message":{"role":"assistant","content":"Hi"},"done":false}"#) == [.text("Hi")])
        let e = try OllamaClient.events(line: #"{"message":{"content":"","tool_calls":[{"function":{"name":"search","arguments":{"query":"a"}}}]}}"#)
        guard case .tools(let t) = e[0] else { Issue.record("no tool"); return }
        #expect(t[0].function.arguments["query"]?.string == "a")
        #expect(throws: OllamaError.server("x")) { try OllamaClient.events(line: #"{"error":"x"}"#) }
        #expect(try OllamaClient(host: "localhost:11434").isLocal)
        #expect(try !OllamaClient(host: "https://example.com").isLocal)
    }
    @Test func cloudModelsAreRecognised() throws {
        func model(_ j: String) throws -> OllamaModel { try JSONDecoder().decode(OllamaModel.self, from: Data(j.utf8)) }
        #expect(try !model(#"{"name":"gemma4:12b","size":1}"#).isCloud)
        #expect(try model(#"{"name":"gpt-oss:120b-cloud","size":1}"#).isCloud)
        #expect(try model(#"{"name":"mine","size":1,"remote_host":"https://ollama.com:443"}"#).isCloud)
    }
    @Test func htmlIsEscapedAndLockable() throws {
        let d = Doc(title: "<b>", blocks: [Block(.text, "<script> [x](javascript:alert)"), Block(.text, "secret")])
        let h = try HTMLExport.page(d, options: HTMLOptions(), asset: { _ in nil }, title: { _ in nil })
        #expect(!h.contains("<script>")); #expect(!h.contains("href=\"javascript"))
        var o = HTMLOptions(); o.password = "pw"
        #expect(try !HTMLExport.page(d, options: o, asset: { _ in nil }, title: { _ in nil }).contains("secret"))
    }
}
