import KamiCore
import SwiftUI

struct CollectionScreen: View {
    let id: UUID
    @ObservedObject var state: AppState
    @State private var filling = false
    @State private var fillProperty: Property?
    @State private var fillPrompt = ""
    @State private var fillTask: Task<Void, Never>?

    private var doc: Doc { state.docs[id] ?? Doc(kind: .collection) }
    private var data: CollectionData { doc.collection ?? CollectionData() }
    private func edit(_ f: (inout CollectionData) -> Void) { state.mutate(id) { d in var c = d.collection ?? CollectionData(); f(&c); d.collection = c } }
    private func bind<T>(_ k: WritableKeyPath<CollectionData, T>) -> Binding<T> { Binding(get: { data[keyPath: k] }, set: { v in edit { $0[keyPath: k] = v } }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Untitled collection", text: Binding(get: { doc.title }, set: { v in state.mutate(id) { $0.title = v } })).textFieldStyle(.plain).font(Font(doc.style.nsFont(30, .bold))).tracksTitle(id, state)
            header
            switch data.layout {
            case .table: table
            case .board: board
            case .gallery: ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 16) { ForEach(data.visibleItems) { card($0).frame(minHeight: 110, alignment: .top) } } }
            case .list: ScrollView { LazyVStack(alignment: .leading, spacing: 8) { ForEach(data.visibleItems) { card($0) } } }
            }
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(doc.style.paperColor).tint(doc.style.tint)
        .sheet(item: $fillProperty) { p in
            VStack(alignment: .leading, spacing: 12) {
                Text("Fill “\(p.name)” with AI").font(.headline)
                Text("The local model answers once per item, using its title, other values and page. Only empty cells are filled.").font(.callout).foregroundStyle(Ink.dim)
                TextField("For example: one-sentence summary", text: $fillPrompt, prompt: Text(""), axis: .vertical).hint("For example: one-sentence summary", fillPrompt.isEmpty, label: "What to fill in").lineLimit(3, reservesSpace: true).kField()
                HStack { Spacer(); Button("Cancel") { fillProperty = nil }.buttonStyle(.kSoft).keyboardShortcut(.cancelAction); Button("Fill") { fill(p); fillProperty = nil }.buttonStyle(.kPrimary).keyboardShortcut(.defaultAction).disabled(fillPrompt.isEmpty) }
            }.padding(20).frame(width: 420)
        }
        .onDisappear { fillTask?.cancel() }
    }

    /// One row where it fits, then two, and in the narrowest pages three with short names.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { layouts; tools(); filterText; Spacer(minLength: 0); actions }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { layouts; Spacer(minLength: 0); actions }; HStack(spacing: 8) { tools(); filterText } }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { layouts; Spacer(minLength: 0); actions }; HStack(spacing: 8) { tools(short: true); filterText } }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { Dropdown("Layout", selection: bind(\.layout), options: layoutChoices).fixedSize(); Spacer(minLength: 0); actions }
                HStack(spacing: 8) { tools(short: true) }; filterText
            }
        }
    }
    private var layoutChoices: [Choice<CollectionLayout>] { CollectionLayout.allCases.map { Choice($0, $0.rawValue.capitalized) } }
    private var layouts: some View { Segments("Layout", selection: bind(\.layout), options: layoutChoices) }
    private var filterText: some View { TextField("Filter text", text: bind(\.filterText), prompt: Text("")).hint("Contains…", data.filterText.isEmpty, label: "Filter text").kField().frame(minWidth: 88, idealWidth: 120, maxWidth: 160) }
    @ViewBuilder private var actions: some View {
        if filling { ProgressView().controlSize(.small); Button("Stop") { fillTask?.cancel() }.buttonStyle(.kSoft).fixedSize() }
        Button("New item") { add() }.buttonStyle(.kPrimary).fixedSize()
    }
    @ViewBuilder private func tools(short: Bool = false) -> some View {
        if data.layout == .board {
            let groups = data.properties.filter { $0.type == .select }
            tool("Group", groups.first { $0.id == data.groupBy }, short, groups.map { p in .action(p.name, checked: p.id == data.groupBy) { edit { $0.groupBy = p.id } } }).disabled(groups.isEmpty)
        }
        tool("Sort", data.properties.first { $0.id == data.sortBy }, short, sortItems)
        tool("Filter", data.properties.first { $0.id == data.filterBy }, short, [.action("Anything", checked: data.filterBy == nil) { edit { $0.filterBy = nil } }] + data.properties.map { p in .action(p.name, checked: p.id == data.filterBy) { edit { $0.filterBy = p.id } } })
    }
    private func tool(_ title: String, _ p: Property?, _ short: Bool, _ items: [MenuItem]) -> some View {
        // Long names are cut here, so the face can keep its natural width.
        let name = p.map { $0.name.count > 20 ? $0.name.prefix(12) + "…" + $0.name.suffix(6) : $0.name }
        return ActionMenu(items: items) {
            HStack(spacing: 8) { Text(short ? title : name.map { title + ": " + $0 } ?? title).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.dim) }.choiceFace()
        }.fixedSize().help(p.map { title + ": " + $0.name } ?? title).accessibilityLabel(title).accessibilityValue(p?.name ?? "")
    }
    private var sortItems: [MenuItem] {
        [.action("None", checked: data.sortBy == nil) { edit { $0.sortBy = nil } }] + data.properties.map { p in .action(p.name, checked: p.id == data.sortBy) { edit { $0.sortBy = p.id } } }
            + [.divider, .action("Ascending", checked: data.ascending) { edit { $0.ascending = true } }, .action("Descending", checked: !data.ascending) { edit { $0.ascending = false } }]
    }
    private func add(_ values: [String: String] = [:]) { edit { var i = CollectionItem(); i.values = values; $0.items.append(i) } }

    private func value(_ item: UUID, _ p: Property) -> Binding<String> {
        Binding(get: { data.items.first { $0.id == item }?.value(p) ?? "" }, set: { v in edit { c in if let i = c.items.firstIndex(where: { $0.id == item }) { c.items[i].values[p.id.uuidString] = v.isEmpty ? nil : v } } })
    }
    private func title(_ item: UUID) -> Binding<String> {
        Binding(get: { data.items.first { $0.id == item }?.title ?? "" }, set: { v in edit { c in if let i = c.items.firstIndex(where: { $0.id == item }) { c.items[i].title = v } } })
    }
    private func openPage(_ item: CollectionItem) {
        if let d = item.docID, state.docs[d]?.trashedAt == nil, state.docs[d] != nil { return state.go(.doc(d)) }
        let d = state.create(title: item.title, parent: id, open: false)
        edit { c in if let i = c.items.firstIndex(where: { $0.id == item.id }) { c.items[i].docID = d.id } }
        state.go(.doc(d.id))
    }

    private var table: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Text("Title").fontWeight(.semibold).padding(8).frame(width: 260, alignment: .leading)
                    ForEach(data.properties) { p in PropertyHeader(property: p, edit: edit) { fillPrompt = ""; fillProperty = p }.frame(width: 170, alignment: .leading) }
                    IconMenu("Add property", systemImage: "plus", items: PropertyType.allCases.map { t in .action(t.rawValue.capitalized) { edit { $0.properties.append(Property("New \(t.rawValue)", t, options: t == .select ? ["Option 1", "Option 2"] : [])) } } }).frame(width: 40)
                }.background(doc.style.tint.opacity(0.1))
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(data.visibleItems) { item in
                        HStack(spacing: 0) {
                            HStack { TextField("Untitled", text: title(item.id)).textFieldStyle(.plain); Button("Open page", systemImage: "arrow.up.right.square") { openPage(item) }.buttonStyle(.kIcon(size: 20)).help("Open page") }.padding(8).frame(width: 260)
                            ForEach(data.properties) { p in PropertyField(property: p, value: value(item.id, p), state: state).padding(.horizontal, [.select, .date].contains(p.type) ? 0 : 8).frame(width: 170, alignment: .leading) }
                        }.contextMenu { itemMenu(item) }
                        Divider()
                    }
                }
            }.fixedSize(horizontal: true, vertical: false).clipShape(RoundedRectangle(cornerRadius: Ink.radius)).overlay(RoundedRectangle(cornerRadius: Ink.radius).strokeBorder(.primary.opacity(0.1)))
        }.defaultScrollAnchor(.topLeading)
    }

    @ViewBuilder private var board: some View {
        if let g = data.properties.first(where: { $0.id == data.groupBy && $0.type == .select }) ?? data.properties.first(where: { $0.type == .select }) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(g.options + [""], id: \.self) { o in
                        let items = data.visibleItems.filter { let v = $0.value(g); return o.isEmpty ? !g.options.contains(v) : v == o }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { Text(o.isEmpty ? "No \(g.name.lowercased())" : o).font(.headline); Text("\(items.count)").foregroundStyle(Ink.dim); Spacer(); Button("Add", systemImage: "plus") { add(o.isEmpty ? [:] : [g.id.uuidString: o]) }.buttonStyle(.kIcon(size: 24)).help("Add an item here") }
                            ScrollView { LazyVStack(spacing: 8) { ForEach(items) { i in card(i, hide: g).draggable(i.id.uuidString) } } }
                        }.padding(12).frame(width: 260).frame(maxHeight: .infinity, alignment: .top).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.outer))
                            .dropDestination(for: String.self) { d, _ in guard let i = d.first.flatMap(UUID.init(uuidString:)), data.items.contains(where: { $0.id == i }) else { return false }; value(i, g).wrappedValue = o; return true }
                    }
                }
            }
        } else { ContentUnavailableView("Add a select property to use the board", systemImage: "rectangle.split.3x1") }
    }

    private func card(_ i: CollectionItem, hide: Property? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(i.title.isEmpty ? "Untitled" : i.title).fontWeight(.semibold)
            ForEach(data.properties.filter { $0.id != hide?.id && !i.value($0).isEmpty }) { p in
                HStack(alignment: .firstTextBaseline) { Text(p.name).foregroundStyle(Ink.dim); Text(p.type == .checkbox ? "Yes" : i.value(p)).lineLimit(3) }.font(.caption)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .topLeading).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Ink.radius)).overlay(RoundedRectangle(cornerRadius: Ink.radius).strokeBorder(.primary.opacity(0.08)))
            .contentShape(Rectangle()).onTapGesture { openPage(i) }.contextMenu { itemMenu(i) }
    }
    @ViewBuilder private func itemMenu(_ i: CollectionItem) -> some View {
        Button("Open page") { openPage(i) }
        Button("Duplicate") { edit { var n = i; n.id = UUID(); n.docID = nil; $0.items.append(n) } }
        Button("Delete item", role: .destructive) { _ = try? state.store?.snapshot(doc, minInterval: 0); edit { $0.items.removeAll { $0.id == i.id } }; if let d = i.docID, state.docs[d] != nil { state.trash(d) } }
    }

    private func fill(_ p: Property) {
        filling = true
        let prompt = fillPrompt, props = data.properties
        let format: String
        switch p.type {
        case .number: format = "Answer with a number only."
        case .date: format = "Answer with a date as yyyy-MM-dd only."
        case .checkbox: format = "Answer with yes or no only."
        case .select: format = "Answer with exactly one of: \(p.options.joined(separator: ", "))."
        default: format = "Answer with short plain text only."
        }
        fillTask = Task {
            defer { filling = false }
            for i in data.items where i.value(p).isEmpty && !i.title.isEmpty {
                let about = ([i.title] + props.map { "\($0.name): \(i.value($0))" } + [i.docID.flatMap { state.docs[$0]?.plainText } ?? ""]).joined(separator: "\n")
                do {
                    let raw = try await state.ai.complete("\(prompt)\n\(format) If it can't be known, answer with a single dash.", on: String(about.prefix(6000)))
                    if Task.isCancelled { return }
                    if let v = Self.clean(raw, p) { value(i.id, p).wrappedValue = v }
                } catch { if !Task.isCancelled { state.say(error.localizedDescription, error: true) }; return }
            }
        }
    }
    /// Accepts only answers that fit the property's type.
    static func clean(_ raw: String, _ p: Property) -> String? {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \n\"*`."))
        if s.isEmpty || s == "-" || s == "—" { return nil }
        switch p.type {
        case .number: return Double(s) == nil ? nil : s
        case .date: return Day.date(s) == nil ? nil : s
        case .checkbox: return s.lowercased().hasPrefix("yes") ? "true" : nil
        case .select: return p.options.first { $0.caseInsensitiveCompare(s) == .orderedSame }
        default: return s
        }
    }
}

struct PropertyHeader: View {
    let property: Property
    let edit: ((inout CollectionData) -> Void) -> Void
    let fill: () -> Void
    @State private var show = false
    @State private var name = ""
    @State private var options = ""
    var body: some View {
        Button { name = property.name; options = property.options.joined(separator: "\n"); show = true } label: { Text(property.name).fontWeight(.semibold).padding(8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
            .popover(isPresented: $show) {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Name", text: $name, prompt: Text("")).hint("Name", name.isEmpty).kField()
                    if property.type == .select {
                        Text("Options, one per line").font(.caption).foregroundStyle(Ink.dim)
                        TextEditor(text: $options).font(.system(size: 13)).scrollContentBackground(.hidden).padding(8).frame(height: 96).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.radius)).accessibilityLabel("Options, one per line")
                    }
                    HStack { Button("Fill with AI…") { show = false; fill() }.buttonStyle(.kSoft); Spacer(); Button("Delete") { show = false; edit { $0.properties.removeAll { $0.id == property.id } } }.buttonStyle(.kDanger) }
                }.padding(16).frame(width: 272)
                    .onDisappear {
                        edit { c in
                            guard let i = c.properties.firstIndex(where: { $0.id == property.id }) else { return }
                            if !name.isEmpty { c.properties[i].name = name }
                            if property.type == .select { var seen = Set<String>(); c.properties[i].options = options.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted } }
                        }
                    }
            }
    }
}

struct PropertyField: View {
    let property: Property
    @Binding var value: String
    let state: AppState
    var body: some View {
        switch property.type {
        case .checkbox: Toggle("", isOn: Binding(get: { value == "true" }, set: { value = $0 ? "true" : "" })).toggleStyle(.kCheck).accessibilityLabel(property.name)
        case .select: Dropdown(property.name, selection: $value, options: [Choice("", "–")] + options, quiet: true)
        case .date:
            if let d = Day.date(value) { HStack(spacing: 0) { DateField(property.name, date: Binding(get: { d }, set: { value = Day.key($0) }), quiet: true); Button("Clear \(property.name)", systemImage: "xmark") { value = "" }.buttonStyle(.kIcon(size: 20)).help("Clear") } }
            else { Button("Set date") { value = Day.key(Date()) }.buttonStyle(.plain).foregroundStyle(Ink.dim).padding(.horizontal, 8) }
        case .number:
            TextField("", text: $value).textFieldStyle(.plain).monospacedDigit().foregroundStyle(value.isEmpty || Double(value) != nil ? Color.primary : Ink.danger)
        case .url: HStack { TextField("", text: $value).textFieldStyle(.plain); if value.hasPrefix("http") { Button("Open", systemImage: "arrow.up.right") { state.openLink(value) }.buttonStyle(.kIcon(size: 20)).help("Open link") } }
        case .text: TextField("", text: $value).textFieldStyle(.plain)
        }
    }
    /// A value that is no longer an option stays visible, and each option appears once.
    private var options: [Choice<String>] { var seen: Set<String> = [""]; return (property.options + [value]).filter { seen.insert($0).inserted }.map { Choice($0, $0) } }
}
