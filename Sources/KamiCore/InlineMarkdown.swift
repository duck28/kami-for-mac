import Foundation

/// Parses the inline Markdown stored in a block. Ranges are UTF-16, ready for NSTextStorage.
public enum InlineMarkdown {
    public enum Style: Equatable, Sendable { case bold, italic, strike, code, highlight, link(String) }

    public struct Node: Equatable, Sendable {
        public var style: Style
        public var range: NSRange
        public var content: NSRange
        public var children: [Node]
    }

    private static let delimiters: [(String, Style)] = [
        ("`", .code), ("**", .bold), ("~~", .strike), ("==", .highlight), ("*", .italic), ("_", .italic)
    ]

    public static func parse(_ text: String) -> [Node] {
        let s = text as NSString
        return parse(s, NSRange(location: 0, length: s.length))
    }

    private static func isWord(_ s: NSString, _ i: Int) -> Bool {
        guard i >= 0, i < s.length, let u = Unicode.Scalar(s.character(at: i)) else { return false }
        return CharacterSet.alphanumerics.contains(u)
    }

    private static func parse(_ s: NSString, _ range: NSRange) -> [Node] {
        var out: [Node] = []
        var i = range.location
        let end = NSMaxRange(range)
        scan: while i < end {
            let c = s.character(at: i)
            if c == 92 { i += 2; continue } // backslash escape
            if c == 91, let link = link(s, at: i, end: end) {
                out.append(link); i = NSMaxRange(link.range); continue
            }
            for (mark, style) in delimiters {
                let n = (mark as NSString).length
                guard i + n < end, s.substring(with: NSRange(location: i, length: n)) == mark else { continue }
                if mark == "_", isWord(s, i - 1) { continue }
                if mark == "**", i + 3 < end, s.character(at: i + 2) == 42, s.character(at: i + 3) != 42 {
                    // "***a** b*": the bold ends first, so the italic is the outer one.
                    let bold = stars(s, from: i + 3, end: end, mark: 2), italic = stars(s, from: i + 3, end: end, mark: 1)
                    if bold.location < italic.location, italic.location != NSNotFound { continue }
                }
                let next = s.character(at: i + n)
                if next == 32 || next == 10 { continue }
                var from = i + n
                while from < end {
                    let hit = mark.hasPrefix("*") ? stars(s, from: from, end: end, mark: n) : s.range(of: mark, range: NSRange(location: from, length: end - from))
                    guard hit.location != NSNotFound else { break }
                    from = hit.location + 1
                    if hit.location == i + n { continue }
                    let before = s.character(at: hit.location - 1)
                    if before == 32 || before == 92 { continue }
                    if mark == "_", isWord(s, NSMaxRange(hit)) { continue }
                    let content = NSRange(location: i + n, length: hit.location - i - n)
                    out.append(Node(style: style, range: NSRange(location: i, length: NSMaxRange(hit) - i), content: content,
                                    children: style == .code ? [] : parse(s, content)))
                    i = NSMaxRange(hit)
                    continue scan
                }
            }
            i += 1
        }
        return out
    }

    /// Finds the end of "*" (`mark` 1) or "**" (2). In a run of three stars the mark that was opened last closes first.
    private static func stars(_ s: NSString, from start: Int, end: Int, mark: Int) -> NSRange {
        var j = start, other = false
        while j < end {
            if s.character(at: j) == 92 { j += 2; continue }
            guard s.character(at: j) == 42 else { j += 1; continue }
            var e = j
            while e < end, s.character(at: e) == 42 { e += 1 }
            let n = e - j, opens = e < end && ![32, 10].contains(s.character(at: e)), closes = j > start && ![32, 10].contains(s.character(at: j - 1))
            if closes, n >= 3 { return NSRange(location: other ? j + 3 - mark : j, length: mark) }
            if closes, n == mark { return NSRange(location: j, length: mark) }
            if closes, other { other = false } else if opens, n != mark { other = true }
            j = e
        }
        return NSRange(location: NSNotFound, length: 0)
    }

    private static func link(_ s: NSString, at i: Int, end: Int) -> Node? {
        let mid = s.range(of: "](", range: NSRange(location: i, length: end - i))
        guard mid.location != NSNotFound, mid.location > i + 1 else { return nil }
        let start = NSMaxRange(mid)
        // The address itself may hold pairs of parentheses.
        var close = s.range(of: ")", range: NSRange(location: start, length: end - start)), from = start
        while close.location != NSNotFound {
            let open = s.range(of: "(", range: NSRange(location: from, length: close.location - from))
            guard open.location != NSNotFound else { break }
            let next = s.range(of: ")", range: NSRange(location: NSMaxRange(close), length: end - NSMaxRange(close)))
            guard next.location != NSNotFound, s.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: start, length: next.location - start)).location == NSNotFound else { break }
            from = NSMaxRange(open); close = next
        }
        guard close.location != NSNotFound else { return nil }
        let content = NSRange(location: i + 1, length: mid.location - i - 1)
        if s.substring(with: content).contains("[") { return nil }
        let url = s.substring(with: NSRange(location: start, length: close.location - start))
        return Node(style: .link(url), range: NSRange(location: i, length: NSMaxRange(close) - i), content: content, children: parse(s, content))
    }

    /// Walks the text as (plain run, active styles) with the markers removed.
    public static func runs(_ text: String) -> [(String, [Style])] {
        let s = text as NSString
        var out: [(String, [Style])] = []
        func walk(_ r: NSRange, _ nodes: [Node], _ styles: [Style]) {
            var i = r.location
            func plain(to e: Int) {
                if e > i {
                    let raw = s.substring(with: NSRange(location: i, length: e - i))
                    out.append((styles.contains(.code) ? raw : unescape(raw), styles))
                }
            }
            for n in nodes {
                plain(to: n.range.location)
                walk(n.content, n.children, styles + [n.style])
                i = NSMaxRange(n.range)
            }
            plain(to: NSMaxRange(r))
        }
        walk(NSRange(location: 0, length: s.length), parse(text), [])
        return out
    }

    private static func unescape(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        return s.replacingOccurrences(of: #"\\([\\`*_~=\[\]()])"#, with: "$1", options: .regularExpression)
    }

    public static func plain(_ text: String) -> String { runs(text).map(\.0).joined() }

    /// Adds or removes a marker pair around a selection. Returns the new text and selection.
    public static func toggle(_ mark: String, in text: String, range: NSRange) -> (String, NSRange) {
        let s = text as NSString
        let n = (mark as NSString).length
        let before = NSRange(location: range.location - n, length: n)
        let after = NSRange(location: NSMaxRange(range), length: n)
        if before.location >= 0, NSMaxRange(after) <= s.length, s.substring(with: before) == mark, s.substring(with: after) == mark {
            // "*" next to another "*" is part of a bold marker, not an italic one.
            let isBold = mark == "*" && before.location > 0 && s.character(at: before.location - 1) == 42
                && !(before.location > 1 && s.character(at: before.location - 2) == 42)
            if !isBold {
                let m = NSMutableString(string: s)
                m.deleteCharacters(in: after); m.deleteCharacters(in: before)
                return (m as String, NSRange(location: range.location - n, length: range.length))
            }
        }
        let m = NSMutableString(string: s)
        m.insert(mark, at: NSMaxRange(range)); m.insert(mark, at: range.location)
        return (m as String, NSRange(location: range.location + n, length: range.length))
    }
}
