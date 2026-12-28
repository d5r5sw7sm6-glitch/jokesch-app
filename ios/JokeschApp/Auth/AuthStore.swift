import Foundation
import Observation

@MainActor
@Observable
final class AuthStore {
    enum State { case loading, signedOut, signedIn }

    private(set) var state: State = .loading
    private(set) var user: AppUser? {
        didSet { DeliveryNoteStore.shared.owner = isDemo ? DeliveryNoteStore.demoOwner : user?.id }
    }
    /// Demo-Modus: Beispieldaten, kein Server, keine Anmeldung.
    private(set) var isDemo = false
    var errorMessage: String?
    /// Hinweis auf der Anmeldeseite, kein Fehler
    private(set) var notice: String?
    /// Passwort stimmt, es fehlt noch der Code; sagt auch, woher er kommt
    var codeRequired: LoginCodeSource?

    private var token: String?
    /// Wechselt mit jeder An- und Abmeldung: Antworten einer früheren Sitzung werden damit verworfen
    private(set) var sessionId = 0
    /// Anmeldung ist gespeichert, auch wenn sie sich ohne Netz gerade nicht prüfen lässt
    var hasSession: Bool { token != nil }
    @ObservationIgnored private var wiping: Task<Void, Never>?

    /// Beim Start: gespeicherte Anmeldung laden und prüfen.
    func restore() async {
        guard state == .loading else { return }
        Keychain.delete(StoredSession.demoKey)
        token = Keychain.load(StoredSession.self, for: StoredSession.key)?.token
        DeviceData.removeOpenedFiles()
        // Vor dem Löschen: Lieferscheine früherer App-Versionen dem gespeicherten Benutzer zuordnen
        if token != nil, DeliveryNoteStore.shared.hasUnowned,
           let data = await OfflineCache.shared.load(OfflineCache.key("me", [:])),
           let me = try? JSONDecoder().decode(AppUser.self, from: data) {
            DeliveryNoteStore.shared.adopt(for: me.id)
        }
        // Ohne Anmeldung (auch nach dem Abmelden in einer älteren Version) darf nichts mehr da sein
        if token == nil || DeviceData.expired { wipe() }
        await wiping?.value
        guard token != nil else { state = .signedOut; return }
        await loadUser()
    }

    /// Beim Zurückkehren in die App: Offline-Stand löschen, wenn der Server zu lange nicht erreichbar war,
    /// und eine Anmeldung nachholen, die nur am fehlenden Netz gescheitert ist.
    func becameActive() async {
        guard state != .loading, !isDemo, token != nil else { return }
        if DeviceData.expired {
            user = nil
            state = .loading
            sessionId += 1
            wipe()
            await wiping?.value
        }
        if user == nil { await loadUser() }
    }

    private func wipe() {
        let earlier = wiping
        wiping = Task {
            await earlier?.value
            await DeviceData.wipe()
        }
    }

    /// Anmeldung mit Benutzername und Passwort am eigenen App-Server.
    func signIn(username: String, password: String, code: String = "") async {
        errorMessage = nil
        notice = nil
        do {
            let result = try await APIClient.login(username: username, password: password, code: code)
            await wiping?.value
            sessionId += 1
            token = result.token
            Keychain.save(StoredSession(token: result.token), for: StoredSession.key)
            Keychain.delete(StoredSession.demoKey)
            user = result.user
            codeRequired = nil
            state = .signedIn
            // Eigenes Profil gleich speichern, damit die App beim nächsten Start auch ohne Netz öffnet
            _ = try? await APIClient(auth: self).me()
        } catch APIError.codeRequired(let source, let message) {
            // Beim ersten Mal ist das keine Fehlermeldung, sondern der nächste Schritt
            if !code.isEmpty { errorMessage = message }
            codeRequired = source
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startDemo() {
        errorMessage = nil
        notice = nil
        // Kunden des echten Bestands haben in der Demo nichts zu suchen
        wipe()
        sessionId += 1
        isDemo = true
        Keychain.save(StoredSession(token: "demo"), for: StoredSession.demoKey)
        user = DemoStore.shared.me
        state = .signedIn
    }

    func signOut() {
        if let token, !isDemo {
            // Sitzung auch auf dem Server beenden (ohne auf die Antwort zu warten)
            Task { await APIClient.logout(token: token) }
        }
        if !isDemo { PushCenter.shared.stop() }
        let unsent = isDemo ? 0 : DeliveryNoteStore.shared.pending.count
        isDemo = false
        sessionId += 1
        token = nil
        user = nil
        Keychain.delete(StoredSession.key)
        Keychain.delete(StoredSession.demoKey)
        // Alles Gespeicherte gehört zur Anmeldung und wird mit gelöscht, nur nicht übertragene Lieferscheine bleiben
        wipe()
        if unsent > 0 { notice = DeliveryNoteStore.pendingText(unsent) }
        state = .signedOut
    }

    /// Sitzungs-Token für Anfragen an den Server.
    func accessToken() async throws -> String {
        guard let token else { throw APIError.notSignedIn }
        return token
    }

    func reloadUser() async { await loadUser() }

    private func loadUser() async {
        let session = sessionId
        do {
            let me = try await APIClient(auth: self).me()
            guard session == sessionId else { return }
            if me != user { user = me }
            errorMessage = nil
            state = .signedIn
        } catch APIError.notSignedIn, APIError.http(401, _), APIError.http(403, _) {
            if session == sessionId { signOut() }
        } catch {
            guard session == sessionId else { return }
            // Server nicht erreichbar: angemeldet bleiben, Fehler anzeigen
            errorMessage = user == nil
                ? "Der Server ist gerade nicht erreichbar. Deine Anmeldung bleibt bestehen: Öffne die App wieder, sobald du Internet hast."
                : error.localizedDescription
            state = user == nil ? .signedOut : .signedIn
        }
    }
}
