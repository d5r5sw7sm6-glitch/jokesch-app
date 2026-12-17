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
    var zip: String?
    var city: String?
    var notes: String?
    var hiwId: String?

    init(id: String, name: String, contactName: String? = nil, email: String? = nil, phone: String? = nil,
         address: String? = nil, zip: String? = nil, city: String? = nil, notes: String? = nil, hiwId: String? = nil) {
        self.id = id; self.name = name; self.contactName = contactName; self.email = email; self.phone = phone
        self.address = address; self.zip = zip; self.city = city; self.notes = notes; self.hiwId = hiwId
    }

    /// "Rheinallee 1, 40545 Düsseldorf"
    var fullAddress: String? {
        let place = [zip, city].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        let parts = [address, place].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Rolle eines Beteiligten am Projekt.
enum ContactRole: String, Codable, CaseIterable, Identifiable {
    case architekt, bauleitung, elektriker, schreiner, trockenbauer, maler, installateur, innenarchitekt, sonstige
    var id: String { rawValue }
    var title: String {
        switch self {
        case .architekt: "Architekt"
        case .bauleitung: "Bauleitung"
        case .elektriker: "Elektriker"
        case .schreiner: "Schreiner"
        case .trockenbauer: "Trockenbauer"
        case .maler: "Maler"
        case .installateur: "Installateur (Sanitär/Heizung)"
        case .innenarchitekt: "Innenarchitekt"
        case .sonstige: "Sonstige"
        }
    }
    var icon: String {
        switch self {
        case .architekt, .innenarchitekt: "ruler"
        case .bauleitung: "person.badge.shield.checkmark"
        case .elektriker: "bolt"
        case .schreiner: "hammer"
        case .trockenbauer: "square.split.2x2"
        case .maler: "paintbrush"
        case .installateur: "wrench.and.screwdriver"
        case .sonstige: "person"
        }
    }
}

/// Architekt oder Handwerker, der am Projekt beteiligt ist.
struct ProjectContact: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var role: ContactRole
    var name: String
    var company: String?
    var phone: String?
    var email: String?
    var notes: String?

    enum CodingKeys: String, CodingKey { case id, role, name, company, phone, email, notes }

    init(id: String = UUID().uuidString, role: ContactRole, name: String, company: String? = nil,
         phone: String? = nil, email: String? = nil, notes: String? = nil) {
        self.id = id; self.role = role; self.name = name; self.company = company
        self.phone = phone; self.email = email; self.notes = notes
    }

    /// Beim Senden an den Server wird die ID weggelassen (vergibt der Server).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(company, forKey: .company)
        try c.encodeIfPresent(phone, forKey: .phone)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encodeIfPresent(notes, forKey: .notes)
    }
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
    var contacts: [ProjectContact] = []
    var syncError: String?

    enum CodingKeys: String, CodingKey {
        case id, customerId, customerName, name, description, status, allMembers, opencloudDriveId,
             opencloudWebUrl, createdBy, memberIds, contacts, syncError
    }

    init(id: String, customerId: String, customerName: String, name: String, description: String?, status: String,
         allMembers: Bool, opencloudDriveId: String?, opencloudWebUrl: String?, createdBy: String?,
         memberIds: [String], contacts: [ProjectContact] = [], syncError: String?) {
        self.id = id; self.customerId = customerId; self.customerName = customerName; self.name = name
        self.description = description; self.status = status; self.allMembers = allMembers
        self.opencloudDriveId = opencloudDriveId; self.opencloudWebUrl = opencloudWebUrl; self.createdBy = createdBy
        self.memberIds = memberIds; self.contacts = contacts; self.syncError = syncError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        customerId = try c.decode(String.self, forKey: .customerId)
        customerName = try c.decode(String.self, forKey: .customerName)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        status = try c.decode(String.self, forKey: .status)
        allMembers = try c.decode(Bool.self, forKey: .allMembers)
        opencloudDriveId = try c.decodeIfPresent(String.self, forKey: .opencloudDriveId)
        opencloudWebUrl = try c.decodeIfPresent(String.self, forKey: .opencloudWebUrl)
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        memberIds = try c.decodeIfPresent([String].self, forKey: .memberIds) ?? []
        contacts = try c.decodeIfPresent([ProjectContact].self, forKey: .contacts) ?? []
        syncError = try c.decodeIfPresent(String.self, forKey: .syncError)
    }
}

struct NewProject: Encodable {
    var customerId: String
    var name: String
    var description: String?
    var allMembers: Bool
    var memberIds: [String]
    var contacts: [ProjectContact]
}

struct NewCustomer: Encodable {
    var name: String
    var address: String?
    var zip: String?
    var city: String?
    var phone: String?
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
    /// Anzahl ungelesener Nachrichten anderer Personen
    var unreadCount: Int = 0
}

/// Anhang einer Chat-Nachricht: Foto oder Datei.
struct ChatAttachment: Identifiable, Hashable {
    enum Kind: Hashable { case image, file }
    let id: String
    let kind: Kind
    let fileName: String
    let data: Data

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }
}

struct ChatMessage: Identifiable, Hashable {
    let id: String
    let chatId: String
    let userId: String
    let userName: String
    let body: String
    let createdAt: Date
    var attachments: [ChatAttachment] = []
    /// Emoji-Reaktionen: Emoji → Namen der Personen
    var reactions: [String: [String]] = [:]
    /// Geteilter Standort (optional)
    var location: ChatLocation? = nil
}

/// Ein im Chat geteilter Standort.
struct ChatLocation: Hashable {
    let latitude: Double
    let longitude: Double
    var address: String?

    /// Link zu Apple Karten (öffnet die App, dort ist auch die Route möglich)
    var mapsURL: URL? {
        var c = URLComponents(string: "https://maps.apple.com/")!
        c.queryItems = [URLQueryItem(name: "ll", value: "\(latitude),\(longitude)"),
                        URLQueryItem(name: "q", value: address ?? "Geteilter Standort")]
        return c.url
    }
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
