import Foundation
import Observation

@MainActor
@Observable
final class AuthStore {
    enum State { case loading, signedOut, signedIn }

    private(set) var state: State = .loading
    private(set) var user: AppUser?
    /// Demo-Modus: Beispieldaten, kein Server, keine Anmeldung.
    private(set) var isDemo = false
    var errorMessage: String?
    /// Passwort stimmt, es fehlt noch der Code; sagt auch, woher er kommt
    var codeRequired: LoginCodeSource?

    private var token: String?

    /// Beim Start: gespeicherte Anmeldung laden und prüfen.
    func restore() async {
        guard state == .loading else { return }
        Keychain.delete(StoredSession.demoKey)
        token = Keychain.load(StoredSession.self, for: StoredSession.key)?.token
        guard token != nil else { state = .signedOut; return }
        await loadUser()
    }

    /// Anmeldung mit Benutzername und Passwort am eigenen App-Server.
    func signIn(username: String, password: String, code: String = "") async {
        errorMessage = nil
        do {
            let result = try await APIClient.login(username: username, password: password, code: code)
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
        isDemo = false
        token = nil
        user = nil
        Keychain.delete(StoredSession.key)
        Keychain.delete(StoredSession.demoKey)
        // Offline gespeicherte Inhalte gehören zur Anmeldung und werden mit gelöscht
        Task { await OfflineCache.shared.clear() }
        state = .signedOut
    }

    /// Sitzungs-Token für Anfragen an den Server.
    func accessToken() async throws -> String {
        guard let token else { throw APIError.notSignedIn }
        return token
    }

    func reloadUser() async { await loadUser() }

    private func loadUser() async {
        do {
            let me = try await APIClient(auth: self).me()
            if me != user { user = me }
            state = .signedIn
        } catch APIError.notSignedIn, APIError.http(401, _), APIError.http(403, _) {
            signOut()
        } catch {
            // Server nicht erreichbar: angemeldet bleiben, Fehler anzeigen
            errorMessage = error.localizedDescription
            state = user == nil ? .signedOut : .signedIn
        }
    }
}
