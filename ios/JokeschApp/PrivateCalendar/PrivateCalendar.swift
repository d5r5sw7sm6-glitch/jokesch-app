import BackgroundTasks
import EventKit
import SwiftUI

/// Eine belegte Zeit für den Server. Mehr verlässt das iPhone von einem privaten Termin nicht.
struct PrivateBlock: Codable, Hashable {
    let start: String
    let end: String
    let allDay: Bool
}

struct PrivateBlocksInput: Encodable {
    let device: String
    let deviceName: String
    let takeOver: Bool
    let blocks: [PrivateBlock]
}

struct PrivateCalendarStatus: Decodable {
    /// Gerät, das die Zeiten überträgt; nil = ausgeschaltet
    var device: String?
    var deviceName: String?
    var count = 0
}

/// Kalender auf diesem iPhone, z. B. „Family“ in iCloud
struct DeviceCalendar: Identifiable, Hashable {
    let id: String
    let title: String
    let account: String
    let color: Color
}

/// Termin auf diesem iPhone. Titel und Ort bleiben hier, sie dienen nur zum Auswählen.
struct DeviceEvent: Identifiable, Hashable {
    /// Bei Serien für alle Termine gleich
    let key: String
    let calendarId: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let repeats: Bool
    /// Als „frei“ eingetragen, abgesagt oder abgelehnt
    let free: Bool
    var id: String { "\(key)|\(start.timeIntervalSince1970)" }

    var block: PrivateBlock {
        guard allDay else { return PrivateBlock(start: ISODate.string(start), end: ISODate.string(end), allDay: false) }
        // Das Ende liegt je nach Kalender kurz vor oder genau auf Mitternacht; der Server erwartet den Tag danach
        let cal = Calendar.current
        let first = cal.startOfDay(for: start)
        let last = max(first, cal.startOfDay(for: end.addingTimeInterval(-1)))
        return PrivateBlock(start: ISODate.day(first), end: ISODate.day(cal.date(byAdding: .day, value: 1, to: last)!), allDay: true)
    }
}

/// Private Termine als „Termin privat“ im Firmenkalender (Mehr › Privater Kalender).
/// Übertragen wird beim Öffnen der App, sofort bei Änderungen, solange sie läuft, und im Hintergrund, wenn iOS es zulässt.
@MainActor
@Observable
final class PrivateCalendar {
    static let shared = PrivateCalendar()
    /// Muss in project.yml unter BGTaskSchedulerPermittedIdentifiers stehen
    nonisolated static let taskId = "de.jokesch.app.privatkalender"
    /// So weit voraus wird geblockt. HIW übernimmt davon jeweils die nächsten 60 Tage.
    nonisolated static let days = 90

    enum Mode: String, Codable {
        /// jeder Termin blockt
        case alle
        /// nur angetippte Termine blocken, z. B. bei gemeinsamen Kalendern
        case einzeln
    }

    /// Neben der Kennung auch der Name: iCloud vergibt nach einer vollständigen Synchronisierung neue Kennungen
    struct Choice: Codable, Equatable {
        var id: String
        var title: String
        var account: String
        var mode: Mode
    }

    struct Settings: Codable, Equatable {
        var userId: String
        /// Kennung dieses Geräts gegenüber dem Server
        var device = UUID().uuidString
        /// Dieses Gerät ist beim Server eingetragen
        var active = false
        var choices: [Choice] = []
        /// Angetippte Termine bzw. Serien in Kalendern mit `einzeln`
        var picked: Set<String> = []
        /// Ganztägige Termine auch blocken; gilt nur für Kalender mit `alle`
        var allDay = false
        var lastSync: Date?
        /// Zuletzt übertragene Zeiten
        var sent: Set<PrivateBlock>?
    }

    private(set) var settings: Settings?
    private(set) var error: String?
    private(set) var syncing = false
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var again = false
    /// Demo: erfundene Kalender, nichts wird gespeichert oder übertragen
    @ObservationIgnored private var demo = false
    private static let key = "privatkalender"

    private init() {
        settings = Self.stored
    }

    private static var stored: Settings? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    private func save(_ s: Settings) {
        settings = s
        if demo { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.key)
    }

    // MARK: Auswahl

    /// Nach der Anmeldung. Die Auswahl gehört zum Benutzer: Meldet sich ein anderer an, beginnt sie leer.
    func start(userId: String, demo: Bool) {
        self.demo = demo
        error = nil
        settings = demo ? nil : Self.stored
        if settings?.userId != userId { save(Settings(userId: userId)) }
        guard !demo else { return }
        Task { await sync() }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    func mode(of c: DeviceCalendar) -> Mode? { settings?.choices.first { $0.id == c.id }?.mode }

    func setMode(_ mode: Mode?, of c: DeviceCalendar) {
        guard var s = settings else { return }
        s.choices.removeAll { $0.id == c.id }
        if let mode { s.choices.append(Choice(id: c.id, title: c.title, account: c.account, mode: mode)) }
        save(s)
        changed()
    }

    func toggle(_ e: DeviceEvent) {
        guard var s = settings else { return }
        if s.picked.remove(e.key) == nil { s.picked.insert(e.key) }
        save(s)
        changed()
    }

    func setAllDay(_ on: Bool) {
        guard var s = settings else { return }
        s.allDay = on
        save(s)
        changed()
    }

    // MARK: Kalender lesen

    var hasAccess: Bool { demo || EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var denied: Bool { [.denied, .restricted, .writeOnly].contains(EKEventStore.authorizationStatus(for: .event)) }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func calendars() -> [DeviceCalendar] {
        if demo { return PrivateCalendarDemo.calendars }
        return store.calendars(for: .event).filter { $0.type != .birthday }
            .map { DeviceCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "", color: Color(cgColor: $0.cgColor)) }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    /// Kommende Termine dieser Kalender, der nächste zuerst
    func events(in ids: Set<String>) async -> [DeviceEvent] {
        if demo { return PrivateCalendarDemo.events(in: ids) }
        let store = store
        return await Task.detached { Self.read(store, ids) }.value
    }

    nonisolated private static func read(_ store: EKEventStore, _ ids: Set<String>) -> [DeviceEvent] {
        let calendars = store.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
        // Ohne Kalender würde iOS alle durchsuchen
        guard !calendars.isEmpty else { return [] }
        let now = Date()
        let until = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: now))!
        return store.events(matching: store.predicateForEvents(withStart: now, end: until, calendars: calendars)).compactMap { e in
            guard let start = e.startDate, let end = e.endDate, end > now, e.isAllDay || end > start else { return nil }
            let declined = e.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
            return DeviceEvent(key: e.calendarItemExternalIdentifier ?? e.calendarItemIdentifier, calendarId: e.calendar.calendarIdentifier,
                               title: e.title ?? "", start: start, end: end, allDay: e.isAllDay, repeats: e.hasRecurrenceRules,
                               free: e.availability == .free || e.status == .canceled || declined)
        }.sorted { $0.start < $1.start }
    }

    /// Was davon den Firmenkalender blockt. Angetippte Termine immer, auch ganztägige und als „frei“ eingetragene.
    nonisolated static func blocks(_ events: [DeviceEvent], _ s: Settings) -> Set<PrivateBlock> {
        let modes = Dictionary(s.choices.map { ($0.id, $0.mode) }, uniquingKeysWith: { a, _ in a })
        return Set(events.filter { e in
            switch modes[e.calendarId] {
            case .alle: !e.free && (s.allDay || !e.allDay)
            case .einzeln: s.picked.contains(e.key)
            case nil: false
            }
        }.map(\.block))
    }

    // MARK: Übertragen

    /// Etwas hat sich geändert: kurz sammeln, dann übertragen
    func changed() {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    /// Überträgt die Zeiten, wenn sie sich geändert haben oder die letzte Übertragung länger her ist
    func sync(force: Bool = false) async {
        guard !syncing else { again = true; return }
        syncing = true
        defer { syncing = false }
        var force = force
        repeat {
            again = false
            await transfer(force: force)
            force = false
        } while again
    }

    private func transfer(force: Bool) async {
        if demo {
            guard let s = settings else { return }
            DemoStore.shared.setPrivateBlocks(Self.blocks(await events(in: Set(s.choices.map(\.id))), s))
            update(s.userId) { $0.active = true; $0.lastSync = Date() }
            return
        }
        // Ohne Auswahl gibt es nur etwas zu tun, wenn vorher schon Zeiten geblockt waren
        guard let user = settings?.userId, settings?.active == true || settings?.choices.isEmpty == false,
              let token = Keychain.load(StoredSession.self, for: StoredSession.key)?.token else { return }
        guard hasAccess else {
            error = "Die App darf deinen Kalender nicht mehr lesen. Die bisher geblockten Zeiten bleiben stehen."
            return
        }
        guard relink(), let s = settings else { return }
        let blocks = Self.blocks(await events(in: Set(s.choices.map(\.id))), s)
        if !force, s.active, s.sent == blocks, let last = s.lastSync, Date().timeIntervalSince(last) < 600 { return }
        do {
            try await APIClient.sendPrivateBlocks(
                PrivateBlocksInput(device: s.device, deviceName: UIDevice.current.name, takeOver: !s.active, blocks: Array(blocks)), token: token)
            update(user) { $0.active = true; $0.lastSync = Date(); $0.sent = blocks }
            error = nil
        } catch APIError.http(409, let message) {
            // Ein anderes Gerät hat übernommen: hier aufhören, sonst holten sich beide die Übertragung immer wieder zurück
            update(user) { $0.active = false; $0.choices = []; $0.sent = nil }
            error = message
        } catch {
            self.error = error is URLError ? "Keine Verbindung zum Server. Die App versucht es später noch einmal." : error.localizedDescription
        }
    }

    /// Einstellungen ändern, falls sich inzwischen niemand anderes angemeldet hat
    private func update(_ userId: String, _ change: (inout Settings) -> Void) {
        guard var s = settings, s.userId == userId else { return }
        change(&s)
        save(s)
    }

    /// Findet Kalender mit neuer Kennung am Namen wieder. Fehlt einer ganz, wird nichts übertragen,
    /// sonst wären seine Zeiten im Firmenkalender plötzlich frei.
    private func relink() -> Bool {
        guard var s = settings else { return false }
        let existing = calendars()
        for i in s.choices.indices where !existing.contains(where: { $0.id == s.choices[i].id }) {
            let c = s.choices[i]
            guard let found = existing.first(where: { $0.title == c.title && $0.account == c.account }) else {
                error = "Der Kalender „\(c.title)“ ist auf diesem Gerät nicht mehr da. Bis du ihn unten entfernst, bleibt alles geblockt wie zuletzt."
                return false
            }
            s.choices[i].id = found.id
        }
        if s != settings { save(s) }
        return true
    }

    /// Ausgewählte Kalender, die es auf diesem Gerät nicht mehr gibt
    func missing(from existing: [DeviceCalendar]) -> [Choice] {
        (settings?.choices ?? []).filter { c in !existing.contains { $0.id == c.id || ($0.title == c.title && $0.account == c.account) } }
    }

    func remove(_ c: Choice) {
        guard var s = settings else { return }
        s.choices.removeAll { $0.id == c.id }
        save(s)
        error = nil
        changed()
    }

    /// Alles ausschalten; der Server nimmt die geblockten Zeiten wieder aus dem Firmenkalender
    func stop(_ api: APIClient) async throws {
        waiting?.cancel()
        try await api.stopPrivateCalendar()
        if let user = settings?.userId { update(user) { $0.active = false; $0.choices = []; $0.picked = []; $0.sent = nil; $0.lastSync = nil } }
        error = nil
    }

    // MARK: Hintergrund

    /// iOS weckt die App irgendwann danach kurz auf, je nach Nutzung und Akku
    func scheduleRefresh() {
        guard settings?.active == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskId)
        request.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func backgroundRefresh() async {
        scheduleRefresh()
        await sync(force: true)
    }
}
