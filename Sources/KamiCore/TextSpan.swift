import Foundation

public struct TextPoint: Equatable, Sendable {
    public var block: UUID, offset: Int
    public init(_ block: UUID, _ offset: Int) { self.block = block; self.offset = offset }
}

/// A selection of text that may run over several blocks. Offsets are UTF-16. A block without text is always selected as a whole.
public struct TextSpan: Equatable, Sendable {
    public var anchor: TextPoint, head: TextPoint
    public init(_ anchor: TextPoint, _ head: TextPoint) { self.anchor = anchor; self.head = head }
}

public extension Array where Element == Block {
    /// The span in page order, moved outward where it would cut through a link or a mark. Nil if it no longer fits these blocks.
    func resolve(_ s: TextSpan) -> (first: Int, start: Int, last: Int, end: Int)? {
        guard let a = firstIndex(where: { $0.id == s.anchor.block }), let h = s.head.block == s.anchor.block ? a : firstIndex(where: { $0.id == s.head.block }) else { return nil }
        let back = h < a || h == a && s.head.offset < s.anchor.offset
        let (i, p, j, q) = back ? (h, s.head.offset, a, s.anchor.offset) : (a, s.anchor.offset, h, s.head.offset)
        let m = self[i].text.utf16.count, n = self[j].text.utf16.count
        guard p >= 0, q >= 0, !self[i].kind.isTextual || p <= m, !self[j].kind.isTextual || q <= n else { return nil }
        func snap(_ b: Block, _ o: Int, _ up: Bool) -> Int { b.kind.isTextual ? b.kind == .code ? o : InlineMarkdown.snap(b.text, o, up: up) : up ? b.text.utf16.count : 0 }
        return (i, snap(self[i], p, false), j, snap(self[j], q, true))
    }
    /// What the span covers of the block at `k`.
    func covered(_ k: Int, _ r: (first: Int, start: Int, last: Int, end: Int)) -> NSRange? {
        guard k >= r.first, k <= r.last else { return nil }
        let from = k == r.first ? r.start : 0, to = k == r.last ? r.end : self[k].text.utf16.count
        return NSRange(location: from, length: Swift.max(0, to - from))
    }
    /// End of the blocks hidden in the collapsed toggle at `i`; `i + 1` for any other block.
    private func hiddenEnd(_ i: Int) -> Int {
        var e = i + 1
        if self[i].kind == .toggle, self[i].collapsed { while e < count, self[e].indent > self[i].indent { e += 1 } }
        return e
    }
    /// End of the blocks that go with the selection. A collapsed toggle at its end, selected as a whole, takes what it hides along.
    private func spanEnd(_ r: (first: Int, start: Int, last: Int, end: Int)) -> Int {
        r.first < r.last && r.end == self[r.last].text.utf16.count ? hiddenEnd(r.last) : r.last + 1
    }
    private func cut(_ i: Int, _ o: Int) -> (String, String) {
        let s = self[i].text as NSString
        return self[i].kind == .code ? (s.substring(to: o), s.substring(from: o)) : InlineMarkdown.cut(self[i].text, at: o)
    }

    /// The selected text as blocks, with their ids.
    func slice(_ span: TextSpan) -> [Block] {
        guard let r = resolve(span) else { return [] }
        if r.first == r.last {
            var b = self[r.first]
            guard b.kind.isTextual else { return [b] }
            guard r.end > r.start else { return [] }
            let raw = (b.text as NSString).substring(with: NSRange(location: r.start, length: r.end - r.start))
            if raw.allSatisfy(\.isWhitespace) { b.text = raw } else if r.start > 0 || r.end < b.text.utf16.count {
                var one = [b]; one[0].text = cut(r.first, r.end).0
                b.text = one.cut(0, Swift.min(r.start, one[0].text.utf16.count)).1
                if r.start > 0, b.kind != .code { b.turn(into: .text) }
            }
            return [b]
        }
        var out: [Block] = [], skip = r.first
        for k in r.first...r.last where k >= skip {
            var b = self[k]
            if k == r.first, b.kind.isTextual, r.start > 0 {
                b.text = cut(k, r.start).1
                skip = hiddenEnd(k) // the toggle itself stays, and so does what it hides
                if b.kind != .code { b.turn(into: .text) }
                if b.text.isEmpty { continue }
            } else if k == r.last, b.kind.isTextual, r.end < b.text.utf16.count {
                if r.end == 0 { continue }
                b.text = cut(k, r.end).0
            }
            out.append(b)
        }
        return skip > r.last ? out : out + self[(r.last + 1)..<spanEnd(r)]
    }

    /// Puts `new` in place of the selected text. What is left of the first and the last block is joined, except for code.
    /// Returns the blocks and where the caret belongs.
    func replacing(_ span: TextSpan, with new: [Block] = []) -> (blocks: [Block], caret: TextPoint)? {
        guard let r = resolve(span) else { return nil }
        let f = self[r.first], l = self[r.last]
        let head = f.kind.isTextual ? cut(r.first, r.start).0 : "", tail = l.kind.isTextual ? cut(r.last, r.end).1 : ""
        // Blocks hidden in a collapsed toggle go only with a toggle that is selected as a whole.
        let kept = r.first < r.last && f.kind.isTextual && !head.isEmpty ? Array(self[(r.first + 1)..<Swift.min(hiddenEnd(r.first), r.last)]) : []
        let before = Array(self[..<r.first]), after = Array(self[spanEnd(r)...])
        let inline = new.count == 1 && new[0].kind == .text ? new[0].text : nil
        var first = f, last = l
        first.text = head; last.text = tail
        if r.first == r.last { last.id = UUID(); if last.kind.isTextual, last.kind != .code { last.turn(into: f.kind.continues ? f.kind : .text) }; last.collapsed = false }

        if new.isEmpty || inline != nil {
            let mid = inline ?? "", n = mid.utf16.count
            let joins = r.first == r.last || (f.kind == .code) == (l.kind == .code) && (f.kind != .code || (f.language == VaultCodec.verbatim) == (l.language == VaultCodec.verbatim))
            if f.kind.isTextual, l.kind.isTextual, joins, r.first == r.last || !head.isEmpty || tail.isEmpty {
                if mid.isEmpty, f.kind != .code {
                    let j = InlineMarkdown.join(f.text, to: r.start, l.text, from: r.end)
                    first.text = j.text
                    if r.first < r.last, j.text.isEmpty { first.turn(into: .text) }
                    return (before + [first] + kept + after, TextPoint(first.id, j.caret))
                }
                var caret = head.utf16.count + n
                if f.kind == .code { first.text = head + mid + tail } else {
                    let x = InlineMarkdown.join(head, to: head.utf16.count, mid, from: 0), y = InlineMarkdown.join(x.text, to: x.text.utf16.count, tail, from: 0)
                    first.text = y.text; caret = y.caret
                }
                if r.first < r.last, head.isEmpty, first.text == mid { first.turn(into: .text) }
                return (before + [first] + kept + after, TextPoint(first.id, caret))
            }
            if f.kind.isTextual, !head.isEmpty {
                first.text = head + mid
                return (before + [first] + kept + (tail.isEmpty ? [] : [last]) + after, TextPoint(first.id, first.text.utf16.count))
            }
            if l.kind.isTextual, !tail.isEmpty { last.text = mid + tail; return (before + [last] + after, TextPoint(last.id, n)) }
            let b = Block(.text, mid, indent: f.indent)
            return (before + [b] + after, TextPoint(b.id, n))
        }
        let end = new.last!, caret = TextPoint(end.id, end.kind.isTextual ? end.text.utf16.count : 0)
        return (before + (head.isEmpty ? [] : [first] + kept) + new + (tail.isEmpty ? [] : [last]) + after, caret)
    }

    /// Adds a mark to all of the selected text, or removes it if all of it has the mark already.
    func formatting(_ span: TextSpan, _ mark: String) -> (blocks: [Block], span: TextSpan)? {
        guard let r = resolve(span) else { return nil }
        let hit = (r.first...r.last).filter { self[$0].kind.isTextual && self[$0].kind != .code && covered($0, r)!.length > 0 }
        let on = !hit.allSatisfy { InlineMarkdown.has(mark, self[$0].text, covered($0, r)!) }
        var out = self, start = r.start, end = r.end
        for k in hit {
            let (t, n) = InlineMarkdown.set(mark, on, self[k].text, covered(k, r)!)
            out[k].text = t
            if k == r.first { start = n.location }
            if k == r.last { end = NSMaxRange(n) }
        }
        let a = TextPoint(self[r.first].id, start), b = TextPoint(self[r.last].id, end)
        return (out, span.anchor.block == b.block && (r.first < r.last || span.anchor.offset > span.head.offset) ? TextSpan(b, a) : TextSpan(a, b))
    }
}

public extension InlineMarkdown {
    private static func path(_ nodes: [Node], _ o: Int) -> [Node] {
        guard let n = nodes.first(where: { $0.range.location < o && o < NSMaxRange($0.range) }) else { return [] }
        return [n] + path(n.children, o)
    }
    private static func all(_ nodes: [Node]) -> [Node] { nodes.flatMap { [$0] + all($0.children) } }
    private static func style(_ mark: String) -> Style { ["**": .bold, "*": .italic, "~~": .strike, "==": .highlight][mark] ?? .code }

    /// Moves an offset out of marks, links and the middle of a character.
    static func snap(_ text: String, _ o: Int, up: Bool) -> Int {
        // Out of an inner mark it may land at the edge of an outer one, so repeat until it stays.
        var o = o
        while true { let n = snapOnce(text, o, up: up); if n == o { return n }; o = n }
    }
    private static func snapOnce(_ text: String, _ o: Int, up: Bool) -> Int {
        let s = text as NSString
        var o = min(max(o, 0), s.length)
        if o > 0, o < s.length { let c = s.rangeOfComposedCharacterSequence(at: o); if c.location < o { o = up ? NSMaxRange(c) : c.location } }
        for n in path(parse(text), o) {
            if case .link = n.style { return up ? NSMaxRange(n.range) : n.range.location }
            if o <= n.content.location { return n.range.location }
            if o >= NSMaxRange(n.content) { return NSMaxRange(n.range) }
        }
        return o
    }

    /// Cuts text in two, and names the marks that run over the cut, the outer ones first.
    static func parts(_ text: String, at o: Int) -> (head: String, tail: String, marks: [String]) {
        let s = text as NSString
        guard o > 0 else { return ("", text, []) }
        guard o < s.length else { return (text, "", []) }
        let marks = path(parse(text), o).compactMap { n -> String? in
            if case .link = n.style { return nil }
            guard o > n.content.location, o < NSMaxRange(n.content) else { return nil }
            return s.substring(with: NSRange(location: n.range.location, length: n.content.location - n.range.location))
        }
        return (s.substring(to: o), s.substring(from: o), marks)
    }
    // A mark next to a space or after a backslash isn't one, so those stay outside.
    static func close(_ head: String, _ marks: some Collection<String>) -> String {
        let n = marks.isEmpty ? 0 : head.reversed().prefix { $0.isWhitespace || $0 == "\\" }.count
        return String(head.dropLast(n)) + marks.reversed().joined() + String(head.suffix(n))
    }
    static func open(_ tail: String, _ marks: some Collection<String>) -> String {
        let n = marks.isEmpty ? 0 : tail.prefix { $0.isWhitespace }.count
        return String(tail.prefix(n)) + marks.joined() + String(tail.dropFirst(n))
    }
    /// Cuts text in two. Marks around the cut are closed before it and opened again after it.
    static func cut(_ text: String, at o: Int) -> (String, String) {
        let p = parts(text, at: o)
        return (close(p.head, p.marks), open(p.tail, p.marks))
    }
    /// The start of one text and the end of another as one text. Marks that run over both cuts go on.
    static func join(_ a: String, to o: Int, _ b: String, from q: Int) -> (text: String, caret: Int) {
        let x = parts(a, at: o), y = parts(b, at: q)
        let same = zip(x.marks, y.marks).prefix { $0 == $1 }.count
        let begin = close(x.head, x.marks.dropFirst(same)), whole = (begin + open(y.tail, y.marks.dropFirst(same)), begin.utf16.count)
        let head = close(x.head, x.marks), tail = open(y.tail, y.marks)
        // Marks that now touch each other or a word may stop working. Then write them another way that reads the same.
        guard !head.isEmpty, !tail.isEmpty else { return whole }
        let want = plain(head) + plain(tail)
        if plain(whole.0) == want { return whole }
        for (h, t) in [(head, tail), (starred(head, atEnd: true), tail), (head, starred(tail, atEnd: false)), (starred(head, atEnd: true), starred(tail, atEnd: false))] {
            if plain(h + t) == want { return (h + t, h.utf16.count) }
            if h.hasSuffix("*"), t.hasPrefix("*") { let h = String(h.dropLast()), t = String(t.dropFirst()); if plain(h + t) == want { return (h + t, h.utf16.count) } }
        }
        return whole
    }
    /// Writes "_italic_" at the start or end of a text as "*italic*", which also works next to a word.
    private static func starred(_ text: String, atEnd: Bool) -> String {
        let s = NSMutableString(string: text), nodes = parse(text)
        guard let n = atEnd ? nodes.last : nodes.first, n.style == .italic, atEnd ? NSMaxRange(n.range) == s.length : n.range.location == 0, s.character(at: n.range.location) == 95 else { return text }
        s.replaceCharacters(in: NSRange(location: NSMaxRange(n.content), length: 1), with: "*"); s.replaceCharacters(in: NSRange(location: n.range.location, length: 1), with: "*")
        return s as String
    }

    private static func marks(_ nodes: [Node]) -> IndexSet {
        var out = IndexSet()
        for n in all(nodes) { out.insert(integersIn: n.range.location..<n.content.location); out.insert(integersIn: NSMaxRange(n.content)..<NSMaxRange(n.range)) }
        return out
    }
    /// Whether all visible text in the range has the mark.
    static func has(_ mark: String, _ text: String, _ r: NSRange) -> Bool {
        let nodes = parse(text), s = text as NSString, hidden = marks(nodes)
        var styled = IndexSet()
        for n in all(nodes) where n.style == style(mark) { styled.insert(integersIn: n.content.location..<NSMaxRange(n.content)) }
        return (r.location..<NSMaxRange(r)).allSatisfy { styled.contains($0) || hidden.contains($0) || [32, 9, 10].contains(s.character(at: $0)) }
    }
    /// Adds or removes a mark for exactly this range. Returns the text and the range, marks included.
    static func set(_ mark: String, _ on: Bool, _ text: String, _ r: NSRange) -> (String, NSRange) {
        let s = text as NSString, nodes = parse(text), n = (mark as NSString).length
        func blank(_ i: Int) -> Bool { [32, 9, 10].contains(s.character(at: i)) }
        var a = r.location, b = NSMaxRange(r)
        while a < b, blank(a) { a += 1 }
        while b > a, blank(b - 1) { b -= 1 }
        guard a < b else { return (text, r) }
        // Marks must nest, and none work inside code. So a range that cuts through another mark takes in all of that one.
        var same: [Node] = []
        while true {
            let was = (a, b)
            // One that only touches the range joins it, or their marks would run together.
            same = all(nodes).filter { $0.style == style(mark) && ($0.range.location < b && NSMaxRange($0.range) > a || on && ($0.range.location == b || NSMaxRange($0.range) == a)) }
            if on { for k in same { a = min(a, k.range.location); b = max(b, NSMaxRange(k.range)) } }
            for k in on ? all(nodes) : same.flatMap({ all($0.children) }) where k.style != style(mark) {
                let l = k.range.location, h = NSMaxRange(k.range), ina = l < a && a < h, inb = l < b && b < h
                if ina != inb || (ina && (!on || k.style == .code)) { a = min(a, l); b = max(b, h) }
            }
            if was == (a, b) { break }
        }
        var cuts: [(NSRange, String)] = []
        func wrap(_ x: Int, _ y: Int) {
            var x = x, y = y
            while x < y, blank(x) { x += 1 }
            while y > x, blank(y - 1) || s.character(at: y - 1) == 92 { y -= 1 }
            while x > 0, s.character(at: x - 1) == 92 { x -= 1 } // a mark after a backslash is plain text
            if x < y { cuts.append((NSRange(location: x, length: 0), mark)); cuts.append((NSRange(location: y, length: 0), mark)) }
        }
        for k in same {
            cuts.append((NSRange(location: k.range.location, length: k.content.location - k.range.location), ""))
            cuts.append((NSRange(location: NSMaxRange(k.content), length: NSMaxRange(k.range) - NSMaxRange(k.content)), ""))
        }
        if on {
            wrap(a, b)
        } else {
            for k in same { if k.content.location < a { wrap(k.content.location, a) }; if NSMaxRange(k.content) > b { wrap(b, NSMaxRange(k.content)) } }
        }
        let out = NSMutableString(string: s)
        // From the back; at one place the removal of an old mark comes after the insertion of a new one.
        for (g, t) in cuts.sorted(by: { ($0.0.location, $0.0.length) > ($1.0.location, $1.0.length) }) { out.replaceCharacters(in: g, with: t) }
        func moved(_ o: Int, _ end: Bool) -> Int {
            o + cuts.reduce(0) { d, c in
                if c.0.length > 0 { return d - max(0, min(o, NSMaxRange(c.0)) - c.0.location) }
                return c.0.location < o || c.0.location == o && end == on ? d + n : d
            }
        }
        let x = moved(r.location, false), y = moved(NSMaxRange(r), true)
        return (out as String, NSRange(location: x, length: max(0, y - x)))
    }
}
