import Foundation

enum Role: String, Codable, CaseIterable, Identifiable {
    case admin, projektleiter, mitarbeiter
    var id: String { rawValue }
    var title: String {
        switch self {
        case .admin: "Admin"
        case .projektleiter: "Projektleiter"
        case .mitarbeiter: "Mitarbeiter"
        }
    }
    var canManageProjects: Bool { self != .mitarbeiter }
}

struct AppUser: Codable, Identifiable, Hashable {
    let id: String
    let opencloudId: String
    let username: String
    let displayName: String
    let email: String?
    var role: Role
    var active: Bool
}

struct Customer: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var contactName: String?
    var email: String?
    var phone: String?
    var address: String?
    var notes: String?
    var hiwId: String?
}

struct Project: Codable, Identifiable, Hashable {
    let id: String
    let customerId: String
    let customerName: String
    var name: String
    var description: String?
    var status: String
    var allMembers: Bool
    var opencloudDriveId: String?
    var opencloudWebUrl: String?
    var createdBy: String?
    var memberIds: [String]
    var syncError: String?
}

struct NewProject: Encodable {
    var customerId: String
    var name: String
    var description: String?
    var allMembers: Bool
    var memberIds: [String]
}

struct NewCustomer: Encodable {
    var name: String
}

struct MemberUpdate: Encodable {
    var allMembers: Bool
    var memberIds: [String]
}

struct UserUpdate: Encodable {
    var role: Role?
    var active: Bool?
}

struct ChatThread: Identifiable, Hashable {
    let id: String
    let title: String
    let projectId: String?
    var lastMessage: String?
    var lastDate: Date?
}

struct ChatMessage: Identifiable, Hashable {
    let id: String
    let chatId: String
    let userId: String
    let userName: String
    let body: String
    let createdAt: Date
}

struct CalendarEvent: Identifiable, Hashable {
    let id: String
    var title: String
    var start: Date
    var end: Date
    var location: String?
    var projectName: String?
    var attendees: [String]
}

struct ProjectPhoto: Identifiable, Hashable {
    let id: String
    let data: Data
    let uploadedBy: String
    let createdAt: Date
}
