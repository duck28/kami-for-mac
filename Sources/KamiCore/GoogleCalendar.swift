import CryptoKit
import Foundation
import Network

// MARK: Events, shared by Google Calendar and the macOS calendar

public struct CalendarInfo: Identifiable, Equatable, Sendable {
    public let id: String, name: String
    /// Six hex digits.
    public let colour: String
    public let editable: Bool, primary: Bool
    /// Whether the calendar is shown until the user decides otherwise.
    public let shown: Bool
    /// The account it belongs to, if there can be several.
    public let account: String?
    /// The user may write to it, but private events of others stay hidden.
    let hidesPrivate: Bool
    public init(id: String, name: String, colour: String, editable: Bool, primary: Bool = false, shown: Bool = true, account: String? = nil, hidesPrivate: Bool = false) {
        self.id = id; self.name = name; self.colour = colour; self.editable = editable; self.primary = primary; self.shown = shown; self.account = account; self.hidesPrivate = hidesPrivate
    }
}

public struct CalendarEvent: Identifiable, Equatable, Sendable {
    public var id: String { calendarID + "/" + eventID }
    public var eventID: String, calendarID: String, title: String
    /// `end` is exclusive. All-day events run from midnight to midnight in the user's time zone.
    public var start: Date, end: Date, allDay: Bool
    public var place: String, notes: String, colour: String
    public var editable: Bool, recurring: Bool, declined: Bool
    /// Names or addresses, without the user.
    public var guests: [String]
    /// The notes hold formatting that is lost if they are changed here.
    public var formatted: Bool
    public var link: URL?
    public var etag: String?
    public init(eventID: String, calendarID: String, title: String, start: Date, end: Date, allDay: Bool = false, place: String = "", notes: String = "", colour: String = "3A5488",
                editable: Bool = true, recurring: Bool = false, declined: Bool = false, guests: [String] = [], formatted: Bool = false, link: URL? = nil, etag: String? = nil) {
        self.eventID = eventID; self.calendarID = calendarID; self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.place = place; self.notes = notes; self.colour = colour
        self.editable = editable; self.recurring = recurring; self.declined = declined; self.guests = guests; self.formatted = formatted; self.link = link; self.etag = etag
    }
    /// An event without a length still belongs to its start.
    public func overlaps(_ a: Date, _ b: Date) -> Bool { start < b && (end > a || (end <= start && start >= a)) }
}

extension Calendar {
    /// Whole days are counted from noon to noon, because some time zones skip midnight when daylight saving starts.
    private func noon(_ d: Date) -> Date { date(bySettingHour: 12, minute: 0, second: 0, of: d) ?? d }
    /// The first moment of the day `n` days after that of `d`.
    public func day(_ n: Int, from d: Date) -> Date { startOfDay(for: date(byAdding: .day, value: n, to: noon(d))!) }
    func days(from a: Date, to b: Date) -> Int { dateComponents([.day], from: noon(a), to: noon(b)).day! }
}

/// What the user can change about an event.
public struct EventDraft: Equatable, Sendable {
    /// For a new event this becomes Google's event ID, so a repeated request can't add it twice.
    public let id: String
    public var calendarID: String, title: String, start: Date, end: Date, allDay: Bool, place: String, notes: String

    public init(calendarID: String, title: String = "", start: Date, end: Date, allDay: Bool = false, place: String = "", notes: String = "") {
        id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        self.calendarID = calendarID; self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.place = place; self.notes = notes
    }
    public init(_ e: CalendarEvent) {
        id = e.eventID; calendarID = e.calendarID; title = e.title; start = e.start; end = e.end; allDay = e.allDay; place = e.place; notes = e.notes
    }
    public var valid: Bool { allDay ? end > start : end >= start }

    /// The last day of an all-day event, as people write it.
    public func lastDay(_ cal: Calendar = .current) -> Date { max(cal.startOfDay(for: start), cal.day(-1, from: end)) }
    public mutating func setLastDay(_ d: Date, _ cal: Calendar = .current) { end = cal.day(1, from: d) }
    /// Moves the end along, so the length stays.
    public mutating func setStart(_ d: Date, _ cal: Calendar = .current) {
        if allDay {
            let days = max(1, cal.days(from: start, to: end))
            start = cal.startOfDay(for: d); end = cal.day(days, from: start)
        } else { let length = max(0, end.timeIntervalSince(start)); start = d; end = d.addingTimeInterval(length) }
    }
    /// `hours` is the start and end from before the event became all-day. It returns to them, moved along if the days have changed since.
    public mutating func setAllDay(_ on: Bool, hours: (Date, Date)? = nil, _ cal: Calendar = .current) {
        guard on != allDay else { return }
        if on {
            let last = end > start ? end.addingTimeInterval(-1) : start
            start = cal.startOfDay(for: start); setLastDay(last, cal)
        } else {
            let last = lastDay(cal)
            if let (a, b) = hours {
                func moved(_ d: Date, _ from: Date, _ to: Date) -> Date { cal.date(byAdding: .day, value: cal.days(from: from, to: to), to: d)! }
                // An end at midnight belongs to the day before.
                start = moved(a, a, start); end = moved(b, b > a ? b.addingTimeInterval(-1) : b, last)
            } else {
                start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: start) ?? start; end = cal.date(bySettingHour: 10, minute: 0, second: 0, of: last) ?? last
            }
            if end < start { end = start.addingTimeInterval(3600) }
        }
        allDay = on
    }
    /// Puts the user's changes to `old` on top of a newer version of the event.
    public func rebased(from old: CalendarEvent, to new: CalendarEvent) -> EventDraft {
        let o = EventDraft(old)
        var d = EventDraft(new)
        if calendarID != o.calendarID { d.calendarID = calendarID }
        if title != o.title { d.title = title }
        if place != o.place { d.place = place }
        if notes != o.notes { d.notes = notes }
        if start != o.start || end != o.end || allDay != o.allDay { d.start = start; d.end = end; d.allDay = allDay }
        return d
    }
}

extension Date {
    /// Midnight of the same calendar date in another time zone.
    public func sameDay(from a: TimeZone, to b: TimeZone) -> Date { GoogleCalendarClient.day(GoogleCalendarClient.day(self, a), b) ?? self }
}

public enum CalendarError: LocalizedError, Equatable {
    case notConfigured, signedOut, expired, badClient, denied, blocked, timeout, noPort, missingScopes, conflict, gone, readOnly, offline, busy, keychain, lost, otherSource, noCalendar(String?), server(String)
    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Enter the client ID and client secret first."
        case .signedOut: return "Kami isn't connected to Google Calendar."
        case .expired: return "Google ended the connection. Connect again in Settings → Calendar."
        case .badClient: return "Google doesn't accept this client ID or client secret. Check both and try again."
        case .denied: return "Access wasn't given in the browser."
        case .blocked: return "The administrator of this Google account doesn't allow access for this app."
        case .timeout: return "The sign-in took too long. Try again."
        case .noPort: return "Kami couldn't wait for the answer from the browser. Try again."
        case .missingScopes: return "Kami needs both permissions: to see the list of your calendars, and to view and edit events. Connect again and tick both."
        case .conflict: return "This event was changed elsewhere in the meantime."
        case .gone: return "This event no longer exists."
        case .readOnly: return "This event can't be changed here."
        case .offline: return "Google Calendar can't be reached."
        case .busy: return "Google Calendar is busy. Try again in a few minutes."
        case .keychain: return "Kami couldn't use its entry in the Keychain."
        case .lost: return "Kami can't find this occurrence any more. It may have been moved or deleted elsewhere."
        case .otherSource: return "This event belongs to a calendar source that is no longer selected in Settings → Calendar. Nothing was changed."
        case .noCalendar(let n): return n.map { "The calendar “\($0)” can't be reached. You can hide it in Settings → Calendar." } ?? "The calendar of this event can't be reached. Check Settings → Calendar."
        case .server(let m): return "Google Calendar: \(m)"
        }
    }
}

// MARK: Sign-in

public struct GoogleSignIn: Sendable {
    /// The narrowest pair that lists the calendars and edits events in all of them.
    public static let scopes = ["https://www.googleapis.com/auth/calendar.calendarlist.readonly", "https://www.googleapis.com/auth/calendar.events"]
    public let verifier: String, state: String
    public init(verifier: String = random(), state: String = random()) { self.verifier = verifier; self.state = state }
    public var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    public func url(_ base: URL, clientID: String, redirect: String) -> URL {
        URL(string: base.absoluteString + "?" + form([("client_id", clientID), ("redirect_uri", redirect), ("response_type", "code"), ("scope", Self.scopes.joined(separator: " ")),
                                                      ("code_challenge", challenge), ("code_challenge_method", "S256"), ("state", state)]))!
    }
    /// 32 random bytes, as 43 characters.
    public static func random() -> String {
        var g = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }
    static func base64URL(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

func escaped(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? "" }
func form(_ p: [(String, String)]) -> String { p.map { escaped($0.0) + "=" + escaped($0.1) }.joined(separator: "&") }

/// Waits on 127.0.0.1 for the one answer that the browser brings back from Google.
public final class LoopbackServer: @unchecked Sendable {
    enum Answer: Equatable { case code(String), failed(CalendarError), ignore }

    private let q = DispatchQueue(label: "kami.loopback"), listener: NWListener, state: String
    // Only touched on q.
    private var starting: CheckedContinuation<UInt16, Error>?, waiting: CheckedContinuation<String, Error>?, outcome: Result<String, Error>?

    public init(state: String) throws {
        self.state = state
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: p)
    }

    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { c in
            q.async { [self] in
                starting = c
                listener.stateUpdateHandler = { [weak self] s in
                    guard let self, let c = self.starting else { return }
                    switch s {
                    case .ready: self.starting = nil; c.resume(returning: self.listener.port?.rawValue ?? 0)
                    case .failed, .cancelled: self.starting = nil; c.resume(throwing: CalendarError.noPort)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.start(queue: q)
            }
        }
    }

    public func code(timeout: Double) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                q.async { [self] in
                    if let outcome { return c.resume(with: outcome) }
                    waiting = c
                    q.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(CalendarError.timeout)) }
                }
            }
        } onCancel: { stop() }
    }
    public func stop() { q.async { self.finish(.failure(CancellationError())) } }

    private func finish(_ r: Result<String, Error>) {
        guard outcome == nil else { return }
        outcome = r; waiting?.resume(with: r); waiting = nil; listener.cancel()
    }
    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        // Browsers open spare connections and leave them idle.
        q.asyncAfter(deadline: .now() + 15) { c.cancel() }
        read(c, Data())
    }
    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, end, err in
            guard let self else { return c.cancel() }
            let all = got + (d ?? Data())
            guard all.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if end || err != nil || all.count > 32768 { c.cancel() } else { self.read(c, all) }
                return
            }
            let a = self.outcome == nil ? Self.parse(String(decoding: all, as: UTF8.self), state: self.state, port: self.listener.port?.rawValue ?? 0) : .ignore
            c.send(content: Self.page(a), completion: .contentProcessed { _ in c.cancel() })
            switch a {
            case .code(let s): self.finish(.success(s))
            case .failed(let e): self.finish(.failure(e))
            case .ignore: break
            }
        }
    }

    /// Anything without the right state is ignored, so another page or program can't end the sign-in.
    static func parse(_ request: String, state: String, port: UInt16) -> Answer {
        let lines = request.components(separatedBy: "\r\n"), first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, first[0] == "GET", first[2].hasPrefix("HTTP/1"), lines.dropFirst().contains(where: { $0.lowercased().replacingOccurrences(of: " ", with: "") == "host:127.0.0.1:\(port)" }),
              let u = URLComponents(string: String(first[1])), u.path == "/" else { return .ignore }
        func value(_ n: String) -> String? { let all = (u.queryItems ?? []).filter { $0.name == n }; return all.count == 1 ? all[0].value : nil }
        guard value("state") == state else { return .ignore }
        if let e = value("error") { return .failed(e == "access_denied" ? .denied : e == "admin_policy_enforced" ? .blocked : .server("the sign-in failed (\(e.prefix(60)))")) }
        guard let c = value("code"), !c.isEmpty else { return .ignore }
        return .code(c)
    }
    static func page(_ a: Answer) -> Data {
        let (status, text): (String, String)
        switch a {
        case .code: (status, text) = ("200 OK", "Kami received the answer from Google. You can close this tab and return to Kami.")
        case .failed: (status, text) = ("200 OK", "Kami wasn't connected. You can close this tab and return to Kami.")
        case .ignore: (status, text) = ("404 Not Found", "There is nothing here.")
        }
        let body = "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>Kami</title><style>body{font:17px/1.5 -apple-system,sans-serif;max-width:26em;margin:20vh auto;padding:0 1em;color-scheme:light dark}</style><p>\(text)</p></html>"
        return Data("HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n\(body)".utf8)
    }
}

// MARK: Client

public struct GoogleAccount: Codable, Equatable, Sendable {
    public var clientID: String, clientSecret: String, refreshToken: String?
    public init(clientID: String, clientSecret: String, refreshToken: String? = nil) { self.clientID = clientID; self.clientSecret = clientSecret; self.refreshToken = refreshToken }
}

/// Where the client secret and the refresh token live; the Keychain in the app. Nil means nothing is stored.
public protocol SecretStore: Sendable {
    func load() throws -> GoogleAccount?
    func save(_ a: GoogleAccount?) throws
}

public actor GoogleCalendarClient {
    public struct Hosts: Sendable {
        public var auth = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!, token = URL(string: "https://oauth2.googleapis.com/token")!
        public var revoke = URL(string: "https://oauth2.googleapis.com/revoke")!, api = URL(string: "https://www.googleapis.com/calendar/v3")!
        public init() {}
    }
    /// `known`: the client ID and secret are stored, but there is no sign-in.
    public enum Status: Sendable { case none, known, connected }

    private let store: SecretStore, session: URLSession, hosts: Hosts, pause: @Sendable (Double) async throws -> Void
    private var account: GoogleAccount?, loaded = false
    /// The store said no. Asking again can open a system dialog, so that waits until the user wants it.
    private var refused = false
    private var access: (value: String, until: Date)?
    private var refreshing: Task<String, Error>?
    /// Changes with every sign-in and sign-out, so a late refresh can't bring an old account back.
    private var epoch = 0
    private var palette: [String: String]?

    /// The default session writes neither tokens nor events to a disk cache.
    public init(store: SecretStore, session: URLSession = URLSession(configuration: .ephemeral), hosts: Hosts = Hosts(), pause: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.session = session; self.hosts = hosts; self.pause = pause
    }

    private func current() throws -> GoogleAccount? {
        if loaded { return account }
        if refused { throw CalendarError.keychain }
        do { account = try store.load(); loaded = true } catch { refused = true; throw error }
        return account
    }
    private func keep(_ a: GoogleAccount?) throws {
        do { try store.save(a) } catch { refused = true; throw error }
        account = a; loaded = true
    }
    /// After a refresh the account counts even if the store refuses it, or every refresh would ask again.
    private func hold(_ a: GoogleAccount) { account = a; loaded = true; try? store.save(a) }
    private func reset() { epoch += 1; access = nil; refreshing = nil; palette = nil }

    /// `again` asks a store that refused before; only for something the user just did.
    public func status(again: Bool = false) throws -> Status {
        if again { refused = false }
        guard let a = try current() else { return .none }
        return a.refreshToken == nil ? .known : .connected
    }

    /// Without an ID and secret, the stored ones are used again. `open` shows a URL in the user's browser.
    public func signIn(clientID: String? = nil, clientSecret: String? = nil, timeout: Double = 300, open: @Sendable (URL) async -> Void) async throws {
        refused = false
        let old = clientID == nil || clientSecret == nil ? try current() : nil
        guard let id = clientID ?? old?.clientID, let secret = clientSecret ?? old?.clientSecret, !id.isEmpty, !secret.isEmpty else { throw CalendarError.notConfigured }
        let flow = GoogleSignIn(), server = try LoopbackServer(state: flow.state)
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(try await server.start())"
        await open(flow.url(hosts.auth, clientID: id, redirect: redirect))
        let code = try await server.code(timeout: timeout)
        try await exchange(code, verifier: flow.verifier, redirect: redirect, GoogleAccount(clientID: id, clientSecret: secret))
    }

    private struct Tokens: Decodable { let access_token: String; let expires_in: Double?; let refresh_token: String?; let scope: String? }

    func exchange(_ code: String, verifier: String, redirect: String, _ a: GoogleAccount) async throws {
        // Not repeated on errors: a code works once.
        let t = try await tokens([("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier), ("redirect_uri", redirect), ("client_id", a.clientID), ("client_secret", a.clientSecret)], repeats: false)
        // People can untick single permissions on Google's page.
        let given = Set((t.scope ?? "").split(separator: " ").map(String.init))
        guard let r = t.refresh_token, given.isSuperset(of: GoogleSignIn.scopes), !Task.isCancelled else {
            let cancelled = Task.isCancelled, used = t.refresh_token ?? t.access_token
            _ = await Task { await self.revoke(used) }.value
            throw cancelled ? CancellationError() : t.refresh_token == nil ? CalendarError.server("the sign-in can't be renewed. Try again.") : CalendarError.missingScopes
        }
        var a = a; a.refreshToken = r
        do { try keep(a) } catch { _ = await revoke(r); throw error }
        reset()
        access = (t.access_token, Date().addingTimeInterval(t.expires_in ?? 3600))
    }

    /// Forgets everything here first, then ends the access at Google. False if Google couldn't be told.
    public func disconnect() async throws -> Bool {
        refused = false
        let old: GoogleAccount?, unread: Bool
        do { old = try current(); unread = false } catch { old = nil; unread = true }
        reset()
        let failed: Error?
        do { try keep(nil); failed = nil } catch { failed = error; account = nil; loaded = true }
        var told = !unread
        if let t = old?.refreshToken { told = await revoke(t) }
        if let failed { throw failed }
        return told
    }
    private func revoke(_ token: String) async -> Bool {
        guard let (d, r) = try? await fetch(post(hosts.revoke, [("token", token)]), repeats: true) else { return false }
        // Google answers 400 invalid_token if the access has already ended.
        return r.statusCode == 200 || (r.statusCode == 400 && Failure(d).code == "invalid_token")
    }

    private func post(_ u: URL, _ p: [(String, String)]) -> URLRequest {
        var r = URLRequest(url: u, timeoutInterval: 30)
        r.httpMethod = "POST"; r.httpBody = Data(form(p).utf8); r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return r
    }
    private func tokens(_ p: [(String, String)], repeats: Bool) async throws -> Tokens {
        let (d, r) = try await fetch(post(hosts.token, p), repeats: repeats)
        guard r.statusCode == 200 else {
            let f = Failure(d)
            switch f.code {
            case "invalid_grant": throw CalendarError.expired
            case "invalid_client", "unauthorized_client": throw CalendarError.badClient
            case "admin_policy_enforced": throw CalendarError.blocked
            default: throw r.statusCode == 429 || r.statusCode >= 500 ? CalendarError.busy : CalendarError.server(f.message)
            }
        }
        do { return try JSONDecoder().decode(Tokens.self, from: d) } catch { throw CalendarError.server("unexpected answer") }
    }

    private func token() async throws -> String {
        if let a = access, a.until > Date().addingTimeInterval(60) { return a.value }
        if let r = refreshing { return try await r.value }
        guard let a = try current(), let r = a.refreshToken else { throw CalendarError.signedOut }
        let e = epoch, t = Task { try await self.renew(a, r, e) }
        refreshing = t
        defer { if epoch == e { refreshing = nil } }
        return try await t.value
    }
    private func renew(_ a: GoogleAccount, _ refresh: String, _ e: Int) async throws -> String {
        do {
            let t = try await tokens([("grant_type", "refresh_token"), ("refresh_token", refresh), ("client_id", a.clientID), ("client_secret", a.clientSecret)], repeats: true)
            guard epoch == e else { throw CalendarError.signedOut }
            if let n = t.refresh_token, n != refresh { var b = a; b.refreshToken = n; hold(b) }
            access = (t.access_token, Date().addingTimeInterval(t.expires_in ?? 3600))
            return t.access_token
        } catch CalendarError.expired {
            guard epoch == e else { throw CalendarError.signedOut }
            // The ID and secret stay, so connecting again takes one click.
            var b = a; b.refreshToken = nil
            reset(); hold(b)
            throw CalendarError.expired
        }
    }

    // MARK: Requests

    private struct Failure {
        var code = "", reason = "", message = "unexpected answer"
        init(_ d: Data) {
            guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
            if let c = o["error"] as? String { code = c; message = o["error_description"] as? String ?? c }
            if let e = o["error"] as? [String: Any] { message = e["message"] as? String ?? message; reason = ((e["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? "" }
        }
        var limited: Bool { reason == "rateLimitExceeded" || reason == "userRateLimitExceeded" }
    }

    /// Waits and repeats while Google is busy: 4 tries, about 7 seconds.
    private func fetch(_ r: URLRequest, repeats: Bool) async throws -> (Data, HTTPURLResponse) {
        var n = 0
        while true {
            let d: Data, resp: URLResponse
            do { (d, resp) = try await session.data(for: r) }
            catch let e as URLError { throw e.code == .cancelled ? CancellationError() : CalendarError.offline }
            guard let h = resp as? HTTPURLResponse else { throw CalendarError.server("unexpected answer") }
            let busy = h.statusCode == 429 || h.statusCode >= 500 || (h.statusCode == 403 && Failure(d).limited)
            guard busy, repeats, n < 3 else { return (d, h) }
            let asked = h.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
            try await pause(min(max(asked, pow(2, Double(n)) + .random(in: 0..<0.5)), 30))
            n += 1
        }
    }

    private func send(_ method: String, _ path: [String], _ query: [(String, String)] = [], body: [String: JSONValue]? = nil, etag: String? = nil) async throws -> Data {
        var renewed = false
        while true {
            let t = try await token()
            var r = URLRequest(url: URL(string: hosts.api.absoluteString + path.map { "/" + escaped($0) }.joined() + (query.isEmpty ? "" : "?" + form(query)))!, timeoutInterval: 30)
            r.httpMethod = method
            r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
            if let etag { r.setValue(etag, forHTTPHeaderField: "If-Match") }
            if let body { r.httpBody = try JSONEncoder().encode(body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (d, h) = try await fetch(r, repeats: true)
            let f = Failure(d)
            switch h.statusCode {
            case 200..<300: return d
            case 401 where !renewed:
                renewed = true
                // Another request may have renewed it already.
                if access?.value == t { access = nil }
            case 401: throw CalendarError.server("the access was refused. Disconnect in Settings → Calendar, then connect again.")
            case 404, 410: throw CalendarError.gone
            case 409: throw Taken()
            case 412: throw CalendarError.conflict
            case 429, 500...: throw CalendarError.busy
            case 403 where f.limited: throw CalendarError.busy
            case 403 where f.reason == "forbiddenForNonOrganizer": throw CalendarError.readOnly
            default: throw CalendarError.server(f.message)
            }
        }
    }
    private struct Taken: Error {}
    private func decode<T: Decodable>(_ d: Data) throws -> T { do { return try JSONDecoder().decode(T.self, from: d) } catch { throw CalendarError.server("unexpected answer") } }

    private struct Page<T: Decodable>: Decodable { let items: [T]?; let nextPageToken: String? }
    private func pages<T: Decodable>(_ path: [String], _ query: [(String, String)]) async throws -> [T] {
        var out: [T] = [], next: String?
        repeat {
            let p: Page<T> = try decode(try await send("GET", path, query + (next.map { [("pageToken", $0)] } ?? [])))
            out += p.items ?? []; next = p.nextPageToken
        } while next != nil
        return out
    }

    // MARK: Calendars and events

    private struct RawCalendar: Decodable { let id: String; let summary, summaryOverride, backgroundColor, accessRole: String?; let selected, primary, deleted: Bool? }
    static func colour(_ s: String?) -> String? { let h = (s ?? "").replacingOccurrences(of: "#", with: ""); return h.count == 6 && UInt32(h, radix: 16) != nil ? h : nil }

    public func calendars() async throws -> [CalendarInfo] {
        let raw: [RawCalendar] = try await pages(["users", "me", "calendarList"], [("maxResults", "250")])
        return raw.filter { $0.deleted != true }.map { c in
            CalendarInfo(id: c.id, name: c.summaryOverride ?? c.summary ?? c.id, colour: Self.colour(c.backgroundColor) ?? "3A5488", editable: ["owner", "writer", "writerWithoutPrivateAccess"].contains(c.accessRole),
                         primary: c.primary == true, shown: c.selected == true || c.primary == true, hidesPrivate: c.accessRole == "writerWithoutPrivateAccess")
        }.sorted { ($0.primary ? 0 : 1, $0.name.lowercased()) < ($1.primary ? 0 : 1, $1.name.lowercased()) }
    }

    struct Raw: Decodable {
        struct When: Decodable { let date, dateTime: String? }
        struct Person: Decodable { let email, displayName, responseStatus: String?; let `self`, resource: Bool? }
        let id: String?, status, summary, location, description, colorId, recurringEventId, eventType, visibility, etag, htmlLink: String?
        let start, end: When?
        let attendees: [Person]?, organizer: Person?
        let locked, guestsCanModify: Bool?
    }
    private struct Colours: Decodable { struct C: Decodable { let background: String? }; let event: [String: C]? }

    private func colours() async -> [String: String] {
        if let palette { return palette }
        guard let d = try? await send("GET", ["colors"]), let c = try? JSONDecoder().decode(Colours.self, from: d) else { return [:] }
        let p = (c.event ?? [:]).compactMapValues { Self.colour($0.background) }
        palette = p
        return p
    }

    /// Repeating events arrive as single occurrences.
    public func events(_ c: CalendarInfo, from a: Date, to b: Date, zone: TimeZone = .current) async throws -> [CalendarEvent] {
        // All-day events follow the calendar's own time zone at Google, so ask for a day more on both sides.
        let raw: [Raw]
        do {
            raw = try await pages(["calendars", c.id, "events"], [("singleEvents", "true"), ("orderBy", "startTime"), ("maxResults", "2500"), ("timeZone", zone.identifier),
                                                                  ("timeMin", Self.stamp(a.addingTimeInterval(-86400))), ("timeMax", Self.stamp(b.addingTimeInterval(86400)))])
        } catch CalendarError.gone { throw CalendarError.noCalendar(c.name) }
        let p = raw.contains { $0.colorId != nil } ? await colours() : [:]
        return raw.compactMap { Self.event($0, c, p, zone) }.filter { $0.overlaps(a, b) }
    }
    public func event(_ id: String, in c: CalendarInfo, zone: TimeZone = .current) async throws -> CalendarEvent { try await read(try await send("GET", ["calendars", c.id, "events", id], [("timeZone", zone.identifier)]), c, zone) }

    private func read(_ d: Data, _ c: CalendarInfo, _ zone: TimeZone) async throws -> CalendarEvent {
        let r: Raw = try decode(d)
        guard r.status != "cancelled" else { throw CalendarError.gone }
        guard let e = Self.event(r, c, r.colorId == nil ? [:] : await colours(), zone) else { throw CalendarError.server("unexpected answer") }
        return e
    }

    /// Guests are never told; the editor says so.
    private static let quiet = ("sendUpdates", "none")

    public func insert(_ d: EventDraft, in c: CalendarInfo, zone: TimeZone = .current) async throws -> CalendarEvent {
        var body: [String: JSONValue] = ["id": .string(d.id), "summary": .string(d.title), "start": Self.when(d.start, d, nil, zone), "end": Self.when(d.end, d, nil, zone)]
        if !d.place.isEmpty { body["location"] = .string(d.place) }
        if !d.notes.isEmpty { body["description"] = .string(Self.rich(d.notes)) }
        do { return try await read(try await send("POST", ["calendars", c.id, "events"], [Self.quiet], body: body), c, zone) }
        catch CalendarError.gone { throw CalendarError.noCalendar(c.name) }
        catch is Taken {
            // An earlier try did arrive, only its answer got lost.
            return try await update(try await event(d.id, in: c, zone: zone), d, in: c, zone: zone)
        }
    }

    /// Sends only what changed. `target` is the calendar to move the event to.
    public func update(_ e: CalendarEvent, _ d: EventDraft, in c: CalendarInfo, target: CalendarInfo? = nil, zone: TimeZone = .current) async throws -> CalendarEvent {
        guard e.editable else { throw CalendarError.readOnly }
        var e = e
        let body = Self.changes(e, d, zone), to = target.flatMap { $0.id == c.id ? nil : $0 }
        // The answer to an earlier try can get lost after Google made the change. A repeat then looks like a conflict or a missing event, so check whether the wish is already fulfilled.
        do {
            if !body.isEmpty {
                do { e = try await read(try await send("PATCH", ["calendars", c.id, "events", e.eventID], [Self.quiet], body: body, etag: e.etag), c, zone) }
                catch CalendarError.conflict {
                    e = try await event(e.eventID, in: c, zone: zone)
                    guard Self.changes(e, d, zone).isEmpty else { throw CalendarError.conflict }
                }
            }
            if let to { e = try await read(try await send("POST", ["calendars", c.id, "events", e.eventID, "move"], [("destination", to.id), Self.quiet]), to, zone) }
            return e
        } catch CalendarError.gone {
            guard let to else { throw CalendarError.gone }
            let there = try await event(e.eventID, in: to, zone: zone)
            guard Self.changes(there, d, zone).isEmpty else { throw CalendarError.gone }
            return there
        }
    }

    public func delete(_ e: CalendarEvent) async throws {
        guard e.editable else { throw CalendarError.readOnly }
        do { _ = try await send("DELETE", ["calendars", e.calendarID, "events", e.eventID], [Self.quiet], etag: e.etag) } catch CalendarError.gone {}
    }

    // MARK: Conversion

    private static let iso = ISO8601DateFormatter()
    private static let isoFraction: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions.insert(.withFractionalSeconds); return f }()
    static func stamp(_ d: Date) -> String { iso.string(from: d) }
    private static func gregorian(_ z: TimeZone) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = z; return c }
    static func day(_ s: String, _ zone: TimeZone) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        let c = gregorian(zone)
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])).map { c.startOfDay(for: $0) }
    }
    static func day(_ d: Date, _ zone: TimeZone) -> String { let c = gregorian(zone).dateComponents([.year, .month, .day], from: d); return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) }

    static func event(_ r: Raw, _ c: CalendarInfo, _ palette: [String: String], _ zone: TimeZone) -> CalendarEvent? {
        func date(_ w: Raw.When?) -> Date? { w?.dateTime.flatMap { iso.date(from: $0) ?? isoFraction.date(from: $0) } ?? w?.date.flatMap { day($0, zone) } }
        guard let id = r.id, r.status != "cancelled", let start = date(r.start) else { return nil }
        let me = r.attendees?.first { $0.`self` == true }, raw = r.description ?? "", notes = plain(raw)
        // A private event of someone else comes without a title.
        let hidden = r.summary == nil && (!c.editable || (c.hidesPrivate && r.visibility == "private"))
        let mine = r.organizer == nil || r.organizer?.`self` == true || r.guestsCanModify == true
        let link = r.htmlLink.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return CalendarEvent(eventID: id, calendarID: c.id, title: r.summary ?? (hidden ? "Busy" : ""), start: start, end: max(start, date(r.end) ?? start), allDay: r.start?.dateTime == nil,
                             place: r.location ?? "", notes: notes, colour: r.colorId.flatMap { palette[$0] } ?? c.colour,
                             editable: c.editable && !hidden && mine && r.locked != true && (r.eventType ?? "default") == "default", recurring: r.recurringEventId != nil, declined: me?.responseStatus == "declined",
                             guests: (r.attendees ?? []).filter { $0.`self` != true && $0.resource != true }.compactMap { $0.displayName ?? $0.email }, formatted: raw.range(of: tag, options: .regularExpression) != nil, link: link, etag: r.etag)
    }

    private static func when(_ d: Date, _ draft: EventDraft, _ old: CalendarEvent?, _ zone: TimeZone) -> JSONValue {
        if draft.allDay { return .object(["date": .string(day(d, zone))].merging(old.map { !$0.allDay } == true ? ["dateTime": .null, "timeZone": .null] : [:]) { a, _ in a }) }
        // An event that already has a time keeps its own time zone.
        var o: [String: JSONValue] = ["dateTime": .string(stamp(d))]
        if old?.allDay != false { o["timeZone"] = .string(zone.identifier) }
        if old?.allDay == true { o["date"] = .null }
        return .object(o)
    }
    static func changes(_ e: CalendarEvent, _ d: EventDraft, _ zone: TimeZone) -> [String: JSONValue] {
        var b: [String: JSONValue] = [:]
        if d.title != e.title { b["summary"] = .string(d.title) }
        if d.place != e.place { b["location"] = .string(d.place) }
        if d.notes != e.notes { b["description"] = .string(rich(d.notes)) }
        if d.start != e.start || d.allDay != e.allDay { b["start"] = when(d.start, d, e, zone) }
        if d.end != e.end || d.allDay != e.allDay { b["end"] = when(d.end, d, e, zone) }
        return b
    }

    private static let attributes = #"(\s+[\w:-]+\s*=\s*("[^"]*"|'[^']*'|[^\s"'<>]+))*\s*"#
    private static let tag = "(?i)</?(a|b|i|u|s|em|strong|br|p|div|span|ul|ol|li|h[1-6]|blockquote|pre|code|font|html-blob)" + attributes + "/?>"
    /// The way back from `plain`: Google reads notes as HTML, so text that looks like it has to be escaped. Other text stays as it is.
    static func rich(_ s: String) -> String {
        guard s.range(of: "(?i)<[/!?a-z]|&#?\\w+;", options: .regularExpression) != nil else { return s }
        return [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    /// Google keeps formatted notes as HTML. Only known tags are removed, so "a < b" and "<b and c>" stay.
    static func plain(_ s: String) -> String {
        func swap(_ s: String, _ p: String, _ to: String) -> String { s.replacingOccurrences(of: "(?is)" + p, with: to, options: .regularExpression) }
        var t = s
        if t.range(of: tag, options: .regularExpression) != nil {
            t = swap(t, "<a\\s[^>]*href=\"([^\"]*)\"[^>]*>\\s*\\1\\s*</a>", "$1")
            t = swap(t, "<a\\s[^>]*href=\"([^\"]*)\"[^>]*>(.*?)</a>", "$2 ($1)")
            t = swap(t, "<li" + attributes + ">", "- ")
            t = swap(t, "<br\\s*/?>|</(p|div|li|h[1-6]|blockquote|pre|ul|ol)>", "\n")
            t = swap(t, tag, "")
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t
    }
}
