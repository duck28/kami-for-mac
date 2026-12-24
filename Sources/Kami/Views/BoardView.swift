import KamiCore
import SwiftUI

struct BoardView: View {
    let id: UUID
    @ObservedObject var state: AppState
    enum Tool: String, CaseIterable { case select, sticky, text, rect, ellipse, connector, ink
        var icon: String { ["select": "cursorarrow", "sticky": "note", "text": "textformat", "rect": "rectangle", "ellipse": "circle", "connector": "arrow.up.right", "ink": "pencil.tip"][rawValue]! } }
    @State private var items: [BoardItem] = []
    @State private var tool = Tool.select
    @State private var color = "F3D98B"
    @State private var picked: Set<UUID> = []
    @State private var pan = CGSize(width: 80, height: 80)
    @State private var zoom = 1.0
    @State private var baseZoom: Double?
    @State private var dragStart: [UUID: BoardItem]?
    @State private var panStart: CGSize?
    @State private var resize: CGSize?
    @State private var stroke: [CGPoint] = []
    @State private var from: UUID?
    @State private var fromPoint = CGPoint.zero
    /// What is being drawn, and where the pointer went down.
    @State private var draft: BoardItem?
    @State private var origin: CGPoint?
    /// The arrow whose end is being dragged, as it was before.
    @State private var pulled: BoardItem?
    @State private var editing: UUID?
    @State private var undo: [[BoardItem]] = []
    @State private var monitor: Any?
    @State private var hover = false
    @State private var host = HostWindow()
    @FocusState private var typing: Bool
    private let colors = [("F3D98B", "Yellow"), ("F2B8A0", "Peach"), ("B9D8C2", "Green"), ("B3CBE6", "Blue"), ("D8C0DE", "Purple"), ("E4E4E0", "Grey"), ("3A5488", "Indigo"), ("22252B", "Ink")]

    private var doc: Doc { state.docs[id] ?? Doc(kind: .whiteboard) }
    private func save() { state.mutate(id) { $0.board = items } }
    private func remember() { undo.append(items); if undo.count > 100 { undo.removeFirst() } }
    private func world(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.width) / zoom, y: (p.y - pan.height) / zoom) }
    private func rect(_ i: BoardItem) -> CGRect { CGRect(x: i.x, y: i.y, width: i.w, height: i.h) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                grid.contentShape(Rectangle()).gesture(moving(nil)).onTapGesture { p in leaveText(); pick(lineItem(at: world(p), within: 8)) }
                ForEach(items.filter { !$0.isLine }) { i in
                    itemView(i).frame(width: i.w, height: i.h)
                        .overlay { if picked.contains(i.id) || [from, draft?.from, draft?.to].contains(i.id) { RoundedRectangle(cornerRadius: 8).strokeBorder(doc.style.tint, lineWidth: 2 / zoom).padding(-4) } }
                        .overlay(alignment: .bottomTrailing) { if picked == [i.id] { Circle().fill(doc.style.tint).frame(width: 13, height: 13).offset(x: 6, y: 6).gesture(resizing(i)).accessibilityLabel("Resize") } }
                        .contentShape(Rectangle())
                        .gesture(moving(i))
                        .simultaneousGesture(TapGesture(count: 2).onEnded { if i.kind == .page, let r = i.ref { state.go(.doc(r)) } else if i.kind != .image { remember(); editing = i.id; typing = true } })
                        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { t in tapItem(i, world(t.location)) })
                        .scaleEffect(zoom, anchor: .topLeading)
                        .offset(x: i.x * zoom + pan.width, y: i.y * zoom + pan.height)
                }
                // Lines lie on top, so an arrow or a stroke drawn on a shape stays visible.
                Canvas { c, _ in
                    c.translateBy(x: pan.width, y: pan.height); c.scaleBy(x: zoom, y: zoom)
                    for i in items { draw(i, in: &c) }
                    if let draft { draw(draft, in: &c) }
                    if stroke.count > 1 { var p = Path(); p.addLines(stroke); c.stroke(p, with: .color(ink(color)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)) }
                }.allowsHitTesting(false)
                if let d = draft, !d.isLine {
                    itemView(d).frame(width: d.w, height: d.h).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(doc.style.tint, lineWidth: 2 / zoom).padding(-4) }
                        .scaleEffect(zoom, anchor: .topLeading).offset(x: d.x * zoom + pan.width, y: d.y * zoom + pan.height).allowsHitTesting(false)
                }
                if tool == .select, picked.count == 1, let i = items.first(where: { picked.contains($0.id) && $0.kind == .connector }), let l = line(i) { handle(i, 0, l.0); handle(i, 1, l.1) }
                // With any other tool the pointer draws, also on top of what is there.
                if tool != .select { Color.clear.contentShape(Rectangle()).gesture(drawing) }
            }
            .coordinateSpace(.named(Self.space))
            .clipped()
            .overlay(alignment: .bottom) { tools(geo.size).padding(.bottom, 16) }
            .overlay(alignment: .topLeading) { TextField("Untitled board", text: Binding(get: { doc.title }, set: { v in state.mutate(id) { $0.title = v } })).textFieldStyle(.plain).font(.title2.bold()).tracksTitle(id, state).frame(width: 340).padding(18) }
        }
        .background(doc.style.paperColor)
        .gesture(MagnifyGesture().onChanged { g in if baseZoom == nil { baseZoom = zoom }; scale(baseZoom! * g.magnification, at: g.startLocation) }.onEnded { _ in baseZoom = nil })
        .onHover { hover = $0 }
        .background(HostWindowReader(host: host))
        .dropDestination(for: URL.self) { u, p in for f in u { addImage(f, world(p)) }; return true }
        .onAppear { items = doc.board ?? []; keys() }
        .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        .onChange(of: doc.board) { _, b in if let b, b != items, dragStart == nil, resize == nil, pulled == nil { items = b } }
    }

    private func scale(_ z: Double, at p: CGPoint) {
        let w = world(p); zoom = min(4, max(0.2, z))
        pan = CGSize(width: p.x - w.x * zoom, height: p.y - w.y * zoom)
    }

    private func keys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { e in
            guard let w = host.window, e.window === w, w.isKeyWindow else { return e }
            if e.type == .scrollWheel {
                guard hover else { return e }
                pan.width += e.scrollingDeltaX; pan.height += e.scrollingDeltaY; return nil
            }
            if e.window?.firstResponder is NSTextView { if e.keyCode == 53, editing != nil { stopEditing(); return nil }; return e }
            if dragStart != nil || resize != nil || pulled != nil {
                // Keys must not change the board under a drag. Without a pressed button the drag was cut off.
                if NSEvent.pressedMouseButtons & 1 == 1 { return nil }
                dragStart = nil; resize = nil; pulled = nil; save()
            }
            let cmd = e.modifierFlags.contains(.command)
            switch (e.keyCode, e.charactersIgnoringModifiers ?? "") {
            case (51, _), (117, _): guard !picked.isEmpty else { return e }; remove()
            case (53, _): picked = []; tool = .select; from = nil; draft = nil; origin = nil; stroke = []
            case (_, "z") where cmd: if let u = undo.popLast() { items = u; picked = []; save() }
            case (_, "a") where cmd: picked = Set(items.map(\.id))
            case (_, "d") where cmd: duplicate()
            default: return e
            }
            return nil
        }
    }
    /// Clicks on the board don't take the keyboard from a text field, such as the title, on their own.
    private func leaveText() { if editing != nil { stopEditing() } else if host.window?.firstResponder is NSTextView { host.window?.makeFirstResponder(nil) } }
    private func stopEditing() { editing = nil; typing = false; NSApp.keyWindow?.makeFirstResponder(nil); save() }
    private func remove() { remember(); items.removeAll { picked.contains($0.id) || $0.from.map(picked.contains) == true || $0.to.map(picked.contains) == true }; picked = []; save() }
    private func duplicate() {
        guard !picked.isEmpty else { return }
        remember()
        let ids = Dictionary(items.filter { picked.contains($0.id) }.map { ($0.id, UUID()) }, uniquingKeysWith: { a, _ in a })
        // Arrows stay attached to shapes that are copied too; other ends become free where they are.
        let new = items.filter { ids[$0.id] != nil }.map { old in
            var i = old
            if let l = line(old) { i.points = [[l.0.x, l.0.y], [l.1.x, l.1.y]] }
            i = shifted(i, by: CGSize(width: 24, height: 24)); i.id = ids[old.id]!; i.from = old.from.flatMap { ids[$0] }; i.to = old.to.flatMap { ids[$0] }; return i
        }
        items += new; picked = Set(new.map(\.id)); save()
    }

    // MARK: Gestures

    private static let space = "board"
    private func shifted(_ i: BoardItem, by d: CGSize) -> BoardItem {
        var i = i; if i.kind != .connector { i.x += d.width; i.y += d.height }
        i.points = i.points.map { [$0[0] + d.width, $0[1] + d.height] }; return i
    }
    /// An arrow between two shapes goes where they go.
    private func movable(_ i: BoardItem) -> Bool { i.kind != .connector || i.from == nil || i.to == nil }

    /// Drags what is under the pointer; on empty board, the board itself.
    private func moving(_ item: BoardItem?) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { g in
                if let item, editing == item.id { return }
                if dragStart == nil, panStart == nil {
                    if let hit = lineItem(at: world(g.startLocation), within: item == nil ? 8 : 4, where: movable) ?? item {
                        leaveText()
                        if !picked.contains(hit.id) { picked = [hit.id] }
                        remember(); dragStart = Dictionary(items.filter { picked.contains($0.id) && movable($0) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    } else { panStart = pan }
                }
                if let panStart { pan = CGSize(width: panStart.width + g.translation.width, height: panStart.height + g.translation.height) }
                let d = CGSize(width: g.translation.width / zoom, height: g.translation.height / zoom)
                for k in items.indices { if let s = dragStart?[items[k].id] { items[k] = shifted(s, by: d) } }
            }
            .onEnded { _ in panStart = nil; if dragStart != nil { dragStart = nil; save() } }
    }

    /// One gesture for a click and a drag, so a click with a slightly moving hand still counts.
    private var drawing: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { g in
                guard tool != .select else { return }
                let p = world(g.location)
                if origin == nil { leaveText(); origin = world(g.startLocation); picked = [] }
                guard let o = origin else { return }
                if tool == .ink { if stroke.isEmpty { stroke = [o] }; if stroke.last != p { stroke.append(p) } }
                else if draft != nil || hypot(g.translation.width, g.translation.height) >= 6 { draft = tool == .connector ? arrow(o, p) : shape(o, p) }
            }
            .onEnded { g in
                guard let o = origin else { return }
                let d = draft, s = stroke
                origin = nil; draft = nil; stroke = []
                if tool == .ink {
                    guard s.count > 1 else { return }
                    let b = s.reduce(CGRect(origin: s[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                    var i = BoardItem(.ink, x: b.minX, y: b.minY, w: b.width, h: b.height, color: color); i.points = s.map { [$0.x, $0.y] }
                    remember(); items.append(i); save()
                } else if let d {
                    // Dragged back to where it began: nothing was meant.
                    if hypot(g.translation.width, g.translation.height) >= 6 { add(d) }
                } else { tap(o) }
            }
    }
    private func add(_ i: BoardItem) {
        remember(); items.append(i); picked = [i.id]; tool = .select; from = nil; save()
        if i.kind != .connector { editing = i.id; typing = true }
    }
    private func shape(_ a: CGPoint, _ b: CGPoint) -> BoardItem {
        let w = max(40, abs(b.x - a.x)), h = max(30, abs(b.y - a.y))
        var i = BoardItem(BoardItemKind(rawValue: tool.rawValue)!, x: b.x < a.x ? a.x - w : a.x, y: b.y < a.y ? a.y - h : a.y, w: w, h: h, color: color)
        i.id = draft?.id ?? i.id; return i
    }

    // MARK: Arrows

    private static let plainArrow = "6B7078"
    private func item(_ id: UUID?) -> BoardItem? { id.flatMap { id in items.first { $0.id == id } } }
    /// The shape an arrow attaches to at this point: the innermost one, as a frame may lie on top of what it holds.
    /// The margin is wider than the gap in which arrows end, so a grip still finds its shape.
    private func shape(at p: CGPoint) -> BoardItem? {
        for m in [0, max(11, 6 / zoom)] {
            let hits = items.filter { !$0.isLine && rect($0).insetBy(dx: -m, dy: -m).contains(p) }
            if let i = hits.last(where: { a in !hits.contains { rect(a) != rect($0) && rect(a).contains(rect($0)) } }) { return i }
        }
        return nil
    }
    /// Ends in the same shape stay free, and so does an end in a shape that holds the other one, like a frame.
    private func joined(_ a: BoardItem?, _ b: BoardItem?) -> (UUID?, UUID?) {
        guard let a, let b else { return (a?.id, b?.id) }
        if a.id == b.id { return (nil, nil) }
        if rect(a).contains(rect(b)) { return (nil, b.id) }
        if rect(b).contains(rect(a)) { return (a.id, nil) }
        return (a.id, b.id)
    }
    private func arrow(_ a: CGPoint, _ b: CGPoint) -> BoardItem {
        var i = BoardItem(.connector, x: 0, y: 0, color: Self.plainArrow)
        i.id = draft?.id ?? i.id; i.points = [[a.x, a.y], [b.x, b.y]]; (i.from, i.to) = joined(shape(at: a), shape(at: b)); return i
    }
    /// The round grip at one end of the chosen arrow.
    private func handle(_ i: BoardItem, _ end: Int, _ p: CGPoint) -> some View {
        Circle().fill(doc.style.tint).frame(width: 11, height: 11).padding(5).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                .onChanged { g in
                    if pulled?.id != i.id { leaveText(); remember(); var s = i; if let l = line(i) { s.points = [[l.0.x, l.0.y], [l.1.x, l.1.y]] }; pulled = s }
                    guard let was = pulled, was.points.count == 2, let k = items.firstIndex(where: { $0.id == was.id }) else { return }
                    let q = CGPoint(x: was.points[end][0] + g.translation.width / zoom, y: was.points[end][1] + g.translation.height / zoom)
                    let still = CGPoint(x: was.points[1 - end][0], y: was.points[1 - end][1]), id = end == 0 ? was.to : was.from
                    // A free end stays free, but counts for the rule on ends in the same shape.
                    let other = item(id) ?? shape(at: still), hit = shape(at: q), l = end == 0 ? joined(hit, other) : joined(other, hit)
                    var s = was; s.points[end] = [q.x, q.y]
                    s.from = end == 0 || id != nil ? l.0 : nil; s.to = end == 1 || id != nil ? l.1 : nil
                    items[k] = s
                }
                .onEnded { _ in pulled = nil; save() })
            .offset(x: p.x * zoom + pan.width - 10.5, y: p.y * zoom + pan.height - 10.5).accessibilityLabel(end == 0 ? "Start of the arrow" : "End of the arrow")
    }
    private func resizing(_ i: BoardItem) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { g in
                if resize == nil { leaveText(); remember(); resize = CGSize(width: i.w, height: i.h) }
                guard let k = items.firstIndex(where: { $0.id == i.id }), let r = resize else { return }
                items[k].w = max(40, r.width + g.translation.width / zoom); items[k].h = i.kind == .image ? items[k].w * r.height / r.width : max(30, r.height + g.translation.height / zoom)
            }
            .onEnded { _ in resize = nil; save() }
    }

    /// A click with a drawing tool.
    private func tap(_ p: CGPoint) {
        switch tool {
        case .sticky, .text, .rect, .ellipse:
            let s = tool == .text ? CGSize(width: 200, height: 40) : CGSize(width: 170, height: tool == .sticky ? 150 : 100)
            add(BoardItem(BoardItemKind(rawValue: tool.rawValue)!, x: p.x - s.width / 2, y: p.y - s.height / 2, w: s.width, h: s.height, color: color))
        case .connector:
            guard let b = shape(at: p) else { from = nil; return }
            guard let a = item(from), a.id != b.id else { from = b.id; fromPoint = p; return }
            add(arrow(fromPoint, p))
        case .select, .ink: break
        }
    }
    private func pick(_ i: BoardItem?) {
        if let i, NSEvent.modifierFlags.contains(.shift) { picked.formSymmetricDifference([i.id]) } else { picked = i.map { [$0.id] } ?? [] }
    }
    private func tapItem(_ i: BoardItem, _ p: CGPoint) {
        guard editing != i.id else { return }
        leaveText()
        pick(lineItem(at: p, within: 4) ?? i)
    }
    /// The topmost arrow or stroke near a point.
    private func lineItem(at p: CGPoint, within d: Double, where ok: (BoardItem) -> Bool = { _ in true }) -> BoardItem? {
        items.last { i in
            if i.kind == .ink { let q = i.points.map { CGPoint(x: $0[0], y: $0[1]) }; return ok(i) && zip(q, q.dropFirst()).contains { distance(p, $0, $1) < d / zoom } }
            return i.kind == .connector && ok(i) && line(i).map { distance(p, $0.0, $0.1) < d / zoom } == true
        }
    }

    // MARK: Drawing

    private func ink(_ hex: String) -> Color { hex == "22252B" ? .primary : Color(hex: hex) }
    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let d = CGPoint(x: b.x - a.x, y: b.y - a.y), l = d.x * d.x + d.y * d.y
        let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / l))
        return hypot(p.x - a.x - t * d.x, p.y - a.y - t * d.y)
    }
    private func line(_ i: BoardItem) -> (CGPoint, CGPoint)? {
        let a = item(i.from), b = item(i.to)
        func middle(_ s: BoardItem?, _ n: Int) -> CGPoint? { s.map { CGPoint(x: rect($0).midX, y: rect($0).midY) } ?? (i.points.count == 2 ? CGPoint(x: i.points[n][0], y: i.points[n][1]) : nil) }
        guard let p = middle(a, 0), let q = middle(b, 1) else { return nil }
        func edge(_ s: BoardItem?, _ c: CGPoint, _ t: CGPoint, _ gap: Double) -> CGPoint {
            let dx = t.x - c.x, dy = t.y - c.y
            guard let s, dx != 0 || dy != 0 else { return c }
            let w = max(1, s.w / 2 + gap), h = max(1, s.h / 2 + gap), k = s.kind == .ellipse ? 1 / hypot(dx / w, dy / h) : 1 / max(abs(dx) / w, abs(dy) / h)
            return CGPoint(x: c.x + dx * k, y: c.y + dy * k)
        }
        // One shape inside the other: from the outer one's border inwards.
        if let a, let b, a.id != b.id {
            let below = CGPoint(x: p.x, y: p.y + 1)
            if rect(a).contains(rect(b)) { let s = edge(a, p, p == q ? below : q, -5); return (s, edge(b, q, s, 5)) }
            if rect(b).contains(rect(a)) { let e = edge(b, q, p == q ? below : p, -5); return (edge(a, p, e, 5), e) }
        }
        let s = edge(a, p, q, 0), e = edge(b, q, p, 0)
        // Shapes that overlap have no gap to bridge.
        guard (e.x - s.x) * (q.x - p.x) + (e.y - s.y) * (q.y - p.y) > 0 else { return (p, q) }
        let gap = min(5, hypot(e.x - s.x, e.y - s.y) / 4)
        return (edge(a, p, q, gap), edge(b, q, p, gap))
    }
    private func draw(_ i: BoardItem, in c: inout GraphicsContext) {
        let on = picked.contains(i.id)
        if i.kind == .ink { var p = Path(); p.addLines(i.points.map { CGPoint(x: $0[0], y: $0[1]) }); c.stroke(p, with: .color(on ? doc.style.tint : ink(i.color)), style: StrokeStyle(lineWidth: on ? 5 : 3, lineCap: .round, lineJoin: .round)) }
        if i.kind == .connector, let (a, b) = line(i) {
            let t = atan2(b.y - a.y, b.x - a.x); var p = Path(); p.move(to: a); p.addLine(to: b)
            for s in [2.6, -2.6] { p.move(to: b); p.addLine(to: CGPoint(x: b.x + cos(t + s) * 13, y: b.y + sin(t + s) * 13)) }
            c.stroke(p, with: .color(on ? doc.style.tint : i.color == Self.plainArrow ? .secondary : ink(i.color)), style: StrokeStyle(lineWidth: on ? 3.5 : 2, lineCap: .round))
        }
    }
    private var grid: some View {
        Canvas { c, s in
            let g = 28 * zoom; guard g > 9 else { return }
            for x in stride(from: pan.width.truncatingRemainder(dividingBy: g), to: s.width, by: g) { for y in stride(from: pan.height.truncatingRemainder(dividingBy: g), to: s.height, by: g) { c.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(.primary.opacity(0.13))) } }
        }
    }
    @ViewBuilder private func itemView(_ i: BoardItem) -> some View {
        let dark = i.color == "3A5488" || i.color == "22252B"
        ZStack {
            switch i.kind {
            case .sticky: RoundedRectangle(cornerRadius: 4).fill(Color(hex: i.color)).shadow(color: .black.opacity(0.15), radius: 5, y: 3)
            case .rect: RoundedRectangle(cornerRadius: 10).fill(Color(hex: i.color).opacity(0.35)); RoundedRectangle(cornerRadius: 10).strokeBorder(ink(i.color), lineWidth: 2)
            case .ellipse: Ellipse().fill(Color(hex: i.color).opacity(0.35)); Ellipse().strokeBorder(ink(i.color), lineWidth: 2)
            case .image: if let u = i.asset.flatMap({ state.store?.asset($0) }), let m = NSImage(contentsOf: u) { Image(nsImage: m).resizable().scaledToFit() }
            case .page: PageCard(ref: i.ref, look: .bordered, tint: doc.style.tint, state: state).allowsHitTesting(false).background(doc.style.paperColor, in: RoundedRectangle(cornerRadius: 12))
            default: Color.clear
            }
            if ![.image, .page].contains(i.kind) {
                let ink: Color = i.kind == .sticky ? (dark ? .white : Color(hex: "22252B")) : .primary
                if editing == i.id {
                    TextField("", text: Binding(get: { items.first { $0.id == i.id }?.text ?? "" }, set: { v in if let k = items.firstIndex(where: { $0.id == i.id }) { items[k].text = v; save() } }), axis: .vertical).textFieldStyle(.plain).multilineTextAlignment(.center).focused($typing).foregroundStyle(ink).padding(10)
                } else { Text(i.text.isEmpty && i.kind == .text ? "Text" : i.text).multilineTextAlignment(.center).foregroundStyle(ink.opacity(i.text.isEmpty ? 0.4 : 1)).padding(10) }
            }
        }.font(Font(doc.style.nsFont(i.kind == .text ? 18 : 14, i.kind == .text ? .semibold : .regular)))
    }

    // MARK: Tools

    private func addImage(_ u: URL, _ p: CGPoint) {
        guard let m = NSImage(contentsOf: u), m.size.width > 0, let a = try? state.importAsset(u, for: doc.id) else { return state.say("\(u.lastPathComponent) isn't an image.", error: true) }
        var i = BoardItem(.image, x: p.x, y: p.y, w: 260, h: 260 * m.size.height / m.size.width); i.asset = a
        remember(); items.append(i); save()
    }
    private func tools(_ size: CGSize) -> some View {
        let mid = world(CGPoint(x: size.width / 2, y: size.height / 2))
        // Everything in one row, then with the colours in a list, and in the narrowest pages in two rows.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { place(mid); bar; swatches; bar; rest(size) }
            HStack(spacing: 4) { place(mid); bar; colorMenu; rest(size) }
            VStack(spacing: 4) { HStack(spacing: 4) { place(mid) }; HStack(spacing: 4) { colorMenu; rest(size) } }
        }.padding(4).background(Ink.panel, in: RoundedRectangle(cornerRadius: Ink.outer)).overlay(RoundedRectangle(cornerRadius: Ink.outer).strokeBorder(Ink.line)).shadow(color: .black.opacity(0.1), radius: 12, y: 4)
    }
    private var bar: some View { Rectangle().fill(Ink.line).frame(width: 1, height: 20).padding(.horizontal, 4) }
    @ViewBuilder private func place(_ mid: CGPoint) -> some View {
        ForEach(Tool.allCases, id: \.self) { t in
            Button(t.rawValue.capitalized, systemImage: t.icon) { tool = t; from = nil; if t != .select { picked = [] } }.buttonStyle(.kIcon(active: tool == t)).help(t.rawValue.capitalized).accessibilityAddTraits(tool == t ? .isSelected : [])
        }
        Button("Image", systemImage: "photo") { let p = NSOpenPanel(); p.allowedContentTypes = [.image]; if p.runModal() == .OK, let u = p.url { addImage(u, mid) } }.buttonStyle(.kIcon).help("Place an image")
        IconMenu("Place a page", systemImage: "doc.text", items: pageItems(mid))
    }
    private func paint(_ h: String) { color = h; if !picked.isEmpty { remember(); for k in items.indices where picked.contains(items[k].id) { items[k].color = h }; save() } }
    private var swatches: some View {
        ForEach(colors, id: \.0) { h, name in
            Button { paint(h) } label: { Circle().fill(ink(h)).frame(width: 17, height: 17).overlay(Circle().strokeBorder(.primary.opacity(color == h ? 0.8 : 0.15), lineWidth: color == h ? 2 : 1)) }.buttonStyle(.plain).padding(.horizontal, 2).help(name).accessibilityLabel(name).accessibilityAddTraits(color == h ? .isSelected : [])
        }
    }
    private var colorMenu: some View {
        ActionMenu(items: colors.map { h, name in .action(name, icon: "#" + h, checked: color == h) { paint(h) } }) {
            Circle().fill(ink(color)).frame(width: 17, height: 17).overlay(Circle().strokeBorder(.primary.opacity(0.15))).frame(width: Ink.height, height: Ink.height)
        }.help("Colour").accessibilityLabel("Colour").accessibilityValue(colors.first { $0.0 == color }?.1 ?? "")
    }
    @ViewBuilder private func rest(_ size: CGSize) -> some View {
        Button("Delete", systemImage: "trash") { remove() }.buttonStyle(.kIcon).help("Delete").disabled(picked.isEmpty)
        Button("\(Int(zoom * 100)) %") { scale(1, at: CGPoint(x: size.width / 2, y: size.height / 2)) }.buttonStyle(KButtonStyle(kind: .quiet, small: true)).monospacedDigit().frame(width: 56).help("Reset zoom")
    }
    private func pageItems(_ mid: CGPoint) -> [MenuItem] {
        let l = state.live.filter { $0.id != id }.sorted { $0.modified > $1.modified }.prefix(20)
        if l.isEmpty { return [.action("No other pages", disabled: true) {}] }
        return l.map { d in .action(d.displayTitle) { var i = BoardItem(.page, x: mid.x, y: mid.y, w: 240, h: 64); i.ref = d.id; remember(); items.append(i); save() } }
    }
}

private extension BoardItem {
    /// Arrows and strokes, which have no frame of their own to click or drag.
    var isLine: Bool { kind == .connector || kind == .ink }
}
