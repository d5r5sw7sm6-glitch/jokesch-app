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

    private let oidc = OIDCClient()
    private var tokens: TokenSet?
    private var refreshTask: Task<TokenSet, Error>?
    private static let keychainKey = "tokens"

    /// Beim Start: gespeicherte Anmeldung laden und prüfen.
    func restore() async {
        guard state == .loading else { return }
        tokens = Keychain.load(TokenSet.self, for: Self.keychainKey)
        guard tokens != nil else { state = .signedOut; return }
        await loadUser()
    }

    func signIn() async {
        errorMessage = nil
        do {
            store(try await oidc.signIn())
            await loadUser()
        } catch OIDCError.cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startDemo() {
        errorMessage = nil
        isDemo = true
        user = DemoStore.shared.me
        state = .signedIn
    }

    func signOut() {
        isDemo = false
        tokens = nil
        user = nil
        Keychain.delete(Self.keychainKey)
        state = .signedOut
    }

    /// Gültiges Access-Token, bei Bedarf automatisch erneuert.
    func accessToken() async throws -> String {
        guard let current = tokens else { throw APIError.notSignedIn }
        guard current.isExpiringSoon else { return current.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }
        let task = Task { try await oidc.refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            store(fresh)
            return fresh.accessToken
        } catch {
            signOut()
            throw APIError.notSignedIn
        }
    }

    func reloadUser() async { await loadUser() }

    private func store(_ t: TokenSet) {
        tokens = t
        Keychain.save(t, for: Self.keychainKey)
    }

    private func loadUser() async {
        do {
            user = try await APIClient(auth: self).me()
            state = .signedIn
        } catch APIError.notSignedIn, APIError.http(401, _) {
            signOut()
        } catch {
            // Server nicht erreichbar: angemeldet bleiben, Fehler anzeigen
            errorMessage = error.localizedDescription
            state = user == nil ? .signedOut : .signedIn
        }
    }
}
