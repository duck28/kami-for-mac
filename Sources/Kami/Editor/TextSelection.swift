import AppKit
import KamiCore
import SwiftUI

/// Sits behind every block, so a point in the window can be traced to its block, and draws the selection of blocks without text.
final class RowProbe: NSView {
    weak var model: EditorModel?
    var blockID = UUID()
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { model?.rows.add(self) } }
    override func draw(_ r: NSRect) {
        guard let m = model, let k = m.index(blockID), !m.doc.blocks[k].kind.isTextual, m.covered(blockID) != nil else { return }
        NSColor.selectedTextBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}
struct RowReader: NSViewRepresentable {
    let id: UUID, model: EditorModel
    func makeNSView(context: Context) -> RowProbe { RowProbe() }
    func updateNSView(_ v: RowProbe, context: Context) { v.blockID = id; v.model = model; if v.window != nil { model.rows.add(v) }; v.needsDisplay = true }
}

/// Follows the mouse from a press in a block's text until it is released. It doesn't depend on the text view where it
/// began, because the page removes that view once it is scrolled far away.
@MainActor
final class SelectionDrag: NSObject {
    private let model: EditorModel, window: NSWindow, unit: NSRange, block: UUID, granularity: NSSelectionGranularity
    private weak var scroll: NSScrollView?
    private var link: CADisplayLink?, monitor: Any?
    private var last: CFTimeInterval = 0, moved: Bool
    private let start: NSPoint
    /// Stands in for the mouse in the self-test.
    var pointer: NSPoint?
    private let testing: Bool

    /// `unit` is what the press itself selected: a caret, a word or a paragraph.
    init(_ model: EditorModel, _ view: BlockTextView, block: UUID? = nil, unit: NSRange, granularity: NSSelectionGranularity, at p: NSPoint, testing: Bool = false) {
        self.model = model; window = view.window!; self.unit = unit; self.block = block ?? view.blockID; self.granularity = granularity
        scroll = view.enclosingScrollView; start = p; moved = testing; self.testing = testing
        super.init()
        link = (window.contentView ?? view).displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common)
        if !testing {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] e in
                MainActor.assumeIsolated { if let self { self.finish(e.window === self.window ? e.locationInWindow : self.window.mouseLocationOutsideOfEventStream) } }; return e
            }
        }
    }
    /// A quick drag may be over before the next screen update, so the place of the release counts too.
    private func finish(_ p: NSPoint) {
        guard link != nil else { return }
        if moved || hypot(p.x - start.x, p.y - start.y) >= 3, model.index(block) != nil { track(p) }
        end()
    }
    func end() {
        guard link != nil else { return }
        link?.invalidate(); link = nil
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        if model.drag === self { model.drag = nil }
        model.settle()
        let v = window.firstResponder as? BlockTextView, id = v?.model === model ? v?.blockID : nil
        if model.focused != id { model.focused = id }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp, dt = last == 0 ? 0 : min(now - last, 0.1); last = now
        if !testing, NSEvent.pressedMouseButtons & 1 == 0 || !window.isVisible { return finish(window.mouseLocationOutsideOfEventStream) }
        guard model.index(block) != nil else { return end() }
        let p = pointer ?? window.mouseLocationOutsideOfEventStream
        if !moved { if hypot(p.x - start.x, p.y - start.y) < 3 { return }; moved = true }
        if let s = scroll, s.window != nil { autoscroll(s, p, dt) }
        track(p)
    }
    /// Faster the further the mouse is outside, at an even speed whatever the refresh rate.
    private func autoscroll(_ s: NSScrollView, _ p: NSPoint, _ dt: CFTimeInterval) {
        let clip = s.contentView, r = clip.convert(clip.bounds, to: nil), edge: CGFloat = 24
        // A press close to the edge scrolls only once the mouse moves towards it.
        let up = min(p.y - (r.maxY - edge - s.contentInsets.top), p.y - start.y - 4), down = min(r.minY + edge - p.y, start.y - p.y - 4), d = max(up, down)
        guard d > 0, let doc = s.documentView else { return }
        let step = min(120 + d * 14, 3000) * dt * (up > down ? -1 : 1) * (doc.isFlipped ? 1 : -1)
        var b = clip.bounds; b.origin.y += step
        let to = clip.constrainBoundsRect(b).origin
        guard abs(to.y - clip.bounds.origin.y) > 0.01 else { return }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: to.y)); s.reflectScrolledClipView(clip)
    }
    private func track(_ p: NSPoint) {
        guard let h = model.locate(p, in: window) else { return }
        var head = NSRange(location: h.offset, length: 0)
        if granularity != .selectByCharacter, let v = model.view(h.block) { head = v.selectionRange(forProposedRange: NSRange(location: v.character(at: v.convert(p, from: nil)), length: 0), granularity: granularity) }
        let i = model.index(block)!, k = model.index(h.block)!
        let back = k < i || k == i && head.location < unit.location
        let a = TextPoint(block, back ? NSMaxRange(unit) : unit.location), e = TextPoint(h.block, back ? head.location : max(NSMaxRange(head), k == i ? NSMaxRange(unit) : 0))
        // Inside the first block it stays an ordinary selection of its text view.
        if model.span == nil, h.block == block, let v = model.view(block), window.firstResponder === v {
            let r = NSRange(location: min(a.offset, e.offset), length: abs(a.offset - e.offset))
            if v.selectedRange() != r { v.setSelectedRange(r, affinity: .downstream, stillSelecting: true); v.anchor = a.offset }
        } else { model.setSpan(TextSpan(a, e)) }
    }
}

/// Takes the keyboard focus while a selection runs over several blocks, so the Edit menu works on it.
final class SpanResponder: NSView, NSTextInputClient {
    weak var model: EditorModel?
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func keyDown(with e: NSEvent) { if model?.spanKey(e) != true { super.keyDown(with: e) } }
    override func resignFirstResponder() -> Bool {
        // Whoever takes the focus next, the title for example, ends the selection. Sheets and menus don't take it.
        DispatchQueue.main.async { [weak self] in guard let self, let w = self.window, w.firstResponder !== self else { return }; self.model?.setSpan(nil) }
        return super.resignFirstResponder()
    }
    @objc func copy(_ s: Any?) { model?.copySpan() }
    @objc func cut(_ s: Any?) { model?.drag?.end(); model?.copySpan(); model?.replaceSpan() }
    @objc func paste(_ s: Any?) { model?.drag?.end(); model?.pasteOverSpan() }
    @objc func delete(_ s: Any?) { model?.drag?.end(); model?.replaceSpan() }
    override func selectAll(_ s: Any?) { model?.selectWholePage() }

    // Text from the emoji picker or dictation. Ordinary keys go through `keyDown`.
    func insertText(_ s: Any, replacementRange: NSRange) {
        let t = (s as? NSAttributedString)?.string ?? s as? String ?? ""
        guard !t.isEmpty, model?.span != nil else { return }
        model?.replaceSpan(typing: true); model?.whenFocused = { $0.insertText(t, replacementRange: $0.selectedRange()) }
    }
    func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange r: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for p: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange r: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let m = model, let s = m.span, let w = window, let v = m.view(s.head.block) else { return .zero }
        return w.convertToScreen(v.convert(v.caret(min(s.head.offset, (v.string as NSString).length)), to: nil))
    }
}

extension EditorModel {
    // MARK: Finding text

    private var liveRows: [RowProbe] { rows.allObjects.filter { $0.window != nil && index($0.blockID) != nil } }
    func view(_ id: UUID) -> BlockTextView? { views.allObjects.first { $0.blockID == id && $0.window != nil } }

    /// The place in the text that is nearest to a point in the window.
    func locate(_ p: NSPoint, in w: NSWindow) -> TextPoint? {
        var best: (RowProbe, NSRect, CGFloat)?
        for r in liveRows where r.window === w {
            let f = r.convert(r.bounds, to: nil), d = p.y > f.maxY ? p.y - f.maxY : p.y < f.minY ? f.minY - p.y : 0
            if f.height > 0, best == nil || d < best!.2 { best = (r, f, d) }
        }
        guard let (row, f, _) = best else { return nil }
        guard block(row.blockID)?.kind.isTextual == true else { return TextPoint(row.blockID, 0) }
        guard let v = view(row.blockID) else { return TextPoint(row.blockID, p.y > f.midY ? 0 : block(row.blockID)!.text.utf16.count) }
        return TextPoint(row.blockID, v.offset(at: v.convert(p, from: nil)))
    }

    // MARK: Selecting

    func covered(_ id: UUID) -> NSRange? {
        guard let r = resolved, let k = index(id) else { return nil }
        return doc.blocks.covered(k, r)
    }
    func setSpan(_ s: TextSpan?) {
        guard s != span else { return }
        let had = span != nil
        span = s; resolved = s.flatMap { doc.blocks.resolve($0) }
        if resolved == nil { span = nil }
        if (span != nil) != spanning { spanning = span != nil }
        if span != nil {
            if !selected.isEmpty { selected = [] }
            if menu != nil { menu = nil }
            if !had { focus = nil }
            // The views themselves are redrawn; going through SwiftUI would rebuild every row at each step.
            if let b = responder, let w = b.window, w.firstResponder !== b { w.makeFirstResponder(b) }
        }
        if had || span != nil { redrawSpan() }
    }
    func redrawSpan() { for v in views.allObjects { v.needsDisplay = true }; for r in rows.allObjects { r.needsDisplay = true } }

    /// After the mouse is released: a selection within one block becomes an ordinary one again.
    func settle() {
        guard let s = span, s.anchor.block == s.head.block, let r = resolved, doc.blocks[r.first].kind.isTextual else { return }
        setSpan(nil)
        let fixed = s.head.offset < s.anchor.offset ? r.end : r.start
        focus = FocusRequest(id: s.anchor.block, place: .range(NSRange(location: r.start, length: r.end - r.start)))
        whenFocused = { $0.anchor = fixed; $0.noteAnchor() }
    }
    /// After a change to the page: a selection whose ends were rewritten no longer marks what the user chose.
    func checkSpan(_ old: [Block]) {
        guard let s = span else { return }
        func text(_ l: [Block], _ id: UUID) -> String? { l.first { $0.id == id }?.text }
        resolved = doc.blocks.resolve(s)
        guard resolved == nil || [s.anchor.block, s.head.block].contains(where: { text(old, $0) != text(doc.blocks, $0) }) else { return }
        let at = old.firstIndex { $0.id == s.head.block } ?? 0
        setSpan(nil); restoreCaret(near: at)
    }
    /// Gives the keyboard back to the text once a selection is gone.
    func restoreCaret(near i: Int) {
        let l = doc.blocks, i = min(i, l.count - 1)
        guard i >= 0 else { return }
        if let b = l[i].kind.isTextual ? l[i] : l[i...].first(where: { $0.kind.isTextual }) ?? l[..<i].last(where: { $0.kind.isTextual }) { focus = FocusRequest(id: b.id, place: .end) }
    }
    func selectWholePage() {
        let v = visible
        guard let a = v.first, let b = v.last else { return }
        if a.id == b.id { return select(a.id, extend: false) } // with what it hides, if it is a collapsed toggle
        setSpan(TextSpan(TextPoint(a.id, 0), TextPoint(b.id, b.kind.isTextual ? b.text.utf16.count : 0)))
    }

    /// Moves the end of the selection with the keyboard.
    func extend(_ s: TextSpan, key: UInt16, mods: NSEvent.ModifierFlags) {
        let v = visible
        guard let i = v.firstIndex(where: { $0.id == s.head.block }) else { return }
        let b = v[i], t = b.text as NSString, n = b.kind.isTextual ? t.length : 0, o = s.head.offset
        func neighbour(_ d: Int) -> TextPoint { v.indices.contains(i + d) ? TextPoint(v[i + d].id, d < 0 && v[i + d].kind.isTextual ? v[i + d].text.utf16.count : 0) : TextPoint(b.id, d < 0 ? 0 : n) }
        var to = s.head
        switch key {
        case 123: to = o <= 0 ? neighbour(-1) : TextPoint(b.id, mods.contains(.command) ? 0 : mods.contains(.option) ? NSAttributedString(string: b.text).nextWord(from: o, forward: false) : t.rangeOfComposedCharacterSequence(at: o - 1).location)
        case 124: to = o >= n ? neighbour(1) : TextPoint(b.id, mods.contains(.command) ? n : mods.contains(.option) ? NSAttributedString(string: b.text).nextWord(from: o, forward: true) : NSMaxRange(t.rangeOfComposedCharacterSequence(at: o)))
        case 126 where mods.contains(.command): to = TextPoint(v[0].id, 0)
        case 125 where mods.contains(.command): let l = v.last!; to = TextPoint(l.id, l.kind.isTextual ? l.text.utf16.count : 0)
        case 126, 125:
            let d = key == 126 ? -1 : 1
            if let tv = view(b.id), b.kind.isTextual, let x = tv.line(d, from: o) { to = TextPoint(b.id, x) }
            else if v.indices.contains(i + d) {
                let x = view(b.id).map { tv in tv.convert(tv.caret(o).origin, to: nil).x }, nb = v[i + d]
                to = neighbour(d)
                if nb.kind.isTextual, let x, let tv = view(nb.id) { to.offset = tv.offset(at: NSPoint(x: tv.convert(NSPoint(x: x, y: 0), from: nil).x, y: d < 0 ? tv.bounds.maxY - 2 : 2)) }
            } else { to = neighbour(d) }
        default: return
        }
        // Skips over marks that aren't shown; otherwise the end would snap back to where it was.
        if to.block == b.id, b.kind.isTextual, b.kind != .code { to.offset = InlineMarkdown.snap(b.text, to.offset, up: to.offset > o) }
        // A mark that isn't passed as a whole would push the end back, so go on to the first character behind it.
        if [123, 124].contains(key), to.block == b.id, b.kind.isTextual, b.kind != .code {
            let on = key == 124
            var raw = to.offset
            func seen(_ x: Int) -> Int { InlineMarkdown.snap(b.text, x, up: (index(b.id) ?? 0, x) > (index(s.anchor.block) ?? 0, s.anchor.offset)) }
            to.offset = seen(raw)
            while on ? to.offset <= o && raw < n : to.offset >= o && raw > 0 {
                raw = on ? NSMaxRange(t.rangeOfComposedCharacterSequence(at: raw)) : t.rangeOfComposedCharacterSequence(at: raw - 1).location
                to.offset = seen(raw)
            }
            if on ? to.offset <= o : to.offset >= o { to = neighbour(on ? 1 : -1) }
        }
        setSpan(TextSpan(s.anchor, to))
        if to.block == s.anchor.block { settle() }
        if let r = liveRows.first(where: { $0.blockID == to.block }) { r.scrollToVisible(r.bounds) } else { reveal = to.block }
    }

    /// Keys while the selection runs over several blocks. Returns false for keys that aren't handled here.
    func spanKey(_ e: NSEvent) -> Bool {
        drag?.end()
        guard let s = span, let r = resolved else { return hold(e) }
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        func caret(_ k: Int, _ o: Int) {
            let b = doc.blocks[k]
            setSpan(nil)
            if b.kind.isTextual { focus = FocusRequest(id: b.id, place: .at(o)) } else { select(b.id, extend: false) }
        }
        switch (e.keyCode, e.charactersIgnoringModifiers?.lowercased() ?? "") {
        case (123...126, _):
            if shift { extend(s, key: e.keyCode, mods: e.modifierFlags) } else if [123, 126].contains(e.keyCode) { caret(r.first, r.start) } else { caret(r.last, r.end) }
        case (53, _): caret(index(s.head.block)!, s.head.block == doc.blocks[r.last].id ? r.end : r.start)
        case (51, _), (117, _): replaceSpan()
        case (48, _): indent(Set(doc.blocks[r.first...r.last].map(\.id)), by: shift ? -1 : 1)
        case (_, "c") where cmd && !shift: copySpan()
        case (_, "x") where cmd && !shift: copySpan(); replaceSpan()
        case (_, "v") where cmd: pasteOverSpan()
        case (_, "a") where cmd && !shift: selectWholePage()
        default:
            // Anything that types something replaces the selection first; the key itself waits for the caret.
            guard !cmd, !e.modifierFlags.contains(.control), let c = e.characters?.unicodeScalars.first.map({ $0.value }) ?? 32 as UInt32?, c >= 32 || c == 13 || c == 3, !(0xF700...0xF8FF).contains(c) else { return false }
            replaceSpan(typing: true)
            if !hold(e) { return true }
        }
        return true
    }

    /// The keyboard selection leaves the block it began in.
    func leave(_ v: BlockTextView, _ key: UInt16, _ mods: NSEvent.ModifierFlags = []) -> Bool {
        let s = TextSpan(TextPoint(v.blockID, v.anchor), TextPoint(v.blockID, v.head)), ids = visible.map(\.id)
        guard ids.count > 1, v.blockID != (key == 126 || key == 123 ? ids.first : ids.last) else { return false }
        extend(s, key: key, mods: mods); return true
    }

    // MARK: Editing

    func replaceSpan(with new: [Block] = [], typing: Bool = false) {
        guard let s = span, let (b, c) = doc.blocks.replacing(s, with: new) else { return }
        setSpan(nil)
        changeText { l in
            l = b
            if l.last?.id == c.block, l.last?.kind.isTextual == false { l.append(Block(.text, indent: l.last!.indent)) }
        }
        if block(c.block)?.kind.isTextual == true { focus = FocusRequest(id: c.block, place: .at(c.offset)) }
        else if let i = index(c.block), let n = doc.blocks[i...].first(where: { $0.kind.isTextual }) { focus = FocusRequest(id: n.id, place: .start) }
        if typing, let f = focus { joinNextEdit(f.id) }
    }
    func copySpan() {
        guard let s = span else { return }
        let b = doc.blocks.slice(s)
        // A piece of one paragraph pastes into the middle of a sentence, like any other text.
        if b.count == 1, b[0].kind == .text { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(b[0].text, forType: .string) } else { copy(b) }
    }
    /// Replaces the selection in one step, and only if there is something to paste.
    func pasteOverSpan() {
        guard span != nil, let r = resolved else { return }
        let pb = NSPasteboard.general, code = doc.blocks[r.first].kind == .code
        var new: [Block] = [], from: [Block] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { new = fileBlocks(urls) }
        else if !code, let b = copiedBlocks() { from = b; new = b.map { var x = $0; x.id = UUID(); return x } }
        else if let s = pb.string(forType: .string) {
            let b = code ? [] : MarkdownCodec.blocks(from: s)
            new = b.count > 1 ? b : s.isEmpty ? [] : [Block(.text, b.first?.kind == .text ? b[0].text : s)]
        } else if let t = NSImage(pasteboard: pb)?.tiffRepresentation, let p = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { new = [imageBlock(p)].compactMap { $0 } }
        guard !new.isEmpty else { NSSound.beep(); return }
        let base = doc.blocks[r.first].indent
        replaceSpan(with: new.map { var x = $0; x.indent += base; return x })
        if !from.isEmpty { state.carry(zip(from, new).map { ($0.id, $1.id) }, into: doc.id, now: doc.blocks) }
    }
    func formatSpan(_ mark: String) {
        guard let s = span, let (b, n) = doc.blocks.formatting(s, mark), b != doc.blocks else { return }
        setSpan(nil); changeText { $0 = b }
        setSpan(n)
    }
}

extension BlockTextView {
    /// The end of the selection that moves.
    var head: Int { let r = selectedRange(); return r.location == anchor ? NSMaxRange(r) : r.location }
    /// The character nearest to a point in this view.
    func offset(at p: NSPoint) -> Int {
        let n = (string as NSString).length
        guard n > 0, let lm = layoutManager, let tc = textContainer else { return 0 }
        lm.ensureLayout(for: tc)
        if p.y < 0 { return 0 }
        if p.y > lm.usedRect(for: tc).maxY { return n }
        return min(characterIndexForInsertion(at: p), n)
    }
    /// The character under a point, for selecting words.
    func character(at p: NSPoint) -> Int {
        let n = (string as NSString).length
        guard n > 0, let lm = layoutManager, let tc = textContainer else { return 0 }
        return min(lm.characterIndexForGlyph(at: lm.glyphIndex(for: p, in: tc)), n - 1)
    }
    func caret(_ o: Int) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer, let s = textStorage, s.length > 0 else { return NSRect(x: 0, y: 0, width: 0, height: bounds.height) }
        if o >= s.length {
            if lm.extraLineFragmentRect.height > 0 { return lm.extraLineFragmentRect }
            lm.ensureLayout(for: tc)
            let g = max(0, lm.numberOfGlyphs - 1), l = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            return NSRect(x: lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil).maxX - tc.lineFragmentPadding, y: l.minY, width: 0, height: l.height)
        }
        let g = lm.glyphIndexForCharacter(at: o), l = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        return NSRect(x: l.minX + lm.location(forGlyphAt: g).x, y: l.minY, width: 0, height: l.height)
    }
    /// The offset one line up or down, or nil at the edge of the text.
    func line(_ d: Int, from o: Int) -> Int? {
        let c = caret(o), y = d < 0 ? c.minY - 3 : c.maxY + 3
        guard y > 0, let lm = layoutManager, let tc = textContainer, y < lm.usedRect(for: tc).maxY else { return nil }
        return offset(at: NSPoint(x: c.minX, y: y))
    }
    func drawSpan() {
        guard let r = model?.covered(blockID), let k = model?.index(blockID), let last = model?.resolved?.last, let lm = layoutManager, let tc = textContainer else { return }
        NSColor.selectedTextBackgroundColor.setFill()
        let n = (string as NSString).length, on = k < last // the line break after this block is selected too
        guard NSMaxRange(r) <= n, r.length > 0 || on else { return }
        lm.ensureLayout(for: tc)
        let a = caret(r.location), z = caret(NSMaxRange(r))
        func fill(_ l: NSRect) {
            guard l.minY > a.minY - 1, l.minY < z.minY + 1 else { return }
            let from = abs(l.minY - a.minY) < 1 ? a.minX : 0, to = on || l.minY < z.minY - 1 ? bounds.maxX : z.minX
            NSRect(x: from, y: l.minY, width: max(to - from, on ? 6 : 0), height: l.height).fill()
        }
        if n == 0 { return fill(NSRect(x: 0, y: 0, width: 0, height: bounds.height)) }
        lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: lm.numberOfGlyphs)) { l, _, _, _, _ in fill(l) }
        if lm.extraLineFragmentRect.height > 0 { fill(lm.extraLineFragmentRect) }
    }
}

struct SpanReader: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> SpanResponder { let v = SpanResponder(); v.model = model; model.responder = v; return v }
    func updateNSView(_ v: SpanResponder, context: Context) { v.model = model; model.responder = v }
}
