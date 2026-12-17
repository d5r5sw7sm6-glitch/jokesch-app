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
    /// Summe ungelesener Chat-Nachrichten, für die Markierung am Chat-Tab
    private(set) var unreadTotal = 0
    @ObservationIgnored private let base = AppConfig.serverURL.appending(path: "api")

    init(auth: AuthStore) { self.auth = auth }

    private var demo: DemoStore? { auth.isDemo ? DemoStore.shared : nil }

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
    func customers() async throws -> [Customer] {
        if let demo { return demo.customers.sorted { $0.name < $1.name } }
        return try await send("GET", "customers")
    }
    func createCustomer(_ c: NewCustomer) async throws -> Customer {
        if let demo { return demo.createCustomer(c) }
        return try await send("POST", "customers", c)
    }
    func projects() async throws -> [Project] {
        if let demo { return demo.projects }
        return try await send("GET", "projects")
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

    // MARK: Chat, Kalender, Fotos – im Demo-Modus mit Beispieldaten, auf dem Server folgen sie in Phase 2 bis 4.

    func chats() async throws -> [ChatThread] {
        if let demo {
            unreadTotal = demo.unreadTotal
            return demo.visibleChats()
        }
        throw APIError.http(501, "Chats folgen in Phase 3.")
    }
    func messages(in chatId: String) async throws -> [ChatMessage] {
        if let demo { return demo.messages.filter { $0.chatId == chatId }.sorted { $0.createdAt < $1.createdAt } }
        throw APIError.http(501, "Chats folgen in Phase 3.")
    }
    func markRead(_ chatId: String) async {
        if let demo {
            demo.markRead(chatId)
            unreadTotal = demo.unreadTotal
        }
    }
    func sendMessage(_ body: String, attachments: [ChatAttachment] = [], location: ChatLocation? = nil,
                     to chatId: String) async throws -> ChatMessage {
        if let demo {
            let sent = demo.send(body, attachments: attachments, location: location, to: chatId)
            // Demo: nach ein paar Sekunden antwortet ein Kollege (erscheint als ungelesen, wenn man den Chat verlassen hat)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                demo.simulateReply(in: chatId)
                self?.unreadTotal = demo.unreadTotal
            }
            return sent
        }
        throw APIError.http(501, "Chats folgen in Phase 3.")
    }
    func toggleReaction(_ emoji: String, on message: ChatMessage) async throws -> ChatMessage {
        if let demo { return demo.toggleReaction(emoji, on: message.id) ?? message }
        throw APIError.http(501, "Chats folgen in Phase 3.")
    }
    func events() async throws -> [CalendarEvent] {
        if let demo { return demo.events.sorted { $0.start < $1.start } }
        throw APIError.http(501, "Der Google-Kalender folgt in Phase 4.")
    }
    func addEvent(_ e: CalendarEvent) async throws {
        if let demo { demo.events.append(e); return }
        throw APIError.http(501, "Der Google-Kalender folgt in Phase 4.")
    }
    func photos(in projectId: String) async throws -> [ProjectPhoto] {
        if let demo { return demo.photos[projectId, default: []] }
        throw APIError.http(501, "Der Foto-Upload folgt in Phase 2.")
    }
    func uploadPhoto(_ data: Data, to projectId: String) async throws -> ProjectPhoto {
        if let demo {
            let photo = ProjectPhoto(id: UUID().uuidString, data: data, uploadedBy: demo.me.displayName, createdAt: Date())
            demo.photos[projectId, default: []].insert(photo, at: 0)
            return photo
        }
        throw APIError.http(501, "Der Foto-Upload folgt in Phase 2.")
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
