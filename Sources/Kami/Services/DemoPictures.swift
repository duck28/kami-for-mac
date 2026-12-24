#if DEBUG
import AppKit
import SwiftUI
import KamiCore

/// Fills a workspace with sample pages and saves pictures of the window, for the website and the README.
///   PARTS=demo scripts/selftest.sh <folder>
/// The assistant's answer is a real one from the chat model in Ollama.
extension SelfTest {
    static func demo(_ s: AppState, _ out: URL) async {
        for d in s.live { s.trash(d.id) }
        s.meta.name = "Studio"
        let work = Folder(name: "Café opening"), home = Folder(name: "Home"); s.meta.folders = [work, home]
        func day(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: Calendar.current.startOfDay(for: Date()))! }
        func task(_ t: String, _ n: Int? = nil, done: Bool = false, deadline: Int? = nil) -> Block {
            var b = Block(.task, t); b.task?.schedule = n.map(day); b.task?.deadline = deadline.map(day); if done { b.task?.state = .done; b.task?.completedAt = Date() }; return b
        }
        func style(_ n: String) -> PageStyle { PageStyle.presets.first { $0.name == n }!.style }
        func page(_ t: String, _ i: String, _ b: [Block], _ st: String, _ f: Folder?, tags: [String] = []) -> Doc {
            var d = s.create(title: t, blocks: b, open: false); s.mutate(d.id) { $0.icon = i; $0.style = style(st); $0.folderID = f?.id; $0.tags = tags }; d = s.docs[d.id]!; return d
        }
        var table = Block(.table); table.table = [["Item", "Budget", "Spent"], ["Espresso machine", "4,200", "3,950"], ["Tables and chairs", "2,600", "2,480"], ["Sign", "700", "—"]]
        let menu = page("Opening menu", "🥐", [Block(.text, "Short menu for the first two weeks. Everything comes from the oven or the grinder."), Block(.h2, "Drinks"), Block(.bullet, "Espresso, cortado, flat white"), Block(.bullet, "House lemonade with rosemary"), Block(.h2, "Food"), Block(.bullet, "Cardamom buns"), Block(.bullet, "Rye toast with herb butter")], "Persimmon", work, tags: ["menu"])
        var link = Block(.page); link.ref = menu.id
        let plan = page("Opening the harbour café", "☕️", [
            Block(.text, "Everything we need before the doors open. The **menu** and the *seating plan* are settled; the sign is still open."),
            Block(.h2, "This week"), task("Order beans for the tasting", 0), task("Paint the wall behind the bar", 1), task("Test the oven with a full tray", 2, done: true), task("Send the invitations", 3, deadline: 5),
            Block(.h2, "Budget"), table, link,
            Block(.callout, "The delivery entrance is on the harbour side and closes at six."),
        ], "Celadon", work, tags: ["project"])
        _ = page("Sourdough notes", "🍞", [Block(.text, "Mix flour, water and salt. Let the dough rise overnight and bake at 230 degrees."), task("Feed the starter", 0)], "Tea", home, tags: ["recipe"])
        _ = page("Books to read", "📚", [Block(.bullet, "Something about tides"), task("Return the library books", 4)], "Plum", home)
        s.mutate(plan.id) { $0.starred = true }

        func item(_ k: BoardItemKind, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: String, _ t: String = "") -> BoardItem { var i = BoardItem(k, x: x, y: y, w: w, h: h, color: c); i.text = t; return i }
        func arrow(_ a: BoardItem, _ b: BoardItem) -> BoardItem { var i = BoardItem(.connector, x: 0, y: 0, color: "6B7078"); i.from = a.id; i.to = b.id; return i }
        let door = item(.sticky, 0, 60, 150, 120, "F3D98B", "Guests come in from the quay"), bar = item(.rect, 270, 60, 200, 120, "B3CBE6", "Bar\norder and pay"), seats = item(.ellipse, 600, 30, 220, 170, "B9D8C2", "24 seats\nby the window")
        let kitchen = item(.rect, 270, 300, 200, 110, "F2B8A0", "Kitchen\none oven"), idea = item(.sticky, 620, 300, 170, 120, "D8C0DE", "Shelf for\nborrowed books?"), title = item(.text, 0, -20, 260, 40, "22252B", "How people move")
        var pen = item(.ink, 20, 320, 160, 60, "B8502C"); pen.points = stride(from: 0.0, through: 160, by: 4).map { [20 + $0, 350 + sin($0 / 13) * 22] }
        let board = s.create(.whiteboard, title: "Seating plan", open: false); s.mutate(board.id) { $0.board = [door, bar, seats, kitchen, idea, title, pen, arrow(door, bar), arrow(bar, seats), arrow(kitchen, bar), arrow(idea, seats)]; $0.folderID = work.id }

        let col = s.create(.collection, title: "Suppliers", open: false)
        s.mutate(col.id) { d in
            guard var c = d.collection, let st = c.properties.first, let when = c.properties.last else { return }
            c.items = [("Beans from the roastery", "Done", 2), ("Milk and butter", "In progress", 4), ("Flour, 25 kg", "In progress", 5), ("Chairs, second hand", "Done", -3), ("Shop sign", "Not started", 12), ("Paper cups", "Not started", 9)].map { t, v, n in
                var i = CollectionItem(title: t); i.values = [st.id.uuidString: v, when.id.uuidString: Day.key(day(n))]; return i }
            c.layout = .board; d.collection = c; d.folderID = work.id; d.icon = "📦"
        }
        s.flush(); await wait(1)
        window?.setContentSize(NSSize(width: 1240, height: 780)); await wait(0.5)
        await s.ai.refresh()
        for a in ["light", "dark"] {
            UserDefaults.standard.set(a, forKey: Pref.appearance)
            for (n, r) in [("page", Route.doc(plan.id)), ("board", .doc(board.id)), ("collection", .doc(col.id)), ("tasks", .tasks), ("calendar", .calendar), ("library", .home)] {
                s.go(r); await wait(1); await front(); window?.makeFirstResponder(nil); await wait(0.3); shot(out.appendingPathComponent("\(n)-\(a).png"))
            }
            guard s.ai.status == .ready else { print("SKIP assistant: Ollama isn't ready"); continue }
            s.go(.doc(plan.id)); s.showAssistant = true
            if a == "light" { s.ai.ask("Read my opening plan and tell me which tasks are still open, soonest first."); for _ in 0..<240 { await wait(0.5); if !s.ai.answering { break } } }
            await wait(1); shot(out.appendingPathComponent("assistant-\(a).png")); s.showAssistant = false
        }
        // Settings in a window of its own, and which model Kami picks.
        print("INFO model", s.ai.chatModel?.name ?? "none", "·", s.ai.away(s.ai.chatModel) ?? "on this Mac")
        for p in [SettingsView.Page.appearance, .ai] {
            s.settingsPage = p
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(state: s, ai: s.ai).tint(.indigoInk))); w.isReleasedWhenClosed = false
            w.orderFront(nil); await wait(1); shot(out.appendingPathComponent("settings-\(p.rawValue.lowercased()).png"), w); w.close()
        }
        // The last step of the setup guide. Return presses Continue; nothing is created before the end.
        let g = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(state: s, ai: s.ai).tint(.indigoInk).frame(width: 900, height: 640))); g.isReleasedWhenClosed = false
        g.makeKeyAndOrderFront(nil); await wait(0.5)
        for _ in 0..<3 {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: g.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { _ = g.performKeyEquivalent(with: e) }
            await wait(0.5)
        }
        shot(out.appendingPathComponent("setup.png"), g); g.close()
        UserDefaults.standard.set("system", forKey: Pref.appearance)
        for t in s.ai.turns { print("INFO", t.role, t.text) }
    }
}
#endif
