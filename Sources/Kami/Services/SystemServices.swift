import KamiCore
import SwiftUI
import UserNotifications
import Vision

enum Reminders {
    /// Notifications need a real app bundle; a bare binary would crash.
    static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    static func allow() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in sync(AppState.shared.tasks) }
        }
    }

    @MainActor static func sync(_ tasks: [TaskRef]) {
        guard available else { return }
        let due = tasks.filter { ($0.info.state == .todo || $0.info.state == .doing) && ($0.info.reminder ?? .distantPast) > Date() }
            .sorted { $0.info.reminder! < $1.info.reminder! }.prefix(60)
        let c = UNUserNotificationCenter.current()
        c.removeAllPendingNotificationRequests()
        for t in due {
            let n = UNMutableNotificationContent()
            n.title = InlineMarkdown.plain(t.block.text); n.body = t.doc.displayTitle; n.sound = .default
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: t.info.reminder!)
            c.add(UNNotificationRequest(identifier: t.block.id.uuidString, content: n, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }
}

enum OCR {
    /// Reads text in an image with Apple's on-device recognition.
    static func text(_ url: URL) async throws -> String {
        try await Task.detached {
            let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(url: url).perform([r])
            return (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }
}
