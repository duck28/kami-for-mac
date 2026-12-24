import Foundation
import Testing
@testable import KamiCore

/// Answers requests without a network. Every test uses its own host name.
private final class Stub: URLProtocol, @unchecked Sendable {
    struct Answer { var status = 200, body = "{}", headers: [String: String] = [:], delay = 0.0 }
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: (URLRequest, String) -> Answer] = [:]
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open(); var b = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&b, maxLength: 4096), n > 0 { body.append(b, count: n) }
            s.close()
        }
        guard let h = Self.lock.withLock({ Self.handlers[request.url!.host!] }) else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let a = h(request, String(decoding: body, as: UTF8.self))
        if a.delay > 0 { Thread.sleep(forTimeInterval: a.delay) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: a.status, httpVersion: nil, headerFields: a.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(a.body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Memory: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: GoogleAccount?, asked = 0, no = false
    init(_ v: GoogleAccount?) { value = v }
    /// How often it was read or written, and whether it says no.
    var asks: Int { lock.withLock { asked } }
    func refuse(_ on: Bool) { lock.withLock { no = on } }
    func load() throws -> GoogleAccount? { try lock.withLock { asked += 1; if no { throw CalendarError.keychain }; return value } }
    func save(_ a: GoogleAccount?) throws { try lock.withLock { asked += 1; if no { throw CalendarError.keychain }; value = a } }
}

private final class Rig: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(URLRequest, String)] = [], waits: [Double] = []
    let store: Memory
    private(set) var client: GoogleCalendarClient!
    var api: [(URLRequest, String)] { lock.withLock { log.filter { $0.0.url!.path.hasPrefix("/v3") } } }
    var auth: [(URLRequest, String)] { lock.withLock { log.filter { !$0.0.url!.path.hasPrefix("/v3") } } }
    var pauses: [Double] { lock.withLock { waits } }

    /// The handler gets the request, its body and how many requests came before it to the same path.
    init(refresh: String? = "R1", _ answer: @escaping (URLRequest, String, Int) -> Stub.Answer) {
        let host = UUID().uuidString.lowercased() + ".test"
        store = Memory(GoogleAccount(clientID: "id", clientSecret: "secret", refreshToken: refresh))
        var h = GoogleCalendarClient.Hosts()
        h.auth = URL(string: "https://\(host)/auth")!; h.token = URL(string: "https://\(host)/token")!; h.revoke = URL(string: "https://\(host)/revoke")!; h.api = URL(string: "https://\(host)/v3")!
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [Stub.self]
        client = GoogleCalendarClient(store: store, session: URLSession(configuration: c), hosts: h) { [weak self] s in self?.lock.withLock { self?.waits.append(s) } }
        Stub.lock.withLock {
            Stub.handlers[host] = { [weak self] r, b in
                guard let self else { return Stub.Answer(status: 500) }
                let n = self.lock.withLock { () -> Int in let n = self.log.filter { $0.0.url!.path == r.url!.path }.count; self.log.append((r, b)); return n }
                return answer(r, b, n)
            }
        }
    }
}

private let token = Stub.Answer(body: #"{"access_token":"A1","expires_in":3600,"token_type":"Bearer"}"#)
private let work = CalendarInfo(id: "work#1@group.calendar.google.com", name: "Work", colour: "0088AA", editable: true)
private let zurich = TimeZone(identifier: "Europe/Zurich")!
private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
private func json(_ s: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:] }
private func fields(_ s: String) -> [String: String] { Dictionary(uniqueKeysWithValues: (URLComponents(string: "?" + s)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) }
private func error(_ f: () async throws -> Void) async -> CalendarError? { do { try await f(); return nil } catch { return error as? CalendarError } }
private func timed(_ id: String, etag: String = "\\\"1\\\"") -> String { #"{"id":"\#(id)","etag":"\#(etag)","summary":"Meet","start":{"dateTime":"2026-12-24T09:00:00+01:00"},"end":{"dateTime":"2026-12-24T10:00:00+01:00"}}"# }
private func sample(etag: String? = "\"1\"") -> CalendarEvent {
    CalendarEvent(eventID: "e1", calendarID: work.id, title: "Meet", start: date("2026-12-24T08:00:00Z"), end: date("2026-12-24T09:00:00Z"), place: "Bern", notes: "Bring tea", etag: etag)
}

@Suite struct GoogleSignInTests {
    @Test func pkceVector() {
        // The example of RFC 7636, appendix B.
        #expect(GoogleSignIn(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk").challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let a = GoogleSignIn()
        #expect(a.verifier.count == 43 && a.verifier != a.state && a.verifier != GoogleSignIn().verifier)
    }
    @Test func address() {
        let f = GoogleSignIn(verifier: "v", state: "s"), u = f.url(URL(string: "https://a.test/auth")!, clientID: "id", redirect: "http://127.0.0.1:5000")
        let q = fields(u.query(percentEncoded: true)!)
        #expect(q == ["client_id": "id", "redirect_uri": "http://127.0.0.1:5000", "response_type": "code", "state": "s", "code_challenge": f.challenge, "code_challenge_method": "S256",
                      "scope": "https://www.googleapis.com/auth/calendar.calendarlist.readonly https://www.googleapis.com/auth/calendar.events"])
        #expect(!u.absoluteString.contains("+"))
    }
    private func parse(_ line: String, host: String = "127.0.0.1:5000") -> LoopbackServer.Answer { LoopbackServer.parse("\(line)\r\nHost: \(host)\r\nAccept: */*\r\n\r\n", state: "s", port: 5000) }
    @Test func requestParser() {
        #expect(parse("GET /?state=s&code=4%2F0Ab&scope=x HTTP/1.1") == .code("4/0Ab"))
        #expect(parse("GET /?error=access_denied&state=s HTTP/1.1") == .failed(.denied))
        #expect(parse("GET /?error=admin_policy_enforced&state=s HTTP/1.1") == .failed(.blocked))
        for l in ["GET /?state=wrong&code=c HTTP/1.1", "GET /?code=c HTTP/1.1", "GET /?error=access_denied HTTP/1.1", "GET /favicon.ico HTTP/1.1", "POST /?state=s&code=c HTTP/1.1",
                  "GET /?state=s&state=s&code=c HTTP/1.1", "GET /?state=s&code= HTTP/1.1", "GET /x?state=s&code=c HTTP/1.1", "", "nonsense"] { #expect(parse(l) == .ignore, "\(l)") }
        #expect(parse("GET /?state=s&code=c HTTP/1.1", host: "evil.test:5000") == .ignore)
    }
    /// Stays on this Mac: the test plays the browser and calls 127.0.0.1.
    @Test func wholeSignIn() async throws {
        let rig = Rig(refresh: nil) { r, _, _ in
            r.url!.path == "/token" ? Stub.Answer(body: #"{"access_token":"A1","expires_in":3600,"refresh_token":"R9","scope":"\#(GoogleSignIn.scopes.joined(separator: " "))"}"#) : Stub.Answer()
        }
        let pages = Pages()
        try await rig.client.signIn(timeout: 10) { u in
            let q = fields(u.query(percentEncoded: true)!), back = q["redirect_uri"]!
            Task {
                await pages.add(try? await URLSession.shared.data(from: URL(string: back + "/?state=wrong&code=bad")!))
                await pages.add(try? await URLSession.shared.data(from: URL(string: back + "/?state=\(q["state"]!)&code=good")!))
            }
        }
        #expect(try rig.store.load()?.refreshToken == "R9")
        let sent = fields(rig.auth[0].1)
        #expect(sent["code"] == "good" && sent["grant_type"] == "authorization_code" && sent["client_id"] == "id" && sent["client_secret"] == "secret")
        #expect(sent["code_verifier"]?.count == 43 && sent["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        try await Task.sleep(for: .seconds(0.3))
        #expect(await pages.status == [404, 200])
    }
    actor Pages { var status: [Int] = []; func add(_ a: (Data, URLResponse)?) { status.append((a?.1 as? HTTPURLResponse)?.statusCode ?? 0) } }

    @Test func timeoutAndCancel() async throws {
        let rig = Rig(refresh: nil) { _, _, _ in token }
        #expect(await error { try await rig.client.signIn(timeout: 0.1) { _ in } } == .timeout)
        let t = Task { try await rig.client.signIn(timeout: 30) { _ in } }
        try await Task.sleep(for: .seconds(0.1)); t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(rig.auth.isEmpty)
    }
    @Test func refusesHalfThePermissions() async throws {
        let rig = Rig(refresh: nil) { r, _, _ in r.url!.path == "/token" ? Stub.Answer(body: #"{"access_token":"A1","refresh_token":"R9","scope":"\#(GoogleSignIn.scopes[0])"}"#) : Stub.Answer() }
        #expect(await error { try await rig.client.exchange("c", verifier: "v", redirect: "r", GoogleAccount(clientID: "id", clientSecret: "secret")) } == .missingScopes)
        #expect(try rig.store.load()?.refreshToken == nil)
        #expect(rig.auth.last?.0.url?.path == "/revoke" && fields(rig.auth.last!.1) == ["token": "R9"])
    }
    @Test func disconnect() async throws {
        let rig = Rig { _, _, _ in Stub.Answer() }
        #expect(try await rig.client.disconnect())
        #expect(try rig.store.load() == nil)
        #expect(rig.auth.count == 1 && fields(rig.auth[0].1) == ["token": "R1"])
        #expect(await error { _ = try await rig.client.calendars() } == .signedOut)
        let ended = Rig { _, _, _ in Stub.Answer(status: 400, body: #"{"error":"invalid_token"}"#) }
        #expect(try await ended.client.disconnect())
        let failing = Rig { _, _, _ in Stub.Answer(status: 503) }
        #expect(try await !failing.client.disconnect())
        #expect(try failing.store.load() == nil)
    }
}

@Suite struct GoogleTokenTests {
    @Test func oneRefreshForParallelCalls() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? Stub.Answer(body: token.body, delay: 0.1) : Stub.Answer(body: #"{"items":[]}"#) }
        try await withThrowingTaskGroup(of: Void.self) { g in
            for _ in 0..<8 { g.addTask { _ = try await rig.client.calendars() } }
            try await g.waitForAll()
        }
        #expect(rig.auth.count == 1 && rig.api.count == 8)
        #expect(fields(rig.auth[0].1) == ["grant_type": "refresh_token", "refresh_token": "R1", "client_id": "id", "client_secret": "secret"])
        #expect(rig.api.allSatisfy { $0.0.value(forHTTPHeaderField: "Authorization") == "Bearer A1" })
    }
    @Test func refreshesOnceAfter401() async throws {
        let rig = Rig { r, _, n in
            if r.url!.path == "/token" { return Stub.Answer(body: #"{"access_token":"A\#(n + 1)","expires_in":3600}"#) }
            return r.value(forHTTPHeaderField: "Authorization") == "Bearer A1" ? Stub.Answer(status: 401) : Stub.Answer(body: #"{"items":[]}"#)
        }
        _ = try await rig.client.calendars()
        #expect(rig.auth.count == 2 && rig.api.count == 2)
        let never = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 401) }
        #expect(await error { _ = try await never.client.calendars() } != nil)
        #expect(never.auth.count == 2 && never.api.count == 2)
    }
    @Test func invalidGrantSignsOut() async throws {
        let rig = Rig { _, _, _ in Stub.Answer(status: 400, body: #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#) }
        #expect(await error { _ = try await rig.client.calendars() } == .expired)
        // The client stays known, only the sign-in is gone.
        #expect(try rig.store.load() == GoogleAccount(clientID: "id", clientSecret: "secret"))
        #expect(try await rig.client.status() == .known)
        #expect(await error { _ = try await rig.client.calendars() } == .signedOut)
        #expect(rig.auth.count == 1)
    }
    @Test func otherRefreshErrorsKeepTheSignIn() async throws {
        let rig = Rig { _, _, _ in Stub.Answer(status: 401, body: #"{"error":"invalid_client"}"#) }
        #expect(await error { _ = try await rig.client.calendars() } == .badClient)
        #expect(try await rig.client.status() == .connected)
    }
    @Test func refusedStoreIsAskedOnlyOnRequest() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(body: #"{"items":[]}"#) }
        rig.store.refuse(true)
        for _ in 0..<3 { #expect(await error { _ = try await rig.client.status() } == .keychain) }
        #expect(await error { _ = try await rig.client.calendars() } == .keychain)
        #expect(rig.store.asks == 1)
        #expect(await error { _ = try await rig.client.status(again: true) } == .keychain)
        #expect(await error { _ = try await rig.client.status() } == .keychain)
        #expect(rig.store.asks == 2)
        rig.store.refuse(false)
        #expect(try await rig.client.status(again: true) == .connected)
        _ = try await rig.client.calendars()
        #expect(rig.store.asks == 3)
    }
    @Test func refusedStoreCannotStopTheSignOut() async throws {
        let rig = Rig { _, _, _ in Stub.Answer(status: 400, body: #"{"error":"invalid_grant"}"#) }
        #expect(try await rig.client.status() == .connected)
        rig.store.refuse(true)
        #expect(await error { _ = try await rig.client.calendars() } == .expired)
        #expect(try await rig.client.status() == .known)
        #expect(rig.store.asks == 2 && rig.auth.count == 1)
        // An unread token can't be revoked, so this must not look complete.
        let unread = Rig { _, _, _ in Stub.Answer() }
        unread.store.refuse(true)
        #expect(await error { _ = try await unread.client.disconnect() } == .keychain)
        #expect(unread.auth.isEmpty)
    }
    @Test func lateRefreshCannotUndoDisconnect() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? Stub.Answer(body: #"{"access_token":"A1","refresh_token":"R2"}"#, delay: 0.3) : Stub.Answer() }
        let t = Task { try await rig.client.calendars() }
        try await Task.sleep(for: .seconds(0.1))
        _ = try await rig.client.disconnect()
        #expect(await error { _ = try await t.value } == .signedOut)
        #expect(try rig.store.load() == nil)
    }
}

@Suite struct GoogleEventTests {
    @Test func calendarsInPages() async throws {
        let rig = Rig { r, _, _ in
            guard r.url!.path != "/token" else { return token }
            return fields(r.url!.query(percentEncoded: true) ?? "")["pageToken"] == nil
                ? Stub.Answer(body: ##"{"nextPageToken":"a+b/c=","items":[{"id":"z","summary":"Zoo","backgroundColor":"#9fe1e7","accessRole":"reader","selected":true},{"id":"gone","summary":"G","deleted":true}]}"##)
                : Stub.Answer(body: #"{"items":[{"id":"me","summary":"me","summaryOverride":"Mine","primary":true,"accessRole":"owner"},{"id":"b","summary":"B","accessRole":"writer","backgroundColor":"odd"}]}"#)
        }
        let c = try await rig.client.calendars()
        #expect(c.map(\.name) == ["Mine", "B", "Zoo"])
        #expect(c.map(\.editable) == [true, true, false] && c.map(\.shown) == [true, false, true] && c.map(\.colour) == ["3A5488", "3A5488", "9fe1e7"])
        #expect(rig.api.count == 2 && rig.api[1].0.url!.absoluteString.contains("pageToken=a%2Bb%2Fc%3D"))
    }
    @Test func eventsInPages() async throws {
        let rig = Rig { r, _, _ in
            if r.url!.path == "/token" { return token }
            return fields(r.url!.query(percentEncoded: true)!)["pageToken"] == nil ? Stub.Answer(body: #"{"nextPageToken":"2","items":[\#(timed("a"))]}"#) : Stub.Answer(body: #"{"items":[\#(timed("b")),{"id":"x","status":"cancelled"}]}"#)
        }
        let e = try await rig.client.events(work, from: date("2026-12-23T23:00:00Z"), to: date("2026-12-24T23:00:00Z"), zone: zurich)
        #expect(e.map(\.eventID) == ["a", "b"] && e[0].start == date("2026-12-24T08:00:00Z"))
        let u = rig.api[0].0.url!, q = fields(u.query(percentEncoded: true)!)
        #expect(u.absoluteString.contains("/calendars/work%231%40group.calendar.google.com/events?"))
        #expect(q["singleEvents"] == "true" && q["timeZone"] == "Europe/Zurich" && q["timeMin"] == "2026-12-22T23:00:00Z" && q["timeMax"] == "2026-12-25T23:00:00Z")
    }
    private func decode(_ s: String, _ c: CalendarInfo = work, zone: TimeZone = zurich) throws -> CalendarEvent? { GoogleCalendarClient.event(try JSONDecoder().decode(GoogleCalendarClient.Raw.self, from: Data(s.utf8)), c, ["11": "dc2127"], zone) }

    @Test func allDayEndsExclusive() throws {
        for z in ["Europe/Zurich", "America/Los_Angeles", "Pacific/Auckland"].map({ TimeZone(identifier: $0)! }) {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = z
            let e = try #require(try decode(#"{"id":"e","summary":"Trip","start":{"date":"2026-12-24"},"end":{"date":"2026-12-26"}}"#, zone: z))
            #expect(e.allDay && e.start == cal.date(from: DateComponents(year: 2026, month: 12, day: 24)) && EventDraft(e).lastDay(cal) == cal.date(from: DateComponents(year: 2026, month: 12, day: 25)))
            let next = e.end
            #expect(!e.overlaps(next, next.addingTimeInterval(86400)) && e.overlaps(next.addingTimeInterval(-86400), next))
            #expect(GoogleCalendarClient.day(e.end, z) == "2026-12-26")
        }
    }
    @Test func details() throws {
        let e = try #require(try decode(#"{"id":"e","start":{"dateTime":"2026-03-29T01:30:00.000-08:00"},"end":{"dateTime":"2026-03-29T10:00:00Z"},"colorId":"11","recurringEventId":"r","description":"<p>Hi &amp; <b>bye</b></p><a href=\"https://a.b\">link</a>","attendees":[{"email":"me@x.y","self":true,"responseStatus":"declined"},{"email":"a@x.y"},{"displayName":"Bo"},{"email":"room","resource":true}],"htmlLink":"https://calendar.google.com/e"}"#))
        #expect(e.start == date("2026-03-29T09:30:00Z") && e.end == date("2026-03-29T10:00:00Z") && e.colour == "dc2127")
        #expect(e.recurring && e.declined && e.formatted && e.guests == ["a@x.y", "Bo"] && e.notes == "Hi & bye\nlink (https://a.b)" && e.title.isEmpty && e.editable)
        #expect(GoogleCalendarClient.plain("a < b and c > d") == "a < b and c > d")
    }
    @Test func whoMayEdit() throws {
        let t = #""start":{"dateTime":"2026-12-24T09:00:00Z"},"end":{"dateTime":"2026-12-24T10:00:00Z"}"#
        #expect(try decode(#"{"id":"e","organizer":{"email":"a@b.c"},\#(t)}"#)?.editable == false)
        #expect(try decode(#"{"id":"e","organizer":{"email":"a@b.c"},"guestsCanModify":true,\#(t)}"#)?.editable == true)
        #expect(try decode(#"{"id":"e","organizer":{"self":true},\#(t)}"#)?.editable == true)
        #expect(try decode(#"{"id":"e","locked":true,\#(t)}"#)?.editable == false)
        #expect(try decode(#"{"id":"e","eventType":"birthday",\#(t)}"#)?.editable == false)
        let reader = CalendarInfo(id: "r", name: "R", colour: "000000", editable: false)
        let e = try decode(#"{"id":"e",\#(t)}"#, reader)
        #expect(e?.editable == false && e?.title == "Busy")
    }

    @Test func patchSendsOnlyChanges() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(body: timed("e1", etag: "\\\"2\\\"")) }
        var d = EventDraft(sample()); d.title = "Tea"
        let n = try await rig.client.update(sample(), d, in: work, zone: zurich)
        #expect(n.etag == "\"2\"")
        let (r, body) = rig.api[0]
        #expect(r.httpMethod == "PATCH" && r.value(forHTTPHeaderField: "If-Match") == "\"1\"" && r.url!.query == "sendUpdates=none" && body == #"{"summary":"Tea"}"#)
        _ = try await rig.client.update(sample(), EventDraft(sample()), in: work, zone: zurich)
        #expect(rig.api.count == 1)
    }
    @Test func patchTimes() {
        var d = EventDraft(sample()), cal = Calendar(identifier: .gregorian); cal.timeZone = zurich
        d.end = date("2026-12-24T09:30:00Z")
        #expect(GoogleCalendarClient.changes(sample(), d, zurich) == ["end": .object(["dateTime": .string("2026-12-24T09:30:00Z")])])
        d = EventDraft(sample()); d.setAllDay(true, cal)
        #expect(GoogleCalendarClient.changes(sample(), d, zurich) == ["start": .object(["date": .string("2026-12-24"), "dateTime": .null, "timeZone": .null]), "end": .object(["date": .string("2026-12-25"), "dateTime": .null, "timeZone": .null])])
        var e = sample(); e.allDay = true; e.start = d.start; e.end = d.end
        var back = EventDraft(e); back.setAllDay(false, hours: (sample().start, sample().end), cal)
        #expect(GoogleCalendarClient.changes(e, back, zurich)["start"] == .object(["dateTime": .string("2026-12-24T08:00:00Z"), "timeZone": .string("Europe/Zurich"), "date": .null]))
    }
    @Test func insertAndMove() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(body: timed("n")) }
        var d = EventDraft(calendarID: work.id, title: "New", start: date("2026-12-24T08:00:00Z"), end: date("2026-12-24T09:00:00Z"))
        _ = try await rig.client.insert(d, in: work, zone: zurich)
        let b = json(rig.api[0].1)
        #expect(Set(b.keys) == ["id", "summary", "start", "end"] && b["start"] as? [String: String] == ["dateTime": "2026-12-24T08:00:00Z", "timeZone": "Europe/Zurich"])
        #expect(d.id.count == 32 && d.id.allSatisfy { "0123456789abcdefghijklmnopqrstuv".contains($0) })
        let home = CalendarInfo(id: "home", name: "Home", colour: "000000", editable: true)
        d = EventDraft(sample()); d.calendarID = "home"
        let m = try await rig.client.update(sample(), d, in: work, target: home, zone: zurich)
        let u = rig.api[1].0
        #expect(m.calendarID == "home" && u.httpMethod == "POST" && u.url!.path.hasSuffix("/events/e1/move") && u.url!.query == "destination=home&sendUpdates=none")
    }
    @Test func repeatedInsertDoesNotDuplicate() async throws {
        let rig = Rig { r, _, _ in
            if r.url!.path == "/token" { return token }
            return r.httpMethod == "POST" ? Stub.Answer(status: 409, body: #"{"error":{"errors":[{"reason":"duplicate"}]}}"#) : Stub.Answer(body: timed("n"))
        }
        let d = EventDraft(calendarID: work.id, title: "Meet again", start: date("2026-12-24T08:00:00Z"), end: date("2026-12-24T09:00:00Z"))
        _ = try await rig.client.insert(d, in: work, zone: zurich)
        #expect(rig.api.map { $0.0.httpMethod } == ["POST", "GET", "PATCH"] && rig.api[2].1 == #"{"summary":"Meet again"}"#)
    }
    @Test func conflict() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 412, body: #"{"error":{"code":412,"errors":[{"reason":"conditionNotMet"}]}}"#) }
        var d = EventDraft(sample()); d.title = "Tea"
        #expect(await error { _ = try await rig.client.update(sample(), d, in: work) } == .conflict)
        #expect(await error { try await rig.client.delete(sample()) } == .conflict)
        #expect(rig.api.map { $0.0.httpMethod } == ["PATCH", "GET", "DELETE"])
        #expect(rig.api[2].0.value(forHTTPHeaderField: "If-Match") == "\"1\"" && rig.api[2].0.url!.query == "sendUpdates=none")
        var now = sample(); now.title = "Changed"; now.place = "Basel"
        let r = d.rebased(from: sample(), to: now)
        #expect(r.title == "Tea" && r.place == "Basel" && r.start == now.start)
    }
    @Test func lostAnswerToAPatch() async throws {
        let rig = Rig { r, _, n in
            if r.url!.path == "/token" { return token }
            return r.httpMethod == "GET" ? Stub.Answer(body: timed("e1", etag: "\\\"2\\\"")) : Stub.Answer(status: n == 0 ? 503 : 412)
        }
        var old = sample(); old.title = "Old"; old.place = ""; old.notes = ""
        var d = EventDraft(old); d.title = "Meet"
        let e = try await rig.client.update(old, d, in: work, zone: zurich)
        #expect(e.title == "Meet" && e.etag == "\"2\"" && rig.api.map { $0.0.httpMethod } == ["PATCH", "PATCH", "GET"])
        // Someone else changed something too.
        old.place = "Bern"; d = EventDraft(old); d.title = "Meet"
        #expect(await error { _ = try await rig.client.update(old, d, in: work, zone: zurich) } == .conflict)
    }
    @Test func lostAnswerToAMove() async throws {
        let home = CalendarInfo(id: "home", name: "Home", colour: "000000", editable: true)
        var old = sample(); old.place = ""; old.notes = ""
        let same = EventDraft(old)
        var titled = same; titled.title = "Tea"
        let rig = Rig { r, _, n in
            if r.url!.path == "/token" { return token }
            if r.url!.path.contains("/home/") { return Stub.Answer(body: timed("e1")) }
            return Stub.Answer(status: n == 0 ? 503 : 404)
        }
        #expect(try await rig.client.update(old, same, in: work, target: home, zone: zurich).calendarID == "home")
        #expect(rig.api.map { $0.0.httpMethod } == ["POST", "POST", "GET"])
        // It is there, but without the change.
        #expect(await error { _ = try await rig.client.update(old, titled, in: work, target: home, zone: zurich) } == .gone)
        let nowhere = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 404) }
        #expect(await error { _ = try await nowhere.client.update(old, same, in: work, target: home, zone: zurich) } == .gone)
    }
    @Test func missingCalendarIsNamed() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 404) }
        #expect(await error { _ = try await rig.client.events(work, from: Date(), to: Date()) } == .noCalendar("Work"))
        #expect(await error { _ = try await rig.client.insert(EventDraft(calendarID: work.id, start: Date(), end: Date()), in: work) } == .noCalendar("Work"))
        #expect(CalendarError.noCalendar("Work").localizedDescription.contains("“Work”"))
    }
    @Test func notesSurviveTheRoundTrip() async throws {
        for s in ["Wrap it in <p> and </p>", "if a <b and c> d", "type &lt; here", "&amp;lt; <br/> ", "a < b & c > d", "Tom & Jerry", "<script>x</script>", " two\nlines ", "&#39;&nbsp;", "<a href=\"x\">y</a>", ""] {
            #expect(GoogleCalendarClient.plain(GoogleCalendarClient.rich(s)) == s, "\(s)")
        }
        #expect(GoogleCalendarClient.rich("a < b & c") == "a < b & c")
        #expect(GoogleCalendarClient.plain("if a <b and c> d") == "if a <b and c> d")
        #expect(GoogleCalendarClient.plain("<p class='x' id=y>Hi</p><ul><li style=\"a\">One</li></ul>") == "Hi\n- One")
        let e = try decode(#"{"id":"e","start":{"date":"2026-12-24"},"end":{"date":"2026-12-25"},"description":"Use &lt;p&gt;"}"#)
        #expect(e?.notes == "Use <p>" && e?.formatted == false)
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(body: timed("e1")) }
        var d = EventDraft(sample()); d.notes = "Use <p>"
        _ = try await rig.client.update(sample(), d, in: work, zone: zurich)
        _ = try await rig.client.insert(d, in: work, zone: zurich)
        #expect(rig.api.map { json($0.1)["description"] as? String } == ["Use &lt;p&gt;", "Use &lt;p&gt;"])
    }
    @Test func deletedAlready() async throws {
        let rig = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 410) }
        try await rig.client.delete(sample())
        #expect(await error { _ = try await rig.client.event("e1", in: work) } == .gone)
    }
    @Test func waitsWhenBusy() async throws {
        let rig = Rig { r, _, n in
            if r.url!.path == "/token" { return token }
            return [Stub.Answer(status: 429, headers: ["Retry-After": "7"]), Stub.Answer(status: 403, body: #"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#), Stub.Answer(status: 503), Stub.Answer(body: #"{"items":[]}"#)][min(n, 3)]
        }
        _ = try await rig.client.calendars()
        let p = rig.pauses
        #expect(p.count == 3 && p[0] == 7 && (2..<2.5).contains(p[1]) && (4..<4.5).contains(p[2]))
        let always = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 429) }
        #expect(await error { _ = try await always.client.calendars() } == .busy)
        #expect(always.api.count == 4)
        let refused = Rig { r, _, _ in r.url!.path == "/token" ? token : Stub.Answer(status: 403, body: #"{"error":{"message":"API is off","errors":[{"reason":"accessNotConfigured"}]}}"#) }
        #expect(await error { _ = try await refused.client.calendars() } == .server("API is off"))
        #expect(refused.api.count == 1)
    }
}

@Suite struct EventDraftTests {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zurich; return c }
    @Test func startMovesTheEnd() {
        var d = EventDraft(sample()); d.setStart(date("2026-12-26T12:00:00Z"), cal)
        #expect(d.end == date("2026-12-26T13:00:00Z") && d.valid)
        d.setAllDay(true, cal); d.setLastDay(date("2026-12-27T12:00:00Z"), cal)
        // Across the change to summer time, days are not 24 hours long.
        d.setStart(date("2027-03-27T12:00:00Z"), cal)
        #expect(d.start == date("2027-03-26T23:00:00Z") && d.end == date("2027-03-28T22:00:00Z"))
        d.setLastDay(date("2027-03-20T12:00:00Z"), cal)
        #expect(!d.valid)
    }
    @Test func allDayAndBack() {
        let old = EventDraft(sample())
        var d = old; d.setAllDay(true, cal)
        #expect(d.lastDay(cal) == d.start)
        d.setAllDay(false, hours: (old.start, old.end), cal)
        #expect(d == old)
        // Ending at midnight doesn't add a day.
        d.start = date("2026-12-24T19:00:00Z"); d.end = date("2026-12-24T23:00:00Z"); d.setAllDay(true, cal)
        #expect(d.lastDay(cal) == d.start)
    }
    @Test func allDayAndBackToMidnight() {
        // Until midnight, over midnight, a whole day, no length.
        for (a, b) in [("2026-12-24T21:00:00Z", "2026-12-24T23:00:00Z"), ("2026-12-24T09:00:00Z", "2026-12-24T23:00:00Z"), ("2026-12-24T21:00:00Z", "2026-12-25T01:00:00Z"),
                       ("2026-12-23T23:00:00Z", "2026-12-24T23:00:00Z"), ("2026-12-23T23:00:00Z", "2026-12-23T23:00:00Z"), ("2026-12-24T08:00:30Z", "2026-12-24T08:15:30Z")] {
            let old = EventDraft(calendarID: "c", start: date(a), end: date(b))
            var d = old; d.setAllDay(true, cal); d.setAllDay(false, hours: (old.start, old.end), cal)
            #expect(d == old, "\(a)")
        }
        // Moved while it was all-day, across the change to summer time.
        var d = EventDraft(calendarID: "c", start: date("2027-03-26T21:00:00Z"), end: date("2027-03-26T23:00:00Z"))
        let hours = (d.start, d.end)
        d.setAllDay(true, cal); d.setStart(date("2027-03-28T12:00:00Z"), cal); d.setAllDay(false, hours: hours, cal)
        #expect(d.start == date("2027-03-28T20:00:00Z") && d.end == date("2027-03-28T22:00:00Z"))
        d = EventDraft(calendarID: "c", start: date("2026-12-24T08:00:00Z"), end: date("2026-12-24T09:00:00Z"))
        let day = (d.start, d.end)
        d.setAllDay(true, cal); d.setLastDay(date("2026-12-26T12:00:00Z"), cal); d.setAllDay(false, hours: day, cal)
        #expect(d.start == day.0 && d.end == date("2026-12-26T09:00:00Z"))
    }
    /// In these zones the clock goes from 23:59 to 01:00 on one day of 2026.
    @Test(arguments: [("Africa/Cairo", "2026-04-24"), ("America/Santiago", "2026-09-06"), ("Asia/Beirut", "2026-03-29")]) func daysWithoutMidnight(_ zone: String, _ change: String) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: zone)!
        let first = GoogleCalendarClient.day(change, cal.timeZone)!
        #expect(cal.component(.hour, from: first) == 1)
        let days = (-3...3).map { cal.day($0, from: first) }
        #expect(days.allSatisfy { $0 == cal.startOfDay(for: $0) } && Set(days).count == 7 && cal.days(from: days[0], to: days[6]) == 6)
        for i in 1..<days.count { #expect(cal.day(1, from: days[i - 1]) == days[i] && cal.day(-1, from: days[i]) == days[i - 1]) }
        for d in days {
            var e = EventDraft(calendarID: "c", start: first, end: cal.day(3, from: first), allDay: true)
            e.setStart(d, cal); #expect(e.start == d && e.end == cal.day(3, from: d) && e.lastDay(cal) == cal.day(2, from: d))
            e.setStart(first, cal); #expect(e.start == first && e.end == cal.day(3, from: first))
        }
    }
    @Test func sameDayInAnotherZone() {
        let london = TimeZone(identifier: "Europe/London")!, d = date("2026-12-23T23:00:00Z")
        #expect(d.sameDay(from: zurich, to: london) == date("2026-12-24T00:00:00Z"))
        #expect(d.sameDay(from: zurich, to: TimeZone(identifier: "Pacific/Auckland")!) == date("2026-12-23T11:00:00Z"))
        #expect(d.sameDay(from: zurich, to: zurich) == d)
    }
}
