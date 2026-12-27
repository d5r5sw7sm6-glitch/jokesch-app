import Foundation
import SwiftUI

enum Role: String, Codable, CaseIterable, Identifiable {
    case admin, werkstattleiter, buchhaltung, projektleiter, mitarbeiter

    /// Eine Rolle, die diese Version noch nicht kennt, gilt als Mitarbeiter; sonst ließe sich die ganze Liste nicht lesen
    init(from decoder: Decoder) throws {
        self = Role(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .mitarbeiter
    }

    var id: String { rawValue }
    var title: String {
        switch self {
        case .admin: "Admin"
        case .werkstattleiter: "Werkstattleiter"
        case .buchhaltung: "Buchhaltung"
        case .projektleiter: "Projektleiter"
        case .mitarbeiter: "Mitarbeiter"
        }
    }
    /// Konten mit dieser Rolle ändert und vergibt nur ein Admin
    var isAdminOnly: Bool { self == .admin || self == .werkstattleiter || self == .buchhaltung }
}

struct AppUser: Codable, Identifiable, Hashable {
    let id: String
    let username: String
    let displayName: String
    var email: String?
    var role: Role
    var active: Bool
    // Funktionen eines Werkstattleiters; bei anderen Rollen ohne Wirkung, nil bei älterem Server
    var canSeeAllProjects: Bool?
    var canManageProjects: Bool?
    var canEditCalendar: Bool?
    var canManageUsers: Bool?
    // Rechte für Überstunden; nil bei älterem Server. Admins dürfen immer alles.
    var canViewOvertime: Bool?
    var canApproveOvertime: Bool?
    var canBookTimeOff: Bool?
    /// Stellvertreter des Chefs beim Urlaub und Pflege der Urlaubskonten
    var canApproveLeave: Bool?
    var canManageLeave: Bool?
    var notifyOvertime: Bool?
    /// Mappen in ProMap ändern; gilt auch für Admins nur, wenn es gesetzt ist
    var canEditProMap: Bool?
    /// Farbe im HIW-Kalender: Unterkategorie, die neue Termine dieses Benutzers automatisch bekommen
    var hiwKategorie: Int?
    var hiwKategorieName: String?
    var hiwKategorieFarbe: String?

    /// Mitglieder eines Projekts festlegen
    var managesMembers: Bool { role == .admin || (role == .werkstattleiter && canManageProjects == true) }
    /// Kunden und Projekte anlegen und ändern, Dateien löschen, Kunden-Links
    var managesProjects: Bool { managesMembers || role == .projektleiter }
    /// Konten anlegen, ändern und sperren
    var managesUsers: Bool { role == .admin || (role == .werkstattleiter && canManageUsers == true) }

    /// Mit einem neuen Passwort könnte man sich als `other` anmelden. Hat das Konto Rechte für Überstunden, Urlaub
    /// oder Rechte, die man selbst nicht hat, setzt es deshalb nur ein Admin (der Server prüft das ebenso).
    func mayResetPassword(of other: AppUser) -> Bool {
        if other.canEditProMap == true && canEditProMap != true { return false }
        if role == .admin { return true }
        let overtime = [other.canViewOvertime, other.canApproveOvertime, other.canBookTimeOff, other.canApproveLeave, other.canManageLeave]
        let functions = [(other.canSeeAllProjects, canSeeAllProjects), (other.canManageProjects, canManageProjects),
                         (other.canEditCalendar, canEditCalendar), (other.canManageUsers, canManageUsers)]
        return !overtime.contains(true) && !functions.contains { $0.0 == true && $0.1 != true }
    }

    var hiwCategory: HiwCategory? {
        guard let nr = hiwKategorie, let name = hiwKategorieName else { return nil }
        return HiwCategory(nr: nr, name: name, color: hiwKategorieFarbe)
    }
}

/// Unterkategorie im HIW-Kalender; daran hängt dort die Farbe eines Termins
struct HiwCategory: Codable, Identifiable, Hashable {
    let nr: Int
    let name: String
    /// „#RRGGBB“
    var color: String?
    var id: Int { nr }

    /// Titel ohne „[Name] “ am Anfang
    static func stripPrefix(_ title: String) -> String {
        guard let r = title.range(of: #"^\s*\[[^\]]*\]\s*"#, options: .regularExpression) else { return title }
        let rest = String(title[r.upperBound...])
        return rest.isEmpty ? title : rest
    }

    /// Titel mit „[Name] “ der Unterkategorie, wie ihn der Server schreibt
    static func title(_ title: String, with cat: HiwCategory?) -> String {
        let bare = stripPrefix(title).trimmingCharacters(in: .whitespaces)
        guard let cat else { return bare }
        return "[\(cat.name)] \(bare)"
    }
}

/// Farbe eines Benutzers setzen; nil wird als null geschickt (Farbe entfernen)
struct HiwColorUpdate: Encodable {
    var hiwKategorie: Int?
    private enum Keys: String, CodingKey { case hiwKategorie }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(hiwKategorie, forKey: .hiwKategorie)
    }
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
    /// Ordner auf dem Server, z. B. "Familie K/Heimkino"
    var folder: String?
    var createdBy: String?
    var memberIds: [String]
    var contacts: [ProjectContact] = []
    /// Im Archiv: nur noch über die Suche zu finden und nur zum Ansehen
    var archived = false
    /// Darf der angemeldete Benutzer archivieren und wiederherstellen? (Ersteller und Admins)
    var canArchive = false

    enum CodingKeys: String, CodingKey {
        case id, customerId, customerName, name, description, status, allMembers, folder, createdBy, memberIds, contacts,
             archived, canArchive
    }

    init(id: String, customerId: String, customerName: String, name: String, description: String?, status: String,
         allMembers: Bool, folder: String?, createdBy: String?, memberIds: [String], contacts: [ProjectContact] = [],
         canArchive: Bool = false) {
        self.id = id; self.customerId = customerId; self.customerName = customerName; self.name = name
        self.description = description; self.status = status; self.allMembers = allMembers
        self.folder = folder; self.createdBy = createdBy
        self.memberIds = memberIds; self.contacts = contacts; self.canArchive = canArchive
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
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        memberIds = try c.decodeIfPresent([String].self, forKey: .memberIds) ?? []
        contacts = try c.decodeIfPresent([ProjectContact].self, forKey: .contacts) ?? []
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        canArchive = try c.decodeIfPresent(Bool.self, forKey: .canArchive) ?? false
    }
}

struct NewProject: Encodable {
    /// Feste Kennung je Formular, siehe `NewChatMessage`
    var id: String
    var customerId: String
    var name: String
    var description: String?
    var allMembers: Bool
    var memberIds: [String]
    var contacts: [ProjectContact]
}

struct NewCustomer: Encodable {
    /// Feste Kennung je Formular, siehe `NewChatMessage`
    var id = UUID().uuidString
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
    var email: String?
    var canSeeAllProjects: Bool?
    var canManageProjects: Bool?
    var canEditCalendar: Bool?
    var canManageUsers: Bool?
    var canViewOvertime: Bool?
    var canApproveOvertime: Bool?
    var canBookTimeOff: Bool?
    var canApproveLeave: Bool?
    var canManageLeave: Bool?
    var notifyOvertime: Bool?
}

struct NewUser: Encodable {
    var username: String
    var displayName: String
    var email: String?
    var role: Role
    var password: String
}

struct LoginResult: Decodable {
    let token: String
    let user: AppUser
}

/// Datei oder Ordner im Projektordner auf dem Server.
/// Bereich „Daten“: Ordner auf der Unraid-Freigabe, die zu keinem Projekt gehören.
/// Steht bei den Datei-Funktionen an der Stelle der Projekt-ID.
let datenAreaId = "daten"

/// Projektmappen aus der iPad-App ProMap, ebenfalls an der Stelle der Projekt-ID (nur zum Laden von Seiten)
let promapAreaId = "promap"

struct ProjectFile: Codable, Identifiable, Hashable {
    let name: String
    let path: String
    let isFolder: Bool
    let size: Int
    let modifiedAt: String
    var id: String { path }

    var modified: Date? { ISODate.parse(modifiedAt) }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    var isImage: Bool {
        ["jpg", "jpeg", "png", "heic", "gif", "webp"].contains((name as NSString).pathExtension.lowercased())
    }
    var isVideo: Bool { ["mp4", "mov", "m4v"].contains((name as NSString).pathExtension.lowercased()) }
    /// Dateiarten, aus denen das iPhone ein Vorschaubild machen kann
    var hasThumbnail: Bool {
        guard !isFolder else { return false }
        return isImage || isVideo
            || ["dng", "tif", "tiff", "avif", "bmp", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
                "pages", "numbers", "key", "rtf", "txt", "csv"].contains((name as NSString).pathExtension.lowercased())
    }
    var icon: String {
        if isFolder { return "folder.fill" }
        if isImage { return "photo" }
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "mp4", "mov": return "film"
        case "dwg", "dxf": return "pencil.and.ruler"
        default: return "doc"
        }
    }
}

/// Projektmappe aus der iPad-App ProMap, in der Jokesch-App nur zum Ansehen
struct ProMapJournal: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let customerName: String
    let address: String
    var hiwCustomerNo: Int?
    /// Zugeordnetes Projekt der Jokesch-App; ohne eines steht die Mappe als eigener Eintrag in der Projektliste
    var projectId: String?
    let pages: [ProMapPage]

    /// Kennung in der Projektliste, damit sie sich nicht mit einem Projekt verwechseln lässt
    var listId: String { "promap:" + id }
    var pagesText: String { pages.count == 1 ? "1\u{00A0}Seite" : "\(pages.count)\u{00A0}Seiten" }
    /// „Gefunden auf Seite 2, 5“, wenn der Suchtext auf den Seiten steht
    var hitText: String? {
        let hits = pages.filter(\.hit).map { String($0.number) }
        guard !hits.isEmpty else { return nil }
        return "Gefunden auf Seite " + hits.prefix(5).joined(separator: ", ") + (hits.count > 5 ? " …" : "")
    }
}

struct ProMapPage: Codable, Identifiable, Hashable {
    let number: Int
    /// Vorschaubild auf dem Server
    let path: String
    let size: Int
    let modifiedAt: String
    /// Der Suchtext steht auf dieser Seite
    let hit: Bool
    var id: String { path }
    var file: ProjectFile { ProjectFile(name: "Seite \(number).png", path: path, isFolder: false, size: size, modifiedAt: modifiedAt) }
}

/// Häkchen und Zuordnung setzen; „kein Projekt“ muss als `null` ankommen, sonst ließe der Server die Zuordnung stehen
struct ProMapVisibility: Encodable {
    let visible: Bool
    let projectId: String?

    private enum Key: CodingKey { case visible, projectId }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(visible, forKey: .visible)
        try c.encode(projectId, forKey: .projectId)
    }
}

struct ProMapSearchResult: Decodable {
    let journals: [ProMapJournal]
    let complete: Bool
}

/// Treffer der Suche nach Ordner- und Dateinamen; `complete` ist falsch, wenn es zu viele gibt
struct FileSearchResult: Decodable {
    let files: [ProjectFile]
    let complete: Bool
}

// MARK: Zwei-Faktor-Anmeldung und gesperrte Adressen

/// Woher der Code beim Anmelden kommt: aus der eigenen Authenticator-App (Admins) oder von einem Admin (alle anderen)
enum LoginCodeSource: String, Decodable { case own, admin }

/// Eintrag in der Authenticator-App: die eigene Anmeldung oder der gemeinsame für alle Mitarbeiter
enum TwoFactorEntry: String, Identifiable {
    case own, staff
    var id: String { rawValue }
}

struct TwoFactorStatus: Decodable {
    struct Admin: Decodable, Identifiable {
        let id: String
        let displayName: String
        var enabled: Bool
    }
    var own: Bool
    var staff: Bool
    /// Beim Anmelden wird ein Code verlangt
    var required: Bool
    var recoveryCodesLeft: Int
    var admins: [Admin]

    /// Erst wenn alles eingerichtet ist, lässt sich der Code verlangen, sonst sperrt sich jemand aus
    var ready: Bool { staff && admins.allSatisfy(\.enabled) }
}

struct TwoFactorSetup: Decodable, Equatable {
    /// Schlüssel zum Eintippen
    let secret: String
    /// otpauth-Link, auch als QR-Code
    let url: String
}

struct RecoveryCodes: Decodable { let recoveryCodes: [String] }

struct CodeRequirement: Encodable {
    let required: Bool
    let password: String
}

struct BlockedAddress: Decodable, Identifiable {
    let address: String
    let reason: String
    let blockedAt: String
    let until: String
    var id: String { address }
    var untilDate: Date? { ISODate.parse(until) }
}

/// Kunden-Link auf einen Projektordner.
struct ProjectShare: Codable, Identifiable, Hashable {
    let id: String
    let token: String
    let folder: String
    let expiresAt: String?
    let createdAt: String
    let hasPassword: Bool
    let url: String

    var expires: Date? { expiresAt.flatMap(ISODate.parse) }
}

struct NewShare: Encodable {
    var folder: String
    var password: String?
    var expiresInDays: Int?
}

enum ISODate {
    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Reines Datum „yyyy-MM-dd“ (ganztägige Termine) als Mitternacht in der eigenen Zeitzone
    static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func string(_ d: Date) -> String {
        ISO8601DateFormatter().string(from: d)
    }
}

struct ChatThread: Identifiable, Hashable, Decodable {
    let id: String
    let title: String
    let projectId: String?
    var lastMessage: String?
    var lastDate: Date?
    /// Anzahl ungelesener Nachrichten anderer Personen
    var unreadCount: Int = 0

    init(id: String, title: String, projectId: String?) {
        self.id = id; self.title = title; self.projectId = projectId
    }

    private enum Keys: String, CodingKey { case id, title, projectId, lastMessage, lastDate, unreadCount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId)
        lastMessage = try c.decodeIfPresent(String.self, forKey: .lastMessage)
        lastDate = try c.decodeIfPresent(String.self, forKey: .lastDate).flatMap(ISODate.parse)
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    }
}

/// Anhang einer Chat-Nachricht: Foto oder Datei.
/// Vom Server kommen Anhänge ohne Inhalt (`data == nil`), er wird erst beim Anzeigen geladen.
struct ChatAttachment: Identifiable, Hashable, Decodable {
    enum Kind: String, Hashable, Decodable { case image, file }
    let id: String
    let kind: Kind
    let fileName: String
    let size: Int
    var data: Data?

    init(id: String, kind: Kind, fileName: String, data: Data) {
        self.id = id; self.kind = kind; self.fileName = fileName; self.size = data.count; self.data = data
    }

    private enum Keys: String, CodingKey { case id, kind, fileName, size }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .file
        fileName = try c.decode(String.self, forKey: .fileName)
        size = try c.decodeIfPresent(Int.self, forKey: .size) ?? 0
        data = nil
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

struct ChatMessage: Identifiable, Hashable, Decodable {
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

    init(id: String, chatId: String, userId: String, userName: String, body: String, createdAt: Date,
         attachments: [ChatAttachment] = [], reactions: [String: [String]] = [:], location: ChatLocation? = nil) {
        self.id = id; self.chatId = chatId; self.userId = userId; self.userName = userName; self.body = body
        self.createdAt = createdAt; self.attachments = attachments; self.reactions = reactions; self.location = location
    }

    private enum Keys: String, CodingKey { case id, chatId, userId, userName, body, createdAt, attachments, reactions, location }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        chatId = try c.decode(String.self, forKey: .chatId)
        userId = try c.decode(String.self, forKey: .userId)
        userName = try c.decode(String.self, forKey: .userName)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        let created = try c.decode(String.self, forKey: .createdAt)
        guard let d = ISODate.parse(created) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: c, debugDescription: "Ungültiges Datum")
        }
        createdAt = d
        attachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        reactions = try c.decodeIfPresent([String: [String]].self, forKey: .reactions) ?? [:]
        location = try c.decodeIfPresent(ChatLocation.self, forKey: .location)
    }
}

/// Nachricht an den Server: Text, vorher hochgeladene Anhänge, Standort.
/// `id`: Kennung aus der App. Kommt dieselbe Nachricht nach einem Verbindungsabbruch noch einmal, legt der Server sie nicht doppelt an.
struct NewChatMessage: Encodable {
    let id: String
    let body: String
    let attachmentIds: [String]
    let location: ChatLocation?
}

/// Ein im Chat geteilter Standort.
struct ChatLocation: Hashable, Codable {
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

/// Termin aus dem gemeinsamen Google-Kalender (derselbe Kalender, den HIW abgleicht).
struct CalendarEvent: Identifiable, Hashable, Decodable {
    let id: String
    var title: String
    var start: Date
    var end: Date
    var allDay = false
    var location: String?
    var description: String?
    var projectName: String?
    var attendees: [String] = []
    /// In der App angelegt von (Anzeigename)
    var createdBy: String?
    /// HIW-Terminnummer, wenn der Termin aus HIW kommt oder vom Sync schon übernommen ist
    var hiwNr: String?
    /// In der App gewählte Farbe in HIW (Unterkategorie); der Titel trägt dann „[Name] “ davor
    var hiwKategorie: Int?
    /// Anzeigefarbe „#RRGGBB“ vom Server (Farbe aus HIW, sonst Google-Farbe)
    var color: String?
    /// Farbe für Balken und Hintergrund im Kalender; ohne Farbe das App-Blau
    var tint: Color { Color(hexString: color) ?? Color.jkBlue }
    /// Herkunft laut Server: "hiw" oder "online"
    var origin: String?
    /// Kennzeichnung für die Anzeige: „HIW“ oder „Online“
    var originLabel: String {
        if let origin { return origin == "hiw" ? "HIW" : "Online" }
        return hiwNr != nil && createdBy == nil ? "HIW" : "Online"
    }
    /// Darf der angemeldete Benutzer den Termin ändern oder löschen?
    var editable = true

    init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, location: String? = nil,
         description: String? = nil, projectName: String? = nil, attendees: [String] = [],
         createdBy: String? = nil, hiwNr: String? = nil, editable: Bool = true) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.allDay = allDay
        self.location = location; self.description = description; self.projectName = projectName
        self.attendees = attendees; self.createdBy = createdBy; self.hiwNr = hiwNr; self.editable = editable
    }

    private enum Keys: String, CodingKey {
        case id, title, start, end, allDay, location, description, createdBy, hiwNr, hiwKategorie, color, origin, editable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        func date(_ key: Keys) throws -> Date {
            let s = try c.decode(String.self, forKey: key)
            guard let d = ISODate.parse(s) ?? ISODate.parseDay(s) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Ungültiges Datum \(s)")
            }
            return d
        }
        start = try date(.start)
        end = try date(.end)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        hiwNr = try c.decodeIfPresent(String.self, forKey: .hiwNr)
        hiwKategorie = try c.decodeIfPresent(Int.self, forKey: .hiwKategorie)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        editable = try c.decodeIfPresent(Bool.self, forKey: .editable) ?? false
    }
}

/// Termin anlegen oder ändern. Ganztägig: Datum als „yyyy-MM-dd“, Ende exklusiv (Tag danach).
struct EventInput: Encodable {
    /// Nur bei neuen Terminen: feste Kennung je Formular, siehe `NewChatMessage`
    var id: String?
    var title: String
    var start: String
    var end: String
    var allDay: Bool
    var location: String?
    var description: String?
    /// Farbe in HIW: nil = nicht schicken (Server nimmt beim Anlegen die Farbe des Benutzers),
    /// .some(nil) = keine Farbe, .some(nr) = diese Unterkategorie
    var hiwKategorie: Int?? = nil

    init(title: String, start: Date, end: Date, allDay: Bool, location: String?, description: String?) {
        self.title = title
        self.allDay = allDay
        self.location = location
        self.description = description
        if allDay {
            let cal = Calendar.current
            let lastDay = cal.startOfDay(for: max(end, start))
            self.start = ISODate.day(start)
            self.end = ISODate.day(cal.date(byAdding: .day, value: 1, to: lastDay)!)
        } else {
            self.start = ISODate.string(start)
            self.end = ISODate.string(end)
        }
    }

    private enum Keys: String, CodingKey { case id, title, start, end, allDay, location, description, hiwKategorie }

    /// Leere Felder als null schicken, damit ein gelöschter Ort oder eine gelöschte Notiz auch in Google verschwindet.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(allDay, forKey: .allDay)
        try c.encode(location, forKey: .location)
        try c.encode(description, forKey: .description)
        if let k = hiwKategorie { try c.encode(k, forKey: .hiwKategorie) }
    }
}

struct ProjectPhoto: Identifiable, Hashable {
    let id: String
    let data: Data
    let uploadedBy: String
    let createdAt: Date
}

/// Kundenstufe nach dem Umsatz in HIW (letzte 10 Jahre). Die App kennt nur die Stufe, keine Beträge.
enum HiwTier: String, Codable, Hashable {
    case bronze, silber, gold

    var title: String {
        switch self {
        case .bronze: "Bronzekunde"
        case .silber: "Silberkunde"
        case .gold: "Goldkunde"
        }
    }
}

/// Antwort auf die Frage nach Stufen bekannter Kunden
struct HiwCustomerTier: Decodable {
    let kundnr: Int
    var stufe: HiwTier?
}

/// Kunde aus HIW (Suche, Auswahl beim Termin; die App ändert in HIW nichts)
struct HiwCustomer: Identifiable, Hashable, Codable {
    let kundnr: Int
    let name: String
    var firma: String?
    var strasse: String?
    var plz: String?
    var ort: String?
    var telefon: String?
    var mobil: String?
    var email: String?
    var stufe: HiwTier?

    var id: Int { kundnr }

    /// „Straße, PLZ Ort“ für das Ortsfeld des Termins
    var address: String? {
        let city = [plz, ort].compactMap { $0 }.joined(separator: " ")
        let parts = [strasse, city.isEmpty ? nil : city].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Kopfzeilen für die Notiz: Kundennummer, Name, Telefon (antippbar)
    var noteBlock: String {
        var lines = ["HIW-Kunde \(kundnr): \(name)" + (firma.map { ", \($0)" } ?? "")]
        if let telefon { lines.append("Tel. \(telefon)") }
        if let mobil { lines.append("Mobil \(mobil)") }
        if let email { lines.append(email) }
        return lines.joined(separator: "\n")
    }
}

/// Kunde aus HIW mit allen Kontaktfeldern (Kundenseite)
struct HiwCustomerDetail: Hashable, Codable {
    let kundnr: Int
    var name: String?
    var vorname: String?
    var firma: String?
    var strasse: String?
    var hausnummer: String?
    var plz: String?
    var ort: String?
    var telefon1: String?
    var telefon2: String?
    var mobil: String?
    var email: String?
    var stufe: HiwTier?

    /// „Vorname Name“, sonst Firma
    var displayName: String {
        let person = [vorname, name].compactMap { $0 }.joined(separator: " ")
        return person.isEmpty ? (firma ?? "Kunde \(kundnr)") : person
    }
    /// Firma nur, wenn sie nicht schon der angezeigte Name ist
    var firmaZusatz: String? { firma == displayName ? nil : firma }
    var streetLine: String? {
        let s = [strasse, hausnummer].compactMap { $0 }.joined(separator: " ")
        return s.isEmpty ? nil : s
    }
    var cityLine: String? {
        let s = [plz, ort].compactMap { $0 }.joined(separator: " ")
        return s.isEmpty ? nil : s
    }
    var address: String? {
        let parts = [streetLine, cityLine].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    /// Für den neuen Termin (Ortsfeld und Notiz)
    var asCustomer: HiwCustomer {
        HiwCustomer(kundnr: kundnr, name: displayName, firma: firmaZusatz, strasse: streetLine, plz: plz, ort: ort,
                    telefon: telefon1 ?? telefon2, mobil: mobil, email: email, stufe: stufe)
    }
}

/// Eine Position aus der HIW-Kartei (Rechnung oder Lieferschein)
struct HiwKarteiItem: Hashable, Codable {
    /// „JJJJ-MM-TT“
    var datum: String?
    var fabrikat: String?
    var bezeichnung: String
    var menge: Double?
    /// R = Rechnung, L = Lieferschein, U = offener Auftrag
    var art: String
    /// Nur bei offenen Aufträgen: Auftragsnummer und bestellte Menge (`menge` ist dort die noch offene)
    var auftragsnr: Int?
    var bestellt: Double?

    var date: Date? { datum.flatMap { ISODate.parseDay($0) } }
    var year: String { datum.map { String($0.prefix(4)) } ?? "Ohne Datum" }
    var mengeText: String? { menge.map(Self.format) }
    /// „0,25 von 2“, wenn ein Teil des Auftrags schon geliefert oder berechnet ist
    var offenText: String? {
        guard let mengeText else { return nil }
        guard let bestellt, bestellt != menge else { return mengeText }
        return "\(mengeText) von \(Self.format(bestellt))"
    }

    static func format(_ n: Double) -> String {
        n.formatted(.number.precision(.fractionLength(0...3)).locale(Locale(identifier: "de_DE")))
    }
}

/// Offener Auftrag aus HIW mit seinen noch offenen Positionen (nur lesen)
struct HiwOrder: Identifiable, Hashable, Codable {
    struct Item: Hashable, Codable {
        /// Position im Auftrag, fest in HIW
        var pos: Int
        var fabrikat: String?
        var bezeichnung: String
        var menge: Double?
        var bestellt: Double?
        /// „Stk“ oder „m“
        var einheit: String?

        var name: String {
            let s = [fabrikat, bezeichnung].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return s.isEmpty ? "Ohne Bezeichnung" : s
        }
        /// Arbeitszeit, Anfahrt und Pauschalen führt HIW unter dem eigenen Namen oder ohne Fabrikat
        var isService: Bool { fabrikat == nil || fabrikat?.lowercased() == "jokesch" }
    }

    let auftragsnr: Int
    var belegnr: String?
    /// „JJJJ-MM-TT“
    var datum: String?
    var kunde: HiwCustomer
    var positionen: [Item]

    var id: Int { auftragsnr }

    var dateText: String? {
        datum.flatMap { ISODate.parseDay($0) }?.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(JKDate.de))
    }

    /// Erstes Jahr, das als aktuell gilt. In HIW stehen viele sehr alte Aufträge noch auf offen.
    static var recentYear: Int { Calendar.jk.component(.year, from: Date()) - 1 }
    var isRecent: Bool { datum.flatMap { Int($0.prefix(4)) }.map { $0 >= Self.recentYear } ?? false }

    /// Positionen in der Form der Kartei
    var karteiItems: [HiwKarteiItem] {
        positionen.map {
            HiwKarteiItem(datum: datum, fabrikat: $0.fabrikat, bezeichnung: $0.bezeichnung, menge: $0.menge, art: "U",
                          auftragsnr: auftragsnr, bestellt: $0.bestellt)
        }
    }

    /// Text für die Notiz eines Termins; lange Aufträge gekürzt
    func noteBlock(withCustomer: Bool) -> String {
        var head = "Auftrag \(auftragsnr)"
        if let dateText { head += " vom \(dateText)" }
        if withCustomer { head += ", \(kunde.name)" }
        var lines = ["\(head):"]
        for i in positionen.prefix(15) {
            let name = [i.fabrikat, i.bezeichnung.isEmpty ? nil : i.bezeichnung].compactMap { $0 }.joined(separator: " ")
            let count = i.menge.map { "\(HiwKarteiItem.format($0)) x " } ?? ""
            lines.append("• \(count)\(name.isEmpty ? "Ohne Bezeichnung" : name)")
        }
        if positionen.count > 15 { lines.append("… und \(positionen.count - 15) weitere") }
        return lines.joined(separator: "\n")
    }
}

struct HiwOrderPage: Codable {
    var orders: [HiwOrder]
    /// true, wenn die Suche mehr Aufträge gefunden hat, als der Server liefert
    var more: Bool
}

struct HiwKarteiPage: Codable {
    var items: [HiwKarteiItem]
    var more: Bool
}

