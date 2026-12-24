import KamiCore
import SwiftUI

struct EventEdit: Identifiable { let id = UUID(); let event: CalendarEvent?, draft: EventDraft, source: CalendarSource }

struct CalendarScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject private var hub = CalendarHub.shared
    /// Also decides which month is on screen, so its events are always loaded.
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var zone = TimeZone.current
    /// In a narrow window the calendar and the note take turns.
    @State private var showNote = false
    @Environment(\.openSettings) private var openSettings
    private var cal: Calendar { .current }

    private var days: [Date] {
        let first = cal.dateInterval(of: .month, for: day)!.start
        let offset = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        return (0..<42).map { cal.day($0 - offset, from: first) }
    }
    private var range: DateInterval { let d = days; return DateInterval(start: d[0], end: cal.day(1, from: d[41])) }

    var body: some View {
        let tasks = Dictionary(grouping: state.tasks.filter { $0.day != nil }) { cal.startOfDay(for: $0.day!) }
        let noted = Set(state.live.compactMap(\.daily))
        GeometryReader { g in
            if g.size.width < 680 {
                VStack(spacing: 0) {
                    Segments("Show", selection: $showNote, options: [Choice(false, "Calendar"), Choice(true, "Daily note")]).padding(.top, 14).padding(.bottom, showNote ? 14 : 0)
                    if showNote { note } else { month(tasks, noted) }
                }
            } else {
                HSplitView { month(tasks, noted).frame(minWidth: 320, idealWidth: 400, maxWidth: 520); note.frame(minWidth: 340) }
            }
        }
        .onAppear { hub.show(range) }.onDisappear { hub.show(nil) }
        .onChange(of: range) { _, r in hub.show(r) }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main)) { _ in
            day = day.sameDay(from: zone, to: .current); zone = .current
        }
    }
    private func month(_ tasks: [Date: [TaskRef]], _ noted: Set<String>) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 4) {
                Text(day.formatted(.dateTime.month(.wide).year())).font(.title2.bold()); Spacer()
                if hub.loading { ProgressView().controlSize(.mini).padding(.trailing, 6).accessibilityLabel("Loading events") }
                Button("Previous month", systemImage: "chevron.left") { page(-1) }.buttonStyle(.kIcon)
                Button("Today") { day = cal.startOfDay(for: Date()) }.buttonStyle(.kSmall)
                Button("Next month", systemImage: "chevron.right") { page(1) }.buttonStyle(.kIcon)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { i in Text(cal.shortWeekdaySymbols[(i + cal.firstWeekday - 1) % 7]).font(.caption).foregroundStyle(Ink.dim) }
                ForEach(days, id: \.self) { d in cell(d, open: tasks[d]?.filter { $0.info.state != .done }.count ?? 0, note: noted.contains(Day.key(d)), events: hub.days[d] ?? []) }
            }
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack {
                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.system(size: 14, weight: .semibold)); Spacer()
                if hub.phase == .ready, !hub.editable.isEmpty { Button("Add event", systemImage: "plus") { add() }.buttonStyle(.kSmall) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hub.days[day] ?? []) { e in EventLine(event: e, day: day) { state.event = EventEdit(event: e, draft: EventDraft(e), source: hub.source) } }
                    ForEach(tasks[day] ?? []) { TaskLine(task: $0, state: state).padding(.horizontal, 8) }
                    if hub.complete, hub.days[day] == nil, tasks[day] == nil { Text("Nothing planned").font(.callout).foregroundStyle(Ink.dim).padding(.vertical, 6) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            status
        }.padding(22)
    }
    private var note: some View {
        Group {
            if let d = state.dailyNote(day) { EditorView(doc: d, state: state, compact: true).id(d.id) }
            else {
                ContentUnavailableView { Label(day.formatted(date: .complete, time: .omitted), systemImage: "note.text") } actions: { Button("Start daily note") { _ = state.openDaily(day) }.buttonStyle(.kPrimary) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    /// The same day of another month, or its last one.
    private func page(_ n: Int) { day = cal.startOfDay(for: cal.date(byAdding: .month, value: n, to: day)!) }

    /// One quiet line under the list, only when there is something to say.
    @ViewBuilder private var status: some View {
        switch hub.phase {
        case .off: hint("Show your events here from Google Calendar or macOS Calendar.", "Set up")
        case .signedOut: hint(hub.problem ?? "Kami isn't connected to Google Calendar.", "Connect")
        case .noAccess: hint("Kami has no access to your calendars.", "Open settings")
        case .loading: EmptyView()
        case .ready:
            if let p = hub.problem {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(p + (hub.days.isEmpty ? "" : " Some events may be out of date.")).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Try again") { hub.reload(again: true) }.buttonStyle(.kSmall).disabled(hub.loading)
                }.font(.callout).foregroundStyle(Ink.dim)
            }
        }
    }
    private func hint(_ t: String, _ action: String) -> some View {
        HStack(spacing: 8) {
            Text(t).font(.callout).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 4)
            Button(action) { state.settingsPage = .calendar; openSettings() }.buttonStyle(.kSmall).help("Settings → Calendar")
        }
    }

    /// The next full hour today, nine o'clock on other days.
    private func add() {
        guard let c = hub.standard else { return }
        let now = Date(), hour = cal.isDateInToday(day) ? min(cal.component(.hour, from: now) + 1, 23) : 9
        let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        state.event = EventEdit(event: nil, draft: EventDraft(calendarID: c.id, start: start, end: start.addingTimeInterval(3600)), source: hub.source)
    }

    private func cell(_ d: Date, open: Int, note: Bool, events: [CalendarEvent]) -> some View {
        let sel = d == day, colours = events.reduce(into: [String]()) { if !$0.contains($1.colour), $0.count < 3 { $0.append($1.colour) } }
        return Button { day = d } label: {
            VStack(spacing: 3) {
                Text("\(cal.component(.day, from: d))").fontWeight(cal.isDateInToday(d) ? .bold : .regular)
                    .foregroundStyle(sel ? Ink.onAccent : cal.isDateInToday(d) ? .indigoInk : cal.isDate(d, equalTo: day, toGranularity: .month) ? .primary : Ink.dim.opacity(0.7))
                HStack(spacing: 3) {
                    if note { Circle().frame(width: 4, height: 4) }
                    if open > 0 { Capsule().frame(width: 9, height: 4) }
                    ForEach(colours, id: \.self) { Circle().fill(sel ? Ink.onAccent : Color(hex: $0)).frame(width: 5, height: 5) }
                }.foregroundStyle(sel ? Ink.onAccent : .indigoInk).frame(height: 5)
            }.frame(maxWidth: .infinity, minHeight: 40).background(RoundedRectangle(cornerRadius: 9).fill(sel ? Color.indigoInk : .primary.opacity(0.03))).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(d.formatted(date: .complete, time: .omitted)), \(events.isEmpty ? "" : "\(events.count) events, ")\(open) tasks\(note ? ", has a note" : "")").accessibilityAddTraits(sel ? .isSelected : [])
    }
}

extension CalendarEvent {
    var shownTitle: String { title.isEmpty ? "No title" : title }
    /// The time as seen from one day, or in full if no day is given.
    func when(on day: Date? = nil) -> String {
        let cal = Calendar.current, last = EventDraft(self).lastDay(cal)
        if allDay {
            if day != nil, last == cal.startOfDay(for: start) { return "All day" }
            let a = start.formatted(.dateTime.weekday().day().month().year()), b = last.formatted(.dateTime.weekday().day().month().year())
            return day != nil ? "All day, until \(last.formatted(.dateTime.day().month()))" : a == b ? a + ", all day" : "\(a) – \(b), all day"
        }
        let time = Date.FormatStyle(date: .omitted, time: .shortened), a = start.formatted(time), b = end.formatted(time)
        if cal.isDate(start, inSameDayAs: end) || (day != nil && end == cal.day(1, from: start)) {
            let t = start == end ? a : "\(a) – \(b)"
            return day != nil ? t : start.formatted(.dateTime.weekday().day().month().year()) + ", " + t
        }
        let full = Date.FormatStyle.dateTime.weekday().day().month().hour().minute()
        return "\(start.formatted(full)) – \(end.formatted(full))"
    }
}

private struct EventLine: View {
    let event: CalendarEvent, day: Date, open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Capsule().fill(Color(hex: event.colour)).frame(width: 4, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.shownTitle).lineLimit(1).strikethrough(event.declined)
                    Text(event.when(on: day) + (event.place.isEmpty ? "" : " · " + event.place)).font(.caption).foregroundStyle(Ink.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                if event.recurring { Image(systemName: "repeat").font(.caption).foregroundStyle(Ink.dim).accessibilityLabel("Repeats") }
            }.opacity(event.declined ? 0.6 : 1).padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: Ink.radius).fill(hover ? Ink.fill : .clear)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct EventEditor: View {
    @State private var event: CalendarEvent?
    @State private var draft: EventDraft
    @State private var busy = false
    @State private var asking = false
    @State private var message: String?
    /// The clock times to return to when "All day" is switched off again.
    @State private var hours: (Date, Date)?
    /// Where the event came from, even if another source is chosen while it is open.
    private let source: CalendarSource
    @ObservedObject private var hub = CalendarHub.shared
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(event: CalendarEvent?, draft: EventDraft, source: CalendarSource) { self.source = source; _event = State(initialValue: event); _draft = State(initialValue: draft) }

    var body: some View {
        Group { if let e = event, !e.editable { details(e) } else { form } }
            .padding(22).frame(width: 440)
    }

    // MARK: Editing

    private var ready: Bool { !busy && draft.valid && (event != nil || !draft.title.trimmingCharacters(in: .whitespaces).isEmpty) && (event.map { EventDraft($0) != draft } ?? true) }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Title", text: $draft.title, prompt: Text("")).hint(event == nil ? "New event" : "No title", draft.title.isEmpty, label: "Title").textFieldStyle(.plain).font(.title2.bold()).focused($focused).onSubmit { save() }
            VStack(alignment: .leading, spacing: 10) {
                row("Calendar") { calendars }
                Toggle(isOn: Binding(get: { draft.allDay }, set: { on in if on { hours = (draft.start, draft.end) }; draft.setAllDay(on, hours: hours) })) { Text("All day").foregroundStyle(Ink.dim) }.toggleStyle(.kami).font(.system(size: 13))
                row("Start") { DateField("Start", date: Binding(get: { draft.start }, set: { draft.setStart($0) }), time: !draft.allDay) }
                row("End") {
                    if draft.allDay { DateField("End", date: Binding(get: { draft.lastDay() }, set: { draft.setLastDay($0) })) }
                    else { DateField("End", date: $draft.end, time: true) }
                }
                if !draft.valid { note("The end must be after the start.", "exclamationmark.triangle", Ink.warn) }
                row("Place") { TextField("Place", text: $draft.place, prompt: Text("")).hint("Add a place", draft.place.isEmpty, label: "Place").kField() }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Notes").font(.system(size: 13)).foregroundStyle(Ink.dim)
                    TextEditor(text: $draft.notes).font(.system(size: 13)).scrollContentBackground(.hidden).padding(.horizontal, 5).padding(.vertical, 7).frame(height: 96)
                        .background(RoundedRectangle(cornerRadius: Ink.radius).fill(Ink.fill)).accessibilityLabel("Notes")
                }
            }.disabled(busy || asking)
            VStack(alignment: .leading, spacing: 6) {
                if let e = event {
                    if e.formatted, draft.notes != e.notes { note("These notes have formatting in Google Calendar. Changing them here removes it.", "textformat") }
                    if e.recurring { note("This event repeats. Kami changes or deletes only this occurrence.", "repeat") }
                    if !e.guests.isEmpty { note(guests(e) + (source == .google ? "\nKami doesn't tell guests about changes." : "\nYour calendar account may tell guests about changes."), "person.2") }
                }
                if let c = hub.calendar(draft.calendarID), !hub.shows(c) { note("This calendar is hidden. Kami shows it again when you save.", "eye") }
                if let message { note(message, "exclamationmark.triangle", Ink.warn) }
            }
            if asking { confirm } else { buttons }
        }.onAppear { if event == nil { DispatchQueue.main.async { focused = true } } }
    }

    @ViewBuilder private var calendars: some View {
        // Google can't move single occurrences, and moving an event with guests would change its organizer.
        if let e = event, e.recurring || !e.guests.isEmpty { name(e.calendarID) }
        else { Dropdown("Calendar", selection: $draft.calendarID, options: hub.editable.map { Choice($0.id, $0.name, note: $0.account) }, width: 260) }
    }
    private var buttons: some View {
        HStack(spacing: 8) {
            if event != nil { Button("Delete") { message = nil; asking = true }.buttonStyle(.kDanger).disabled(busy) }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.buttonStyle(.kSoft).keyboardShortcut(.cancelAction).disabled(busy)
            Button(event == nil ? "Add event" : "Save") { save() }.buttonStyle(.kPrimary).keyboardShortcut(.return, modifiers: .command).disabled(!ready).help("⌘ Return")
        }
    }
    private var confirm: some View {
        HStack(spacing: 8) {
            Text(event?.recurring == true ? "Delete this occurrence?" : "Delete this event?").font(.system(size: 13, weight: .medium))
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Keep") { asking = false }.buttonStyle(.kSoft).keyboardShortcut(.cancelAction).disabled(busy)
            Button("Delete") { remove() }.buttonStyle(.kDanger).disabled(busy)
        }
    }

    private func save() {
        guard ready else { return }
        run(saving: true) { try await hub.save(draft, over: event, from: source); dismiss() }
    }
    private func remove() { if let e = event { run { try await hub.delete(e, from: source); dismiss() } } }
    private func run(saving: Bool = false, _ work: @escaping () async throws -> Void) {
        busy = true; message = nil
        Task {
            do { try await work() }
            catch CalendarError.conflict { await merge(saving) }
            catch { message = error.localizedDescription }
            busy = false; asking = false
        }
    }
    /// Someone changed the event in the meantime: show the new version with the user's own changes on top.
    private func merge(_ saving: Bool) async {
        guard let old = event else { return }
        do {
            let new = try await hub.latest(old, from: source)
            draft = draft.rebased(from: old, to: new); event = new
            // Nothing left to save: the event already is what the user wants.
            if saving, draft == EventDraft(new) { hub.reload(); return dismiss() }
            message = "This event was changed elsewhere in the meantime. Kami loaded the new version and kept your changes. Check it, then try again."
        } catch { message = error.localizedDescription }
    }

    // MARK: Reading

    private func details(_ e: CalendarEvent) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(e.shownTitle).font(.title2.bold()).strikethrough(e.declined)
            VStack(alignment: .leading, spacing: 10) {
                row("Calendar") { name(e.calendarID) }
                row("Time") { Text(e.when()) }
                if !e.place.isEmpty { row("Place") { Text(e.place) } }
                if !e.notes.isEmpty { ScrollView { Text(e.notes).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true) }
                if !e.guests.isEmpty { note(guests(e), "person.2") }
            }.font(.system(size: 13)).textSelection(.enabled)
            note("This event can't be changed in Kami.", "lock")
            HStack {
                if let l = e.link { Button("Open in Google Calendar") { NSWorkspace.shared.open(l) }.buttonStyle(.kSoft) }
                Spacer(); Button("Close") { dismiss() }.buttonStyle(.kPrimary).keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: Parts

    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) { Text(t).font(.system(size: 13)).foregroundStyle(Ink.dim).frame(width: 66, alignment: .leading); c().frame(maxWidth: .infinity, alignment: .leading) }
    }
    private func name(_ id: String) -> some View {
        HStack(spacing: 7) { Circle().fill(Color(hex: hub.calendar(id)?.colour ?? "3A5488")).frame(width: 8, height: 8); Text(hub.calendar(id)?.name ?? "").font(.system(size: 13)) }
    }
    private func note(_ t: String, _ icon: String, _ c: Color = Ink.dim) -> some View {
        Label { Text(t).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }.font(.callout).foregroundStyle(c)
    }
    private func guests(_ e: CalendarEvent) -> String { "Guests: " + e.guests.prefix(5).joined(separator: ", ") + (e.guests.count > 5 ? " and \(e.guests.count - 5) more" : "") }
}
