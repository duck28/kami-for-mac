import AppKit
import KamiCore
import SwiftUI

/// Leaves out the glyphs of Markdown marks in blocks that aren't being edited.
final class MarkHider: NSObject, NSLayoutManagerDelegate {
    static let shared = MarkHider()
    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange r: NSRange) -> Int {
        guard let s = lm.textStorage else { return 0 }
        var props = Array(UnsafeBufferPointer(start: properties, count: r.length)), any = false
        for i in 0..<r.length where characterIndexes[i] < s.length && s.attribute(.kamiHidden, at: characterIndexes[i], effectiveRange: nil) != nil { props[i] = .null; any = true }
        guard any else { return 0 }
        lm.setGlyphs(glyphs, properties: props, characterIndexes: characterIndexes, font: font, forGlyphRange: r)
        return r.length
    }
}

final class BlockTextView: NSTextView {
    var model: EditorModel?
    var blockID = UUID()
    /// The end of the selection that stays when it is extended.
    var anchor = 0

    static func make() -> BlockTextView {
        let storage = NSTextStorage(), layout = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        layout.delegate = MarkHider.shared
        storage.addLayoutManager(layout); layout.addTextContainer(box)
        box.lineFragmentPadding = 0; box.widthTracksTextView = true
        let v = BlockTextView(frame: .zero, textContainer: box)
        v.isRichText = false; v.drawsBackground = false; v.textContainerInset = .zero; v.allowsUndo = false
        v.isVerticallyResizable = false; v.isHorizontallyResizable = false
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false
        v.isContinuousSpellCheckingEnabled = true
        v.unregisterDraggedTypes()
        return v
    }
    override func updateDragTypeRegistration() {} // drops are handled by the page

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let m = model {
            m.textView = self; m.setSpan(nil)
            // While the mouse is down the marks stay as they are, or the text would move under the pointer.
            DispatchQueue.main.async { [blockID] in if m.drag == nil, m.focused != blockID, m.textView === self { m.focused = blockID }; if !m.selected.isEmpty { m.selected = [] }; if let b = m.menu?.block, b != blockID { m.menu = nil } }
        }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok, let m = model {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            DispatchQueue.main.async { [blockID] in if m.drag == nil, m.focused == blockID, m.textView === self { m.focused = nil; m.hasSelection = false; if m.menu?.block == blockID { m.menu = nil } } }
        }
        return ok
    }

    override func keyDown(with event: NSEvent) { if model?.hold(event) != true { super.keyDown(with: event) } }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { model?.addFiles(urls, at: blockID); return }
        if model?.block(blockID)?.kind != .code, let b = model?.copiedBlocks() { model?.paste(b, at: blockID, range: selectedRange()); return }
        guard let s = pb.string(forType: .string) else {
            if let i = NSImage(pasteboard: pb), let t = i.tiffRepresentation, let p = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { model?.addImage(p, at: blockID) }
            return
        }
        if model?.block(blockID)?.kind != .code {
            let b = MarkdownCodec.blocks(from: s)
            if b.count > 1 || (string.isEmpty && b.first.map { $0.kind != .text } == true) { model?.paste(b, at: blockID, range: selectedRange()); return }
            if selectedRange().length > 0, s.hasPrefix("http"), !s.contains(where: \.isWhitespace) {
                insertText("[\((string as NSString).substring(with: selectedRange()))](\(s))", replacementRange: selectedRange()); return
            }
        }
        insertText(s, replacementRange: selectedRange())
    }

    override func mouseDown(with event: NSEvent) {
        let field = window?.firstResponder is NSText && !(window?.firstResponder is BlockTextView)
        if event.modifierFlags.contains(.shift), let m = model, !field, window?.firstResponder !== self, m.focused != nil || !m.selected.isEmpty || m.span != nil || m.lastAnchor != nil {
            if !m.selected.isEmpty { m.select(blockID, extend: true); return }
            let here = TextPoint(blockID, offset(at: convert(event.locationInWindow, from: nil)))
            if let a = m.span?.anchor ?? m.lastAnchor, let b = m.block(a.block), !b.kind.isTextual || a.offset <= b.text.utf16.count {
                m.drag?.end(); m.setSpan(TextSpan(a, here))
                m.drag = SelectionDrag(m, self, block: a.block, unit: NSRange(location: a.offset, length: 0), granularity: .selectByCharacter, at: event.locationInWindow)
                return
            }
        }
        // A click on a link follows it, unless this block is already being edited (then ⌘-click does).
        if window?.firstResponder !== self || event.modifierFlags.contains(.command), let lm = layoutManager, let tc = textContainer {
            let p = convert(event.locationInWindow, from: nil)
            let g = lm.glyphIndex(for: p, in: tc)
            if lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(p), let u = textStorage?.attribute(.kamiLink, at: lm.characterIndexForGlyph(at: g), effectiveRange: nil) as? String {
                model?.state.openLink(u, from: model?.doc.id); return
            }
        }
        press(event)
    }
    /// Takes the place of NSTextView's own mouse handling, which can't leave this view and scrolls only as far as it reaches.
    private func press(_ event: NSEvent) {
        if model?.focus != nil { model?.focus = nil } // a click wins over a caret that is still on its way
        let p = convert(event.locationInWindow, from: nil), at = offset(at: p), old = selectedRange(), mine = window?.firstResponder === self
        if event.clickCount == 1 { model?.clicked = (TextPoint(blockID, character(at: p)), event.timestamp) }
        else if let c = model?.clicked, event.timestamp - c.time > NSEvent.doubleClickInterval { model?.clicked = nil } // from another place
        else { model?.clicked?.time = event.timestamp }
        let first = event.clickCount > 1 ? model?.clicked?.at : nil
        if let first, first.block != blockID, let v = model?.view(first.block) { return v.press(event) }
        guard let m = model, let w = window, !hasMarkedText(), !(mine && event.clickCount == 1 && old.length > 0 && NSLocationInRange(at, old) && !event.modifierFlags.contains(.shift)) else { return super.mouseDown(with: event) }
        if event.modifierFlags.contains(.shift), mine {
            setSelectedRange(NSRange(location: min(anchor, at), length: abs(at - anchor))) // `anchor` stays, see below
            m.drag?.end()
            m.drag = SelectionDrag(m, self, unit: NSRange(location: anchor, length: 0), granularity: .selectByCharacter, at: event.locationInWindow); return
        }
        let char = first?.block == blockID ? min(first!.offset, (string as NSString).length) : character(at: p)
        guard mine || w.makeFirstResponder(self) else { return }
        let g: NSSelectionGranularity = event.clickCount == 1 ? .selectByCharacter : event.clickCount == 2 ? .selectByWord : .selectByParagraph
        let unit = selectionRange(forProposedRange: NSRange(location: event.clickCount == 1 ? at : char, length: 0), granularity: g)
        setSelectedRange(unit); anchor = unit.location; noteAnchor()
        m.drag?.end()
        m.drag = SelectionDrag(m, self, unit: unit, granularity: g, at: event.locationInWindow)
    }
    override func setSelectedRanges(_ r: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let old = selectedRange()
        super.setSelectedRanges(r, affinity: affinity, stillSelecting: stillSelecting)
        let n = selectedRange()
        // Whichever end didn't move is the fixed one.
        if n.length == 0 || n.location != anchor && NSMaxRange(n) != anchor { anchor = NSMaxRange(n) == NSMaxRange(old) && n.location != old.location ? NSMaxRange(n) : n.location }
        noteAnchor()
    }
    func noteAnchor() { if let m = model, window?.firstResponder === self { m.lastAnchor = TextPoint(blockID, anchor) } }
    override func draw(_ r: NSRect) { drawSpan(); super.draw(r) }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let m = model, m.covered(blockID) != nil, let t = m.responder else { return super.menu(for: event) }
        let menu = NSMenu()
        for (n, a) in [("Cut", #selector(SpanResponder.cut(_:))), ("Copy", #selector(SpanResponder.copy(_:))), ("Paste", #selector(SpanResponder.paste(_:)))] { menu.addItem(withTitle: n, action: a, keyEquivalent: "").target = t }
        return menu
    }
    override func rightMouseDown(with event: NSEvent) {
        // NSTextView would move the caret here first and lose the selection.
        if model?.covered(blockID) != nil, let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) } else { super.rightMouseDown(with: event) }
    }
}

extension NSAttributedString.Key { static let kamiLink = NSAttributedString.Key("kamiLink"); static let kamiHidden = NSAttributedString.Key("kamiHidden") }

struct BlockText: NSViewRepresentable {
    let block: Block
    let style: PageStyle
    let model: EditorModel
    let focused: Bool
    let request: FocusRequest?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BlockText
        var token: UUID?
        var signature = ""
        var updating = false
        init(_ p: BlockText) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? BlockTextView, !updating else { return }
            if !tv.hasMarkedText() { parent.restyle(tv, editing: true) }
            MainActor.assumeIsolated { parent.model.setText(parent.block.id, tv.string, caret: tv.selectedRange().location) }
        }
        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? BlockTextView, !updating else { return }
            let has = tv.selectedRange().length > 0, m = parent.model
            DispatchQueue.main.async { if m.hasSelection != has { m.hasSelection = has } }
        }
        func textView(_ tv: NSTextView, doCommandBy s: Selector) -> Bool {
            MainActor.assumeIsolated {
                let m = parent.model, id = parent.block.id, r = tv.selectedRange(), code = parent.block.kind == .code
                if m.menuKey(s) { return true }
                switch s {
                case #selector(NSResponder.insertNewline(_:)):
                    if code {
                        if tv.string.hasSuffix("\n"), r.location == (tv.string as NSString).length {
                            m.update(id) { $0.text.removeLast() }
                            let n = Block(); m.insert(n, at: id); return true
                        }
                        return false
                    }
                    m.split(id, at: r); return true
                case #selector(NSResponder.deleteBackward(_:)):
                    if r.location == 0, r.length == 0 { m.mergeBack(id); return true }
                    return false
                case #selector(NSResponder.insertTab(_:)):
                    if code { tv.insertText("    ", replacementRange: r) } else { m.indent([id], by: 1) }
                    return true
                case #selector(NSResponder.insertBacktab(_:)): m.indent([id], by: -1); return true
                case #selector(NSResponder.moveLeft(_:)) where r == NSRange(location: 0, length: 0): m.move(from: id, by: -1); return true
                case #selector(NSResponder.moveRight(_:)) where r.length == 0 && r.location == (tv.string as NSString).length: m.move(from: id, by: 1); return true
                case #selector(NSResponder.moveUp(_:)) where edge(tv, first: true): m.move(from: id, by: -1); return true
                case #selector(NSResponder.moveDown(_:)) where edge(tv, first: false): m.move(from: id, by: 1); return true
                case #selector(NSResponder.moveUpAndModifySelection(_:)) where (tv as! BlockTextView).line(-1, from: (tv as! BlockTextView).head) == nil: return m.leave(tv as! BlockTextView, 126)
                case #selector(NSResponder.moveDownAndModifySelection(_:)) where (tv as! BlockTextView).line(1, from: (tv as! BlockTextView).head) == nil: return m.leave(tv as! BlockTextView, 125)
                case #selector(NSResponder.moveLeftAndModifySelection(_:)) where (tv as! BlockTextView).head == 0: return m.leave(tv as! BlockTextView, 123)
                case #selector(NSResponder.moveRightAndModifySelection(_:)) where (tv as! BlockTextView).head == (tv.string as NSString).length: return m.leave(tv as! BlockTextView, 124)
                case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)): return m.leave(tv as! BlockTextView, 126, .command)
                case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)): return m.leave(tv as! BlockTextView, 125, .command)
                case #selector(NSResponder.moveWordLeftAndModifySelection(_:)) where (tv as! BlockTextView).head == 0: return m.leave(tv as! BlockTextView, 123, .option)
                case #selector(NSResponder.moveWordRightAndModifySelection(_:)) where (tv as! BlockTextView).head == (tv.string as NSString).length: return m.leave(tv as! BlockTextView, 124, .option)
                case #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:)) where (tv as! BlockTextView).head == 0: return m.leave(tv as! BlockTextView, 126)
                case #selector(NSResponder.moveParagraphForwardAndModifySelection(_:)) where (tv as! BlockTextView).head == (tv.string as NSString).length: return m.leave(tv as! BlockTextView, 125)
                case #selector(NSResponder.cancelOperation(_:)): m.select(id, extend: false); return true
                default: return false
                }
            }
        }
        /// Whether the caret is on the first or last visual line.
        private func edge(_ tv: NSTextView, first: Bool) -> Bool {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return true }
            let len = (tv.string as NSString).length
            if len == 0 { return true }
            let used = lm.usedRect(for: tc), at = first ? tv.selectedRange().location : NSMaxRange(tv.selectedRange())
            let line = at >= len && lm.extraLineFragmentRect.height > 0 ? lm.extraLineFragmentRect : lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(at, len - 1)), effectiveRange: nil)
            return first ? line.minY <= 1 : line.maxY >= used.maxY - 1
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> BlockTextView {
        let v = BlockTextView.make()
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: BlockTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        v.model = model; v.blockID = block.id; model.views.add(v)
        v.setAccessibilityLabel(block.kind.rawValue)
        let sig = "\(block.kind)|\(style.accent)|\(style.font)|\(focused)|\(block.task?.state.rawValue ?? "")"
        // The live text, because this update may have been prepared before the latest key press.
        let text = model.block(block.id)?.text ?? block.text
        if v.string != text, !v.hasMarkedText() {
            c.updating = true
            let r = v.selectedRange()
            v.string = text
            v.setSelectedRange(NSRange(location: min(r.location, (text as NSString).length), length: 0))
            c.updating = false
            c.signature = ""
        }
        if c.signature != sig { c.signature = sig; restyle(v, editing: focused) }
        if let q = request, q.id == block.id, c.token != q.token {
            c.token = q.token
            DispatchQueue.main.async { place(q, in: v) }
        }
    }

    /// Moves the caret into `v`. A view that was just created may not be in its window yet, so this tries again shortly.
    private func place(_ q: FocusRequest, in v: BlockTextView, tries: Int = 25) {
        guard model.focus?.token == q.token else { return }
        guard let w = v.window else {
            if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { place(q, in: v, tries: tries - 1) } }
            return
        }
        if w.firstResponder !== v { w.makeFirstResponder(v) }
        let n = (v.string as NSString).length
        switch q.place {
        case .start: v.setSelectedRange(NSRange(location: 0, length: 0))
        case .end: v.setSelectedRange(NSRange(location: n, length: 0))
        case .at(let i): v.setSelectedRange(NSRange(location: min(i, n), length: 0))
        case .range(let r): if NSMaxRange(r) <= n { v.setSelectedRange(r) }
        }
        v.scrollRangeToVisible(v.selectedRange())
        model.focus = nil // done; also hands over the held keys
    }

    func sizeThatFits(_ p: ProposedViewSize, nsView v: BlockTextView, context: Context) -> CGSize? {
        guard let w = p.width, w.isFinite, w > 0, let lm = v.layoutManager, let tc = v.textContainer else { return nil }
        if abs(tc.size.width - w) > 0.5 { tc.size = NSSize(width: w, height: .greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let min = lm.defaultLineHeight(for: v.font ?? baseFont)
        return CGSize(width: w, height: ceil(max(lm.usedRect(for: tc).height, min)))
    }

    var baseFont: NSFont {
        switch block.kind {
        case .h1: return style.nsFont(27, .bold)
        case .h2: return style.nsFont(21, .semibold)
        case .h3: return style.nsFont(17.5, .semibold)
        case .code: return .monospacedSystemFont(ofSize: 13, weight: .regular)
        default: return style.nsFont(15.5)
        }
    }

    func restyle(_ v: BlockTextView, editing: Bool) {
        guard let s = v.textStorage else { return }
        let font = baseFont, all = NSRange(location: 0, length: s.length)
        let para = NSMutableParagraphStyle(); para.lineSpacing = block.kind == .code ? 3 : 4
        let closed = block.task.map { $0.state == .done || $0.state == .cancelled } ?? false
        let color: NSColor = closed ? .secondaryLabelColor : .labelColor
        s.beginEditing()
        s.setAttributes([.font: font, .foregroundColor: color, .paragraphStyle: para], range: all)
        if closed { s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: all) }
        if block.kind == .code { CodeColor.apply(s) } else { apply(InlineMarkdown.parse(v.string), s, editing: editing) }
        s.endEditing()
        v.layoutManager?.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
        v.layoutManager?.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        v.typingAttributes = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        if s.length == 0 { v.font = font } // with text it would replace the fonts of the marks
        v.insertionPointColor = style.nsTint
    }

    private func apply(_ nodes: [InlineMarkdown.Node], _ s: NSTextStorage, editing: Bool) {
        let fm = NSFontManager.shared
        for n in nodes {
            func fonts(_ f: (NSFont) -> NSFont) {
                s.enumerateAttribute(.font, in: n.content) { v, r, _ in s.addAttribute(.font, value: f(v as? NSFont ?? baseFont), range: r) }
            }
            switch n.style {
            case .bold: fonts { fm.convert($0, toHaveTrait: .boldFontMask) }
            case .italic: fonts { fm.convert($0, toHaveTrait: .italicFontMask) }
            case .strike: s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: n.content)
            case .highlight: s.addAttribute(.backgroundColor, value: NSColor(hex: "F0C94A").withAlphaComponent(0.4), range: n.content)
            case .code:
                fonts { .monospacedSystemFont(ofSize: $0.pointSize * 0.9, weight: .regular) }
                s.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor, range: n.content)
            case .link(let u):
                s.addAttributes([.foregroundColor: style.nsTint, .underlineStyle: NSUnderlineStyle.single.rawValue, .kamiLink: u], range: n.content)
            }
            apply(n.children, s, editing: editing)
            for r in [NSRange(location: n.range.location, length: n.content.location - n.range.location),
                      NSRange(location: NSMaxRange(n.content), length: NSMaxRange(n.range) - NSMaxRange(n.content))] {
                // Marks stay in the text; while the block isn't edited they take no visible space.
                s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r)
                s.removeAttribute(.underlineStyle, range: r)
                if !editing { s.addAttribute(.kamiHidden, value: true, range: r) }
            }
        }
    }
}

enum CodeColor {
    private static let patterns: [(String, NSColor)] = [
        (#"\b\d+(\.\d+)?\b"#, .systemOrange),
        (#"\b(func|let|var|if|else|for|while|return|class|struct|enum|import|from|def|const|function|public|private|static|guard|switch|case|in|do|try|catch|throw|throws|async|await|new|extends|interface|type|fn|mut|pub|use|package|void|int|string|bool|true|false|null|nil|None|True|False|self|this|select|where|join|insert|update|delete)\b"#, .systemPurple),
        (#""(\\.|[^"\\\n])*"|'(\\.|[^'\\\n])*'|`[^`]*`"#, .systemGreen),
        (#"(?m)(//|#(?!\w+\())[^\n]*$|/\*[\s\S]*?\*/"#, .systemGray)
    ]
    private static let rules: [(NSRegularExpression, NSColor)] = patterns.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    static func apply(_ s: NSTextStorage) {
        for (r, c) in rules { for m in r.matches(in: s.string, range: NSRange(location: 0, length: s.length)) { s.addAttribute(.foregroundColor, value: c, range: m.range) } }
    }
}
