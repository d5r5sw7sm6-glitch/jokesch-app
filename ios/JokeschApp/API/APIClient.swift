import Foundation
import UIKit
import Observation

enum APIError: LocalizedError {
    case notSignedIn
    case http(Int, String)
    /// Server nicht erreichbar. `reading`: es sollte nur etwas angezeigt werden.
    case offline(reading: Bool)
    /// Benutzername und Passwort stimmen, es fehlt der Code aus der Authenticator-App
    case codeRequired(LoginCodeSource, String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Bitte neu anmelden."
        case .http(_, let message), .codeRequired(_, let message): message
        case .offline(true): "Keine Verbindung zum Server. Dieser Inhalt ist noch nicht auf dem iPhone gespeichert."
        case .offline(false): "Keine Verbindung zum Server. Offline kannst du nur ansehen, aber nichts ändern oder hochladen."
        }
    }
}

/// Zugriff auf den Jokesch App-Server. Jede Anfrage trägt das Sitzungs-Token.
@MainActor
@Observable
final class APIClient {
    @ObservationIgnored private let auth: AuthStore
    /// Summe ungelesener Chat-Nachrichten, für die Markierung am Chat-Tab
    private(set) var unreadTotal = 0
    @ObservationIgnored private let base = AppConfig.serverURL.appending(path: "api")

    /// Server gerade nicht erreichbar: die App zeigt den zuletzt gespeicherten Stand.
    private(set) var isOffline = false
    /// Letzte erfolgreiche Verbindung zum Server (für den Hinweis „Stand von …“)
    private(set) var lastOnline = UserDefaults.standard.object(forKey: DeviceData.lastOnlineKey) as? Date
    @ObservationIgnored private let cache = OfflineCache.shared
    @ObservationIgnored private var offlineDetectedAt: Date?
    @ObservationIgnored private var lastPrefetch: Date?

    init(auth: AuthStore) { self.auth = auth }

    private var demo: DemoStore? { auth.isDemo ? DemoStore.shared : nil }
    /// Demo-Modus ohne Server (Texte in der Oberfläche passen sich an)
    var isDemo: Bool { auth.isDemo }
    var sessionId: Int { auth.sessionId }

    /// Nach dem Abmelden: auch im Arbeitsspeicher nichts vom bisherigen Benutzer behalten
    func forget() {
        unreadTotal = 0
        news = NewsList()
        overtimePending = OvertimePending()
        leavePending = nil
        attachmentCache = [:]
        lastPrefetch = nil
        offlineDetectedAt = nil
        isOffline = false
        lastOnline = nil
    }

    func me() async throws -> AppUser {
        if let demo { return demo.me }
        return try await send("GET", "me")
    }
    func users() async throws -> [AppUser] {
        if let demo { return demo.users }
        return try await send("GET", "users")
    }
    func updateUser(_ id: String, _ update: UserUpdate) async throws -> AppUser {
        if let demo { return demo.updateUser(id, update) }
        return try await send("PATCH", "users/\(id)", update)
    }
    /// Farbe im HIW-Kalender eines Benutzers setzen (nil = keine), nur Admins
    func setHiwColor(of userId: String, to nr: Int?) async throws -> AppUser {
        if let demo { return demo.setHiwColor(of: userId, to: nr) }
        return try await send("PATCH", "users/\(userId)", HiwColorUpdate(hiwKategorie: nr))
    }
    func createUser(_ u: NewUser) async throws -> AppUser {
        if let demo { return demo.createUser(u) }
        return try await send("POST", "users", u)
    }
    func resetPassword(of userId: String, to password: String) async throws {
        if demo != nil { return }
        let _: OK = try await send("POST", "users/\(userId)/password", ["password": password])
    }
    func changeOwnPassword(current: String, new: String) async throws {
        if demo != nil { return }
        let _: OK = try await send("POST", "me/password", ["current": current, "new": new])
    }

    // MARK: Sicherheit (nur Admins)

    func twoFactorStatus() async throws -> TwoFactorStatus {
        if let demo { return demo.twoFactorStatus }
        return try await send("GET", "security/two-factor")
    }
    /// Neuen Eintrag erzeugen; er gilt erst nach `confirmTwoFactor`
    func startTwoFactor(_ entry: TwoFactorEntry, password: String) async throws -> TwoFactorSetup {
        if demo != nil { return DemoStore.twoFactorSetup(entry) }
        return try await send("POST", "security/two-factor/start", ["entry": entry.rawValue, "password": password])
    }
    func confirmTwoFactor(_ entry: TwoFactorEntry, code: String) async throws -> [String] {
        if let demo { return try demo.confirmTwoFactor(entry, code) }
        let r: RecoveryCodes = try await send("POST", "security/two-factor/confirm", ["entry": entry.rawValue, "code": code])
        return r.recoveryCodes
    }
    /// Den gemeinsamen Eintrag „Mitarbeiter“ noch einmal zeigen, für die übrigen Admins
    func showStaffTwoFactor(password: String) async throws -> TwoFactorSetup {
        if demo != nil { return DemoStore.twoFactorSetup(.staff) }
        return try await send("POST", "security/two-factor/staff", ["password": password])
    }
    func setCodeRequired(_ required: Bool, password: String) async throws -> TwoFactorStatus {
        if let demo { return try demo.setCodeRequired(required) }
        return try await send("PUT", "security/two-factor/required", CodeRequirement(required: required, password: password))
    }
    func resetTwoFactor(of userId: String, password: String) async throws -> TwoFactorStatus {
        if let demo { return demo.resetTwoFactor(userId) }
        return try await send("POST", "security/two-factor/reset", ["userId": userId, "password": password])
    }
    func blockedAddresses() async throws -> [BlockedAddress] {
        if let demo { return demo.blockedAddresses }
        return try await send("GET", "security/blocked-addresses")
    }
    func releaseAddress(_ address: String) async throws {
        if let demo { demo.blockedAddresses.removeAll { $0.address == address }; return }
        let _: OK = try await send("POST", "security/blocked-addresses/release", ["address": address])
        await refreshNews()
    }

    // MARK: Anmeldung (ohne Sitzungs-Token)

    nonisolated static func login(username: String, password: String, code: String = "") async throws -> LoginResult {
        var req = URLRequest(url: AppConfig.serverURL.appending(path: "api/auth/login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var fields = ["username": username, "password": password]
        if !code.isEmpty { fields["code"] = code }
        req.httpBody = try JSONEncoder().encode(fields)
        let (data, response) = try await AppConfig.session.data(for: req)
        if (response as? HTTPURLResponse)?.statusCode != 200,
           let missing = try? JSONDecoder().decode(CodeRequiredBody.self, from: data) {
            throw APIError.codeRequired(missing.codeRequired, missing.error)
        }
        try check(data, response)
        return try JSONDecoder().decode(LoginResult.self, from: data)
    }

    /// Private Zeiten übertragen; auch im Hintergrund, wenn die App noch nicht wieder angemeldet gestartet ist
    nonisolated static func sendPrivateBlocks(_ input: PrivateBlocksInput, token: String) async throws {
        var req = URLRequest(url: AppConfig.serverURL.appending(path: "api/calendar/private"))
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        req.httpBody = try JSONEncoder().encode(input)
        let (data, response) = try await AppConfig.session.data(for: req)
        try check(data, response)
    }

    nonisolated static func logout(token: String) async {
        var req = URLRequest(url: AppConfig.serverURL.appending(path: "api/auth/logout"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try? await AppConfig.session.data(for: req)
    }

    func customers() async throws -> [Customer] {
        if let demo { return demo.customers.sorted { $0.name < $1.name } }
        return try await send("GET", "customers")
    }
    func createCustomer(_ c: NewCustomer) async throws -> Customer {
        if let demo { return demo.createCustomer(c) }
        return try await send("POST", "customers", c)
    }
    /// Alle sichtbaren Projekte, auch die archivierten (`archived`)
    func projects() async throws -> [Project] {
        if let demo { return demo.projects }
        return try await send("GET", "projects", query: ["archiv": "1"])
    }
    /// Ins Archiv verschieben (`true`) oder wiederherstellen (`false`)
    func setArchived(_ archived: Bool, project id: String) async throws -> Project {
        if let demo { return demo.setArchived(archived, project: id) }
        return try await send("POST", "projects/\(id)/\(archived ? "archive" : "restore")")
    }

    // MARK: Projektmappen aus ProMap (nur ansehen)

    /// Mappen mit Häkchen „In der Jokesch-App zeigen“: ohne Projekt oder in einem, das man sehen darf
    func promapJournals() async throws -> [ProMapJournal] {
        if let demo { return demo.promapJournals }
        return try await send("GET", "promap/shown")
    }
    /// Sucht in denselben Mappen: Titel, Kunde, Adresse, HIW-Nummer und Text auf den Seiten
    func searchPromap(_ query: String) async throws -> ProMapSearchResult {
        if let demo { return demo.searchPromap(query) }
        return try await send("GET", "promap/search", query: ["q": query])
    }
    /// Häkchen ausschalten; die Mappe selbst bleibt in ProMap unverändert
    func hidePromap(_ id: String) async throws {
        if let demo { demo.hidePromap(id); return }
        let _: OK = try await send("PUT", "promap/journals/\(id)/visibility", ProMapVisibility(visible: false, projectId: nil))
    }
    /// Mappe einem Projekt zuordnen; `nil` macht sie wieder zum eigenen Eintrag
    func assignPromap(_ id: String, to projectId: String?) async throws {
        if let demo { demo.assignPromap(id, to: projectId); return }
        let _: OK = try await send("PUT", "promap/journals/\(id)/visibility", ProMapVisibility(visible: true, projectId: projectId))
    }

    func createProject(_ p: NewProject) async throws -> Project {
        if let demo { return demo.createProject(p) }
        return try await send("POST", "projects", p)
    }
    func updateMembers(_ projectId: String, _ m: MemberUpdate) async throws -> Project {
        if let demo { return demo.updateMembers(projectId, m) }
        return try await send("PUT", "projects/\(projectId)/members", m)
    }

    func updateContacts(_ projectId: String, _ contacts: [ProjectContact]) async throws -> Project {
        if let demo { return demo.updateContacts(projectId, contacts) }
        return try await send("PUT", "projects/\(projectId)/contacts", contacts)
    }

    // MARK: Chat (Firmen-Chat und ein Chat pro Projekt). Neue Nachrichten holt die App regelmäßig ab.

    func chats() async throws -> [ChatThread] {
        if let demo {
            unreadTotal = demo.unreadTotal
            return demo.visibleChats()
        }
        let list: [ChatThread] = try await send("GET", "chats")
        unreadTotal = list.reduce(0) { $0 + $1.unreadCount }
        return list
    }
    /// Der Chat eines Projekts
    func chat(for project: Project) async throws -> ChatThread {
        if let demo {
            return demo.chats.first { $0.projectId == project.id }
                ?? ChatThread(id: "chat-\(project.id)", title: "\(project.customerName) – \(project.name)", projectId: project.id)
        }
        return try await send("GET", "projects/\(project.id)/chat")
    }
    func messages(in chatId: String) async throws -> [ChatMessage] {
        if let demo { return demo.messages.filter { $0.chatId == chatId }.sorted { $0.createdAt < $1.createdAt } }
        return try await send("GET", "chats/\(chatId)/messages")
    }
    func markRead(_ chatId: String) async {
        if let demo {
            demo.markRead(chatId)
            unreadTotal = demo.unreadTotal
            news = demo.news
            return
        }
        do { let _: OK = try await send("POST", "chats/\(chatId)/read") } catch {}
        _ = try? await chats()
        await refreshNews()
    }

    // MARK: Neuigkeiten (Glocke und Zahl am App-Symbol)

    private(set) var news = NewsList()

    func refreshNews() async {
        if let demo { news = demo.news; return }
        guard let fresh: NewsList = try? await send("GET", "news"), auth.state == .signedIn else { return }
        news = fresh
        PushCenter.shared.setBadge(fresh.total)
    }
    func markNewsRead(_ ids: [String]) async {
        if let demo {
            demo.readNews.formUnion(ids)
        } else {
            do { let _: OK = try await send("POST", "news/read", ["ids": ids]) } catch {}
        }
        await refreshNews()
    }
    /// Dieses Gerät bekommt ab jetzt die Mitteilungen des angemeldeten Benutzers
    func registerDevice(token: String, sandbox: Bool) async {
        struct Device: Encodable { let token: String; let sandbox: Bool }
        do { let _: OK = try await send("POST", "devices", Device(token: token, sandbox: sandbox)) } catch {}
    }

    func sendMessage(_ body: String, attachments: [ChatAttachment] = [], location: ChatLocation? = nil,
                     to chatId: String, id: String) async throws -> ChatMessage {
        if let demo {
            let sent = demo.send(body, attachments: attachments, location: location, to: chatId)
            // Demo: nach ein paar Sekunden antwortet ein Kollege (erscheint als ungelesen, wenn man den Chat verlassen hat)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                demo.simulateReply(in: chatId)
                guard let self, self.isDemo else { return }
                self.unreadTotal = demo.unreadTotal
                self.news = demo.news
            }
            return sent
        }
        // 1. Anhänge hochladen, 2. Nachricht mit deren IDs senden
        var ids: [String] = []
        for a in attachments {
            guard let data = a.data else { continue }
            let res = try await raw("POST", "chats/\(chatId)/attachments", query: ["name": a.fileName], body: data)
            let uploaded = try JSONDecoder().decode(ChatAttachment.self, from: res)
            attachmentCache[uploaded.id] = data
            ids.append(uploaded.id)
        }
        var sent: ChatMessage = try await send("POST", "chats/\(chatId)/messages",
                                               NewChatMessage(id: id, body: body, attachmentIds: ids, location: location))
        for i in sent.attachments.indices { sent.attachments[i].data = attachmentCache[sent.attachments[i].id] }
        return sent
    }
    func toggleReaction(_ emoji: String, on message: ChatMessage) async throws -> ChatMessage {
        if let demo { return demo.toggleReaction(emoji, on: message.id) ?? message }
        return try await send("POST", "chats/\(message.chatId)/messages/\(message.id)/reactions", ["emoji": emoji])
    }

    /// Bereits geladene Anhänge (Fotos/Dateien ändern sich nie)
    @ObservationIgnored private var attachmentCache: [String: Data] = [:]

    /// Inhalt eines Anhangs; vom Server nur einmal geladen.
    func attachmentData(_ a: ChatAttachment, in chatId: String) async throws -> Data {
        if let data = a.data ?? attachmentCache[a.id] { return data }
        if demo != nil { return Data() }
        let data = try await raw("GET", "chats/\(chatId)/attachments/\(a.id)")
        if attachmentCache.count > 200 { attachmentCache.removeAll() }
        attachmentCache[a.id] = data
        return data
    }

    // MARK: Kalender (gemeinsamer Google-Kalender, den auch HIW abgleicht)

    /// Termine ab gestern bis zwei Monate voraus.
    func events(from: Date = Date().addingTimeInterval(-86_400),
                to: Date = Date().addingTimeInterval(61 * 86_400)) async throws -> [CalendarEvent] {
        if let demo { return demo.events.sorted { $0.start < $1.start } }
        let list: [CalendarEvent] = try await send("GET", "calendar/events",
                                                   query: ["from": ISODate.string(from), "to": ISODate.string(to)])
        return list.sorted { $0.start < $1.start }
    }
    /// Volltextsuche: Titel, Kunde, Ort und Notiz, zwei Jahre zurück und ein Jahr voraus.
    /// Kommende Termine zuerst, danach vergangene (neueste zuerst).
    func searchEvents(_ query: String) async throws -> [CalendarEvent] {
        if let demo { return demo.searchEvents(query) }
        return try await send("GET", "calendar/search", query: ["q": query])
    }
    @discardableResult
    func addEvent(_ e: EventInput) async throws -> CalendarEvent {
        if let demo { return demo.addEvent(e) }
        return try await send("POST", "calendar/events", e)
    }
    @discardableResult
    func updateEvent(_ id: String, _ e: EventInput) async throws -> CalendarEvent {
        if let demo { return demo.updateEvent(id, e) }
        return try await send("PATCH", "calendar/events/\(id)", e)
    }
    func deleteEvent(_ id: String) async throws {
        if let demo { demo.events.removeAll { $0.id == id }; return }
        let _: OK = try await send("DELETE", "calendar/events/\(id)")
    }
    func privateCalendarStatus() async throws -> PrivateCalendarStatus {
        if let demo { return PrivateCalendarStatus(device: PrivateCalendar.shared.settings?.device, count: demo.privateBlockCount) }
        return try await send("GET", "calendar/private")
    }
    func stopPrivateCalendar() async throws {
        if let demo { demo.setPrivateBlocks([]); return }
        let _: PrivateCalendarStatus = try await send("DELETE", "calendar/private")
    }
    /// Farben (Unterkategorien) des HIW-Kalenders; bleiben für die Sitzung im Speicher
    func hiwCategories() async throws -> [HiwCategory] {
        if let demo { return demo.hiwCategories }
        if let cached = hiwCategoryCache { return cached }
        let list: [HiwCategory] = try await send("GET", "hiw/categories")
        hiwCategoryCache = list
        return list
    }
    private var hiwCategoryCache: [HiwCategory]?

    /// Kunden aus HIW suchen (Name, Firma, Straße, Ort, PLZ oder Kundennummer), höchstens 300 Treffer (plus einer als Zeichen für „mehr“), beste zuerst
    func hiwCustomers(matching query: String) async throws -> [HiwCustomer] {
        if let demo { return demo.hiwCustomers(matching: query) }
        return try await send("GET", "hiw/customers", query: ["q": query])
    }

    /// Aktuelle Stufen für schon bekannte Kunden („Zuletzt angesehen“)
    func hiwTiers(_ kundnr: [Int]) async throws -> [HiwCustomerTier] {
        guard !kundnr.isEmpty else { return [] }
        if let demo { return kundnr.map { nr in HiwCustomerTier(kundnr: nr, stufe: demo.demoHiwCustomers.first { $0.kundnr == nr }?.stufe) } }
        return try await send("GET", "hiw/customers/stufen", query: ["nr": kundnr.map(String.init).joined(separator: ",")])
    }

    /// Kunde mit allen Kontaktfeldern aus HIW (nur lesen)
    func hiwCustomer(_ kundnr: Int) async throws -> HiwCustomerDetail {
        if let demo { return try demo.hiwCustomer(kundnr) }
        return try await send("GET", "hiw/customers/\(kundnr)")
    }

    /// Offene Aufträge eines Kunden, neueste zuerst
    func hiwOrders(of kundnr: Int) async throws -> HiwOrderPage {
        if let demo { return HiwOrderPage(orders: demo.hiwOrders.filter { $0.kunde.kundnr == kundnr }, more: false) }
        return try await send("GET", "hiw/customers/\(kundnr)/auftraege")
    }

    /// Alle offenen Aufträge durchsuchen (Nummer, Kunde, Anschrift, Gerät); ohne Suchwort die neuesten
    func hiwOrders(matching query: String) async throws -> HiwOrderPage {
        if let demo { return HiwOrderPage(orders: demo.hiwOrders(matching: query), more: false) }
        return try await send("GET", "hiw/auftraege", query: ["q": query])
    }

    /// Kartei des Kunden (Rechnungen und Lieferscheine), neueste zuerst, 200 je Abruf
    func hiwKartei(_ kundnr: Int, offset: Int = 0) async throws -> HiwKarteiPage {
        if let demo { return demo.hiwKartei(kundnr) }
        return try await send("GET", "hiw/customers/\(kundnr)/kartei", query: offset > 0 ? ["offset": String(offset)] : [:])
    }

    // MARK: Überstunden und Freizeit

    /// Eigene Rechte und Zahl der wartenden Anträge, für „Mehr“ und die Markierung am Tab
    private(set) var overtimePending = OvertimePending()

    func refreshOvertimePending() async {
        await refreshLeavePending()
        if let demo { overtimePending = demo.overtimePending; return }
        if let p: OvertimePending = try? await send("GET", "overtime/pending") { overtimePending = p }
    }
    /// Eigenes Stundenkonto
    func overtime() async throws -> OvertimeOverview {
        if let demo { return demo.overtime(of: demo.me.id) }
        return try await send("GET", "overtime")
    }
    func saveOvertime(_ input: OvertimeInput, id: String?) async throws {
        if let demo {
            try demo.saveOvertime(input, id: id)
        } else if let id {
            let _: OvertimeEntry = try await send("PUT", "overtime/\(id)", input)
        } else {
            let _: OvertimeEntry = try await send("POST", "overtime", input)
        }
        await refreshOvertimePending()
    }
    func deleteOvertime(_ id: String) async throws {
        if let demo {
            demo.overtimeEntries.removeAll { $0.id == id }
        } else {
            let _: OK = try await send("DELETE", "overtime/\(id)")
        }
        await refreshOvertimePending()
    }
    func overtimeRequests() async throws -> OvertimeRequests {
        if let demo { return demo.overtimeRequests }
        return try await send("GET", "overtime/requests")
    }
    func decideOvertime(_ id: String, _ decision: OvertimeDecision) async throws {
        if let demo { try demo.decideOvertime(id, decision); return }
        let _: OvertimeEntry = try await send("POST", "overtime/\(id)/decision", decision)
    }
    func overtimeAccounts() async throws -> [OvertimeAccount] {
        if let demo { return demo.overtimeAccounts }
        return try await send("GET", "overtime/accounts")
    }
    func overtime(of userId: String) async throws -> OvertimeOverview {
        if let demo { return demo.overtime(of: userId) }
        return try await send("GET", "overtime/accounts/\(userId)")
    }
    func bookTimeOff(_ b: TimeOffBooking) async throws {
        if let demo { try demo.bookTimeOff(b); return }
        let _: OvertimeEntry = try await send("POST", "overtime/bookings", b)
    }
    func deleteTimeOffBooking(_ id: String) async throws {
        if let demo { demo.overtimeEntries.removeAll { $0.id == id }; return }
        let _: OK = try await send("DELETE", "overtime/bookings/\(id)")
    }
    func setOvertimeStart(_ minutes: Int, for userId: String) async throws {
        if let demo { demo.setOvertimeStart(minutes, for: userId); return }
        let _: OvertimeAccount = try await send("PUT", "overtime/accounts/\(userId)/start", ["minutes": minutes])
    }
    /// Excel-Tabelle für einen Zeitraum (yyyy-MM-dd)
    func overtimeExport(from: String, to: String) async throws -> Data {
        if demo != nil { throw APIError.http(503, "Im Demo-Modus gibt es keine Excel-Tabelle.") }
        return try await raw("GET", "overtime/export", query: ["from": from, "to": to])
    }
    func sendTestMail(to userId: String) async throws {
        if demo != nil { throw APIError.http(503, "Im Demo-Modus werden keine E-Mails verschickt.") }
        let _: OK = try await send("POST", "overtime/mail-test", ["userId": userId])
    }

    // MARK: Urlaub

    /// Eigene Rechte und wartende Anträge; nil, solange der Server den Bereich noch nicht kennt
    private(set) var leavePending: LeavePending?

    func refreshLeavePending() async {
        if let demo { leavePending = demo.leave.pending; return }
        if let p: LeavePending = try? await send("GET", "leave/pending") { leavePending = p }
    }
    /// Eigenes Konto und eigene Anträge
    func leave(year: Int) async throws -> LeaveOverview {
        if let demo { return demo.leave.overview(year) }
        return try await send("GET", "leave", query: ["year": String(year)])
    }
    func checkLeave(_ input: LeaveInput) async throws -> LeaveCheck {
        if let demo { return demo.leave.check(input) }
        return try await send("POST", "leave/check", input)
    }
    func requestLeave(_ input: LeaveInput) async throws {
        if let demo { try demo.leave.create(input) } else { let _: LeaveRequest = try await send("POST", "leave", input) }
        await refreshLeavePending()
    }
    func leaveRequests() async throws -> LeaveRequests {
        if let demo { return demo.leave.requestLists }
        return try await send("GET", "leave/requests")
    }
    func leaveDetail(_ id: String) async throws -> LeaveDetail {
        if let demo { return try demo.leave.detail(id) }
        return try await send("GET", "leave/requests/\(id)")
    }
    func decideLeave(_ id: String, _ decision: LeaveDecision) async throws {
        if let demo { try demo.leave.decide(id, decision) } else {
            let _: LeaveRequest = try await send("POST", "leave/requests/\(id)/decision", decision)
        }
        await refreshLeavePending()
    }
    func withdrawLeave(_ id: String) async throws {
        if let demo { demo.leave.withdraw(id) } else { let _: LeaveRequest = try await send("POST", "leave/requests/\(id)/withdraw") }
        await refreshLeavePending()
    }
    /// Genehmigte freie Tage zurückgeben; das muss noch bestätigt werden
    func cancelLeave(_ id: String) async throws {
        if demo != nil { return }
        let _: LeaveRequest = try await send("POST", "leave/requests/\(id)/cancel")
    }
    func leaveAccounts(year: Int) async throws -> [LeaveAccount] {
        if let demo { return demo.leave.accounts(year) }
        return try await send("GET", "leave/accounts", query: ["year": String(year)])
    }
    func leaveAccount(of userId: String, year: Int) async throws -> LeaveAccountDetail {
        if let demo { return demo.leave.accountDetail(userId, year) }
        return try await send("GET", "leave/accounts/\(userId)", query: ["year": String(year)])
    }
    func saveLeaveAccount(of userId: String, _ input: LeaveAccountInput) async throws -> LeaveAccountDetail {
        if let demo { return try demo.leave.save(userId, input) }
        return try await send("PUT", "leave/accounts/\(userId)", input)
    }
    func leaveCalendar(from: String, to: String) async throws -> LeaveCalendarData {
        if let demo { return demo.leave.calendar(from, to) }
        return try await send("GET", "leave/calendar", query: ["from": from, "to": to])
    }
    func leaveRules() async throws -> LeaveRules {
        if let demo { return demo.leave.rules }
        return try await send("GET", "leave/rules")
    }
    func addLeaveBlock(_ b: LeaveBlockInput) async throws -> LeaveRules {
        if let demo { return demo.leave.addBlock(b) }
        return try await send("POST", "leave/blocks", b)
    }
    func removeLeaveBlock(_ id: String) async throws -> LeaveRules {
        if let demo { return demo.leave.removeBlock(id) }
        return try await send("DELETE", "leave/blocks/\(id)")
    }

    // MARK: Lieferscheine (iPad und iPhone)

    /// Firmenangaben für das PDF; bleiben offline verfügbar
    func deliveryNoteInfo() async throws -> DeliveryNoteInfo {
        if demo != nil { return DemoStore.deliveryNoteInfo }
        return try await send("GET", "delivery-notes/info")
    }
    /// Eigene Entwürfe und die letzten abgeschlossenen, ohne Inhalt
    func deliveryNotes() async throws -> [DeliveryNoteRow] {
        if let demo { return demo.deliveryNoteRows }
        return try await send("GET", "delivery-notes")
    }
    /// Häufig und zuletzt benutzte Produkte und Arbeiten
    func deliveryNoteSuggestions() async throws -> NoteSuggestions {
        if demo != nil { return DemoStore.noteSuggestions }
        return try await send("GET", "delivery-notes/suggestions")
    }
    /// Was von diesen HIW-Aufträgen schon auf Lieferscheinen steht (höchstens 50 Aufträge)
    func orderDeliveries(_ orders: [Int]) async throws -> [OrderDelivery] {
        if let demo { return demo.orderDeliveries(orders) }
        return try await send("GET", "delivery-notes/orders", query: ["nr": orders.map(String.init).joined(separator: ",")])
    }
    func deliveryNote(_ id: String) async throws -> DeliveryNoteDetail {
        if let demo { return try demo.deliveryNote(id) }
        return try await send("GET", "delivery-notes/\(id)")
    }
    /// Entwurf sichern, Antwort ist der Zeitstempel des Servers
    func saveDeliveryNote(_ note: DeliveryNote) async throws -> String {
        if let demo { return demo.saveDeliveryNote(note) }
        let row: DeliveryNoteRow = try await send("PUT", "delivery-notes/\(note.id)", DeliveryNoteDraft(customerName: note.customer.name, data: note))
        return row.updatedAt
    }
    func deleteDeliveryNote(_ id: String) async throws {
        if let demo { demo.deleteDeliveryNote(id); return }
        let _: OK = try await send("DELETE", "delivery-notes/\(id)")
    }
    func deliveryNoteNumber(_ id: String) async throws -> String {
        if let demo { return demo.deliveryNoteNumber(id) }
        let r: [String: String] = try await send("POST", "delivery-notes/\(id)/number")
        return r["number"] ?? ""
    }
    /// PDF ablegen; danach ist der Lieferschein auf dem Server gesperrt
    func finishDeliveryNote(_ id: String, pdf: Data, signedBy: String?, projectId: String?) async throws -> DeliveryNoteRow {
        if let demo { return try demo.finishDeliveryNote(id, pdf: pdf, signedBy: signedBy, projectId: projectId) }
        var query: [String: String] = [:]
        if let signedBy { query["signedBy"] = signedBy }
        if let projectId { query["projectId"] = projectId }
        let data = try await raw("PUT", "delivery-notes/\(id)/pdf", query: query, body: pdf)
        return try JSONDecoder().decode(DeliveryNoteRow.self, from: data)
    }
    func deliveryNotePDF(_ id: String) async throws -> Data {
        if let demo { return demo.deliveryNotePDFs[id] ?? Data() }
        return try await raw("GET", "delivery-notes/\(id)/pdf")
    }
    func sendDeliveryNote(_ id: String, _ s: DeliveryNoteSend) async throws -> DeliveryNoteSent {
        if demo != nil {
            return DeliveryNoteSent(sent: ([s.customerEmail].compactMap { $0 } + (s.office ? [DemoStore.deliveryNoteInfo.officeEmail] : [])).map { .init(to: $0) },
                                    failed: [], termsMissing: false)
        }
        return try await send("POST", "delivery-notes/\(id)/send", s)
    }

    // MARK: Fotos und Dateien im Projektordner und im Bereich „Daten“

    /// Pfad auf dem Server: ein Projekt oder der Bereich „Daten“ (`datenAreaId`)
    nonisolated static func area(_ id: String) -> String {
        switch id {
        case datenAreaId: "daten"
        case promapAreaId: "promap"
        default: "projects/\(id)"
        }
    }

    /// Die neuesten Fotos aus dem Ordner "Fotos" (max. 60).
    func photos(in projectId: String) async throws -> [ProjectPhoto] {
        if let demo { return demo.projectPhotos(projectId) }
        let images = try await files(in: projectId, path: "Fotos")
            .filter { !$0.isFolder && $0.isImage }
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            .prefix(60)
        var result: [ProjectPhoto] = []
        for f in images {
            if let data = try? await fileData(in: projectId, path: f.path) {
                result.append(ProjectPhoto(id: f.path, data: data, uploadedBy: "", createdAt: f.modified ?? Date()))
            }
        }
        return result
    }

    /// Foto in den Ordner "Fotos" hochladen, Name mit Datum und Uhrzeit.
    func uploadPhoto(_ data: Data, to projectId: String) async throws -> ProjectPhoto {
        if let demo {
            let photo = ProjectPhoto(id: UUID().uuidString, data: data, uploadedBy: demo.me.displayName, createdAt: Date())
            demo.photos[projectId, default: []].insert(photo, at: 0)
            return photo
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        // Endung nach dem echten Inhalt; RAW-Fotos werden zu JPEG, damit sie überall angezeigt werden
        let (photo, ext) = ImageFormat.forUpload(data)
        let file = try await upload(photo, to: projectId, path: "Fotos/Foto \(f.string(from: Date())).\(ext)")
        return ProjectPhoto(id: file.path, data: photo, uploadedBy: auth.user?.displayName ?? "", createdAt: Date())
    }

    func files(in projectId: String, path: String) async throws -> [ProjectFile] {
        if let demo { return demo.files(projectId, path) }
        return try await send("GET", "\(Self.area(projectId))/files", query: ["path": path])
    }

    /// Ordner und Dateien, deren Name den Suchtext enthält, in allen Unterordnern
    func searchFiles(in projectId: String, _ query: String) async throws -> FileSearchResult {
        if let demo { return demo.searchFiles(projectId, query) }
        return try await send("GET", "\(Self.area(projectId))/files/search", query: ["q": query])
    }

    /// Datei herunterladen und für die Vorschau bereitlegen
    func previewRequest(for f: ProjectFile, in areaId: String) async throws -> PreviewRequest {
        // eigener Unterordner, damit die Vorschau den echten Dateinamen zeigt
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url: URL
        if f.size > FileThumbnails.maxBytes, !isDemo {
            url = dir.appending(path: f.name)
            try await downloadFile(in: areaId, path: f.path, to: url)
        } else {
            let shown = ImageFormat.forPreview(f.name, try await fileData(in: areaId, path: f.path))
            url = dir.appending(path: shown.name)
            try shown.data.write(to: url)
        }
        return PreviewRequest(urls: [url], start: 0, serverPaths: [url: f.path])
    }

    func fileData(in projectId: String, path: String) async throws -> Data {
        if let demo { return demo.fileData[projectId + "|" + path] ?? Data() }
        return try await raw("GET", "\(Self.area(projectId))/files/content", query: ["path": path])
    }

    /// Große Dateien (meist Videos) direkt auf die Platte laden statt in den Arbeitsspeicher; ohne Offline-Kopie
    func downloadFile(in projectId: String, path: String, to target: URL) async throws {
        let session = auth.sessionId
        let req = try await request("GET", "\(Self.area(projectId))/files/content", query: ["path": path])
        do {
            let (tmp, response) = try await AppConfig.session.download(for: req)
            guard session == auth.sessionId else { throw APIError.notSignedIn }
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            if (response as? HTTPURLResponse)?.statusCode == 401 { auth.signOut() }
            try Self.check(ok ? Data() : (try? Data(contentsOf: tmp)) ?? Data(), response)
            try FileManager.default.moveItem(at: tmp, to: target)
            wentOnline()
        } catch {
            guard Self.isConnectionProblem(error) else { throw error }
            wentOffline()
            throw APIError.offline(reading: true)
        }
    }

    /// `replace`: vorhandene Datei gleichen Namens ersetzen (sonst hängt der Server „(2)“ an)
    @discardableResult
    func upload(_ data: Data, to projectId: String, path: String, replace: Bool = false) async throws -> ProjectFile {
        if let demo { return demo.saveFile(projectId, path, data) }
        var query = ["path": path]
        if replace { query["replace"] = "1" }
        let body = try await raw("PUT", "\(Self.area(projectId))/files", query: query, body: data)
        return try JSONDecoder().decode(ProjectFile.self, from: body)
    }

    func createFolder(in projectId: String, path: String) async throws {
        if let demo { demo.createFolder(projectId, path); return }
        let _: OK = try await send("POST", "\(Self.area(projectId))/folders", ["path": path])
    }

    func deleteFile(in projectId: String, path: String) async throws {
        if let demo { demo.deleteFile(projectId, path); return }
        let _: OK = try await send("DELETE", "\(Self.area(projectId))/files", query: ["path": path])
    }

    // MARK: Kunden-Links

    func shares(of projectId: String) async throws -> [ProjectShare] {
        if let demo { return demo.shares[projectId, default: []] }
        return try await send("GET", "projects/\(projectId)/shares")
    }

    func createShare(_ s: NewShare, for projectId: String) async throws -> ProjectShare {
        if let demo { return demo.createShare(s, projectId) }
        return try await send("POST", "projects/\(projectId)/shares", s)
    }

    func deleteShare(_ shareId: String, of projectId: String) async throws {
        if let demo { demo.shares[projectId]?.removeAll { $0.id == shareId }; return }
        let _: OK = try await send("DELETE", "projects/\(projectId)/shares/\(shareId)")
    }

    // MARK: Offline

    /// Wichtige Inhalte vorab laden, damit sie auch ohne Internet da sind:
    /// Projekte, Kunden, Chats und Termine von 30 Tagen zurück bis 4 Monate voraus.
    func prefetchForOffline() async {
        guard !isDemo else { return }
        if let lastPrefetch, Date().timeIntervalSince(lastPrefetch) < 600 { return }
        lastPrefetch = Date()
        _ = try? await projects()
        _ = try? await promapJournals()
        _ = try? await customers()
        _ = try? await chats()
        _ = try? await files(in: datenAreaId, path: "")
        let now = Date()
        _ = try? await events(from: now.addingTimeInterval(-30 * 86_400), to: now.addingTimeInterval(120 * 86_400))
        await cache.trim()
    }

    private func wentOnline() {
        offlineDetectedAt = nil
        if isOffline { isOffline = false }
        let now = Date()
        lastOnline = now
        UserDefaults.standard.set(now, forKey: DeviceData.lastOnlineKey)
    }

    private func wentOffline() {
        offlineDetectedAt = Date()
        if !isOffline { isOffline = true }
    }

    /// Kein Netz, Server aus oder Zwischenstation (Router/Caddy) meldet, dass der App-Server fehlt
    nonisolated private static func isConnectionProblem(_ error: Error) -> Bool {
        if case APIError.http(let status, _) = error { return [502, 503, 504].contains(status) }
        guard let e = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
                .secureConnectionFailed, .cannotLoadFromNetwork].contains(e.code)
    }

    /// Termine liegen als eine gemeinsame Liste im Speicher, alles andere pro Anfrage.
    private func cachedRead(_ path: String, _ query: [String: String]) async -> Data? {
        if path == "calendar/events", let from = query["from"].flatMap(ISODate.parse), let to = query["to"].flatMap(ISODate.parse) {
            return await cache.events(from: from, to: to)
        }
        return await cache.load(OfflineCache.key(path, query))
    }

    private func storeRead(_ data: Data, _ path: String, _ query: [String: String]) async {
        if path == "calendar/events", let from = query["from"].flatMap(ISODate.parse), let to = query["to"].flatMap(ISODate.parse) {
            await cache.mergeEvents(data, from: from, to: to)
        } else {
            await cache.store(data, for: OfflineCache.key(path, query))
        }
    }

    private struct ErrorBody: Decodable { let error: String }
    private struct CodeRequiredBody: Decodable { let error: String; let codeRequired: LoginCodeSource }
    private struct Empty: Encodable {}
    private struct OK: Decodable {}

    private func send<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:]) async throws -> T {
        try await send(method, path, Optional<Empty>.none, query: query)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, _ body: B?,
                                                   query: [String: String] = [:]) async throws -> T {
        let data = try await raw(method, path, query: query, json: try body.map { try JSONEncoder().encode($0) })
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func request(_ method: String, _ path: String, query: [String: String]) async throws -> URLRequest {
        var req = URLRequest(url: base.appending(path: path).withQuery(query))
        req.httpMethod = method
        req.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        return req
    }

    /// Anfrage mit Sitzungs-Token; liefert die rohe Antwort (z. B. Dateiinhalt).
    /// Antworten zum Ansehen (GET) werden gespeichert und ohne Verbindung von dort geliefert.
    private func raw(_ method: String, _ path: String, query: [String: String] = [:],
                     json: Data? = nil, body: Data? = nil) async throws -> Data {
        let isRead = method == "GET"
        let session = auth.sessionId
        // Gerade erst festgestellt, dass der Server fehlt: gespeicherten Stand sofort zeigen statt erneut zu warten
        if isRead, let offlineDetectedAt, Date().timeIntervalSince(offlineDetectedAt) < 30,
           let cached = await cachedRead(path, query) {
            return cached
        }
        var req = try await request(method, path, query: query)
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = json
        } else if let body {
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        if isRead { req.timeoutInterval = 20 }
        do {
            let (data, response) = try await AppConfig.session.data(for: req)
            // Inzwischen abgemeldet: die Antwort weder zeigen noch speichern
            guard session == auth.sessionId else { throw APIError.notSignedIn }
            if (response as? HTTPURLResponse)?.statusCode == 401 { auth.signOut() }
            try Self.check(data, response)
            wentOnline()
            if isRead { await storeRead(data, path, query) }
            return data
        } catch {
            guard session == auth.sessionId else { throw APIError.notSignedIn }
            guard Self.isConnectionProblem(error) else {
                if error is APIError { wentOnline() }
                throw error
            }
            wentOffline()
            if isRead, let cached = await cachedRead(path, query) { return cached }
            throw APIError.offline(reading: isRead)
        }
    }

    nonisolated private static func check(_ data: Data, _ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = (try? JSONDecoder().decode(ErrorBody.self, from: data)).map { $0.error } ?? "Serverfehler (\(status))"
            throw APIError.http(status, msg)
        }
    }
}
