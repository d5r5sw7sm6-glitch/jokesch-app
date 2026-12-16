import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

struct TokenSet: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date

    var isExpiringSoon: Bool { expiresAt.timeIntervalSinceNow < 60 }
}

enum OIDCError: LocalizedError {
    case discoveryFailed
    case cancelled
    case invalidCallback
    case tokenRequestFailed(String)

    var errorDescription: String? {
        switch self {
        case .discoveryFailed: "OpenCloud ist nicht erreichbar."
        case .cancelled: "Anmeldung abgebrochen."
        case .invalidCallback: "Ungültige Antwort von der Anmeldung."
        case .tokenRequestFailed(let msg): "Anmeldung fehlgeschlagen: \(msg)"
        }
    }
}

/// Anmeldung am eingebauten Login von OpenCloud (OpenID Connect, Authorization Code + PKCE).
@MainActor
final class OIDCClient: NSObject, ASWebAuthenticationPresentationContextProviding {
    private struct Discovery: Decodable {
        let authorization_endpoint: URL
        let token_endpoint: URL
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let expires_in: Double?
    }

    private let issuer: URL
    private var discovery: Discovery?
    private var session: ASWebAuthenticationSession?

    init(issuer: URL = AppConfig.openCloudURL) {
        self.issuer = issuer
    }

    private func discover() async throws -> Discovery {
        if let discovery { return discovery }
        let url = issuer.appending(path: ".well-known/openid-configuration")
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let d = try JSONDecoder().decode(Discovery.self, from: data)
            discovery = d
            return d
        } catch {
            throw OIDCError.discoveryFailed
        }
    }

    func signIn() async throws -> TokenSet {
        let d = try await discover()
        let verifier = Self.randomURLSafe(32)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
        let state = Self.randomURLSafe(16)

        var comps = URLComponents(url: d.authorization_endpoint, resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: AppConfig.oidcClientID),
            .init(name: "redirect_uri", value: AppConfig.redirectURI),
            .init(name: "scope", value: "openid profile email offline_access"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "prompt", value: "select_account consent"),
        ]

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: comps.url!, callbackURLScheme: AppConfig.redirectScheme) { url, error in
                if let url { cont.resume(returning: url) }
                else if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin { cont.resume(throwing: OIDCError.cancelled) }
                else { cont.resume(throwing: error ?? OIDCError.invalidCallback) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            s.start()
        }

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value
        else { throw OIDCError.invalidCallback }

        return try await tokenRequest(d.token_endpoint, [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": AppConfig.redirectURI,
            "client_id": AppConfig.oidcClientID,
            "code_verifier": verifier,
        ], previousRefresh: nil)
    }

    func refresh(_ tokens: TokenSet) async throws -> TokenSet {
        guard let refreshToken = tokens.refreshToken else { throw OIDCError.tokenRequestFailed("kein Refresh-Token") }
        let d = try await discover()
        return try await tokenRequest(d.token_endpoint, [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": AppConfig.oidcClientID,
        ], previousRefresh: refreshToken)
    }

    private func tokenRequest(_ endpoint: URL, _ form: [String: String], previousRefresh: String?) async throws -> TokenSet {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = comps.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw OIDCError.tokenRequestFailed(String(data: data, encoding: .utf8) ?? "")
        }
        let t = try JSONDecoder().decode(TokenResponse.self, from: data)
        return TokenSet(
            accessToken: t.access_token,
            refreshToken: t.refresh_token ?? previousRefresh,
            idToken: t.id_token,
            expiresAt: Date().addingTimeInterval(t.expires_in ?? 300)
        )
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URLEncoded()
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
