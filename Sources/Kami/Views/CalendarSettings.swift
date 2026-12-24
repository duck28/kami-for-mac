import KamiCore
import SwiftUI

struct CalendarSettings: View {
    @ObservedObject var state: AppState
    @ObservedObject private var hub = CalendarHub.shared
    @State private var id = ""
    @State private var secret = ""
    @State private var other = false
    @State private var leaving = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                KRow("Show events from") {
                    Segments("Show events from", selection: Binding(get: { hub.source }, set: { message = nil; leaving = false; hub.use($0) }), options: [Choice(.off, "Off"), Choice(.google, "Google"), Choice(.mac, "macOS Calendar")])
                }
                switch hub.source {
                case .off: caption("Kami can show your events next to your daily notes, and add, change or delete them. Tasks stay in Kami.")
                case .google: google
                case .mac: mac
                }
                if let m = message ?? hub.problem { Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.warn).fixedSize(horizontal: false, vertical: true) }
            }
            if !hub.calendars.isEmpty {
                KSection("Calendars to show") {
                    ForEach(hub.calendars) { c in
                        Toggle(isOn: Binding(get: { hub.shows(c) }, set: { hub.setShown(c, $0) })) {
                            HStack(spacing: 9) {
                                Circle().fill(Color(hex: c.colour)).frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.name)
                                    let sub = [c.account, c.editable ? nil : "Read only"].compactMap { $0 }.joined(separator: " · ")
                                    if !sub.isEmpty { Text(sub).font(.system(size: 12)).foregroundStyle(Ink.dim) }
                                }
                            }
                        }.toggleStyle(.kami)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).onAppear { hub.reload() }
            .onChange(of: hub.phase) { _, p in if p == .ready { id = ""; secret = ""; other = false } }
    }

    private func caption(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
    private var loading: some View { ProgressView().controlSize(.small) }

    // MARK: macOS

    @ViewBuilder private var mac: some View {
        switch hub.phase {
        case .noAccess:
            HStack {
                Text(hub.canAsk ? "Kami needs access to your calendars." : "Access is off. Allow full access in System Settings → Privacy & Security → Calendars."); Spacer()
                if hub.canAsk { Button("Allow access") { hub.askAccess() }.buttonStyle(.kPrimary) }
                else { Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!) }.buttonStyle(.kSoft) }
            }
        case .ready: Label("Connected to macOS Calendar", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.good)
        default: loading
        }
        caption("Shows every account that is set up in the Calendar app, such as iCloud, Google or Exchange. No sign-in in Kami is needed.")
    }

    // MARK: Google

    @ViewBuilder private var google: some View {
        if hub.connecting {
            HStack { loading; Text("Waiting for your browser"); Spacer(); Button("Cancel") { hub.cancelConnect() }.buttonStyle(.kSoft) }
        } else {
            switch hub.phase {
            case .signedOut where hub.known && !other:
                HStack {
                    Text("Not connected"); Spacer()
                    Button("Use another client") { other = true }.buttonStyle(.kQuiet)
                    Button("Connect") { message = nil; hub.connect() }.buttonStyle(.kPrimary)
                }
                caption("Your client ID and client secret are still in the Keychain.")
            case .signedOut: setup
            case .ready where leaving:
                Text("Disconnect from Google Calendar? Kami ends its access and also removes the client ID and client secret from the Keychain. Google may not show the secret again, so keep a copy if you want to connect later. Your events stay as they are.").fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Stay connected") { leaving = false }.buttonStyle(.kSoft)
                    Button("Disconnect") { leaving = false; other = false; Task { message = await hub.disconnect() } }.buttonStyle(.kDanger)
                }
            case .ready:
                HStack {
                    if hub.calendars.isEmpty { Text("Google Calendar") }
                    else { Label("Connected" + (hub.calendars.first(where: \.primary).map { " as " + $0.id } ?? ""), systemImage: "checkmark.circle.fill").foregroundStyle(Ink.good).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    if hub.problem != nil { Button("Try again") { message = nil; hub.reload(again: true) }.buttonStyle(.kQuiet).disabled(hub.loading) }
                    Button("Disconnect") { message = nil; leaving = true }.buttonStyle(.kSoft)
                }
                caption("Your events go directly between Google and this Mac. Kami keeps them in memory only and doesn't give them to the assistant.")
            default: loading
            }
        }
    }

    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 9) {
            step(1, "Open Google's setup page for personal use, signed in with the account whose calendar you want. Only this account will be able to connect.")
            step(2, "If Google asks for a project, choose Create a new project. Choose Desktop app, accept the terms of service and continue.")
            step(3, "Copy the client ID and secret right away, because Google shows the secret only once.")
            step(4, "Open the Google Calendar API page, choose the new project at the top (Google may have named it personal-mode-app), and click Enable.")
            HStack(spacing: 8) {
                Button("Open setup page") { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/auth/overview/personal")!) }
                Button("Open Calendar API page") { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com")!) }
            }.buttonStyle(.kSoft)
            caption("You can also use a Desktop app client from a project of your own. If that project is still in testing, Google ends the connection after 7 days.")
        }.padding(.vertical, 4)
        KRow("Client ID") { TextField("Client ID", text: $id, prompt: Text("")).hint("….apps.googleusercontent.com", id.isEmpty, label: "Client ID").kField().frame(width: 280) }
        KRow("Client secret") { SecureField("Client secret", text: $secret, prompt: Text("")).accessibilityLabel("Client secret").kField().frame(width: 280) }
        HStack {
            Spacer()
            if hub.known { Button("Back") { other = false; id = ""; secret = "" }.buttonStyle(.kQuiet) }
            Button("Connect") { message = nil; hub.connect(clean(id), clean(secret)) }.buttonStyle(.kPrimary).disabled(clean(id).isEmpty || clean(secret).isEmpty)
        }
        caption("Your browser opens and Google asks for your permission. Kami asks to see the list of your calendars and to view and edit events. The ID, the secret and the sign-in are kept in the Keychain on this Mac.")
    }
    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(n)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.indigoInk).frame(width: 18, height: 18).background(Circle().fill(Color.indigoInk.opacity(0.12)))
            Text(t).fixedSize(horizontal: false, vertical: true)
        }.font(.callout).accessibilityElement(children: .combine)
    }
}
