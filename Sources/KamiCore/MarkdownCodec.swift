import Foundation

/// Converts between blocks and Markdown text, for paste, import, export and AI results.
public enum MarkdownCodec {
    static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; return f }()

    public static func blocks(from markdown: String) -> [Block] {
        var out: [Block] = []
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        while let raw = lines.popFirst() {
            let lead = raw.prefix { $0 == " " || $0 == "\t" }
            let width = lead.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("```") {
                var body: [String] = []
                while let l = lines.popFirst(), !l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { body.append(l) }
                var b = Block(.code, body.joined(separator: "\n"))
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                b.language = lang.isEmpty ? nil : lang
                out.append(b); continue
            }
            if line.hasPrefix("|"), let sep = lines.first, isSeparator(sep) {
                lines.removeFirst()
                var rows = [cells(line)]
                while let l = lines.first, l.trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(l)); lines.removeFirst() }
                let cols = rows.map(\.count).max() ?? 1
                var b = Block(.table)
                b.table = rows.map { $0 + Array(repeating: "", count: cols - $0.count) }
                out.append(b); continue
            }
            if ["---", "***", "___"].contains(line) { out.append(Block(.divider)); continue }

            // Two-space lists are the norm; four spaces also work because the depth is limited by the previous block.
            var indent = width / 2
            if let p = out.last { indent = min(indent, p.indent + 1) } else { indent = 0 }
            if let m = line.wholeMatch(of: /(#{1,6})\s+(.*)/) {
                let kind: BlockKind = m.1.count == 1 ? .h1 : m.1.count == 2 ? .h2 : .h3
                out.append(Block(kind, String(m.2)))
            } else if let m = line.wholeMatch(of: /[-*+]\s+\[([ xX])\]\s*(.*)/) {
                var b = Block(.task, String(m.2), indent: indent)
                if m.1 != " " { b.task?.state = .done }
                out.append(b)
            } else if let m = line.wholeMatch(of: /[-*+•]\s+(.*)/) {
                out.append(Block(.bullet, String(m.1), indent: indent))
            } else if let m = line.wholeMatch(of: /\d+[.)]\s+(.*)/) {
                out.append(Block(.numbered, String(m.1), indent: indent))
            } else if line.hasPrefix(">") {
                let t = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if let last = out.last, last.kind == .quote { out[out.count - 1].text += "\n" + t } else { out.append(Block(.quote, t)) }
            } else if let m = line.wholeMatch(of: /!\[(.*?)\]\((.*?)\)/) {
                var b = Block(.image, String(m.1))
                let src = String(m.2)
                if src.hasPrefix("assets/") { b.asset = decoded(src.dropFirst(7)) } else { b.kind = .bookmark; b.url = src }
                out.append(b)
            } else if let m = line.wholeMatch(of: /\[([^\[\]]*)\]\(assets\/([^()]+)\)/) {
                var b = Block(.file, String(m.1)); b.asset = decoded(m.2); out.append(b)
            } else if let m = line.wholeMatch(of: /\[[^\[\]]*\]\(kami:\/\/doc\/([0-9A-Fa-f\-]{36})\)/), let id = UUID(uuidString: String(m.1)) {
                var b = Block(.page); b.ref = id; out.append(b)
            } else {
                out.append(Block(.text, line, indent: width >= 2 && out.last.map { $0.kind.continues || $0.indent > 0 } == true ? indent : 0))
            }
        }
        return out
    }

    private static func decoded(_ path: Substring) -> String { path.removingPercentEncoding ?? String(path) }

    private static func isSeparator(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// `title` looks up the name of a linked document.
    public static func markdown(_ blocks: [Block], title: (UUID) -> String? = { _ in nil }) -> String {
        var out = ""
        var counters: [Int: Int] = [:]
        var previous: Block?
        for b in blocks {
            let pad = String(repeating: "  ", count: b.indent)
            if b.kind != .numbered { counters[b.indent] = 0 }
            for k in counters.keys where k > b.indent { counters[k] = 0 }
            var line: String
            switch b.kind {
            case .h1: line = "# " + b.text
            case .h2: line = "## " + b.text
            case .h3: line = "### " + b.text
            case .bullet, .toggle: line = pad + "- " + b.text
            case .numbered:
                counters[b.indent, default: 0] += 1
                line = pad + "\(counters[b.indent]!). " + b.text
            case .task:
                line = pad + (b.task?.state == .done ? "- [x] " : "- [ ] ") + b.text
                if let d = b.task?.deadline { line += " (due \(Day.key(d)))" }
            case .quote, .callout: line = b.text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            case .code where b.language == VaultCodec.verbatim: line = b.text // already Markdown
            case .code: line = "```\(b.language ?? "")\n\(b.text)\n```"
            case .divider: line = "---"
            case .image: line = "![\(b.text)](assets/\(VaultCodec.encode(b.asset ?? "")))"
            case .file: line = "[\(b.text)](assets/\(VaultCodec.encode(b.asset ?? "")))"
            case .bookmark: line = "[\(b.text.isEmpty ? b.url ?? "" : b.text)](\(b.url ?? ""))"
            case .page: line = "[\(b.ref.flatMap(title) ?? "Untitled")](kami://doc/\(b.ref?.uuidString ?? ""))"
            case .table:
                let rows = (b.table ?? []).map { "| " + $0.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |" }
                let sep = "|" + String(repeating: " --- |", count: b.table?.first?.count ?? 1)
                line = ([rows.first ?? "", sep] + rows.dropFirst()).joined(separator: "\n")
            case .text: line = pad + b.text
            }
            if let p = previous {
                let list: Set<BlockKind> = [.bullet, .numbered, .task, .toggle]
                out += list.contains(p.kind) && list.contains(b.kind) ? "\n" : "\n\n"
            }
            out += line
            previous = b
        }
        return out
    }

    public static func markdown(_ doc: Doc, title: (UUID) -> String? = { _ in nil }) -> String {
        var out = "# \(doc.displayTitle)\n\n"
        if let c = doc.collection {
            var b = Block(.table)
            b.table = [["Title"] + c.properties.map(\.name)] + c.visibleItems.map { i in [i.title] + c.properties.map { i.value($0) } }
            out += markdown([b])
        } else if let board = doc.board {
            out += board.filter { !$0.text.isEmpty }.map { "- " + $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
        } else { out += markdown(doc.blocks, title: title) }
        return out + "\n"
    }
}
