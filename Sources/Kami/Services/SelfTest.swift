#if DEBUG
import AppKit
import KamiCore
import PDFKit

/// Drives the running app with real key events. Start with KAMI_SELFTEST=<empty folder>.
/// It works in that folder only and exits when finished. KAMI_SELFTEST_PART=app, text, board, themes, ai or vault runs one part,
/// so the parts can run side by side. The vault part keeps its extras in the home folder, so give it its own.
@MainActor
enum SelfTest {
    static var failed = 0
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        print(ok ? "PASS" : "FAIL", name, ok ? "" : detail()); if !ok { failed += 1 }
    }
    static func wait(_ s: Double = 0.25) async { try? await Task.sleep(for: .seconds(s)) }
    static func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], pause: Double = 0.25) async {
        guard let w = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code), AppState.shared.activeEditor?.hold(e) != true { w.firstResponder?.keyDown(with: e) }
        await wait(pause)
    }
    static func type(_ s: String) async {
        for c in s { await key(String(c), 0, pause: 0.01) }
        await wait(0.15)
    }
    /// No pause afterwards: keys typed straight after Return must reach the new block.
    static func enter() async { await key("\r", 36, pause: 0) }

    static func run(_ out: URL) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let s = AppState.shared
        let previous = (UserDefaults.standard.string(forKey: Pref.path), UserDefaults.standard.stringArray(forKey: Pref.recent))
        UserDefaults.standard.set(true, forKey: Pref.onboarded)
        await wait(1)
        check("create workspace", s.open(out.appendingPathComponent("A"), create: true, name: "Test"))
        let part = ProcessInfo.processInfo.environment["KAMI_SELFTEST_PART"]
        if part == nil || part == "text" { await highlight(s, out) }
        if part == nil || part == "app" { await app(s, out) }
        if part == nil || part == "ai" { await models(s) }
        if part == nil || part == "board" { await board(s, out) }
        if part == nil || part == "themes" { await themes(s, out) }
        if part == "demo" { await demo(s, out) }
        if part == "vault" { await vault(s, out) }
        s.flush()
        UserDefaults.standard.set(previous.0, forKey: Pref.path); UserDefaults.standard.set(previous.1, forKey: Pref.recent)
        print("FAILED:", failed); exit(failed == 0 ? 0 : 1)
    }

    /// Saves what the main window shows.
    static func picture(_ u: URL) {
        guard let v = NSApp.windows.first(where: { $0.canBecomeMain })?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: u)
    }

    static func vault(_ s: AppState, _ out: URL) async {
        let fm = FileManager.default, root = out.appendingPathComponent("Sample vault")
        func file(_ p: String) -> URL { root.appendingPathComponent(p) }
        func read(_ p: String) -> String { (try? String(contentsOf: file(p), encoding: .utf8)) ?? "missing" }
        let plan = "---\ntags: [work]\nstatus:   open # keep\n---\n# Plan\n\nSee [[Trip|the trip]] and ![[pic.png]].\n\n* [ ] Call 📅 2027-01-04 ^call\n* [x] Done ✅ 2026-12-01\n\n> [!tip]- Fold\n> inside\n\n| a | b |\n|:-:|--|\n| 1 | 2 |\n\n```dataview\nLIST\n```\nlast line without newline"
        let other = "Back to [[Plan]], [[Plan#Plan|heading]].\r\n"
        try? fm.createDirectory(at: file("Sub"), withIntermediateDirectories: true); try? fm.createDirectory(at: file(".obsidian"), withIntermediateDirectories: true)
        try? plan.write(to: file("Plan.md"), atomically: true, encoding: .utf8); try? other.write(to: file("Sub/Trip.md"), atomically: true, encoding: .utf8); try? sample().write(to: file("pic.png"))

        check("open vault", s.openVault(root) && s.isVault && s.live.count == 2, s.openError ?? "\(s.live.map(\.title))")
        guard let d = s.live.first(where: { $0.title == "Plan" }) else { check("note found", false); return }
        s.go(.doc(d.id)); await wait(1)
        guard let e = s.activeEditor, e.doc.id == d.id else { check("note open", false); return }
        s.flush(); check("opening changes nothing", read("Plan.md") == plan && read("Sub/Trip.md") == other, read("Plan.md"))
        check("tasks from the vault", s.tasks.count == 2, "\(s.tasks.count)")
        picture(out.appendingPathComponent("note.png"))

        guard let l = e.doc.blocks.last(where: { $0.kind.isTextual }) else { check("last block", false); return }
        e.focus = FocusRequest(id: l.id, place: .end); await wait(0.5); await type("!"); await wait(0.5); s.flush()
        check("typing changes one line only", read("Plan.md") == plan + "!", read("Plan.md"))
        await enter(); await type("[] New task"); s.flush()
        check("new task is Markdown", read("Plan.md").hasPrefix(plan + "!") && read("Plan.md").contains("[ ] New task"), read("Plan.md"))
        while e.doc.blocks != d.blocks, e.doc.blocks.count >= d.blocks.count { let n = e.doc.blocks; e.undo(); await wait(0.05); if e.doc.blocks == n { break } }
        s.flush(); check("undo restores the exact file", read("Plan.md") == plan, read("Plan.md"))

        try? (plan + "\nfrom Obsidian").write(to: file("Plan.md"), atomically: true, encoding: .utf8); await wait(2.5)
        check("outside change appears", e.doc.blocks.contains { $0.text.contains("from Obsidian") }, "\(e.doc.blocks.last?.text ?? "")")
        e.edit { $0.title = "Big plan" }; await wait(4); s.flush()
        check("rename moves the file", !fm.fileExists(atPath: file("Plan.md").path) && read("Big plan.md") == plan + "\nfrom Obsidian", read("Big plan.md"))
        check("rename updates links", read("Sub/Trip.md") == "Back to [[Big plan]], [[Big plan#Plan|heading]].\r\n", read("Sub/Trip.md"))
        let extra = Set((fm.subpaths(atPath: root.path) ?? []).filter { !file($0).hasDirectoryPath }.map { ($0 as NSString).lastPathComponent })
        check("nothing else in the vault", extra == ["Big plan.md", "Trip.md", "pic.png"], "\(extra.sorted())")
        for (n, r) in [("calendar", Route.calendar), ("tasks", .tasks)] { s.go(r); await wait(1); picture(out.appendingPathComponent(n + ".png")) }
        NSApp.appearance = NSAppearance(named: .darkAqua); s.go(.doc(d.id)); await wait(1); picture(out.appendingPathComponent("note-dark.png")); Appearance.apply()
        check("back to a workspace", s.open(out.appendingPathComponent("A")) && !s.isVault)
    }

    static func sample() -> Data {
        let img = NSImage(size: NSSize(width: 300, height: 120), flipped: false) { r in NSColor.white.setFill(); r.fill(); ("KAMI 4271" as NSString).draw(at: NSPoint(x: 30, y: 40), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.black]); return true }
        return NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    /// Highlights text over many blocks with a moving pointer, as with the mouse.
    static func highlight(_ s: AppState, _ out: URL) async {
        let kinds: [BlockKind] = [.text, .bullet, .task, .text, .quote, .h2]
        let d = s.create(title: "Highlight", blocks: (0..<400).map { i in
            i % 25 == 24 ? Block(.divider) : Block(kinds[i % 6], "Line \(i) " + String(repeating: "with **some** more text ", count: i % 7 + 1))
        } + [Block(.text, "The end")]); await wait(1)
        guard let e = s.activeEditor, e.doc.id == d.id, let w = NSApp.windows.first(where: { $0.canBecomeMain }) else { check("highlight page open", false); return }
        let first = e.doc.blocks[0], end = e.doc.blocks.last!
        guard let v = e.view(first.id), let sc = v.enclosingScrollView else { check("highlight view", false); return }
        func at(_ v: BlockTextView, _ o: Int) -> NSPoint { let c = v.caret(o); return v.convert(NSPoint(x: c.minX, y: c.midY), to: nil) }
        let clip = sc.contentView, area = clip.convert(clip.bounds, to: nil)

        // Down past the lower edge until the page ends.
        w.makeFirstResponder(v); await wait()
        let p = at(v, 5), drag = SelectionDrag(e, v, unit: NSRange(location: 5, length: 0), granularity: .selectByCharacter, at: p, testing: true)
        e.drag = drag; drag.pointer = NSPoint(x: p.x + 40, y: area.minY - 30)
        var steps: [CGFloat] = [], gaps: [Double] = [], last = clip.bounds.minY, time = CACurrentMediaTime(), still = 0
        let begin = time
        while still < 60, CACurrentMediaTime() - begin < 60 {
            try? await Task.sleep(for: .milliseconds(8))
            let y = clip.bounds.minY, now = CACurrentMediaTime()
            if y == last { still += 1 } else { still = 0; steps.append(y - last); gaps.append(now - time); time = now }
            last = y
        }
        let bottom = (sc.documentView?.bounds.height ?? 0) + sc.contentInsets.bottom - clip.bounds.height
        check("highlighting scrolls to the end of the page", abs(clip.bounds.minY - bottom) < 40 && e.span?.head.block == end.id, "\(clip.bounds.minY) of \(bottom), \(e.doc.blocks.firstIndex { $0.id == e.span?.head.block } ?? -1)")
        let sorted = gaps.sorted()
        print("INFO scrolled \(Int(last)) points in \(steps.count) steps; gap median \(Int(sorted[sorted.count / 2] * 1000)) ms, 99% \(Int(sorted[sorted.count * 99 / 100] * 1000)) ms, longest \(Int((sorted.last ?? 0) * 1000)) ms; backward \(steps.filter { $0 < 0 }.count)")
        check("scrolling is even", steps.count > 100 && sorted[sorted.count * 99 / 100] < 0.06, "\(steps.count) steps")
        if let l = e.view(end.id) { drag.pointer = at(l, 3) }; await wait(0.3); drag.end(); await wait()
        check("exact start and end", e.span == TextSpan(TextPoint(first.id, 5), TextPoint(end.id, 3)), "\(String(describing: e.span))")
        picture(out.appendingPathComponent("highlight.png"))
        check("highlight keeps the keyboard", w.firstResponder is SpanResponder, "\(String(describing: w.firstResponder))")
        let before = e.doc.blocks
        await key("c", 8, .command)
        let copied = e.copiedBlocks()?.map(\.text) ?? []
        check("copy takes exactly the highlighted text", copied.count == 401 && copied.first == String(first.text.dropFirst(5)) && copied.last == "The", "\(copied.count) \(copied.last ?? "")")
        await key("\u{7f}", 51); await wait(0.4)
        check("delete removes exactly the highlighted text", e.doc.blocks.map(\.text) == ["Line  end"] && e.focused == first.id, "\(e.doc.blocks.count) \(e.doc.blocks[0].text)")
        await type("x"); check("caret after deleting", e.doc.blocks[0].text == "Line x end", e.doc.blocks[0].text)
        e.undo(); await wait(0.1); e.undo(); await wait(0.5); check("undo brings it all back", e.doc.blocks == before, "\(e.doc.blocks.count)")

        // Upwards, from the middle to the start.
        let mid = e.doc.blocks[200]; e.focus = FocusRequest(id: mid.id, place: .at(4)); await wait(0.8)
        if let v = e.view(mid.id) {
            let up = SelectionDrag(e, v, unit: NSRange(location: 4, length: 0), granularity: .selectByCharacter, at: at(v, 4), testing: true)
            e.drag = up; up.pointer = NSPoint(x: at(v, 4).x, y: area.maxY + 80)
            let t = CACurrentMediaTime(); while clip.bounds.minY > 1 - sc.contentInsets.top, CACurrentMediaTime() - t < 30 { await wait(0.05) }
            await wait(0.3); up.end(); await wait()
            check("highlighting scrolls up to the start", e.span?.anchor == TextPoint(mid.id, 4) && e.span?.head == TextPoint(first.id, 0), "\(String(describing: e.span)) \(clip.bounds.minY)")
        } else { check("middle on screen", false) }
        await key("\u{1b}", 53); check("escape ends the highlight", e.span == nil && e.focused == first.id)

        // Short pages: formatting, typing over, keyboard, words and paste.
        let q = s.create(title: "Short", blocks: [Block(.text, "Hello big world"), Block(.bullet, "middle"), Block(.text, "last line here")]); await wait(0.8)
        guard let m = s.activeEditor, m.doc.id == q.id, let a = m.view(m.doc.blocks[0].id), let z = m.view(m.doc.blocks[2].id) else { check("short page", false); return }
        var t: [String] { m.doc.blocks.map(\.text) }
        w.makeFirstResponder(a); await wait()
        let word = SelectionDrag(m, a, unit: NSRange(location: 6, length: 3), granularity: .selectByWord, at: at(a, 7), testing: true)
        m.drag = word; word.pointer = at(z, 7); await wait(); word.end(); await wait()
        check("dragging by words", m.span == TextSpan(TextPoint(m.doc.blocks[0].id, 6), TextPoint(m.doc.blocks[2].id, 9)), "\(String(describing: m.span))")
        m.format("**"); await wait()
        check("format over blocks", t == ["Hello **big world**", "**middle**", "**last line** here"], "\(t)")
        m.format("**"); await wait(); check("format off again", t == ["Hello big world", "middle", "last line here"], "\(t)")
        await type("Now"); check("typing over", t == ["Hello Now here"], "\(t)")
        m.undo(); await wait(0.3)
        check("one undo step", t == ["Hello big world", "middle", "last line here"], "\(t)")
        m.focus = FocusRequest(id: m.doc.blocks[0].id, place: .at(6)); await wait(0.4)
        for _ in 0..<2 { await key("\u{F701}", 125, [.shift, .numericPad, .function]) }
        await key("\u{F703}", 124, [.shift, .numericPad, .function])
        check("shift and arrows extend over blocks", m.span?.anchor == TextPoint(m.doc.blocks[0].id, 6) && m.span?.head.block == m.doc.blocks[2].id && (m.span?.head.offset ?? 0) > 0, "\(String(describing: m.span))")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("PASTE", forType: .string)
        m.setSpan(TextSpan(TextPoint(m.doc.blocks[0].id, 6), TextPoint(m.doc.blocks[2].id, 5))); await wait()
        await key("v", 9, .command); await wait(0.4); check("paste over", t == ["Hello PASTEline here"], "\(t)")
        m.undo(); await wait(0.3); check("paste over is one undo step", t == ["Hello big world", "middle", "last line here"], "\(t)")
        check("caret after undo", m.focused != nil, "")
        m.setSpan(TextSpan(TextPoint(m.doc.blocks[0].id, 6), TextPoint(m.doc.blocks[2].id, 5))); await wait()
        NSPasteboard.general.clearContents(); await key("v", 9, .command)
        check("empty clipboard deletes nothing", t.count == 3 && m.span != nil, "\(t)")
        await key("\r", 36); await wait(0.4); check("return over a selection", t == ["Hello ", "line here"], "\(t)")
        m.undo(); await wait(0.3)

        // Step by step over marks, back to where it began, and undo while text is highlighted.
        m.update(m.doc.blocks[1].id) { $0.text = "**ab** c" }; await wait(0.3)
        m.focus = FocusRequest(id: m.doc.blocks[0].id, place: .end); await wait(0.4)
        var seen: [String] = []
        for _ in 0..<6 { await key("\u{F703}", 124, [.shift, .numericPad, .function], pause: 0.1); seen.append(m.span.map { m.doc.blocks.slice($0).map { InlineMarkdown.plain($0.text) }.joined() } ?? "-") }
        check("shift and right pass marks", seen == ["", "a", "ab", "ab ", "ab c", "ab c"], "\(seen)")
        for _ in 0..<6 { await key("\u{F702}", 123, [.shift, .numericPad, .function], pause: 0.15) }
        await wait(0.3); check("shrinking back gives a caret", m.span == nil && m.focused == m.doc.blocks[0].id && m.textView?.selectedRange() == NSRange(location: 15, length: 0), "\(String(describing: m.span)) \(String(describing: m.textView?.selectedRange()))")
        m.setSpan(TextSpan(TextPoint(m.doc.blocks[0].id, 0), TextPoint(m.doc.blocks[1].id, 8))); m.format("=="); await wait(); m.undo(); await wait(0.4)
        await type("z"); check("undo while highlighted keeps the keyboard", t.joined().contains("z") && t.count == 3, "\(t)")
        m.undo(); await wait(0.3)
        m.setSpan(TextSpan(TextPoint(m.doc.blocks[0].id, 0), TextPoint(m.doc.blocks[1].id, 2)))
        m.perform(Command.all.first { $0.id == "Quote" }!, at: m.doc.blocks[2].id); await wait()
        check("insert menu changes the highlighted blocks", m.doc.blocks.map(\.kind) == [.quote, .quote, .text], "\(m.doc.blocks.map(\.kind))")

        // Real mouse events: a double click on the right half of a word's last letter.
        m.setSpan(nil); m.focus = FocusRequest(id: m.doc.blocks[2].id, place: .start); await wait(0.4)
        if let v = m.view(m.doc.blocks[2].id) {
            let c = v.caret(4), p = v.convert(NSPoint(x: c.minX - 1, y: c.midY), to: nil)
            // Through the event queue, like a real mouse, so the release is noticed the same way.
            func double(_ p: NSPoint) { for n in 1...2 { for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            } } }
            let late = m.focus != nil
            double(p)
            await wait(0.4); check("double click selects the word", v.selectedRange() == NSRange(location: 0, length: 4), "\(v.selectedRange()), caret late: \(late), on screen: \(v.window != nil), focus: \(w.firstResponder === v)")
            v.setSelectedRange(NSRange(location: 0, length: 14)); let c2 = v.caret(11); double(v.convert(NSPoint(x: c2.minX + 2, y: c2.midY), to: nil))
            await wait(0.4); check("double click inside a selection selects that word", v.selectedRange() == NSRange(location: 10, length: 4), "\(v.selectedRange())")
        }
    }

    /// Saves a window as it is on the screen, including anything that was not redrawn.
    static func shot(_ u: URL, _ w: NSWindow? = nil) {
        typealias F = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let w = w ?? window, let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        guard let i = unsafeBitCast(f, to: F.self)(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue() else { return print("INFO no picture", u.lastPathComponent) }
        try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: u)
    }

    // MARK: Whiteboard

    static var window: NSWindow? { NSApp.windows.first { $0.canBecomeMain } }
    /// Mouse events through the queue, as from a real mouse. Points are in the window, from its lower left corner.
    static func mouse(_ k: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1, _ mods: NSEvent.ModifierFlags = []) {
        guard let w = window, let e = NSEvent.mouseEvent(with: k, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: k == .leftMouseUp ? 0 : 1) else { return }
        NSApp.postEvent(e, atStart: false)
    }
    /// SwiftUI ignores gestures in a window that is not the active one.
    static func front() async {
        for _ in 0..<5 where window?.isKeyWindow != true { NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil); await wait(0.3) }
        if window?.isKeyWindow != true { print("INFO the test window is not active; mouse checks need an unused Mac") }
    }
    static func click(_ p: NSPoint, clicks: Int = 1, _ mods: NSEvent.ModifierFlags = []) async {
        await front()
        for n in 1...clicks { mouse(.leftMouseDown, p, clicks: n, mods); await wait(0.03); mouse(.leftMouseUp, p, clicks: n, mods); await wait(0.05) }
        await wait(0.3)
    }
    static func drag(_ a: NSPoint, _ b: NSPoint, _ mods: NSEvent.ModifierFlags = []) async {
        await front()
        mouse(.leftMouseDown, a, mods); await wait(0.03)
        for i in 1...12 { let t = Double(i) / 12; mouse(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), mods); await wait(0.016) }
        mouse(.leftMouseUp, b, mods); await wait(0.3)
    }
    /// A key press through the queue, so the app's key monitors see it.
    static func post(_ c: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) async {
        guard let w = window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) else { return }
        NSApp.postEvent(e, atStart: false); await wait(0.3)
    }
    private static func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }

    static func board(_ s: AppState, _ out: URL) async {
        guard let w = window, let root = w.contentView else { check("window", false); return }
        let d = s.create(.whiteboard, title: "Board test"); await wait(0.8)
        var items: [BoardItem] { s.docs[d.id]?.board ?? [] }
        var arrows: [BoardItem] { items.filter { $0.kind == .connector } }
        guard let area = all(root).first(where: { String(describing: Swift.type(of: $0)) == "Probe" && $0.frame.width > 500 }).map({ $0.convert($0.bounds, to: nil) }),
              let bar = all(root).map({ $0.convert($0.bounds, to: nil) }).first(where: { $0.height == 36 && $0.minY == area.minY + 16 }) else { check("board on screen", false); return }
        var pan = CGSize(width: 80, height: 80)
        /// A point on the board, in the window.
        func at(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: area.minX + pan.width + x, y: area.maxY - pan.height - y) }
        func tool(_ n: Int) async { await click(NSPoint(x: bar.minX + 18 + 32 * Double(n), y: bar.midY)) }
        func swatch(_ n: Int) async { await click(NSPoint(x: bar.minX + 4 + 288 + 13 + 10.5 + 25 * Double(n), y: bar.midY)) }
        let (select, sticky, text, box, circle, arrow, pen) = (0, 1, 2, 3, 4, 5, 6)
        func near(_ a: [Double]?, _ x: Double, _ y: Double, _ d: Double = 2) -> Bool { a.map { abs($0[0] - x) <= d && abs($0[1] - y) <= d } ?? false }
        func board(_ l: [BoardItem]) async { s.mutate(d.id) { $0.board = l }; await wait(0.3) }
        let a = BoardItem(.sticky, x: 60, y: 60, w: 160, h: 120), b = BoardItem(.rect, x: 420, y: 200, w: 160, h: 100, color: "B3CBE6"), c = BoardItem(.ellipse, x: 60, y: 320, w: 160, h: 100, color: "B9D8C2")
        let plain = [a, b, c]
        await board(plain)

        await tool(arrow); await drag(at(300, 20), at(380, 140))
        check("arrow on empty board", arrows.count == 1 && arrows[0].from == nil && arrows[0].to == nil && near(arrows[0].points.first, 300, 20) && near(arrows[0].points.last, 380, 140), "\(arrows)")
        await tool(arrow); await drag(at(140, 120), at(500, 250))
        check("arrow between shapes", arrows.count == 2 && arrows.last?.from == a.id && arrows.last?.to == b.id, "\(arrows)")
        await tool(arrow); await drag(at(140, 370), at(340, 400))
        check("arrow from a shape to nowhere", arrows.count == 3 && arrows.last?.from == c.id && arrows.last?.to == nil && near(arrows.last?.points.last, 340, 400), "\(arrows)")
        await tool(arrow); await click(at(140, 370)); await click(at(500, 250))
        check("arrow by two clicks", arrows.count == 4 && arrows.last?.from == c.id && arrows.last?.to == b.id, "\(arrows)")
        await tool(arrow); await drag(at(80, 80), at(200, 160))
        check("arrow inside one shape", arrows.count == 5 && arrows.last?.from == nil && arrows.last?.to == nil, "\(arrows.last as Any)")
        shot(out.appendingPathComponent("arrows.png"))
        await click(at(700, 500)); await drag(at(500, 250), at(560, 290))
        check("dragging a shape", items[1].x == b.x + 60 && items[1].y == b.y + 40, "\(items[1])")
        shot(out.appendingPathComponent("arrows-moved.png"))
        var n = arrows.count
        await click(at(340, 80)); await post("\u{7f}", 51); check("click chooses an arrow, delete removes it", arrows.count == n - 1 && !arrows.contains { near($0.points.first, 300, 20) }, "\(arrows.count)")
        await post("z", 6, .command); check("undo", arrows.count == n, "\(arrows.count)")

        // Moving a free arrow, and moving its ends.
        var f = BoardItem(.connector, x: 0, y: 0, color: "6B7078"); f.points = [[300, 20], [380, 140]]
        await board(plain + [f])
        await drag(at(340, 80), at(640, 60))
        check("dragging a free arrow", near(items.last?.points.first, 600, 0) && near(items.last?.points.last, 680, 120), "\(items.last!)")
        await drag(at(680, 120), at(500, 250))
        check("dragging an end onto a shape attaches it", items.last?.to == b.id && items.last?.from == nil && near(items.last?.points.first, 600, 0), "\(items.last!)")
        await board(plain + [items.last!]); await click(at(700, 500)); await click(at(558, 113)); shot(out.appendingPathComponent("arrow-chosen.png"))
        await swatch(1); check("colour of an arrow", items.last?.color == "F2B8A0", "\(items.last!)")
        shot(out.appendingPathComponent("arrow-colour.png"))

        // An arrow that is attached goes with its shape, also when both are copied.
        var g = BoardItem(.connector, x: 0, y: 0); g.from = a.id; g.to = b.id
        await board(plain + [g]); await click(at(700, 500)); await post("a", 0, .command); await post("d", 2, .command)
        check("duplicate keeps arrows", items.count == 8 && arrows.count == 2 && items[4...6].contains { $0.id == arrows[1].from } && items[4...6].contains { $0.id == arrows[1].to }, "\(items.count) \(arrows)")
        await board(plain + [g]); await click(at(140, 120)); await post("\u{7f}", 51); check("deleting a shape takes its arrow", items.count == 2 && arrows.isEmpty, "\(items.count)")

        // Frames, ends pulled inside a shape, and arrows copied without their shape.
        let frame = BoardItem(.rect, x: 20, y: 20, w: 660, h: 420)
        await board(plain + [frame]); await tool(arrow); await drag(at(140, 120), at(500, 250))
        check("arrow between shapes in a frame", arrows.last?.from == a.id && arrows.last?.to == b.id, "\(arrows)")
        await board(plain + [frame]); await tool(arrow); await click(at(300, 150)); await click(at(500, 250))
        check("two clicks from a frame to a shape in it", arrows.last?.from == nil && arrows.last?.to == b.id && near(arrows.last?.points.first, 300, 150), "\(arrows)")
        var h = f; h.points = [[300, 80], [380, 140]]
        await board([frame, h]); await click(at(700, 500)); await click(at(340, 110)); await drag(at(380, 140), at(330, 300))
        check("pulling an end inside a shape keeps it free", items.last?.to == nil && near(items.last?.points.last, 330, 300), "\(items.last!)")
        await board(plain + [g]); await click(at(700, 500)); await click(at(320, 185)); await drag(at(415, 217), at(411, 217))
        check("a small slip on a grip keeps the arrow attached", items.last?.from == a.id && items.last?.to == b.id, "\(items.last!)")
        await post("d", 2, .command); check("duplicating only an arrow", arrows.count == 2 && arrows[1].from == nil && arrows[1].points.count == 2, "\(arrows)")
        // The title must not keep the keyboard.
        await board(plain); await click(NSPoint(x: area.minX + 60, y: area.maxY - 28)); await post("Q", 12)
        check("title takes the keyboard", s.docs[d.id]?.title.contains("Q") == true, s.docs[d.id]?.title ?? "")
        await tool(arrow); await drag(at(300, 20), at(380, 140)); await post("\u{7f}", 51)
        check("delete after drawing removes the arrow, not the title", arrows.isEmpty && s.docs[d.id]?.title.contains("Q") == true, "\(arrows.count)")

        // Shapes: dragged to a size, and placed with a click.
        await board([])
        for (t, k) in [(sticky, BoardItemKind.sticky), (text, .text), (box, .rect), (circle, .ellipse)] {
            await tool(t); await drag(at(300, 260), at(100, 60)); await wait(0.2)
            check("dragging draws \(k.rawValue)", items.last?.kind == k && near([items.last?.x ?? 0, items.last?.y ?? 0], 100, 60) && near([items.last?.w ?? 0, items.last?.h ?? 0], 200, 200), "\(items.last as Any)")
            for c in ["a", "b"] { await post(c, 0) }
            check("typing in \(k.rawValue)", items.last?.text == "ab", "\(items.last?.text ?? "") \(String(describing: w.firstResponder))")
            await click(at(700, 500)); await tool(t); await click(at(500, 200))
            check("click places \(k.rawValue)", items.count == 2 && items.last?.kind == k && items.last?.w == (k == .text ? 200 : 170), "\(items)")
            await click(at(700, 500)); await board([])
        }
        await board([a]); await click(at(140, 120)); await drag(at(219, 179), at(269, 229)); check("resizing", near([items[0].w, items[0].h], 210, 170, 3), "\(items[0])")
        await board([a]); await click(at(140, 120), clicks: 2); await post("x", 7); check("double click edits", items[0].text == "x", items[0].text); await post("\u{1b}", 53)

        // Pen strokes, also on top of a shape.
        await click(at(700, 500)); await tool(pen); await drag(at(80, 90), at(400, 90)); check("pen draws over a shape", items.count == 2 && items.last?.kind == .ink, "\(items.count)")
        shot(out.appendingPathComponent("pen.png"))
        await tool(select); await drag(at(300, 90), at(300, 190)); check("dragging a stroke", near(items.last?.points.first, 80, 190, 4), "\(items.last?.points.first ?? [])")
        n = items.count
        // Escape while drawing.
        await tool(arrow); mouse(.leftMouseDown, at(300, 300)); await wait(0.05); mouse(.leftMouseDragged, at(350, 350)); await wait(0.1); await post("\u{1b}", 53); mouse(.leftMouseDragged, at(380, 380)); mouse(.leftMouseUp, at(380, 380)); await wait()
        check("escape cancels an arrow", items.count == n, "\(items.count)")
        // The board itself moves only with the select tool.
        await drag(at(600, 400), at(560, 370)); pan = CGSize(width: 40, height: 50)
        await tool(arrow); await drag(at(500, 300), at(600, 300)); check("drawing on a moved board", near(items.last?.points.first, 500, 300) && near(items.last?.points.last, 600, 300), "\(items.last?.points ?? [])")
        shot(out.appendingPathComponent("end.png"))
        s.flush()
        check("board is saved", s.store?.load(d.id)?.board?.count == items.count)
    }

    /// Every part of the windows must change together. Compares the screen after each switch with the first time.
    static func themes(_ s: AppState, _ out: URL) async {
        guard let w = window else { check("window", false); return }
        var i = BoardItem(.sticky, x: 60, y: 60); i.text = "Note"
        let d = s.create(.whiteboard, title: "Theme"); s.mutate(d.id) { $0.board = [i] }
        let n = s.create(title: "Theme", blocks: [Block(.h2, "Heading"), Block(.text, "Some **bold** text"), Block(.task, "Task"), Block(.code, "let a = 1")], open: false)
        let pages: [(String, Route)] = [("board", .doc(d.id)), ("note", .doc(n.id)), ("library", .home), ("calendar", .calendar), ("tasks", .tasks)]
        let dark = NSApp.effectiveAppearance.isDark
        func colours(_ u: URL) -> [Double] {
            guard let r = (try? Data(contentsOf: u)).flatMap(NSBitmapImageRep.init(data:)) else { return [] }
            // Toolbar, sidebar and page, away from text.
            return [(0.5, 0.032), (0.17, 0.5), (0.95, 0.9)].map { x, y in r.colorAt(x: Int(Double(r.pixelsWide) * x), y: Int(Double(r.pixelsHigh) * y))?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1 }
        }
        for (k, a) in ["dark", "system", "light", "system", "dark", "light"].enumerated() {
            let (name, r) = pages[k % pages.count]
            s.go(r); await wait(0.4)
            UserDefaults.standard.set(a, forKey: Pref.appearance); await wait(0.6)
            for (name, r) in [(name, r)] + pages.filter({ $0.0 != name }) {
                s.go(r); await wait(0.35)
                let u = out.appendingPathComponent("\(k)-\(a)-\(name).png"); shot(u)
                let want = a == "system" ? dark : a == "dark", c = colours(u)
                check("\(k) \(a) \(name)", c.count == 3 && c.allSatisfy { want ? $0 >= 0 && $0 < 0.45 : $0 > 0.75 } && w.effectiveAppearance.isDark == want && NSApp.effectiveAppearance.isDark == want, "\(c)")
            }
        }
        UserDefaults.standard.set("system", forKey: Pref.appearance)
    }

    static func app(_ s: AppState, _ out: URL) async {
        let d = s.create(title: "Keys"); await wait(0.8)
        guard let e = s.activeEditor, e.doc.id == d.id else { check("editor open", false); exit(1) }
        var b: [Block] { e.doc.blocks }
        var dump: String { b.map { "\($0.kind.rawValue)/\($0.indent):\($0.text)" }.joined(separator: " | ") }
        e.focus = FocusRequest(id: b[0].id, place: .start); await wait(0.5)

        await type("## Plan"); await enter()
        check("heading shortcut and return", b.map(\.kind) == [.h2, .text] && b[0].text == "Plan", dump)
        await type("hello world"); await enter(); await type("[] first"); await enter(); await type("second")
        check("tasks continue", b.map(\.kind) == [.h2, .text, .task, .task], dump)
        await key("\t", 48); check("tab indents", b[3].indent == 1, dump)
        await enter(); await enter(); await enter(); await wait(0.5)
        check("return on empty item leaves the list", b.last?.kind == .text && b.last?.indent == 0, dump)
        await key("\u{7f}", 51); check("backspace merges up", b.count == 4 && e.focused == b[3].id, dump)
        await type("!"); check("caret after merge", b[3].text == "second!", dump)
        let before = b.count
        await enter(); await type("/quo"); await wait(0.2); check("slash menu", e.menu?.query == "quo", "\(String(describing: e.menu))")
        await enter(); await type("wise"); check("slash picks quote", b.last?.kind == .quote && b.last?.text == "wise", dump)
        let long = s.create(title: "Long", blocks: (0..<300).map { Block(.text, "Line \($0)") }, open: false)
        for _ in 0..<12 where b.count > before { e.undo(); await wait(0.05) }
        await wait(); check("undo", b.count == before, dump); check("caret survives undo", b.contains { $0.id == e.focused }, dump)
        e.redo(); await wait(); check("redo", b.count == before + 1, dump)
        e.focus = FocusRequest(id: b.last!.id, place: .start); await wait()
        await key("\u{F700}", 126); check("arrow moves between blocks", e.focused == b[b.count - 2].id, dump)
        e.focus = FocusRequest(id: b[1].id, place: .range(NSRange(location: 0, length: 5))); await wait()
        e.format("**"); await wait(); check("bold", b[1].text == "**hello** world", dump)
        e.moveBlocks(b[2].id, before: b[0].id); await wait(); check("drag moves subtree", b[0].kind == .task && b[1].text == "second!", dump)
        e.toggleTask(b[0].id); await wait(0.6); check("task state saved", s.docs[d.id]?.blocks[0].task?.state == .done)

        s.go(.doc(long.id)); await wait(0.6)
        if let l = s.activeEditor { l.focus = FocusRequest(id: l.doc.blocks[280].id, place: .end); await wait(0.8); check("focus reaches an off-screen block", l.focused == l.doc.blocks[280].id) }
        s.go(.doc(d.id)); await wait(0.5)

        // Paste, toggles and AI replace on a page of their own.
        let p = s.create(title: "Blocks", blocks: [Block(.text, "one two three"), Block(.toggle, "T"), Block(.text, "hidden", indent: 1), Block(.text, "last")]); await wait(0.6)
        if let m = s.activeEditor, m.doc.id == p.id {
            var t: [String] { m.doc.blocks.map(\.text) }
            m.paste([Block(.text, "A"), Block(.text, "B")], at: m.doc.blocks[0].id, range: NSRange(location: 4, length: 3)); await wait()
            check("paste replaces the selection", t == ["one ", "A", "B", " three", "T", "hidden", "last"], "\(t)")
            m.undo(); await wait(); m.update(m.doc.blocks[1].id) { $0.collapsed = true }
            m.shift([m.doc.blocks[1].id], by: 1); check("collapsed toggle moves with its content", t == ["one two three", "last", "T", "hidden"], "\(t)")
            var c = Block(.page); c.ref = d.id
            m.change { $0.append(c) }
            m.apply("**New** text", to: AITarget(scope: .page, text: ""), replace: true); await wait()
            check("AI replace keeps page cards", m.doc.blocks.map(\.kind) == [.text, .page], "\(m.doc.blocks.map(\.kind))")
            m.commit()
        } else { check("second editor", false) }
        // A change made by another program while this app also saves something else.
        s.flush(); await wait(1.1)
        var outside = s.docs[p.id]!; outside.title = "Changed outside"; try? s.store?.save(outside)
        s.mutate(long.id) { $0.title = "Long 2" }; s.flush(); s.reloadChanged()
        check("outside change survives another save", s.docs[p.id]?.title == "Changed outside", s.docs[p.id]?.title ?? "")
        let coll = s.create(.collection, title: "Src", open: false), sub = s.create(title: "Item", parent: coll.id, open: false)
        check("unlinked subpage shows in the library", s.topLevel.contains { $0.id == sub.id })
        s.mutate(coll.id) { var i = CollectionItem(title: "Item"); i.docID = sub.id; $0.collection?.items = [i] }
        check("linked subpage doesn't", !s.topLevel.contains { $0.id == sub.id })
        let twin = s.duplicate(s.docs[coll.id]!)
        check("copied collection has its own pages", twin.collection?.items[0].docID != nil && twin.collection?.items[0].docID != sub.id)
        s.go(.doc(d.id)); await wait(0.5)

        // Every exporter, with an image and a table.
        let png = sample()
        var im = Block(.image, "Caption"); im.asset = try? s.store?.importAsset(png, ext: "png")
        s.mutate(d.id) { $0.blocks += [im] + MarkdownCodec.blocks(from: "| A | B |\n| --- | --- |\n| cellone | celltwo |\n\n```swift\nlet a = 1\n```\n\n---\n\n1. one\n2. two") }
        await wait(0.5)
        for f in ExportFormat.allCases {
            let u = out.appendingPathComponent("export." + f.ext)
            do {
                try Exporter.write(s.docs[d.id]!, f, to: u)
                var ok = true, note = ""
                if f == .pdf { let t = PDFDocument(url: u)?.string ?? ""; ok = t.contains("cellone") && t.contains("hello"); note = t }
                if f == .word { let t = (try? NSAttributedString(url: u, options: [:], documentAttributes: nil))?.string ?? ""; ok = t.contains("cellone"); note = t }
                check("export \(f.rawValue)", ok, note)
            } catch { check("export \(f.rawValue)", false, "\(error)") }
        }
        do { check("text recognition", try await OCR.text(s.store!.asset(im.asset!)!).contains("4271")) } catch { check("text recognition", false, "\(error)") }

        s.flush(); _ = try? s.store?.snapshot(s.docs[d.id]!, minInterval: 0)
        check("version history", s.store?.snapshots(d.id).isEmpty == false)
        for r in [Route.home, .tasks, .calendar, .templates, .trash] { s.go(r); await wait(0.3) }
        let board = s.create(.whiteboard, title: "Board"); await wait(0.4)
        s.mutate(board.id) { $0.board = [BoardItem(.sticky, x: 0, y: 0)] }; await wait(0.4)
        let col = s.create(.collection, title: "Coll"); await wait(0.4)
        s.mutate(col.id) { $0.collection?.items = [CollectionItem(title: "Bern")] }
        for l in CollectionLayout.allCases { s.mutate(col.id) { $0.collection?.layout = l }; await wait(0.3) }
        let day = s.openDaily(Date()); check("daily note is reused", s.openDaily(Date()).id == day.id)
        s.trash(d.id); check("trash", s.docs[d.id]?.trashedAt != nil); s.restore(d.id); check("restore", s.docs[d.id]?.trashedAt == nil)

        let count = s.docs.count, old = s.store!.root
        s.moveWorkspace(to: out.appendingPathComponent("B")); await wait(0.5)
        check("move workspace", s.store?.root.lastPathComponent == "B" && s.docs.count == count && !WorkspaceStore.isWorkspace(old), s.notice?.text ?? "")

    }

    /// Needs Ollama with a chat model that reads images and uses tools.
    static func models(_ s: AppState) async {
        let png = sample()
        await s.ai.refresh(); check("ollama connected", s.ai.status == .ready)
        if s.ai.status == .ready {
            do {
                let fixed = try await s.ai.complete(AIAction.writing[1].prompt, on: "We takes the train on friday.")
                check("fix grammar", fixed.contains("We take the train"), fixed); print("   ", fixed)
                let seen = try await s.ai.complete("What number is in this image? Answer with the number only.", on: "", images: [png]); check("read image", seen.contains("4271"), seen)
                let t = try await s.ai.suggestTitleAndTags(Doc(blocks: [Block(.text, "Buy flour, yeast and salt. Bake the sourdough on Sunday at 230 degrees.")])); check("title and tags", !t.title.isEmpty && !t.tags.isEmpty, "\(t)"); print("   ", t)
            } catch { check("model call", false, error.localizedDescription) }
            if s.ai.embedModel == nil { print("SKIP search by meaning: no embedding model") } else {
                let bread = s.create(title: "Sourdough", blocks: [Block(.text, "Mix flour, water and salt. Let the dough rise overnight and bake at 230 degrees.")], open: false)
                let tax = s.create(title: "Tax return 2026", blocks: [Block(.text, "Collect salary statement, pension receipts and bank interest for the canton.")], open: false)
                s.flush()
                func indexed(_ id: UUID, _ date: Date) -> Bool { (s.ai.index[id]?.modified ?? .distantPast) >= date.addingTimeInterval(-1) }
                for _ in 0..<60 where !(indexed(bread.id, bread.modified) && indexed(tax.id, tax.modified)) { await wait(0.25) }
                check("pages are indexed", s.ai.index[bread.id] != nil && s.ai.index[tax.id] != nil)
                let q = "how do I make a loaf"
                check("words alone don't find it", Search.keyword(q, in: s.live).isEmpty)
                var h = await s.ai.search(q); check("search by meaning finds it", h.first?.docID == bread.id, "\(h)")
                h = await s.ai.search("money I owe the government"); check("second meaning search", h.first?.docID == tax.id, "\(h)")
                h = await s.ai.search("football world cup results"); check("unrelated query finds nothing", h.isEmpty, "\(h.map { s.docs[$0.docID]?.title ?? "" })")
                h = await s.ai.search("salary canton"); check("words still work", h.first?.docID == tax.id, "\(h)")
                await wait(1.2)
                s.mutate(bread.id) { $0.title = "Bicycle"; $0.blocks = [Block(.text, "Pump the tyres, oil the chain and adjust the brakes.")] }
                let edited = s.docs[bread.id]!.modified; s.flush()
                for _ in 0..<60 where s.ai.index[bread.id]?.modified ?? .distantPast < edited.addingTimeInterval(-0.5) { await wait(0.25) }
                h = await s.ai.search("repairing my two-wheeler"); check("edited page is indexed again", h.first?.docID == bread.id, "\(h)")
                check("old text left the index", s.ai.index[bread.id]?.chunks.contains { $0.text.contains("flour") } == false)
                s.trash(tax.id); h = await s.ai.search("money I owe the government"); check("trashed page stays out", !h.contains { $0.docID == tax.id })
                check("index is saved", s.store?.loadIndex().contains { $0.docID == bread.id } == true)
            }
            s.go(.home)
            s.ai.ask("Create a page called Packing with three things to pack for a rainy hike, and add a task to dry the boots for 2027-01-04.")
            for _ in 0..<240 where s.ai.answering { await wait(0.5) }
            check("assistant creates page", s.live.contains { $0.title.contains("Packing") && $0.blocks.count >= 3 }, "\(s.ai.turns.map(\.text))")
            check("assistant adds dated task", s.tasks.contains { $0.info.schedule.map(Day.key) == "2027-01-04" }, "\(s.ai.turns.map(\.text))")
            for t in s.ai.turns { print("   ", t.role, t.text.prefix(160)) }
        }
    }
}
#endif
