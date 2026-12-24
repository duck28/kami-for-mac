import Foundation
import Testing
@testable import KamiCore

@Suite struct TextSpanTests {
    func span(_ b: [Block], _ i: Int, _ p: Int, _ j: Int, _ q: Int) -> TextSpan { TextSpan(TextPoint(b[i].id, p), TextPoint(b[j].id, q)) }

    @Test func deletesExactly() throws {
        let b = [Block(.h1, "Hello world"), Block(.text, "middle"), Block(.divider), Block(.bullet, "last line")]
        for s in [span(b, 0, 6, 3, 5), span(b, 3, 5, 0, 6)] {
            let (r, c) = try #require(b.replacing(s))
            #expect(r.map(\.text) == ["Hello line"]); #expect(r[0].kind == .h1); #expect(r[0].id == b[0].id)
            #expect(c == TextPoint(b[0].id, 6))
        }
    }
    @Test func keepsBlocksOutside() throws {
        let b = ["a", "bcd", "efg", "h"].map { Block(.text, $0) }
        let (r, _) = try #require(b.replacing(span(b, 1, 1, 2, 2)))
        #expect(r.map(\.text) == ["a", "bg", "h"]); #expect(r[0] == b[0]); #expect(r[2] == b[3])
    }
    @Test func wholePage() throws {
        let b = [Block(.h1, "One"), Block(.image), Block(.task, "Two")]
        let (r, c) = try #require(b.replacing(span(b, 0, 0, 2, 3)))
        #expect(r.count == 1); #expect(r[0].text.isEmpty); #expect(r[0].kind == .text); #expect(c.block == r[0].id)
        #expect(b.slice(span(b, 0, 0, 2, 3)).map(\.kind) == [.h1, .image, .task])
    }
    @Test func onlyBlocksWithoutText() throws {
        let b = [Block(.text, "a"), Block(.divider), Block(.divider), Block(.text, "b")]
        let (r, c) = try #require(b.replacing(span(b, 1, 0, 2, 0)))
        #expect(r.map(\.text) == ["a", "", "b"]); #expect(c.block == r[1].id)
    }
    @Test func copiesExactly() {
        let b = [Block(.text, "Hello world"), Block(.bullet, "mid"), Block(.text, "last line")]
        #expect(b.slice(span(b, 0, 6, 2, 4)).map(\.text) == ["world", "mid", "last"])
        #expect(b.slice(span(b, 0, 11, 1, 3)).map(\.text) == ["mid"])
        #expect(b.slice(span(b, 0, 2, 0, 4)).map(\.text) == ["ll"])
    }
    @Test func marksStayPaired() throws {
        let b = [Block(.text, "a **bold text** b"), Block(.text, "x *it al* y")]
        let s = span(b, 0, 9, 1, 6) // after "bold ", before "al"
        #expect(b.slice(s).map(\.text) == ["**text** b", "x *it* "])
        let (r, _) = try #require(b.replacing(s))
        #expect(InlineMarkdown.plain(r[0].text) == "a bold al y")
    }
    @Test func linksAreNeverCut() {
        let b = [Block(.text, "see [the page](http://x.ch) now"), Block(.text, "end")]
        #expect(b.slice(span(b, 0, 8, 1, 3)).map(\.text) == ["[the page](http://x.ch) now", "end"])
    }
    @Test func collapsedToggleKeepsHidden() throws {
        var t = Block(.toggle, "Toggle"); t.collapsed = true
        let b = [t, Block(.text, "hidden", indent: 1), Block(.text, "after")]
        let (r, _) = try #require(b.replacing(span(b, 0, 3, 2, 2)))
        #expect(r.map(\.text) == ["Togter", "hidden"])
        #expect(b.slice(span(b, 0, 3, 2, 2)).map(\.text) == ["gle", "af"])
        let (all, _) = try #require(b.replacing(span(b, 0, 0, 2, 2)))
        #expect(!all.contains { $0.text == "hidden" })
    }
    @Test func codeIsNotJoined() throws {
        let b = [Block(.text, "text"), Block(.code, "let a = 1")]
        let (r, _) = try #require(b.replacing(span(b, 0, 2, 1, 4)))
        #expect(r.map(\.text) == ["te", "a = 1"]); #expect(r.map(\.kind) == [.text, .code])
    }
    @Test func pastesOver() throws {
        let b = ["one", "two", "three"].map { Block(.text, $0) }
        let (r, c) = try #require(b.replacing(span(b, 0, 1, 2, 2), with: [Block(.text, "X")]))
        #expect(r.map(\.text) == ["oXree"]); #expect(c.offset == 2)
        let (m, d) = try #require(b.replacing(span(b, 0, 1, 2, 2), with: [Block(.h2, "X"), Block(.bullet, "Y")]))
        #expect(m.map(\.text) == ["o", "X", "Y", "ree"]); #expect(d == TextPoint(m[2].id, 1)); #expect(Set(m.map(\.id)).count == 4)
    }
    @Test func formatsAndUndoesFormat() throws {
        let b = [Block(.text, "Hello world"), Block(.code, "code"), Block(.text, "last line")]
        let (r, s) = try #require(b.formatting(span(b, 0, 6, 2, 4), "**"))
        #expect(r.map(\.text) == ["Hello **world**", "code", "**last** line"])
        #expect(r.slice(s).map { InlineMarkdown.plain($0.text) } == ["world", "code", "last"])
        let (back, _) = try #require(r.formatting(s, "**"))
        #expect(back.map(\.text) == b.map(\.text))
    }
    @Test func staleSpan() {
        let b = [Block(.text, "abc")]
        #expect(b.resolve(TextSpan(TextPoint(UUID(), 0), TextPoint(b[0].id, 1))) == nil)
        #expect(b.resolve(TextSpan(TextPoint(b[0].id, 0), TextPoint(b[0].id, 9))) == nil)
    }
    @Test func boldAndItalicEndTogether() {
        for (s, p) in [("***both***", "both"), ("**bold *both***", "bold both"), ("*it **both***", "it both"), ("*a***b**", "ab"), ("**a***b*", "ab"), ("**a** 2 * 3", "a 2 * 3"), ("**a * b**", "a * b")] { #expect(InlineMarkdown.plain(s) == p, "\(s)") }
    }
    @Test func collapsedToggleAtTheEnd() throws {
        var t = Block(.toggle, "T"); t.collapsed = true
        let b = [Block(.text, "a"), t, Block(.text, "hidden", indent: 1), Block(.text, "z")]
        #expect(b.slice(span(b, 0, 0, 1, 1)).map(\.text) == ["a", "T", "hidden"])
        #expect(try #require(b.replacing(span(b, 0, 0, 1, 1))).blocks.map(\.text) == ["", "z"])
        #expect(try #require(b.replacing(span(b, 0, 0, 1, 0))).blocks.contains { $0.text == "hidden" })
    }
    @Test func snapsOutOfNestedMarks() throws {
        let b = [Block(.text, "intro"), Block(.text, "***Warning*** now")]
        #expect(try #require(b.replacing(span(b, 0, 5, 1, 10))).blocks.map(\.text) == ["intro now"])
        #expect(b.slice(span(b, 0, 5, 1, 10)).map(\.text) == ["***Warning***"])
        let c = [Block(.text, "**[ab](u) more** y"), Block(.text, "two")]
        #expect(try #require(c.replacing(span(c, 0, 4, 1, 0))).blocks.map(\.text) == ["two"])
    }
    @Test func sourceBlockStaysApartFromCode() throws {
        var a = Block(.code, "> [!note] T\n> body"), c = Block(.code, "x = 1\ny = 2"); a.language = VaultCodec.verbatim; c.language = "python"
        #expect(try #require([a, c].replacing(span([a, c], 0, 11, 1, 6))).blocks.map(\.text) == ["> [!note] T", "y = 2"])
    }
    @Test func marksWorkAtTheSeam() {
        for (a, o, b, q) in [("*one* x", 5, "y *two*", 2), ("_one_ x", 5, "y two", 2), ("see _that word_", 9, "x two", 2), ("**one** x", 7, "y **two**", 2)] {
            let j = InlineMarkdown.join(a, to: o, b, from: q)
            #expect(!InlineMarkdown.plain(j.text).contains { "*_".contains($0) }, "\(j.text)")
        }
        for (one, p, two, q, new) in [("see _that word_ now", 9, "next line", 2, "new"), ("**see _that word_ now**", 11, "**next line**", 4, ""), ("*that word* x", 5, "a two", 2, "*new*")] {
            let b = [Block(.text, one), Block(.text, two)], r = b.replacing(span(b, 0, p, 1, q), with: new.isEmpty ? [] : [Block(.text, new)])!
            #expect(r.blocks.count == 1 && !InlineMarkdown.plain(r.blocks[0].text).contains { "*_".contains($0) }, "\(r.blocks[0].text)")
        }
    }
    /// Pressing a format twice on any selection changes no visible text and leaves the marks of other kinds.
    @Test func formattingNeverHarmsText() {
        let texts = ["**Note** this is text", "**a** *b*", "a **b *c* d** e", "some *italic*", "*Note*: text", "some **bold** x", "==**all** of it==", "x `co de` y", "a [link](http://u.v) b", "~~*x* y~~ z", "C:\\Temp\\", "plain words"]
        for s in texts { for mark in ["**", "*", "~~", "=="] { let n = s.utf16.count; for p in 0..<n { for q in (p + 1)...n {
            let a = InlineMarkdown.snap(s, p, up: false), z = InlineMarkdown.snap(s, q, up: true)
            let one = InlineMarkdown.set(mark, !InlineMarkdown.has(mark, s, NSRange(location: a, length: z - a)), s, NSRange(location: a, length: z - a))
            #expect(InlineMarkdown.plain(one.0) == InlineMarkdown.plain(s), "\(mark) \(p)-\(q) \(s) → \(one.0)")
            let two = InlineMarkdown.set(mark, !InlineMarkdown.has(mark, one.0, one.1), one.0, one.1)
            #expect(InlineMarkdown.plain(two.0) == InlineMarkdown.plain(s), "\(mark) \(p)-\(q) \(s) → \(one.0) → \(two.0)")
        } } } }
    }
    /// Whatever is selected, the visible text left and the visible text copied add up to what was there.
    @Test func nothingLostNothingLeft() throws {
        let texts = ["plain words here", "a **bold *both* text** b", "x `co de` ==mark me== y", "emoji 👩‍👩‍👧 é end", "~~out~~ [link](http://a.b) z", ""]
        let b = texts.map { Block(.text, $0) }
        func vis(_ l: [Block]) -> String { l.map { InlineMarkdown.plain($0.text) }.joined() }
        for i in b.indices { for j in i..<b.count { for p in 0...texts[i].utf16.count { for q in 0...texts[j].utf16.count where i < j || p < q {
            let s = span(b, i, p, j, q), cut = b.slice(s), (rest, c) = try #require(b.replacing(s))
            #expect(vis(cut).count + vis(rest).count == vis(b).count, "\(i),\(p) – \(j),\(q): \(cut.map(\.text)) | \(rest.map(\.text))")
            let n = rest.first { $0.id == c.block }?.text.utf16.count
            #expect(n.map { c.offset <= $0 } == true)
        } } } }
    }
}
