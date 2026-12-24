import AppKit
import KamiCore
import SwiftUI

struct FocusRequest: Equatable {
    enum Place: Equatable { case start, end, at(Int), range(NSRange) }
    let id: UUID; let place: Place; let token = UUID()
}
struct EditorMenu: Equatable {
    enum Kind { case slash, link }
    var kind: Kind; var block: UUID; var start: Int; var query: String; var canCreate = false; var index = 0
}
struct AITarget: Identifiable {
    enum Scope { case range(UUID, NSRange), span(TextSpan), blocks([UUID]), page }
    let id = UUID(); let scope: Scope; let text: String
}

struct Command: Identifiable {
    let id: String, icon: String, kind: BlockKind?, action: Action
    enum Action { case turn, image, file, bookmark, page, whiteboard, collection, today, ai }
    static let all: [Command] = [
        .init(id: "Text", icon: "text.alignleft", kind: .text, action: .turn),
        .init(id: "Task", icon: "checkmark.square", kind: .task, action: .turn),
        .init(id: "Heading 1", icon: "textformat.size.larger", kind: .h1, action: .turn),
        .init(id: "Heading 2", icon: "textformat.size", kind: .h2, action: .turn),
        .init(id: "Heading 3", icon: "textformat.size.smaller", kind: .h3, action: .turn),
        .init(id: "Bulleted list", icon: "list.bullet", kind: .bullet, action: .turn),
        .init(id: "Numbered list", icon: "list.number", kind: .numbered, action: .turn),
        .init(id: "Toggle list", icon: "chevron.right.square", kind: .toggle, action: .turn),
        .init(id: "Page", icon: "doc.badge.plus", kind: nil, action: .page),
        .init(id: "Whiteboard", icon: "scribble.variable", kind: nil, action: .whiteboard),
        .init(id: "Collection", icon: "tablecells.badge.ellipsis", kind: nil, action: .collection),
        .init(id: "Quote", icon: "text.quote", kind: .quote, action: .turn),
        .init(id: "Callout", icon: "exclamationmark.bubble", kind: .callout, action: .turn),
        .init(id: "Code", icon: "curlybraces", kind: .code, action: .turn),
        .init(id: "Table", icon: "tablecells", kind: .table, action: .turn),
        .init(id: "Divider", icon: "minus", kind: .divider, action: .turn),
        .init(id: "Image", icon: "photo", kind: nil, action: .image),
        .init(id: "File", icon: "paperclip", kind: nil, action: .file),
        .init(id: "Bookmark", icon: "link", kind: nil, action: .bookmark),
        .init(id: "Today's date", icon: "calendar", kind: nil, action: .today),
        .init(id: "Ask AI", icon: "sparkles", kind: nil, action: .ai)
    ]
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var doc: Doc { didSet { if span != nil { checkSpan(oldValue.blocks) } } }
    @Published var focus: FocusRequest? { didSet { focusChanged() } }
    @Published var focused: UUID?
    @Published var selected: Set<UUID> = [] { didSet { if span != nil, !selected.isEmpty { setSpan(nil) } } }
    @Published var menu: EditorMenu?
    @Published var target: AITarget?
    @Published var hasSelection = false
    @Published var dropTarget: UUID?
    weak var textView: BlockTextView?
    /// Text selected over several blocks. It isn't published: the views on screen draw it themselves.
    var span: TextSpan?
    var resolved: (first: Int, start: Int, last: Int, end: Int)?
    @Published var spanning = false
    /// A block to scroll to.
    @Published var reveal: UUID?
    var drag: SelectionDrag?
    weak var responder: SpanResponder?
    let views = NSHashTable<BlockTextView>.weakObjects(), rows = NSHashTable<RowProbe>.weakObjects()
    /// Where a selection extended by a Shift-click begins, also after its block was scrolled away.
    var lastAnchor: TextPoint?
    /// The character of the last single click. The text may move before the second click of a double click.
    var clicked: (at: TextPoint, time: TimeInterval)?
    /// Typing that replaced a selection is one undo step with the deletion.
    private var joining: (UUID, Date)?
    func joinNextEdit(_ id: UUID) { joining = (id, Date()) }
    /// Runs once the caret has arrived.
    var whenFocused: ((BlockTextView) -> Void)?

    let state: AppState
    private var undoStack: [[Block]] = [], redoStack: [[Block]] = []
    private var lastEdit: (UUID?, Date) = (nil, .distantPast)
    private var pending: Task<Void, Never>?
    private var changed = false

    init(doc: Doc, state: AppState) { self.doc = doc; self.state = state; state.register(self) }

    // MARK: Focus

    /// The caret reaches another block only after the next screen update. Keys pressed until then wait here.
    private(set) var awaitingFocus = false
    private var heldKeys: [NSEvent] = []

    private func focusChanged() {
        if let f = focus, block(f.id)?.kind.isTextual == false { focus = nil; return } // no text view would ever take it
        // A block inside a collapsed toggle isn't on screen either; the toggle takes the caret instead.
        if let f = focus, let i = index(f.id) {
            let shown = Set(visible.map(\.id))
            if !shown.contains(f.id), let b = doc.blocks[..<i].last(where: { shown.contains($0.id) }) { focus = FocusRequest(id: b.id, place: .end); return }
        }
        awaitingFocus = focus != nil
        guard let token = focus?.token else { return releaseKeys() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in if self?.awaitingFocus == true, self?.focus?.token == token { self?.focus = nil } }
    }
    func hold(_ e: NSEvent) -> Bool { if awaitingFocus { heldKeys.append(e) }; return awaitingFocus }
    func releaseKeys() {
        awaitingFocus = false
        let keys = heldKeys, then = whenFocused; heldKeys = []; whenFocused = nil
        if let then, let v = textView, v.window?.firstResponder === v { then(v) }
        // A replayed Return may move the caret again; the rest is then held once more.
        for k in keys { NSApp.window(withWindowNumber: k.windowNumber)?.firstResponder?.keyDown(with: k) }
    }

    // MARK: Saving

    func commit() {
        pending?.cancel()
        guard changed else { return }
        changed = false
        // Fields such as folder or star are owned by AppState; only page content comes from here.
        guard var d = state.docs[doc.id] else { return }
        d.title = doc.title; d.blocks = doc.blocks; d.icon = doc.icon; d.style = doc.style; d.tags = doc.tags
        state.put(d)
        doc = state.docs[doc.id] ?? doc
    }
    private func touch() {
        changed = true
        pending?.cancel()
        pending = Task { [weak self] in try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { self?.commit() } }
    }
    func reload(_ d: Doc) {
        if d.blocks != doc.blocks { record(nil) }
        doc = d; changed = false
    }
    var hasEdits: Bool { changed }
    /// Takes over changes made to this page's file or fields elsewhere, keeping what was typed here since.
    /// `quiet`: only what the app itself had to adjust. `undoable`: the user made this change, so it can be undone.
    func absorb(_ old: Doc, _ new: Doc, quiet: Bool = false, undoable: Bool = false) {
        let d = Doc.merge(base: old, local: doc, new: new)
        guard d != doc else { return }
        if undoable, d.blocks != doc.blocks { record(nil) }
        doc = d
        if !undoable, !quiet, old.blocks != new.blocks { rebase(old.blocks, new.blocks) }
    }
    /// Undo takes back what was done here, never what another program wrote.
    private func rebase(_ old: [Block], _ new: [Block]) {
        func up(_ steps: [[Block]]) -> [[Block]] {
            var out: [[Block]] = []
            for s in steps { let r = s.rebased(from: old, to: new); if !r.isEmpty, r != out.last { out.append(r) } }
            while out.last == doc.blocks { out.removeLast() }
            return out
        }
        undoStack = up(undoStack); redoStack = up(redoStack); lastEdit = (nil, .distantPast)
    }
    /// Something these blocks link to has a new name: edits and undo steps must not bring back the old one.
    func relink(_ old: Doc?, _ new: Doc?, _ f: (Block) -> Block) {
        let was = Dictionary((old?.blocks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), now = Dictionary((new?.blocks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func up(_ b: Block) -> Block { was[b.id] == b ? now[b.id] ?? f(b) : f(b) }
        undoStack = undoStack.map { $0.map(up) }; redoStack = redoStack.map { $0.map(up) }
        let mine = doc.blocks.map { was[$0.id] == $0 ? $0 : f($0) }
        if mine != doc.blocks { doc.blocks = mine }
    }
    /// Puts the caret at the heading a link asked for.
    func showHeading() {
        guard let h = state.vaultLink.heading else { return }
        state.vaultLink.heading = nil
        func bare(_ s: String) -> String { InlineMarkdown.plain(s).lowercased().filter { $0.isLetter || $0.isNumber } }
        let want = bare(h.components(separatedBy: "#").last ?? h)
        if let b = doc.blocks.first(where: { [.h1, .h2, .h3].contains($0.kind) && bare($0.text) == want }) { focus = FocusRequest(id: b.id, place: .start) }
    }
    func edit(_ change: (inout Doc) -> Void) { change(&doc); touch() }

    // MARK: Undo

    private func record(_ typing: UUID?) {
        let join = joining; joining = nil
        if let join, typing == nil || typing == join.0, Date().timeIntervalSince(join.1) < 1.5 { lastEdit = (typing, Date()); redoStack = []; return }
        // Typing in one block is grouped into steps of up to 1.2 seconds between keys.
        if let typing, lastEdit.0 == typing, Date().timeIntervalSince(lastEdit.1) < 1.2 { lastEdit.1 = Date(); return }
        lastEdit = (typing, Date())
        undoStack.append(doc.blocks); if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
    }
    func undo() { step(from: &undoStack, to: &redoStack) }
    func redo() { step(from: &redoStack, to: &undoStack) }
    private func step(from: inout [[Block]], to: inout [[Block]]) {
        guard let b = from.popLast() else { NSSound.beep(); return }
        let old = doc.blocks, chosen = span?.head.block, caret = chosen ?? focus?.id ?? focused
        setSpan(nil); joining = nil
        to.append(old); doc.blocks = b; lastEdit = (nil, .distantPast); menu = nil
        selected.formIntersection(b.map(\.id)); touch()
        // The block with the caret is gone: the text before it takes the caret, or else the first text after it.
        if let caret, index(caret) == nil, let i = old.firstIndex(where: { $0.id == caret }) {
            let near = old[..<i].reversed() + old[i...]
            if let n = near.first(where: { block($0.id)?.kind.isTextual == true }) ?? b.first(where: { $0.kind.isTextual }) { focus = FocusRequest(id: n.id, place: .end) }
        } else if let chosen, let i = index(chosen) { restoreCaret(near: i) }
    }

    /// Runs a structural change as one undo step.
    func change(_ body: (inout [Block]) -> Void) {
        record(nil); body(&doc.blocks)
        if doc.blocks.isEmpty { doc.blocks = [Block()] }
        touch()
    }

    /// Like `rearrange`, for the changes in TextSelection.swift.
    func changeText(_ body: (inout [Block]) -> Void) { rearrange(body) }

    /// Like `change`, for moving and nesting blocks: nothing on screen may vanish into a collapsed toggle.
    private func rearrange(_ body: (inout [Block]) -> Void) {
        let shown = Set(visible.map(\.id))
        change { l in
            body(&l)
            var hide: Int?
            for i in l.indices {
                if let h = hide, l[i].indent > h {
                    guard shown.contains(l[i].id) else { continue }
                    let old = l[i].indent
                    l[i].indent = h
                    var j = i + 1
                    while j < l.count, l[j].indent > old { l[j].indent -= old - h; j += 1 }
                }
                hide = l[i].kind == .toggle && l[i].collapsed ? l[i].indent : nil
            }
        }
    }

    // MARK: Lookup

    func index(_ id: UUID) -> Int? { doc.blocks.firstIndex { $0.id == id } }
    func block(_ id: UUID) -> Block? { index(id).map { doc.blocks[$0] } }

    /// Blocks nested under the one at `i`.
    func subtree(_ i: Int) -> Range<Int> {
        var e = i + 1
        while e < doc.blocks.count, doc.blocks[e].indent > doc.blocks[i].indent { e += 1 }
        return i..<e
    }
    var visible: [Block] {
        var out: [Block] = [], hide: Int?
        for b in doc.blocks {
            if let h = hide { if b.indent > h { continue }; hide = nil }
            out.append(b)
            if b.collapsed, b.kind == .toggle { hide = b.indent }
        }
        return out
    }
    var numbers: [UUID: Int] {
        var out: [UUID: Int] = [:], c: [Int: Int] = [:]
        for b in doc.blocks {
            for k in c.keys where k > b.indent { c[k] = nil }
            if b.kind == .numbered { c[b.indent, default: 0] += 1; out[b.id] = c[b.indent] } else { c[b.indent] = nil }
        }
        return out
    }

    // MARK: Text input

    func setText(_ id: UUID, _ text: String, caret: Int) {
        guard let i = index(id), doc.blocks[i].text != text else { return }
        let old = doc.blocks[i].text
        record(id); doc.blocks[i].text = text; touch()
        if text.utf16.count > old.utf16.count, applyShortcut(i, caret: caret) { menu = nil; return }
        updateMenu(id, text, caret)
    }

    private func applyShortcut(_ i: Int, caret: Int) -> Bool {
        let b = doc.blocks[i]
        guard b.kind != .code else { return false }
        let head = (b.text as NSString).substring(to: min(caret, (b.text as NSString).length))
        let map: [String: BlockKind] = ["# ": .h1, "## ": .h2, "### ": .h3, "- ": .bullet, "* ": .bullet, "1. ": .numbered, "[] ": .task, "[ ] ": .task,
                                        "> ": .quote, "! ": .callout, "+ ": .toggle, "```": .code, "---": .divider]
        guard let k = map[head], k != b.kind, b.kind == .text || k == .task else { return false }
        record(nil)
        doc.blocks[i].text = String(b.text.dropFirst(head.count))
        doc.blocks[i].turn(into: k)
        if k == .divider {
            let n = Block(.text, doc.blocks[i].text, indent: b.indent); doc.blocks[i].text = ""
            doc.blocks.insert(n, at: i + 1); focus = FocusRequest(id: n.id, place: .start)
        } else { focus = FocusRequest(id: b.id, place: .start) }
        return true
    }

    private func updateMenu(_ id: UUID, _ text: String, _ caret: Int) {
        guard block(id)?.kind != .code else { menu = nil; return }
        let head = (text as NSString).substring(to: min(caret, (text as NSString).length)) as NSString
        for (mark, kind) in [("/", EditorMenu.Kind.slash), ("[[", .link), ("@", .link)] {
            let r = head.range(of: mark, options: .backwards)
            guard r.location != NSNotFound else { continue }
            let q = head.substring(from: NSMaxRange(r))
            let starts = r.location == 0 || [32, 10].contains(head.character(at: r.location - 1)) || mark == "[["
            if starts, q.count < 30, !q.contains("\n"), !q.hasPrefix(" "), !q.contains("]") {
                // "@" also occurs in ordinary text, so only "[[" offers to create a page.
                let m = EditorMenu(kind: kind, block: id, start: r.location, query: q, canCreate: mark == "[[")
                let empty = kind == .slash ? commands(q).isEmpty : mark == "@" && linkTargets(q).isEmpty
                menu = empty ? nil : m
                return
            }
        }
        menu = nil
    }

    func commands(_ q: String) -> [Command] { q.isEmpty ? Command.all : Command.all.filter { $0.id.localizedCaseInsensitiveContains(q) } }
    func linkTargets(_ q: String) -> [Doc] {
        Array(state.live.filter { $0.id != doc.id && (q.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(q)) }.sorted { $0.modified > $1.modified }.prefix(7))
    }
    var menuCount: Int { menu.map { $0.kind == .slash ? commands($0.query).count : linkTargets($0.query).count + ($0.canCreate && !$0.query.isEmpty ? 1 : 0) } ?? 0 }

    /// Keys that drive an open menu. Returns true when handled.
    func menuKey(_ s: Selector) -> Bool {
        guard var m = menu, menuCount > 0 else { return false }
        switch s {
        case #selector(NSResponder.moveDown(_:)): m.index = (m.index + 1) % menuCount; menu = m
        case #selector(NSResponder.moveUp(_:)): m.index = (m.index + menuCount - 1) % menuCount; menu = m
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): pick(m.index)
        case #selector(NSResponder.cancelOperation(_:)): menu = nil
        default: return false
        }
        return true
    }

    func pick(_ n: Int) {
        guard let m = menu, let i = index(m.block) else { return }
        menu = nil
        record(nil)
        let s = NSMutableString(string: doc.blocks[i].text)
        let marker = m.kind == .slash || s.substring(from: m.start).hasPrefix("@") ? 1 : 2
        s.deleteCharacters(in: NSRange(location: m.start, length: min(marker + (m.query as NSString).length, s.length - m.start)))
        if m.kind == .link {
            let t = linkTargets(m.query)
            let target = n < t.count ? t[n] : state.create(title: m.query, parent: doc.id, open: false)
            let link = "[\(target.displayTitle.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))](kami://doc/\(target.id.uuidString)) "
            s.insert(link, at: m.start)
            doc.blocks[i].text = s as String; touch()
            focus = FocusRequest(id: m.block, place: .at(m.start + (link as NSString).length))
        } else {
            doc.blocks[i].text = s as String; touch()
            let c = commands(m.query)
            if n < c.count { perform(c[n], at: m.block, caret: m.start) }
        }
    }

    func perform(_ c: Command, at id: UUID, caret: Int = 0) {
        if span != nil, let r = resolved {
            if c.action == .ai { return askAI() }
            if c.action == .turn, let k = c.kind, k.isTextual { return turn(Set(visible.map(\.id)).intersection(doc.blocks[r.first...r.last].map(\.id)), into: k) }
            let last = doc.blocks[r.last].id, end = r.end
            setSpan(nil); return perform(c, at: last, caret: end)
        }
        guard let i = index(id) else { return }
        switch c.action {
        case .turn:
            guard let k = c.kind else { return }
            if k.isTextual { turn([id], into: k); focus = FocusRequest(id: id, place: .at(caret)) } else { insert(Block(k, indent: doc.blocks[i].indent), at: id) }
        case .image: pickFiles(images: true, at: id)
        case .file: pickFiles(images: false, at: id)
        case .bookmark:
            var b = Block(.bookmark, indent: doc.blocks[i].indent)
            if let s = NSPasteboard.general.string(forType: .string), s.hasPrefix("http"), !s.contains("\n") { b.url = s }
            insert(b, at: id)
        case .page, .whiteboard, .collection:
            commit()
            let d = state.create(c.action == .page ? .note : c.action == .whiteboard ? .whiteboard : .collection, parent: doc.id, open: false)
            var b = Block(.page, indent: doc.blocks[i].indent); b.ref = d.id
            insert(b, at: id)
        case .today:
            let t = Date().formatted(date: .long, time: .omitted), s = NSMutableString(string: doc.blocks[i].text)
            s.insert(t, at: min(caret, s.length)); doc.blocks[i].text = s as String; touch()
            focus = FocusRequest(id: id, place: .at(caret + (t as NSString).length))
        case .ai: target = AITarget(scope: .page, text: MarkdownCodec.markdown(doc.blocks))
        }
    }

    /// Puts a block at the given one, replacing it if it is an empty text block.
    func insert(_ b: Block, at id: UUID) {
        guard let i = index(id) else { return }
        let next = Block(.text, indent: b.indent), end = subtree(i).upperBound
        change { l in
            if l[i].kind.isTextual, l[i].text.isEmpty { l[i] = b } else { l.insert(b, at: end) }
            if !b.kind.isTextual, let j = l.firstIndex(where: { $0.id == b.id }), j == l.count - 1 { l.append(next) }
        }
        focus = FocusRequest(id: b.kind.isTextual ? b.id : (index(next.id) != nil ? next.id : b.id), place: .start)
    }

    func addFiles(_ urls: [URL], at id: UUID?) {
        var last = id ?? doc.blocks.last!.id
        for b in fileBlocks(urls) { insert(b, at: last); last = b.id }
    }
    /// Imports files and returns the blocks that show them.
    func fileBlocks(_ urls: [URL]) -> [Block] {
        guard state.store != nil else { return [] }
        return urls.compactMap { u in
            do {
                let isImage = NSImage(contentsOf: u) != nil && u.pathExtension.lowercased() != "pdf"
                var b = Block(isImage ? .image : .file, isImage ? "" : u.lastPathComponent)
                b.asset = try state.importAsset(u, for: doc.id)
                return b
            } catch { state.say("Couldn't add \(u.lastPathComponent): \(error.localizedDescription)", error: true); return nil }
        }
    }
    func addImage(_ data: Data, at id: UUID) { if let b = imageBlock(data) { insert(b, at: id) } }
    func imageBlock(_ data: Data) -> Block? {
        do { var b = Block(.image); b.asset = try state.importAsset(data, ext: "png", for: doc.id); return b }
        catch { state.say(error.localizedDescription, error: true); return nil }
    }
    private func pickFiles(images: Bool, at id: UUID) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true
        if images { p.allowedContentTypes = [.image] }
        if p.runModal() == .OK { addFiles(p.urls, at: id) }
    }

    // MARK: Structure

    func split(_ id: UUID, at range: NSRange) {
        guard let i = index(id) else { return }
        let b = doc.blocks[i], s = b.text as NSString
        if s.length == 0, b.kind != .text || b.indent > 0 {
            // Return on an empty list item leaves the list one step at a time.
            change { l in if l[i].indent > 0 { l[i].indent -= 1 } else { l[i].turn(into: .text) } }
            focus = FocusRequest(id: id, place: .start); return
        }
        var n = Block(b.kind.continues ? b.kind : .text, s.substring(from: NSMaxRange(range)), indent: b.indent)
        if b.kind == .toggle { n.kind = b.collapsed ? .toggle : .text; if !b.collapsed { n.indent += 1 } }
        let at = b.collapsed ? subtree(i).upperBound : i + 1
        change { l in
            if range.location == 0, s.length > 0, b.kind != .toggle { l.insert(Block(b.kind.continues ? b.kind : .text, "", indent: b.indent), at: i) }
            else { l[i].text = s.substring(to: range.location); l.insert(n, at: at) }
        }
        focus = FocusRequest(id: range.location == 0 && s.length > 0 && b.kind != .toggle ? id : n.id, place: .start)
    }

    func mergeBack(_ id: UUID) {
        guard let i = index(id) else { return }
        let b = doc.blocks[i]
        if b.kind != .text { change { $0[i].turn(into: .text) }; focus = FocusRequest(id: id, place: .start); return }
        if b.indent > 0 { change { $0[i].indent -= 1 }; focus = FocusRequest(id: id, place: .start); return }
        let vis = visible
        guard let v = vis.firstIndex(where: { $0.id == id }), v > 0 else { return }
        let p = vis[v - 1]
        if !p.kind.isTextual {
            if b.text.isEmpty { change { $0.remove(at: i) } }
            selected = [p.id]; focus = nil; textView?.window?.makeFirstResponder(nil); return
        }
        let at = (p.text as NSString).length
        change { l in l[l.firstIndex { $0.id == p.id }!].text += b.text; l.remove(at: i) }
        focus = FocusRequest(id: p.id, place: .at(at))
    }

    func move(from id: UUID, by d: Int) {
        let v = visible.filter { $0.kind.isTextual }
        guard let i = v.firstIndex(where: { $0.id == id }) else { return }
        if v.indices.contains(i + d) { focus = FocusRequest(id: v[i + d].id, place: d < 0 ? .end : .start) }
    }

    /// Adds the hidden blocks of collapsed toggles, so they always go where their toggle goes.
    func expand(_ ids: Set<UUID>) -> Set<UUID> {
        var out = ids
        for i in doc.blocks.indices where ids.contains(doc.blocks[i].id) && doc.blocks[i].kind == .toggle && doc.blocks[i].collapsed { out.formUnion(doc.blocks[subtree(i)].map(\.id)) }
        return out
    }

    func indent(_ picked: Set<UUID>, by d: Int) {
        rearrange { l in
            var i = 0
            while i < l.count {
                guard picked.contains(l[i].id) else { i += 1; continue }
                let old = l[i].indent
                var end = i + 1
                if l[i].kind == .toggle, l[i].collapsed { while end < l.count, l[end].indent > old { end += 1 } }
                let by = max(0, min(old + d, i > 0 ? l[i - 1].indent + 1 : 0)) - old
                for k in i..<end { l[k].indent += by } // hidden content moves exactly as far as its toggle
                i = end
            }
        }
    }

    func turn(_ ids: Set<UUID>, into k: BlockKind) { change { l in for i in l.indices where ids.contains(l[i].id) && l[i].kind.isTextual { l[i].turn(into: k) } } }

    func remove(_ picked: Set<UUID>) {
        let ids = expand(picked)
        let first = doc.blocks.firstIndex { ids.contains($0.id) } ?? 0
        rearrange { $0.removeAll { ids.contains($0.id) } }
        selected = []
        let before = doc.blocks[..<min(first, doc.blocks.count)].last { $0.kind.isTextual } ?? doc.blocks.first { $0.kind.isTextual }
        if let b = before { focus = FocusRequest(id: b.id, place: .end) }
    }

    func duplicate(_ picked: Set<UUID>) {
        let ids = expand(picked)
        change { l in
            guard let last = l.lastIndex(where: { ids.contains($0.id) }) else { return }
            let old = l.filter { ids.contains($0.id) }, new = old.map { var b = $0; b.id = UUID(); return b }
            l.insert(contentsOf: new, at: last + 1)
            state.carry(zip(old, new).map { ($0.id, $1.id) }, into: doc.id, now: l)
        }
    }

    /// Moves blocks to a new page and leaves a card for it.
    func intoPage(_ picked: Set<UUID>) {
        let ids = expand(picked), moving = doc.blocks.filter { ids.contains($0.id) }
        guard let first = moving.first, let i = index(first.id) else { return }
        // The first block becomes the title only if nothing of it gets lost that way.
        var title = InlineMarkdown.plain(first.text)
        let whole = first.kind.isTextual && ![.callout, .code].contains(first.kind) && (first.kind != .task || !state.isVault && first.task == TaskInfo())
            && !title.isEmpty && title == first.text && !title.contains("\n") && (!state.isVault || VaultStore.clean(title) == title)
        if !whole {
            title = first.kind == .code ? "" : title.components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespaces)
            if title.count > 60 { let cut = title.prefix(60); title = String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) }
        }
        let old = whole ? Array(moving.dropFirst()) : moving, base = old.map(\.indent).min() ?? 0
        let new = old.map { var b = $0; b.id = UUID(); b.indent -= base; return b }
        let d = state.create(title: title, blocks: new, parent: doc.id, open: false)
        var p = Block(.page, indent: first.indent); p.ref = d.id
        change { l in l.insert(p, at: i); l.removeAll { ids.contains($0.id) } }
        commit()
        state.carry(zip(old, new).map { ($0.id, $1.id) }, into: d.id, now: new)
        selected = []
    }

    /// Moves blocks (with everything nested below them) before another block, or to the end.
    func moveBlocks(_ dragged: UUID, before target: UUID?) {
        var ids = selected.contains(dragged) ? selected : [dragged]
        for id in ids { if let i = index(id) { ids.formUnion(doc.blocks[subtree(i)].map(\.id)) } }
        if let t = target, ids.contains(t) { return }
        rearrange { l in
            let moving = l.filter { ids.contains($0.id) }
            l.removeAll { ids.contains($0.id) }
            l.insert(contentsOf: moving, at: target.flatMap { t in l.firstIndex { $0.id == t } } ?? l.count)
        }
    }
    func shift(_ picked: Set<UUID>, by d: Int) {
        let ids = expand(picked), v = visible
        guard let first = v.firstIndex(where: { ids.contains($0.id) }), let last = v.lastIndex(where: { ids.contains($0.id) }) else { return }
        let n = d < 0 ? first - 1 : last + 1
        guard v.indices.contains(n) else { return }
        let neighbour = expand([v[n].id])
        rearrange { l in
            let moving = l.filter { ids.contains($0.id) }
            l.removeAll { ids.contains($0.id) }
            let at = d < 0 ? l.firstIndex { neighbour.contains($0.id) } : l.lastIndex { neighbour.contains($0.id) }.map { $0 + 1 }
            l.insert(contentsOf: moving, at: at ?? l.count)
        }
    }

    func toggleTask(_ id: UUID) {
        guard let i = index(id) else { return }
        change { l in
            var t = l[i].task ?? TaskInfo()
            if t.state == .done || t.state == .cancelled { t.state = .todo; t.completedAt = nil } else { t.complete() }
            l[i].task = t
        }
    }
    func update(_ id: UUID, _ f: (inout Block) -> Void) { guard let i = index(id) else { return }; change { f(&$0[i]) } }

    /// Pastes blocks in place of `range`; without one, after the block's text.
    func paste(_ blocks: [Block], at id: UUID, range: NSRange? = nil) {
        guard let i = index(id), !blocks.isEmpty else { return }
        let b = doc.blocks[i], end = b.kind == .toggle && b.collapsed ? subtree(i).upperBound : i + 1
        let new = blocks.map { var x = $0; x.id = UUID(); x.indent += b.indent; return x }
        let s = b.text as NSString, r = range ?? NSRange(location: s.length, length: 0)
        guard NSMaxRange(r) <= s.length else { return }
        let head = s.substring(to: r.location), tail = s.substring(from: NSMaxRange(r))
        change { l in
            if !b.kind.isTextual { l.insert(contentsOf: new, at: i + 1) }
            else if head.isEmpty, tail.isEmpty, end == i + 1 { l.replaceSubrange(i...i, with: new) }
            else if head.isEmpty, !tail.isEmpty { l[i].text = tail; l.insert(contentsOf: new, at: i) }
            else { l[i].text = head; l.insert(contentsOf: new + (tail.isEmpty ? [] : [Block(b.kind, tail, indent: b.indent)]), at: end) }
        }
        state.carry(zip(blocks, new).map { ($0.id, $1.id) }, into: doc.id, now: doc.blocks)
        focus = FocusRequest(id: new.last!.id, place: .end)
    }

    // MARK: Selection

    func select(_ id: UUID, extend: Bool) {
        if extend, let a = doc.blocks.firstIndex(where: { selected.contains($0.id) }) ?? focused.flatMap(index), let b = index(id) {
            selected = Set(doc.blocks[min(a, b)...max(a, b)].map(\.id))
        } else { selected = [id] }
        menu = nil; lastAnchor = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
    static let blockType = NSPasteboard.PasteboardType("dev.rollando.kami.blocks")
    private struct Copied: Codable { let root: String; let blocks: [Block] }

    /// Blocks copied in this workspace. Files and pages of another workspace don't exist here, so those paste as Markdown.
    func copiedBlocks() -> [Block]? {
        guard let d = NSPasteboard.general.data(forType: Self.blockType), let c = try? JSONDecoder().decode(Copied.self, from: d), c.root == state.store?.root.path else { return nil }
        let base = c.blocks.map(\.indent).min() ?? 0
        return c.blocks.map { var b = $0; b.indent -= base; return b }
    }
    func copySelection() {
        let ids = expand(selected)
        copy(doc.blocks.filter { ids.contains($0.id) })
    }
    func copy(_ b: [Block]) {
        guard !b.isEmpty else { return }
        NSPasteboard.general.clearContents()
        // Next to the Markdown for other apps, an exact copy for Kami: dates, page cards and files survive.
        if let d = try? JSONEncoder().encode(Copied(root: state.store?.root.path ?? "", blocks: b)) { NSPasteboard.general.setData(d, forType: Self.blockType) }
        NSPasteboard.general.setString(MarkdownCodec.markdown(b) { self.state.docs[$0]?.title }, forType: .string)
    }

    func format(_ mark: String) {
        if span != nil { return formatSpan(mark) }
        guard let tv = textView, let id = focused, block(id)?.kind != .code else { return }
        let r = tv.selectedRange()
        let (t, n) = InlineMarkdown.toggle(mark, in: tv.string, range: r)
        guard let i = index(id) else { return }
        record(nil); doc.blocks[i].text = t; touch()
        focus = FocusRequest(id: id, place: .range(n))
    }
    func addLink() {
        guard let tv = textView, let id = focused, let i = index(id) else { return }
        let r = tv.selectedRange(), s = NSMutableString(string: tv.string)
        let clip = NSPasteboard.general.string(forType: .string) ?? ""
        let url = clip.hasPrefix("http") && !clip.contains(where: \.isWhitespace) ? clip : "https://"
        let word = r.length > 0 ? s.substring(with: r) : "link"
        s.replaceCharacters(in: r, with: "[\(word)](\(url))")
        record(nil); doc.blocks[i].text = s as String; touch()
        focus = FocusRequest(id: id, place: .range(NSRange(location: r.location + (word as NSString).length + 3, length: (url as NSString).length)))
    }

    // MARK: AI

    func askAI() {
        if let s = span {
            target = AITarget(scope: .span(s), text: MarkdownCodec.markdown(doc.blocks.slice(s)) { self.state.docs[$0]?.title })
        } else if !selected.isEmpty {
            let ids = expand(selected), b = doc.blocks.filter { ids.contains($0.id) }
            target = AITarget(scope: .blocks(b.map(\.id)), text: MarkdownCodec.markdown(b))
        } else if let id = focused, let tv = textView, tv.selectedRange().length > 0 {
            target = AITarget(scope: .range(id, tv.selectedRange()), text: (tv.string as NSString).substring(with: tv.selectedRange()))
        } else { target = AITarget(scope: .page, text: doc.displayTitle + "\n\n" + MarkdownCodec.markdown(doc.blocks) { self.state.docs[$0]?.title }) }
    }

    /// Puts the original pages, files, images and bookmarks back into an AI answer. Replacing text must not
    /// remove a card, nor lose what Markdown can't express, such as the width of an image.
    private func keepingCards(_ old: [Block], _ new: [Block]) -> [Block] {
        var cards = old.filter { [.page, .file, .image, .bookmark].contains($0.kind) }
        func same(_ o: Block, _ n: Block) -> Bool {
            switch o.kind {
            case .page: return n.kind == .page && n.ref == o.ref
            case .file, .image: return n.kind == o.kind && n.asset != nil && n.asset == o.asset
            default:
                guard let u = o.url, !u.isEmpty else { return false }
                let t = n.text.trimmingCharacters(in: .whitespaces)
                return n.kind == .bookmark ? n.url == u : n.kind == .text && (t == u || t.hasPrefix("[") && t.hasSuffix("](\(u))") && !t.dropFirst().contains("["))
            }
        }
        let out = new.map { n -> Block in
            guard let i = cards.firstIndex(where: { same($0, n) }) else { return n }
            var c = cards.remove(at: i)
            c.id = n.id; c.indent = n.indent
            if c.kind == .image || c.kind == .file, !n.text.isEmpty { c.text = n.text }
            return c
        }
        return out + cards.map { var c = $0; c.id = UUID(); return c }
    }

    func apply(_ result: String, to t: AITarget, replace: Bool) {
        commit()
        if let d = state.docs[doc.id] { _ = try? state.store?.snapshot(d, minInterval: 0) }
        let new = MarkdownCodec.blocks(from: result)
        guard !new.isEmpty else { return }
        switch t.scope {
        case .range(let id, let r):
            guard let i = index(id) else { return }
            let b = doc.blocks[i], end = b.kind == .toggle && b.collapsed ? subtree(i).upperBound : i + 1
            let nested = new.map { var x = $0; x.indent += b.indent; return x }
            if replace, NSMaxRange(r) <= (doc.blocks[i].text as NSString).length {
                change { l in
                    if new.count == 1, new[0].kind.isTextual { l[i].text = (l[i].text as NSString).replacingCharacters(in: r, with: new[0].text) }
                    else {
                        let s = l[i].text as NSString, tail = s.substring(from: NSMaxRange(r))
                        l[i].text = s.substring(to: r.location)
                        l.insert(contentsOf: nested + (tail.isEmpty ? [] : [Block(.text, tail, indent: b.indent)]), at: end)
                        if l[i].text.isEmpty, end == i + 1 { l.remove(at: i) }
                    }
                }
            } else { change { $0.insert(contentsOf: nested, at: end) } }
        case .span(let s):
            guard let r = doc.blocks.resolve(s) else { return }
            let base = doc.blocks[r.first...r.last].map(\.indent).min() ?? 0
            let nested = (replace ? keepingCards(doc.blocks.slice(s), new) : new).map { var x = $0; x.indent += base; return x }
            if replace, let (b, _) = doc.blocks.replacing(s, with: nested) { setSpan(nil); changeText { $0 = b }; restoreCaret(near: r.first) }
            else { let end = subtree(r.last).upperBound; change { $0.insert(contentsOf: nested, at: end) } }
        case .blocks(let ids):
            let new = replace ? keepingCards(doc.blocks.filter { ids.contains($0.id) }, new) : new
            change { l in
                let at = l.lastIndex { ids.contains($0.id) }.map { $0 + 1 } ?? l.count
                l.insert(contentsOf: new, at: at)
                if replace { l.removeAll { ids.contains($0.id) } }
            }
            selected = Set(new.map(\.id))
        case .page: change { l in if replace { l = keepingCards(l, new) } else { if l.last?.text.isEmpty == true, l.last?.kind == .text { l.removeLast() }; l += new } }
        }
    }
}
