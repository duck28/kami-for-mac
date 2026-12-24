import KamiCore
import SwiftUI

struct TasksScreen: View {
    @ObservedObject var state: AppState
    enum Scope: String, CaseIterable { case today = "Today", upcoming = "Upcoming", undated = "No date", all = "All open", done = "Done" }
    @State private var scope = Scope.today
    @AppStorage("tasksAsBoard") private var board = false
    @State private var new = ""

    private var tomorrow: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))! }
    private func open(_ t: TaskRef) -> Bool { t.info.state == .todo || t.info.state == .doing }
    private var list: [TaskRef] {
        let all = state.tasks
        switch scope {
        case .today: return sort(all.filter { open($0) && ($0.day.map { $0 < tomorrow } ?? false) })
        case .upcoming: return sort(all.filter { open($0) && ($0.day.map { $0 >= tomorrow } ?? false) })
        case .undated: return all.filter { open($0) && $0.day == nil }
        case .all: return sort(all.filter(open))
        case .done: return all.filter { !open($0) }.sorted { ($0.info.completedAt ?? .distantPast) > ($1.info.completedAt ?? .distantPast) }
        }
    }
    private func sort(_ l: [TaskRef]) -> [TaskRef] { l.sorted { ($0.day ?? .distantFuture) < ($1.day ?? .distantFuture) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Tasks").font(.largeTitle.bold()); Spacer()
                Segments("View", selection: $board, options: [Choice(false, "List", icon: "list.bullet"), Choice(true, "Board", icon: "rectangle.split.3x1")], iconsOnly: true)
            }
            if board { GeometryReader { g in ScrollView(.horizontal) { kanban.frame(width: max(g.size.width, 560)) }.scrollBounceBehavior(.basedOnSize, axes: .horizontal) } } else {
                let scopes = Scope.allCases.map { Choice($0, $0.rawValue) }
                ViewThatFits(in: .horizontal) { Segments("Show", selection: $scope, options: scopes); Dropdown("Show", selection: $scope, options: scopes).fixedSize() }
                HStack {
                    Image(systemName: "plus").foregroundStyle(Ink.dim)
                    TextField("New task", text: $new, prompt: Text("")).hint(scope == .today ? "Add a task for today" : "Add a task to the inbox", new.isEmpty).textFieldStyle(.plain)
                        .onSubmit { let t = new.trimmingCharacters(in: .whitespaces); if t.isEmpty || state.addTask(t, schedule: scope == .today ? Calendar.current.startOfDay(for: Date()) : scope == .upcoming ? tomorrow : nil) { new = "" } }
                }.padding(.horizontal, 12).frame(height: 36).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.radius))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) { ForEach(list) { TaskLine(task: $0, state: state) } }
                    if list.isEmpty { ContentUnavailableView(scope == .today ? "Nothing due today" : "No tasks here", systemImage: "checkmark.circle").padding(.top, 60) }
                }
            }
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var kanban: some View {
        let all = state.tasks
        return HStack(alignment: .top, spacing: 16) {
            ForEach([(TaskState.todo, "To do"), (.doing, "In progress"), (.done, "Done")], id: \.0) { s, name in
                let col = sort(all.filter { $0.info.state == s })
                VStack(alignment: .leading) {
                    HStack { Text(name).font(.headline); Text("\(col.count)").foregroundStyle(Ink.dim) }
                    ScrollView { LazyVStack(spacing: 8) { ForEach(col) { t in TaskLine(task: t, state: state).padding(8).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Ink.radius)).draggable(t.id.uuidString) } } }
                }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Ink.fill, in: RoundedRectangle(cornerRadius: Ink.outer))
                .dropDestination(for: String.self) { i, _ in
                    guard let t = state.tasks.first(where: { $0.id.uuidString == i.first }) else { return false }
                    state.updateTask(t) { if s == .done { $0.complete() } else { $0.state = s; $0.completedAt = nil } }; return true
                }
            }
        }
    }
}

struct TaskLine: View {
    let task: TaskRef
    @ObservedObject var state: AppState
    @State private var edit = false
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TaskBox(state: task.info.state, tint: task.doc.style.tint) { state.updateTask(task) { if $0.state == .done || $0.state == .cancelled { $0.state = .todo; $0.completedAt = nil } else { $0.complete() } } }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 8) {
                    Text(InlineMarkdown.plain(task.block.text)).strikethrough(task.info.state == .done).foregroundStyle(task.info.state == .done ? Ink.dim : Color.primary)
                    Spacer(minLength: 0)
                    Button("Details", systemImage: "calendar.badge.clock") { edit = true }.buttonStyle(.kIcon(size: 24)).help("Dates, reminder and repeat").revealed(hover || edit)
                        .popover(isPresented: $edit) { TaskEditor(info: task.info) { n in state.updateTask(task) { $0 = n } } }.padding(.vertical, -4)
                }
                Flow(spacing: 10) {
                    Button { state.go(.doc(task.doc.id)) } label: { Text((task.doc.icon.map { $0 + " " } ?? "") + task.doc.displayTitle).font(.caption).foregroundStyle(Ink.dim).lineLimit(1) }.buttonStyle(.plain)
                    TaskBadges(info: task.info)
                }
            }
        }.padding(.vertical, 6).contentShape(Rectangle()).onHover { hover = $0 }
    }
}
