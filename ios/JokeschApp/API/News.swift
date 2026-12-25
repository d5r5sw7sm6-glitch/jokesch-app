import Foundation

/// Eine ungelesene Neuigkeit: Chat, Termin, Projekt, Überstunden oder wartende Anträge
struct NewsItem: Identifiable, Hashable, Decodable {
    enum Kind: String, Decodable { case chat, termin, projekt, ueberstunden, antraege, sicherheit, urlaub, sonstiges }

    let id: String
    let kind: Kind
    /// Chat-, Termin-, Projekt- bzw. Eintrags-ID
    let ref: String
    /// Betrifft genau diesen Benutzer, sonst „Neues für alle“
    let personal: Bool
    let title: String
    let body: String
    var date: Date?
    /// So viel zählt der Eintrag an der Hinweiszahl
    var count = 1

    /// Chats und Anträge erledigen sich dort, wo man sie bearbeitet, alles andere durch Ansehen
    var readOnView: Bool { kind != .chat && kind != .antraege }

    init(id: String, kind: Kind, ref: String, personal: Bool, title: String, body: String, date: Date?, count: Int = 1) {
        self.id = id; self.kind = kind; self.ref = ref; self.personal = personal
        self.title = title; self.body = body; self.date = date; self.count = count
    }

    private enum Keys: String, CodingKey { case id, kind, ref, personal, title, body, date, count }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .sonstiges
        ref = try c.decode(String.self, forKey: .ref)
        personal = try c.decode(Bool.self, forKey: .personal)
        title = try c.decode(String.self, forKey: .title)
        body = try c.decode(String.self, forKey: .body)
        date = try c.decodeIfPresent(String.self, forKey: .date).flatMap(ISODate.parse)
        count = try c.decode(Int.self, forKey: .count)
    }
}

struct NewsList: Decodable {
    var items: [NewsItem] = []

    /// Zahl am App-Symbol: alles Neue
    var total: Int { items.reduce(0) { $0 + $1.count } }
    var personalCount: Int { items.filter(\.personal).reduce(0) { $0 + $1.count } }
    var generalCount: Int { total - personalCount }
}
