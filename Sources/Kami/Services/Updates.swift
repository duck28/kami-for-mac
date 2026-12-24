import AppKit
import KamiCore
import SwiftUI

/// Looks for a newer Kami on GitHub. Nothing is asked until the user turns it on or presses the button.
@MainActor final class Updates: ObservableObject {
    enum Status: Equatable { case idle, checking, current, available(Release), failed(String) }
    static let shared = Updates()
    static let project = "duck28/kami-for-mac"
    static var installed: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    @Published private(set) var status = Status.idle
    private var timer: Task<Void, Never>?

    /// Starts or stops the regular check, as set in the preferences.
    func apply() {
        guard UserDefaults.standard.bool(forKey: Pref.updates) else { timer?.cancel(); timer = nil; return }
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                // The last answer counts across starts. Without a connection, the next try is an hour later.
                let wait = Self.wait
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)); continue }
                await self?.check(quietly: true)
                if Self.wait == 0 { try? await Task.sleep(for: .seconds(3600)) }
            }
        }
    }
    /// Seconds until the next check is due.
    private static var wait: Double {
        let since = Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: Pref.lastUpdateCheck)
        return since < 0 ? 0 : max(0, 12 * 3600 - since)
    }
    func check(quietly: Bool = false) async {
        guard status != .checking else { return }
        let before = status
        if !quietly { status = .checking }
        var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.project)/releases/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept"); r.setValue("Kami", forHTTPHeaderField: "User-Agent")
        do {
            let (data, answer) = try await URLSession(configuration: .ephemeral).data(for: r)
            // 404: nothing is published yet. Anything else but 200 is a fault or a limit, and is tried again sooner.
            let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 || code == 404 else { if !quietly { status = .failed("GitHub didn't answer the request. Try again later.") }; return }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Pref.lastUpdateCheck)
            guard code == 200, let found = Release(github: data, project: Self.project) else {
                if !quietly { status = .failed("GitHub has no version to compare with. Try again later.") }
                return
            }
            guard let mine = Version(Self.installed), found.version > mine else { status = .current; return }
            status = .available(found)
            if quietly, before != status { AppState.shared.say("Kami \(found.version) is available. Settings → Appearance has the download.") }
        } catch { if !quietly { status = .failed("GitHub couldn't be reached.") } }
    }
}

struct UpdateSettings: View {
    @ObservedObject private var updates = Updates.shared
    var body: some View {
        KRow("Version", note: note) {
            HStack(spacing: 8) {
                Text(Updates.installed).foregroundStyle(Ink.dim)
                if case .available(let r) = updates.status {
                    Button("What's new") { NSWorkspace.shared.open(r.page) }.buttonStyle(.kSoft)
                    Button("Download \(r.version.description)") { NSWorkspace.shared.open(r.download) }.buttonStyle(.kPrimary)
                } else { Button("Check now") { Task { await updates.check() } }.buttonStyle(.kSoft).disabled(updates.status == .checking) }
            }
        }
        UpdateToggle()
    }
    private var note: String? {
        switch updates.status {
        case .idle: return nil
        case .checking: return "Asking GitHub…"
        case .current: return "This is the newest version."
        case .available(let r): return "Kami \(r.version) is available."
        case .failed(let m): return m
        }
    }
}

struct UpdateToggle: View {
    @AppStorage(Pref.updates) private var on = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Check for new versions", isOn: $on).toggleStyle(.kami).frame(minHeight: Ink.height)
            Text("Asks GitHub up to twice a day which version is the newest. Nothing about you or your notes is sent.").font(.caption).foregroundStyle(Ink.dim)
        }.onChange(of: on) { Updates.shared.apply() }
    }
}
