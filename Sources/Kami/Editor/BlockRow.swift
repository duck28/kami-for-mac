import KamiCore
import SwiftUI

struct BlockRow: View {
    let block: Block
    let number: Int?
    let style: PageStyle
    @ObservedObject var model: EditorModel
    @State private var hover = false
    @State private var showTask = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            handle
            content.padding(.leading, CGFloat(block.indent) * 26)
        }
        .padding(.top, topSpace)
        .background(RowReader(id: block.id, model: model).padding(.leading, 34))
        .background(RoundedRectangle(cornerRadius: 6).fill(style.tint.opacity(model.selected.contains(block.id) ? 0.16 : 0)).padding(.leading, 28))
        .overlay(alignment: .top) { if model.dropTarget == block.id { Capsule().fill(style.tint).frame(height: 3).padding(.leading, 34) } }
        .overlay(alignment: .bottomLeading) {
            if let m = model.menu, m.block == block.id { MenuPopup(model: model, menu: m, tint: style.tint).padding(.leading, 34).padding(.top, 4).alignmentGuide(.bottom) { $0[.top] } }
        }
        .zIndex(model.menu?.block == block.id ? 10 : 0)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .dropDestination(for: String.self) { items, _ in
            model.dropTarget = nil
            guard let id = items.first.flatMap(UUID.init(uuidString:)), model.index(id) != nil else { return false }
            model.moveBlocks(id, before: block.id); return true
        } isTargeted: { model.dropTarget = $0 ? block.id : (model.dropTarget == block.id ? nil : model.dropTarget) }
    }

    private var topSpace: CGFloat { [.h1: 18, .h2: 14, .h3: 10][block.kind] ?? 3 }
    private var ids: Set<UUID> { model.selected.contains(block.id) ? model.selected : [block.id] }

    private var handle: some View {
        Image(systemName: "circle.grid.2x2.fill").font(.system(size: 10)).foregroundStyle(.tertiary)
            .frame(width: 24, height: 24).contentShape(Rectangle())
            .revealed(hover || model.selected.contains(block.id))
            .onTapGesture { model.select(block.id, extend: NSEvent.modifierFlags.contains(.shift)) }
            .draggable(block.id.uuidString)
            .contextMenu { blockMenu }
            .help("Click to select, drag to move, right-click for more")
            .accessibilityLabel("Block handle").accessibilityAddTraits(.isButton).accessibilityAction { model.select(block.id, extend: false) }
            .accessibilityActions { if block.kind.isTextual { kinds("Turn into ") }; blockActions }
            .padding(.trailing, 10)
    }

    @ViewBuilder private var blockMenu: some View {
        if block.kind.isTextual {
            Menu("Turn into") { kinds() }
        }
        blockActions
    }
    private func kinds(_ prefix: String = "") -> some View { ForEach(Command.all.filter { $0.kind?.isTextual == true }) { c in Button(prefix + c.id, systemImage: c.icon) { model.turn(ids, into: c.kind!) } } }
    @ViewBuilder private var blockActions: some View {
        Button("Turn into page", systemImage: "doc") { model.intoPage(ids) }
        Divider()
        Button("Ask AI…", systemImage: "sparkles") { if !model.selected.contains(block.id) { model.select(block.id, extend: false) }; model.askAI() }
        Button("Copy", systemImage: "doc.on.doc") { if !model.selected.contains(block.id) { model.selected = [block.id] }; model.copySelection() }
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(ids) }
        Button("Move up", systemImage: "arrow.up") { model.shift(ids, by: -1) }
        Button("Move down", systemImage: "arrow.down") { model.shift(ids, by: 1) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { model.remove(ids) }
    }

    private func text(_ b: Block? = nil) -> some View {
        BlockText(block: b ?? block, style: style, model: model, focused: model.focused == block.id, request: model.focus?.id == block.id ? model.focus : nil)
            .overlay(alignment: .topLeading) {
                if block.text.isEmpty, let p = placeholder { Text(p).font(Font(BlockText(block: block, style: style, model: model, focused: false, request: nil).baseFont)).foregroundStyle(.tertiary).allowsHitTesting(false) }
            }
    }
    private var placeholder: String? {
        switch block.kind {
        case .h1: return "Heading 1"
        case .h2: return "Heading 2"
        case .h3: return "Heading 3"
        case .task: return "To do"
        case .toggle: return "Toggle"
        case .code: return "Code"
        case .text: return model.focused == block.id || model.doc.blocks.count == 1 ? "Write, or type / for more" : nil
        default: return nil
        }
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .text, .h1, .h2, .h3: text()
        case .bullet: HStack(alignment: .top, spacing: 10) { Circle().fill(style.tint).frame(width: 6, height: 6).padding(.top, 7).frame(width: 18); text() }
        case .numbered: HStack(alignment: .top, spacing: 10) { Text("\(number ?? 1).").font(Font(style.nsFont(15.5))).monospacedDigit().foregroundStyle(style.tint).fixedSize().frame(minWidth: 18, alignment: .trailing); text() }
        case .toggle:
            HStack(alignment: .top, spacing: 10) {
                Button { model.update(block.id) { $0.collapsed.toggle() } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).rotationEffect(.degrees(block.collapsed ? 0 : 90)).frame(width: 18, height: 19).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(style.tint).accessibilityLabel(block.collapsed ? "Expand" : "Collapse")
                text()
            }
        case .task:
            HStack(alignment: .top, spacing: 10) {
                TaskBox(state: block.task?.state ?? .todo, tint: style.tint) { model.toggleTask(block.id) }.padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    text()
                    if let t = block.task.map(TaskBadges.init), t.any { Flow(spacing: 10) { t } }
                }
                Button { showTask = true } label: { Image(systemName: "calendar.badge.clock").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).revealed(hover || showTask).help("Dates, reminder and repeat").accessibilityLabel("Task details")
                    .popover(isPresented: $showTask) { TaskEditor(info: block.task ?? TaskInfo()) { n in model.update(block.id) { $0.task = n } } }
            }
        case .quote: HStack(spacing: 14) { Capsule().fill(style.tint).frame(width: 3); text() }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 5)
        case .callout: HStack(alignment: .top, spacing: 12) { Image(systemName: "lightbulb").foregroundStyle(style.tint).padding(.top, 2); text() }.padding(14).background(style.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).padding(.vertical, 4)
        case .code:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if block.language == VaultCodec.verbatim {
                        Text("Markdown source").font(.caption).foregroundStyle(.secondary).help("Kami can't show this part as a block, so you see it as it stands in the file"); Spacer()
                    } else {
                        // The reserved name would drop the fence, so it can't be typed.
                        TextField("Language", text: Binding(get: { block.language ?? "" }, set: { v in model.update(block.id) { $0.language = v.isEmpty ? nil : v == VaultCodec.verbatim ? "Obsidian" : v } })).textFieldStyle(.plain).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(block.text, forType: .string) }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).revealed(hover)
                }
                text()
            }.padding(14).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12)).padding(.vertical, 4)
        case .divider: DividerArt(look: style.divider, tint: style.tint).frame(height: 28).contentShape(Rectangle()).onTapGesture { model.select(block.id, extend: false) }
        case .image: ImageBlock(block: block, model: model)
        case .file: FileBlock(block: block, model: model, tint: style.tint)
        case .bookmark: BookmarkBlock(block: block, model: model, tint: style.tint)
        case .table: TableBlock(block: block, model: model, tint: style.tint)
        case .page: PageCard(ref: block.ref, look: style.card, tint: style.tint, state: model.state).padding(.vertical, 4)
        }
    }
}

struct TaskBox: View {
    let state: TaskState, tint: Color, action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).strokeBorder(state == .done ? .clear : tint.opacity(0.75), lineWidth: 1.5)
                if state == .done { RoundedRectangle(cornerRadius: 5).fill(tint); Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Color(nsColor: .textBackgroundColor)) }
                if state == .doing { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 8, height: 8) }
                if state == .cancelled { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(tint) }
            }.frame(width: 18, height: 18).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(state == .done ? "Mark as not done" : "Mark as done")
    }
}

/// The dates of a task, as separate items for a `Flow`.
struct TaskBadges: View {
    let info: TaskInfo
    var any: Bool { info.schedule != nil || info.deadline != nil || info.reminder != nil || info.repeats != nil }
    var body: some View {
        Group {
            if let d = info.schedule { Label(Self.day(d), systemImage: "calendar") }
            if let d = info.deadline { Label("Due " + Self.day(d), systemImage: "flag").foregroundStyle(d < Calendar.current.startOfDay(for: Date()) && info.state != .done ? Color.red : .secondary) }
            if let d = info.reminder { Label(d.formatted(.dateTime.day().month(.abbreviated).hour().minute()), systemImage: "bell") }
            if let r = info.repeats { Label(r.rawValue.capitalized, systemImage: "repeat") }
        }.font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon).lineLimit(1)
    }
    static func day(_ d: Date) -> String {
        let c = Calendar.current
        if c.isDateInToday(d) { return "Today" }; if c.isDateInTomorrow(d) { return "Tomorrow" }; if c.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

struct TaskEditor: View {
    @State var info: TaskInfo
    let onChange: (TaskInfo) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            KRow("Status") { Dropdown("Status", selection: $info.state, options: [Choice(.todo, "To do"), Choice(.doing, "In progress"), Choice(.done, "Done"), Choice(.cancelled, "Cancelled")], width: 128) }
            OptionalDate(title: "Scheduled", date: $info.schedule)
            OptionalDate(title: "Deadline", date: $info.deadline)
            OptionalDate(title: "Reminder", date: $info.reminder, time: true)
            KRow("Repeat") { Dropdown("Repeat", selection: $info.repeats, options: [Choice(nil, "Never")] + RepeatRule.allCases.map { Choice($0, $0.rawValue.capitalized) }, width: 128) }
        }.font(.system(size: 13)).padding(16).frame(width: 376)
            .onChange(of: info) { old, new in
                if new.state == .done, old.state != .done { info.completedAt = Date() }
                if new.reminder != nil, old.reminder == nil { Reminders.allow() }
                onChange(info)
            }
    }
}

struct OptionalDate: View {
    let title: String
    @Binding var date: Date?
    var time = false
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? (time ? Date().addingTimeInterval(3600) : Calendar.current.startOfDay(for: Date())) : nil })).toggleStyle(.kCheck)
            Spacer()
            if date != nil { DateField(title, date: Binding(get: { date ?? Date() }, set: { date = $0 }), time: time) }
        }.frame(minHeight: Ink.height)
    }
}

struct DividerArt: View {
    let look: DividerLook, tint: Color
    var body: some View {
        Canvas { c, s in
            let y = s.height / 2
            switch look {
            case .line: c.fill(Path(CGRect(x: 0, y: y, width: s.width, height: 1)), with: .color(.primary.opacity(0.15)))
            case .dots: for i in -1...1 { c.fill(Path(ellipseIn: CGRect(x: s.width / 2 + CGFloat(i) * 18 - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(tint)) }
            case .wave:
                var p = Path(); p.move(to: CGPoint(x: 0, y: y))
                for x in stride(from: 0, through: s.width, by: 2) { p.addLine(to: CGPoint(x: x, y: y + sin(x / 7) * 3)) }
                c.stroke(p, with: .color(tint.opacity(0.6)), lineWidth: 1.5)
            case .space: break
            }
        }
    }
}

struct MenuPopup: View {
    @ObservedObject var model: EditorModel
    let menu: EditorMenu, tint: Color
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if menu.kind == .slash { ForEach(Array(model.commands(menu.query).enumerated()), id: \.offset) { i, c in row(i, c.icon, c.id) } }
                    else {
                        let t = model.linkTargets(menu.query)
                        ForEach(Array(t.enumerated()), id: \.offset) { i, d in row(i, d.kind == .note ? "doc.text" : d.kind == .whiteboard ? "scribble" : "tablecells", d.displayTitle) }
                        if menu.canCreate, !menu.query.isEmpty { row(t.count, "plus", "New page “\(menu.query)”") }
                        if t.isEmpty, menu.query.isEmpty { Text("Type a name to make a page").font(.callout).foregroundStyle(.secondary).padding(8) }
                    }
                }.padding(6)
            }
            .onChange(of: menu.index) { _, i in proxy.scrollTo(i) }
        }
        .frame(width: 260).frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
    private func row(_ i: Int, _ icon: String, _ name: String) -> some View {
        HStack(spacing: 10) { Image(systemName: icon).frame(width: 20).foregroundStyle(tint); Text(name).lineLimit(1); Spacer(minLength: 0) }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(tint.opacity(i == menu.index ? 0.18 : 0)))
            .contentShape(Rectangle()).onTapGesture { model.pick(i) }.id(i)
            .accessibilityAddTraits(.isButton)
    }
}
