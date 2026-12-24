import AppKit
import KamiCore
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf = "PDF", markdown = "Markdown", word = "Word", png = "PNG image", textbundle = "TextBundle", html = "Web page"
    var id: String { rawValue }
    var ext: String { ["PDF": "pdf", "Markdown": "md", "Word": "docx", "PNG image": "png", "TextBundle": "textbundle", "Web page": "html"][rawValue]! }
    var icon: String { ["PDF": "doc.richtext", "Markdown": "number", "Word": "doc.text", "PNG image": "photo", "TextBundle": "shippingbox", "Web page": "globe"][rawValue]! }
}

@MainActor
enum Exporter {
    static func fileName(_ d: Doc) -> String { d.displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: "-") }

    static func export(_ doc: Doc, as format: ExportFormat, options: HTMLOptions = HTMLOptions()) {
        let p = NSSavePanel()
        p.nameFieldStringValue = fileName(doc) + "." + format.ext
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try write(doc, format, to: url, options: options); AppState.shared.say("Exported to \(url.lastPathComponent)") }
        catch { AppState.shared.say("Export failed: \(error.localizedDescription)", error: true) }
    }

    /// Vault files sit in folders ("img/a.png"). An export puts them side by side in "assets", so names that clash get a number.
    static func flat(_ doc: Doc) -> (doc: Doc, files: [(name: String, asset: String)]) {
        var d = doc, names: [String: String] = [:], used = Set<String>(), files: [(name: String, asset: String)] = []
        for i in d.blocks.indices {
            guard let a = d.blocks[i].asset else { continue }
            if names[a] == nil {
                let f = (a as NSString).lastPathComponent as NSString, ext = f.pathExtension.isEmpty ? "" : "." + f.pathExtension
                var n = f as String, k = 0
                while !used.insert(n.lowercased()).inserted { k += 1; n = "\(f.deletingPathExtension) \(k)\(ext)" }
                names[a] = n; files.append((n, a))
            }
            d.blocks[i].asset = names[a]
        }
        return (d, files)
    }

    static func write(_ doc: Doc, _ format: ExportFormat, to url: URL, options: HTMLOptions = HTMLOptions()) throws {
        let state = AppState.shared
        let title: (UUID) -> String? = { state.docs[$0]?.displayTitle }
        let asset: (String) -> URL? = { state.store?.asset($0) }
        let fm = FileManager.default
        switch format {
        case .markdown:
            let (doc, files) = flat(doc)
            try MarkdownCodec.markdown(doc, title: title).write(to: url, atomically: true, encoding: .utf8)
            if !files.isEmpty {
                let dir = url.deletingLastPathComponent().appendingPathComponent("assets")
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for f in files { if let s = asset(f.asset), !fm.fileExists(atPath: dir.appendingPathComponent(f.name).path) { try fm.copyItem(at: s, to: dir.appendingPathComponent(f.name)) } }
            }
        case .textbundle:
            let (doc, files) = flat(doc)
            let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".textbundle")
            try fm.createDirectory(at: tmp.appendingPathComponent("assets"), withIntermediateDirectories: true)
            try MarkdownCodec.markdown(doc, title: title).write(to: tmp.appendingPathComponent("text.md"), atomically: true, encoding: .utf8)
            try JSONSerialization.data(withJSONObject: ["version": 2, "type": "net.daringfireball.markdown", "transient": false, "creatorIdentifier": "dev.rollando.kami"]).write(to: tmp.appendingPathComponent("info.json"))
            for f in files { if let s = asset(f.asset) { try fm.copyItem(at: s, to: tmp.appendingPathComponent("assets/" + f.name)) } }
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
        case .html:
            try HTMLExport.page(doc, options: options, asset: { asset($0).flatMap { try? Data(contentsOf: $0) } }, title: title).write(to: url, atomically: true, encoding: .utf8)
        case .word:
            let s = attributed(doc)
            try s.data(from: NSRange(location: 0, length: s.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML, .title: doc.displayTitle]).write(to: url, options: .atomic)
        case .pdf:
            let info = printInfo()
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
            let op = NSPrintOperation(view: textView(doc, width: info.paperSize.width - 128), printInfo: info)
            op.showsPrintPanel = false; op.showsProgressPanel = false
            guard op.run() else { throw CocoaError(.fileWriteUnknown) }
        case .png:
            let v = textView(doc, width: 720)
            v.textContainerInset = NSSize(width: 48, height: 48); v.frame.size.width = 816
            v.drawsBackground = true; v.backgroundColor = NSColor(hex: doc.style.paper); v.sizeToFit()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { throw CocoaError(.fileWriteUnknown) }
            v.cacheDisplay(in: v.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        }
    }

    static func printDoc(_ doc: Doc) {
        let info = printInfo()
        NSPrintOperation(view: textView(doc, width: info.paperSize.width - 128), printInfo: info).run()
    }

    private static func printInfo() -> NSPrintInfo {
        let i = NSPrintInfo.shared.copy() as! NSPrintInfo
        i.topMargin = 64; i.bottomMargin = 64; i.leftMargin = 64; i.rightMargin = 64
        i.isVerticallyCentered = false; i.horizontalPagination = .fit
        return i
    }

    private static func textView(_ doc: Doc, width: CGFloat) -> NSTextView {
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        v.appearance = NSAppearance(named: .aqua)
        v.textContainerInset = .zero; v.textContainer?.lineFragmentPadding = 0; v.drawsBackground = false
        v.isVerticallyResizable = true; v.isHorizontallyResizable = false
        v.textStorage?.setAttributedString(attributed(doc))
        v.layoutManager?.ensureLayout(for: v.textContainer!)
        v.sizeToFit()
        return v
    }

    /// A paginable rich-text version, used for PDF, print, Word and PNG.
    static func attributed(_ doc: Doc) -> NSAttributedString {
        let state = AppState.shared, st = doc.style
        let ink = NSColor(hex: "22252B"), accent = NSColor(hex: st.accent)
        let out = NSMutableAttributedString()

        func inline(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil, para: NSParagraphStyle) -> NSAttributedString {
            let r = NSMutableAttributedString()
            for (run, styles) in InlineMarkdown.runs(text) {
                var f = st.nsFont(size, weight), a: [NSAttributedString.Key: Any] = [.foregroundColor: color ?? ink, .paragraphStyle: para]
                for s in styles {
                    switch s {
                    case .bold: f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask)
                    case .italic: f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask)
                    case .code: f = .monospacedSystemFont(ofSize: size * 0.92, weight: .regular)
                    case .strike: a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    case .highlight: a[.backgroundColor] = NSColor(hex: "F3D98B")
                    case .link(let u): a[.foregroundColor] = accent; if !u.hasPrefix("kami:"), let l = URL(string: u) { a[.link] = l }
                    }
                }
                a[.font] = f
                r.append(NSAttributedString(string: run.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: a))
            }
            return r
        }
        func para(_ indent: Int, hang: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 6) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle(), x = CGFloat(indent) * 20
            p.firstLineHeadIndent = x; p.headIndent = x + hang; p.paragraphSpacing = after; p.paragraphSpacingBefore = before; p.lineHeightMultiple = 1.15
            if hang > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: x + hang)] }
            return p
        }
        func line(_ s: NSAttributedString, _ p: NSParagraphStyle) { out.append(s); out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p, .font: st.nsFont(12)])) }
        func table(_ rows: [[String]]) {
            let t = NSTextTable(); t.numberOfColumns = rows.map(\.count).max() ?? 1; t.setContentWidth(100, type: .percentageValueType)
            for (r, row) in rows.enumerated() {
                for (c, cell) in row.enumerated() {
                    let b = NSTextTableBlock(table: t, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                    b.setWidth(0.5, type: .absoluteValueType, for: .border); b.setBorderColor(NSColor(hex: "B9BDC4")); b.setWidth(5, type: .absoluteValueType, for: .padding)
                    let p = NSMutableParagraphStyle(); p.textBlocks = [b]
                    line(inline(cell, size: 11, weight: r == 0 ? .semibold : .regular, para: p), p)
                }
            }
            line(NSAttributedString(), para(0))
        }

        let tp = para(0, after: 16)
        line(inline((doc.icon.map { $0 + " " } ?? "") + doc.displayTitle, size: 26, weight: .bold, para: tp), tp)
        if let c = doc.collection { table([["Title"] + c.properties.map(\.name)] + c.visibleItems.map { i in [i.title] + c.properties.map { i.value($0) } }) }
        for i in doc.board ?? [] where !i.text.isEmpty { let p = para(0, hang: 16); line(inline("•\t" + i.text, size: 12, para: p), p) }
        var counters: [Int: Int] = [:]
        for b in doc.collection == nil ? doc.blocks : [] {
            if b.kind != .numbered { counters[b.indent] = 0 }
            for k in counters.keys where k > b.indent { counters[k] = 0 }
            func bulleted(_ mark: String, _ color: NSColor? = nil) {
                let p = para(b.indent, hang: 20, after: 3)
                let s = NSMutableAttributedString(string: mark + "\t", attributes: [.font: st.nsFont(12), .foregroundColor: accent, .paragraphStyle: p])
                s.append(inline(b.text, size: 12, color: color, para: p)); line(s, p)
            }
            switch b.kind {
            case .h1: let p = para(0, before: 14); line(inline(b.text, size: 20, weight: .bold, para: p), p)
            case .h2: let p = para(0, before: 10); line(inline(b.text, size: 16, weight: .semibold, para: p), p)
            case .h3: let p = para(0, before: 8); line(inline(b.text, size: 13.5, weight: .semibold, para: p), p)
            case .text: let p = para(b.indent); line(inline(b.text, size: 12, para: p), p)
            case .bullet, .toggle: bulleted("•")
            case .numbered: counters[b.indent, default: 0] += 1; bulleted("\(counters[b.indent]!).")
            case .task: b.task?.state == .done ? bulleted("☑", .gray) : bulleted("☐")
            case .quote, .callout: let p = para(b.indent + 1, before: 4, after: 8); line(inline(b.text, size: 12, color: accent, para: p), p)
            case .code:
                let p = para(b.indent + 1, before: 4, after: 8)
                line(NSAttributedString(string: b.text.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: ink, .paragraphStyle: p]), p)
            case .divider: let p = para(0, before: 6, after: 10); p.alignment = .center; line(NSAttributedString(string: "·   ·   ·", attributes: [.foregroundColor: accent, .paragraphStyle: p, .font: st.nsFont(12)]), p)
            case .image:
                if let u = b.asset.flatMap({ state.store?.asset($0) }), let img = NSImage(contentsOf: u), img.size.width > 0 {
                    let w = min(460, img.size.width), a = NSTextAttachment()
                    img.size = NSSize(width: w, height: img.size.height * w / img.size.width)
                    a.image = img; a.bounds = NSRect(origin: .zero, size: img.size)
                    line(NSAttributedString(attachment: a), para(0))
                }
                if !b.text.isEmpty { let p = para(0); line(inline(b.text, size: 10.5, color: .gray, para: p), p) }
            case .file: let p = para(b.indent); line(inline("📎 " + b.text, size: 12, para: p), p)
            case .bookmark: let p = para(b.indent); line(inline("[\(b.text.isEmpty ? b.url ?? "" : b.text)](\(b.url ?? ""))", size: 12, para: p), p)
            case .page: let p = para(b.indent); line(inline("→ " + (b.ref.flatMap { state.docs[$0]?.displayTitle } ?? "Untitled"), size: 12, color: accent, para: p), p)
            case .table: table(b.table ?? [])
            }
        }
        return out
    }
}
