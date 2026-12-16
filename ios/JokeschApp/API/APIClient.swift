import Foundation
import Observation

enum APIError: LocalizedError {
    case notSignedIn
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Bitte neu anmelden."
        case .http(_, let message): message
        }
    }
}

/// Zugriff auf den Jokesch App-Server. Jede Anfrage trägt das OpenCloud-Token.
@MainActor
@Observable
final class APIClient {
    @ObservationIgnored private let auth: AuthStore
    @ObservationIgnored private let base = AppConfig.serverURL.appending(path: "api")

    init(auth: AuthStore) { self.auth = auth }

    func me() async throws -> AppUser { try await send("GET", "me") }
    func users() async throws -> [AppUser] { try await send("GET", "users") }
    func updateUser(_ id: String, _ update: UserUpdate) async throws -> AppUser { try await send("PATCH", "users/\(id)", update) }
    func customers() async throws -> [Customer] { try await send("GET", "customers") }
    func createCustomer(_ c: NewCustomer) async throws -> Customer { try await send("POST", "customers", c) }
    func projects() async throws -> [Project] { try await send("GET", "projects") }
    func project(_ id: String) async throws -> Project { try await send("GET", "projects/\(id)") }
    func createProject(_ p: NewProject) async throws -> Project { try await send("POST", "projects", p) }
    func updateMembers(_ projectId: String, _ m: MemberUpdate) async throws -> Project {
        try await send("PUT", "projects/\(projectId)/members", m)
    }

    private struct ErrorBody: Decodable { let error: String; let detail: String? }
    private struct Empty: Encodable {}

    private func send<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        try await send(method, path, Optional<Empty>.none)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, _ body: B?) async throws -> T {
        var req = URLRequest(url: base.appending(path: path))
        req.httpMethod = method
        req.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = (try? JSONDecoder().decode(ErrorBody.self, from: data)).map { $0.error } ?? "Serverfehler (\(status))"
            throw APIError.http(status, msg)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
