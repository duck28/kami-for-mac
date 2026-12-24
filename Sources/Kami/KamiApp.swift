import KamiCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var watcher: NSObjectProtocol?
    func applicationWillFinishLaunching(_ n: Notification) {
        MainActor.assumeIsolated { Popups.install(); Appearance.apply() }
        watcher = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Appearance.apply() } }
    }
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate()
        MainActor.assumeIsolated { Updates.shared.apply() }
        #if DEBUG
        if let out = ProcessInfo.processInfo.environment["KAMI_SELFTEST"] { Task { @MainActor in await SelfTest.run(URL(fileURLWithPath: out)) } }
        #endif
    }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            AppState.shared.flush()
            return !AppState.shared.hasUnsaved || AppState.shared.confirmLoss("Quit and lose changes") ? .terminateNow : .terminateCancel
        }
    }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { AppState.shared.flush() } }
    func applicationDidBecomeActive(_ n: Notification) { MainActor.assumeIsolated { AppState.shared.reloadChanged() } }
    func applicationWillResignActive(_ n: Notification) { MainActor.assumeIsolated { AppState.shared.flush() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

@main
struct KamiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared
    @AppStorage(Pref.onboarded) private var onboarded = false

    private var openDoc: Doc? { if case .doc(let id) = state.route { return state.docs[id] }; return nil }

    /// No page can be made or opened: there is no workspace yet, or an event is being edited.
    private var locked: Bool { !onboarded || state.store == nil || state.event != nil }

    var body: some Scene {
        Window("Kami", id: "main") {
            RootView(state: state).tint(.indigoInk).frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Group {
                    Button("New Page") { state.create() }.keyboardShortcut("n")
                    Button("New Whiteboard") { state.create(.whiteboard) }.keyboardShortcut("n", modifiers: [.command, .option])
                    Button("New Collection") { state.create(.collection) }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("Today's Note") { state.go(.doc(state.openDaily(Date()).id)) }.keyboardShortcut("t")
                    Divider()
                    Button("Import Markdown…") { state.importMarkdown() }
                }.disabled(locked)
                Button("Open Obsidian Vault…") { state.pickVault() }.disabled(!onboarded || state.event != nil)
            }
            CommandGroup(replacing: .saveItem) { Button("Save Now") { state.flush() }.keyboardShortcut("s") }
            CommandGroup(replacing: .printItem) { Button("Print…") { state.flush(); if let d = openDoc { Exporter.printDoc(d) } }.keyboardShortcut("p").disabled(openDoc == nil) }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { undo(false) }.keyboardShortcut("z")
                Button("Redo") { undo(true) }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandMenu("Go") {
                Button("Search…") { state.showSearch = true }.keyboardShortcut("k").disabled(locked)
                Button("Back") { state.goBack() }.keyboardShortcut("[").disabled(locked || state.back.isEmpty)
                Button("Forward") { state.goForward() }.keyboardShortcut("]").disabled(locked || state.forward.isEmpty)
                Divider()
                Group {
                    Button("Library") { state.go(.home) }.keyboardShortcut("1")
                    Button("Calendar") { state.go(.calendar) }.keyboardShortcut("2")
                    Button("Tasks") { state.go(.tasks) }.keyboardShortcut("3")
                }.disabled(locked)
                Divider()
                Button("Assistant") { state.showAssistant.toggle() }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Focus Mode") { state.focusMode.toggle() }.keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandMenu("Format") {
                Button("Bold") { state.activeEditor?.format("**") }.keyboardShortcut("b")
                Button("Italic") { state.activeEditor?.format("*") }.keyboardShortcut("i")
                Button("Strikethrough") { state.activeEditor?.format("~~") }.keyboardShortcut("x", modifiers: [.command, .shift])
                Button("Highlight") { state.activeEditor?.format("==") }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Code") { state.activeEditor?.format("`") }.keyboardShortcut("e")
                Button("Link") { state.activeEditor?.addLink() }.keyboardShortcut("l")
                Divider()
                Button("Ask AI…") { state.activeEditor?.askAI() }.keyboardShortcut("j")
            }
        }
        Settings { SettingsView(state: state, ai: state.ai).tint(.indigoInk) }
    }

    /// Page edits have their own undo; other text fields keep the system one.
    private func undo(_ redo: Bool) {
        let r = NSApp.keyWindow?.firstResponder
        if let t = r as? NSTextView, !(t is BlockTextView) { redo ? t.undoManager?.redo() : t.undoManager?.undo(); return }
        if let e = state.activeEditor { redo ? e.redo() : e.undo() }
    }
}
