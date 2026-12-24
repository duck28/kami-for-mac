import AppKit
import EventKit
import KamiCore
import Security
import SwiftUI

extension Pref {
    static let calendarSource = "calendarSource", calendarShown = "calendarShown", calendarLast = "calendarLast"
}

enum CalendarSource: String { case off, google, mac }

/// Holds the client secret and the refresh token, on this Mac only.
struct KeychainStore: SecretStore {
    private var item: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.rollando.kami.google-calendar", kSecAttrAccount as String: "google"] }
    func load() throws -> GoogleAccount? {
        var out: CFTypeRef?
        switch SecItemCopyMatching(item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out) {
        case errSecSuccess: return (out as? Data).flatMap { try? JSONDecoder().decode(GoogleAccount.self, from: $0) }
        case errSecItemNotFound: return nil
        default: throw CalendarError.keychain
        }
    }
    func save(_ a: GoogleAccount?) throws {
        guard let a else {
            guard [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(item as CFDictionary)) else { throw CalendarError.keychain }
            return
        }
        let v: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(a)]
        var s = SecItemUpdate(item as CFDictionary, v as CFDictionary)
        if s == errSecItemNotFound {
            s = SecItemAdd(item.merging(v) { $1 }.merging([kSecAttrLabel as String: "Kami Google Calendar", kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw CalendarError.keychain }
    }
}

/// Reads and changes events through macOS, for every account set up in the Calendar app.
@MainActor
final class MacCalendar {
    let store = EKEventStore()
    var access: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    private var had = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    /// A store made before the user agreed stays empty until it is reset. Access can also be given in System Settings.
    func check() -> Bool {
        let now = access == .fullAccess
        if now, !had { had = true; store.reset() }
        had = now
        return now
    }
    func request() async { _ = try? await store.requestFullAccessToEvents() }

    func calendars() -> [CalendarInfo] {
        let main = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map {
            CalendarInfo(id: $0.calendarIdentifier, name: $0.title, colour: $0.color?.hex ?? "3A5488", editable: $0.allowsContentModifications, primary: $0.calendarIdentifier == main, account: $0.source?.title)
        }.sorted { (($0.account ?? "").lowercased(), $0.name.lowercased()) < (($1.account ?? "").lowercased(), $1.name.lowercased()) }
    }

    func events(_ ids: [String], from a: Date, to b: Date) -> [CalendarEvent] { found(ids, a, b).compactMap(convert).filter { $0.overlaps(a, b) } }
    private func found(_ ids: [String], _ a: Date, _ b: Date) -> [EKEvent] {
        let c = ids.compactMap(store.calendar(withIdentifier:))
        return c.isEmpty ? [] : store.events(matching: store.predicateForEvents(withStart: a, end: b, calendars: c))
    }

    private func convert(_ e: EKEvent) -> CalendarEvent? {
        guard let c = e.calendar, e.status != .canceled, let start = e.startDate else { return nil }
        let cal = Calendar.current, repeats = e.hasRecurrenceRules || e.isDetached, from = e.isAllDay ? cal.startOfDay(for: start) : start
        var to = max(e.endDate ?? start, start)
        // macOS ends all-day events in the last second of their last day.
        if e.isAllDay { to = cal.day(1, from: max(from, to.addingTimeInterval(-1))) }
        let mine = e.organizer?.isCurrentUser ?? true
        // All occurrences share an identifier; the original date tells them apart.
        // One that was changed on its own can carry a suffix, which would hide that it is the same.
        let item = e.eventIdentifier ?? e.calendarItemIdentifier
        let id = (repeats ? item.components(separatedBy: "/RID=")[0] : item) + (repeats ? "@\(Int((e.occurrenceDate ?? start).timeIntervalSince1970))" : "")
        return CalendarEvent(eventID: id, calendarID: c.calendarIdentifier, title: e.title ?? "", start: from, end: to, allDay: e.isAllDay, place: e.location ?? "", notes: e.notes ?? "", colour: c.color?.hex ?? "3A5488",
                             editable: c.allowsContentModifications && mine && e.birthdayContactIdentifier == nil, recurring: repeats, declined: e.attendees?.first { $0.isCurrentUser }?.participantStatus == .declined,
                             guests: (e.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }.map { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") })
    }

    /// Looks the event up again, because objects from an earlier search can be out of date.
    private func live(_ e: CalendarEvent) throws -> EKEvent {
        func near(_ days: Double) -> EKEvent? { found([e.calendarID], e.start.addingTimeInterval(-days * 86400), e.end.addingTimeInterval(days * 86400)).first { convert($0)?.eventID == e.eventID } }
        if let x = near(1) { return x }
        guard e.recurring else {
            guard let x = store.event(withIdentifier: e.eventID) else { throw CalendarError.gone }
            return x
        }
        // A single occurrence can only be found by its dates, and macOS searches four years at most.
        guard let x = near(700) else { throw CalendarError.lost }
        return x
    }
    func latest(_ e: CalendarEvent) throws -> CalendarEvent {
        guard let n = convert(try live(e)) else { throw CalendarError.gone }
        return n
    }

    func save(_ d: EventDraft, over old: CalendarEvent?) throws -> CalendarEvent {
        guard let c = store.calendar(withIdentifier: d.calendarID), c.allowsContentModifications else { throw CalendarError.readOnly }
        let e: EKEvent
        if let old {
            guard old.editable else { throw CalendarError.readOnly }
            e = try live(old)
            guard let now = convert(e), EventDraft(now) == EventDraft(old) else { throw CalendarError.conflict }
        } else { e = EKEvent(eventStore: store); e.calendar = c }
        if old == nil || old?.title != d.title { e.title = d.title }
        if (old?.place ?? "") != d.place { e.location = d.place.isEmpty ? nil : d.place }
        if (old?.notes ?? "") != d.notes { e.notes = d.notes.isEmpty ? nil : d.notes }
        if old == nil || old?.allDay != d.allDay || old?.start != d.start || old?.end != d.end {
            if e.isAllDay != d.allDay { e.isAllDay = d.allDay }
            if !d.allDay, e.timeZone == nil { e.timeZone = .current }
            e.startDate = d.start; e.endDate = d.allDay ? max(d.start, d.end.addingTimeInterval(-1)) : d.end
        }
        if let old, old.calendarID != d.calendarID { e.calendar = c }
        do { try store.save(e, span: .thisEvent, commit: true) } catch { e.reset(); throw error }
        guard let n = convert(e) else { throw CalendarError.gone }
        return n
    }
    func delete(_ old: CalendarEvent) throws {
        guard old.editable else { throw CalendarError.readOnly }
        let e: EKEvent
        do { e = try live(old) } catch CalendarError.gone { return }
        guard let now = convert(e), EventDraft(now) == EventDraft(old) else { throw CalendarError.conflict }
        do { try store.remove(e, span: .thisEvent, commit: true) } catch { e.reset(); throw error }
    }
}

/// The one calendar the views work with, whichever source is behind it.
@MainActor
final class CalendarHub: ObservableObject {
    static let shared = CalendarHub()
    enum Phase: Equatable { case off, loading, signedOut, noAccess, ready }

    @Published private(set) var source: CalendarSource
    @Published private(set) var phase = Phase.off
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var days: [Date: [CalendarEvent]] = [:]
    @Published private(set) var loading = false
    /// Why the events may be missing or old.
    @Published private(set) var problem: String?
    /// A client ID and secret are in the Keychain.
    @Published private(set) var known = false
    @Published private(set) var connecting = false
    @Published private var chosen = UserDefaults.standard.dictionary(forKey: Pref.calendarShown) as? [String: Bool] ?? [:]

    private let mac = MacCalendar()
    private let google = GoogleCalendarClient(store: KeychainStore())
    private var range: DateInterval?
    /// Recently seen months. They show at once while newer data loads.
    private var cache: [DateInterval: [CalendarEvent]] = [:]
    /// Those of them that hold every calendar shown.
    private var whole: Set<DateInterval> = []
    private var run = 0
    private var signIn: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        source = CalendarSource(rawValue: d.string(forKey: Pref.calendarSource) ?? "") ?? (d.bool(forKey: Pref.calendar) ? .mac : .off)
        phase = source == .off ? .off : .loading
        func on(_ n: Notification.Name, _ f: @escaping @MainActor (CalendarHub) -> Void) {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { f(CalendarHub.shared) } }
        }
        on(NSApplication.didBecomeActiveNotification) { if $0.range != nil || $0.phase == .noAccess { $0.reload() } }
        on(.EKEventStoreChanged) { if $0.source == .mac { $0.reload() } }
        // All-day events begin at midnight, so their dates depend on the time zone.
        on(.NSSystemTimeZoneDidChange) { $0.clear(); if $0.range != nil { $0.reload() } }
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in MainActor.assumeIsolated { let h = CalendarHub.shared; if h.range != nil { h.reload() } } }
    }

    // MARK: What is shown

    func shows(_ c: CalendarInfo) -> Bool { chosen[c.id] ?? c.shown }
    func setShown(_ c: CalendarInfo, _ on: Bool) {
        chosen[c.id] = on; UserDefaults.standard.set(chosen, forKey: Pref.calendarShown)
        if on { whole = [] }
        arrange(); if on { reload() }
    }
    /// Whether a day without events really is free.
    var complete: Bool { source == .off || (phase == .ready && problem == nil && range.map(whole.contains) == true) }
    func calendar(_ id: String) -> CalendarInfo? { calendars.first { $0.id == id } }
    var editable: [CalendarInfo] { calendars.filter(\.editable) }
    /// Where a new event goes unless the user picks another calendar; one that is shown, if possible.
    var standard: CalendarInfo? {
        let last = UserDefaults.standard.string(forKey: Pref.calendarLast)
        let seen = editable.filter(shows), l = seen.isEmpty ? editable : seen
        return l.first { $0.id == last } ?? l.first(where: \.primary) ?? l.first
    }
    /// The days on screen; nil when the calendar is closed, which also stops the regular refresh.
    func show(_ r: DateInterval?) {
        guard r != range else { return }
        range = r; arrange()
        if r != nil { reload() }
    }
    private func arrange() {
        var out: [Date: [CalendarEvent]] = [:]
        if let range {
            let cal = Calendar.current, on = Set(calendars.filter(shows).map(\.id))
            for e in cache[range] ?? [] where on.contains(e.calendarID) {
                var d = max(cal.startOfDay(for: e.start), range.start)
                repeat { out[d, default: []].append(e); d = cal.day(1, from: d) } while d < e.end && d < range.end
            }
        }
        days = out.mapValues { $0.sorted { ($0.allDay ? 0 : 1, $0.start, $0.title) < ($1.allDay ? 0 : 1, $1.start, $1.title) } }
    }

    // MARK: Loading

    /// `again` is for something the user just did: it may ask for the Keychain once more after a no.
    func reload(again: Bool = false) { Task { await load(again: again) } }
    private func load(again: Bool = false) async {
        run += 1
        let n = run, r = range
        guard source != .off else { phase = .off; loading = false; return }
        loading = true
        defer { if n == run { loading = false } }
        do {
            var trouble: Error?
            if source == .mac {
                guard mac.check() else { calendars = []; clear(); phase = .noAccess; problem = nil; return }
                calendars = mac.calendars()
                if let r { keep(r, mac.events(calendars.filter(shows).map(\.id), from: r.start, to: r.end)) }
            } else {
                let s = try await google.status(again: again)
                guard n == run else { return }
                known = s != .none
                guard s == .connected else { calendars = []; clear(); phase = .signedOut; return }
                let list = try await google.calendars()
                guard n == run else { return }
                calendars = list
                if let r {
                    let got = await fetch(list.filter(shows), r)
                    guard n == run else { return }
                    // A calendar that failed keeps the events it had.
                    var all = cache[r] ?? []
                    for (id, answer) in got {
                        switch answer {
                        case .success(let e): all.removeAll { $0.calendarID == id }; all += e
                        case .failure(let e): trouble = trouble ?? e
                        }
                    }
                    let ids = Set(list.map(\.id))
                    keep(r, all.filter { ids.contains($0.calendarID) }, whole: trouble == nil)
                }
            }
            if let e = trouble as? CalendarError, e == .expired || e == .signedOut { throw e }
            phase = .ready; problem = trouble?.localizedDescription; arrange()
        } catch {
            guard n == run else { return }
            if let e = error as? CalendarError, e == .expired || e == .signedOut { calendars = []; clear(); phase = .signedOut } else { phase = .ready }
            problem = error is CancellationError ? nil : error.localizedDescription
        }
    }
    private func fetch(_ l: [CalendarInfo], _ r: DateInterval) async -> [(String, Result<[CalendarEvent], Error>)] {
        let g = google
        return await withTaskGroup(of: (String, Result<[CalendarEvent], Error>).self) { t in
            for c in l { t.addTask { do { return (c.id, .success(try await g.events(c, from: r.start, to: r.end))) } catch { return (c.id, .failure(error)) } } }
            var out: [(String, Result<[CalendarEvent], Error>)] = []
            for await x in t { out.append(x) }
            return out
        }
    }
    private func keep(_ r: DateInterval, _ e: [CalendarEvent], whole all: Bool = true) {
        if cache.count > 12 { cache = cache.filter { $0.key == range } }
        cache[r] = e
        if all { whole.insert(r) } else { whole.remove(r) }
        arrange()
    }
    private func clear() { cache = [:]; whole = []; days = [:] }

    // MARK: Changing events

    /// An editor can stay open while the source or the account changes in Settings. `from` is the source its event came from.
    private func check(_ from: CalendarSource, _ ids: String...) throws {
        guard from == source, from != .off else { throw CalendarError.otherSource }
        guard ids.allSatisfy({ calendar($0) != nil }) else { throw CalendarError.noCalendar(nil) }
    }
    func save(_ d: EventDraft, over old: CalendarEvent?, from: CalendarSource) async throws {
        try check(from, d.calendarID, old?.calendarID ?? d.calendarID)
        let new: CalendarEvent
        if source == .mac { new = try mac.save(d, over: old) }
        else {
            guard let c = calendar(old?.calendarID ?? d.calendarID), let t = calendar(d.calendarID) else { throw CalendarError.noCalendar(nil) }
            new = try await old == nil ? google.insert(d, in: c) : google.update(old!, d, in: c, target: t)
        }
        guard from == source else { return }
        if old == nil { UserDefaults.standard.set(d.calendarID, forKey: Pref.calendarLast) }
        // In a hidden calendar the event would seem lost.
        if let c = calendar(new.calendarID), !shows(c) { setShown(c, true) }
        replace(old, new)
    }
    func delete(_ e: CalendarEvent, from: CalendarSource) async throws {
        try check(from, e.calendarID)
        if from == .mac { try mac.delete(e) } else { try await google.delete(e) }
        if from == source { replace(e, nil) }
    }
    /// The event as it is now, after someone else changed it.
    func latest(_ e: CalendarEvent, from: CalendarSource) async throws -> CalendarEvent {
        try check(from, e.calendarID)
        if from == .mac { return try mac.latest(e) }
        guard let c = calendar(e.calendarID) else { throw CalendarError.noCalendar(nil) }
        return try await google.event(e.eventID, in: c)
    }
    /// Shows the change at once; the reload then confirms it.
    private func replace(_ old: CalendarEvent?, _ new: CalendarEvent?) {
        for (r, list) in cache {
            var l = list.filter { $0.id != old?.id && $0.id != new?.id }
            if let new, new.overlaps(r.start, r.end) { l.append(new) }
            cache[r] = l
        }
        arrange(); reload()
    }

    // MARK: Settings

    func use(_ s: CalendarSource) {
        guard s != source else { return }
        cancelConnect()
        // An answer still on its way belongs to the old source.
        run += 1; loading = false
        source = s; UserDefaults.standard.set(s.rawValue, forKey: Pref.calendarSource)
        calendars = []; clear(); problem = nil; phase = s == .off ? .off : .loading
        if s == .mac, mac.access == .notDetermined { askAccess() } else { reload(again: true) }
    }
    /// False once the user has answered; then only System Settings can change it.
    var canAsk: Bool { mac.access == .notDetermined }
    func askAccess() { Task { await mac.request(); await load() } }

    /// Without an ID and secret, those in the Keychain are used.
    func connect(_ id: String? = nil, _ secret: String? = nil) {
        guard signIn == nil else { return }
        connecting = true; problem = nil
        signIn = Task {
            var trouble: String?
            do {
                try await google.signIn(clientID: id, clientSecret: secret) { u in await MainActor.run { _ = NSWorkspace.shared.open(u) } }
                NSApp.activate()
            } catch is CancellationError {} catch { trouble = error.localizedDescription }
            signIn = nil; connecting = false
            if source == .google { await load(); if let trouble { problem = trouble } }
        }
    }
    func cancelConnect() { signIn?.cancel() }
    /// Returns a message if something is left to do.
    func disconnect() async -> String? {
        run += 1
        let ids = Set(calendars.map(\.id))
        calendars = []; clear(); phase = .signedOut; known = false; problem = nil; loading = false
        chosen = chosen.filter { !ids.contains($0.key) }; UserDefaults.standard.set(chosen, forKey: Pref.calendarShown)
        if let l = UserDefaults.standard.string(forKey: Pref.calendarLast), ids.contains(l) { UserDefaults.standard.removeObject(forKey: Pref.calendarLast) }
        do { return try await google.disconnect() ? nil : "Kami signed out, but couldn't tell Google. Remove Kami's access in your Google account as well." }
        catch { return error.localizedDescription + " Delete the entry \"Kami Google Calendar\" in Keychain Access." }
    }
}
