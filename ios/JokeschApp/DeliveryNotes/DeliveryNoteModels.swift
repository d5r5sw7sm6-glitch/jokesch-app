import Foundation

/// Lieferschein, wie ihn die App bearbeitet. Liegt als Entwurf auf dem Gerät und als JSON auf dem Server.
struct DeliveryNote: Codable, Identifiable, Hashable {
    var id = UUID().uuidString.lowercased()
    var customer = NoteCustomer()
    /// Zeit des Termins: Vorschlag, wenn ein Name angetippt wird
    var appointment: ClockSpan?
    /// Namen aus dem Termin, stehen in der Zeitliste oben
    var suggestedNames: [String] = []
    var days = [WorkDay(date: ISODate.day(Date()))]
    /// Alle, für die schon einmal eine Zeit eingetragen wurde
    var people: [NotePerson] = []
    var works: [NoteWork] = []
    var products: [NoteProduct] = []
    var sketches: [NoteSketch] = []
    /// Auftrag aus HIW, zu dem der Lieferschein gehört (aus dem Termin oder ausgewählt)
    var orderNr: Int?
    /// Projekt, in dessen Ordner das PDF kommt; nil = Bereich „Daten“
    var projectId: String?
    /// „LS-2027-0012“, vergibt der Server beim Abgleich
    var number: String?
    /// Gesetzt = abgeschlossen, danach ist nichts mehr zu ändern
    var closing: NoteClosing?
    var updatedAt = Date()

    /// Zum Vergleichen ohne den Zeitstempel
    var content: DeliveryNote {
        var copy = self
        copy.updatedAt = .distantPast
        return copy
    }

    func person(_ id: String) -> NotePerson? { people.first { $0.id == id } }

    /// Zeiten eines Tages, gleiche Zeit zusammengefasst, größtes Team zuerst
    func groups(on day: WorkDay) -> [TimeGroup] {
        var result: [TimeGroup] = []
        for entry in day.entries {
            guard let person = person(entry.personId) else { continue }
            for span in entry.spans {
                if let i = result.firstIndex(where: { $0.span == span }) {
                    result[i].people.append(person)
                } else {
                    result.append(TimeGroup(date: day.date, span: span, people: [person]))
                }
            }
        }
        return result.sorted { ($1.people.count, $0.span.from) < ($0.people.count, $1.span.from) }
    }

    var allGroups: [TimeGroup] { days.sorted { $0.date < $1.date }.flatMap { groups(on: $0) } }
    var totalMinutes: Int { allGroups.reduce(0) { $0 + $1.span.minutes * $1.people.count } }
    var workDayCount: Int { days.filter { day in day.entries.contains { !$0.spans.isEmpty } }.count }

    /// „Zusammen 12 Mitarbeiterstunden an 2 Tagen“
    var totalText: String? {
        guard totalMinutes > 0 else { return nil }
        let hours = totalMinutes == 60 ? "Mitarbeiterstunde" : "Mitarbeiterstunden"
        return "Zusammen \(Hours.text(totalMinutes)) \(hours)" + (workDayCount > 1 ? " an \(workDayCount) Tagen" : "")
    }

    var filledWorks: [NoteWork] { works.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
    var filledProducts: [NoteProduct] { products.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty } }
    /// Aufträge, aus denen etwas auf dem Lieferschein steht
    var orderNumbers: [Int] { Set((filledProducts.map(\.order) + filledWorks.map(\.order)).compactMap { $0?.auftragsnr }).sorted() }
    var hasContent: Bool { totalMinutes > 0 || !filledWorks.isEmpty || !filledProducts.isEmpty || !sketches.isEmpty }
}

struct NoteCustomer: Codable, Hashable {
    /// Name oder Firma
    var name = ""
    var contact = ""
    var street = ""
    var city = ""
    var phone = ""
    var email = ""
    var hiwNr: Int?

    var isEmpty: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty }
    var address: String { [street, city].filter { !$0.isEmpty }.joined(separator: ", ") }

    init() {}

    init(_ c: HiwCustomer) {
        name = c.firma ?? c.name
        contact = c.firma == nil || c.firma == c.name ? "" : c.name
        street = c.strasse ?? ""
        city = [c.plz, c.ort].compactMap { $0 }.joined(separator: " ")
        phone = c.telefon ?? c.mobil ?? ""
        email = c.email ?? ""
        hiwNr = c.kundnr
    }

    init(_ c: HiwCustomerDetail) {
        name = c.firma ?? c.displayName
        contact = c.firmaZusatz == nil ? "" : c.displayName
        street = c.streetLine ?? ""
        city = c.cityLine ?? ""
        phone = c.telefon1 ?? c.mobil ?? ""
        email = c.email ?? ""
        hiwNr = c.kundnr
    }

    /// Kunde aus Notiz und Ort eines Termins, z. B. „HIW-Kunde 10234: Familie Beispiel“ oder
    /// „Kunde: Familie Beispiel, Musterallee 12, 40212 Düsseldorf, Tel. 0211/5550123“
    init(_ event: CalendarEvent) {
        let notes = event.description ?? ""
        if let m = notes.firstMatch(of: #/HIW-Kunde\s+(\d+):\s*([^\n]*)/#) {
            hiwNr = Int(m.1)
            name = String(m.2).trimmingCharacters(in: .whitespaces)
        } else if let m = notes.firstMatch(of: #/Kunde:\s*([^\n]+)/#) {
            var parts = String(m.1).components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let i = parts.firstIndex(where: { $0.hasPrefix("Tel") }) {
                phone = parts.remove(at: i).replacing(#/^Tel\.?:?\s*/#, with: "")
            }
            if let i = parts.firstIndex(where: { $0.firstMatch(of: #/^\d{5}\s+\S/#) != nil }) { city = parts.remove(at: i) }
            if parts.count > 1, let last = parts.last, last.contains(#/\d/#) { street = parts.removeLast() }
            name = parts.joined(separator: ", ")
        }
        if let place = event.location, !place.isEmpty {
            if name.isEmpty { name = place.components(separatedBy: ",")[0] }
            if street.isEmpty, city.isEmpty, let m = place.firstMatch(of: #/^(.*?),?\s*(\d{5}\s+[^,\n]+)/#) {
                street = String(m.1).trimmingCharacters(in: .whitespaces)
                city = String(m.2).trimmingCharacters(in: .whitespaces)
            }
        }
        if name.isEmpty { name = HiwCategory.stripPrefix(event.title) }
    }
}

struct NotePerson: Codable, Hashable, Identifiable {
    /// Benutzer-ID, bei Aushilfen „gast-…“
    let id: String
    var name: String
    var isHelper = false
    var shortName: String { name.components(separatedBy: " ").first ?? name }
}

/// Uhrzeit von/bis in Minuten seit Mitternacht
struct ClockSpan: Codable, Hashable {
    var from: Int
    var to: Int
    var pause = 0

    /// Bereich des Zeitstrahls, 6 bis 20 Uhr
    static let dayStart = 6 * 60, dayEnd = 20 * 60, step = 15

    var minutes: Int { max(0, to - from - pause) }

    static func clock(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
    var text: String { "\(Self.clock(from)) bis \(Self.clock(to)) Uhr" + (pause > 0 ? ", \(pause) Min. Pause" : "") }

    /// Auf Viertelstunden gerundet und in den Zeitstrahl geholt; ab sechs Stunden mit 30 Minuten Pause
    static func suggestion(start: Date, end: Date, calendar: Calendar = .current) -> ClockSpan? {
        func minute(_ d: Date) -> Int {
            let c = calendar.dateComponents([.hour, .minute], from: d)
            let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            return min(max(Int((Double(m) / Double(step)).rounded()) * step, dayStart), dayEnd)
        }
        let from = minute(start), to = calendar.isDate(start, inSameDayAs: end) ? minute(end) : dayEnd
        guard to - from >= step else { return nil }
        return ClockSpan(from: from, to: to, pause: to - from >= 360 ? 30 : 0)
    }

    static let standard = ClockSpan(from: 8 * 60, to: 16 * 60 + 30, pause: 30)
}

struct WorkDay: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    /// yyyy-MM-dd
    var date: String
    var entries: [PersonTimes] = []

    func spans(of personId: String) -> [ClockSpan] { entries.first { $0.personId == personId }?.spans ?? [] }

    mutating func set(_ spans: [ClockSpan], for personId: String) {
        if let i = entries.firstIndex(where: { $0.personId == personId }) {
            if spans.isEmpty { entries.remove(at: i) } else { entries[i].spans = spans }
        } else if !spans.isEmpty {
            entries.append(PersonTimes(personId: personId, spans: spans))
        }
    }

    /// Zieht eine Zeit auf neue Grenzen, ohne die Nachbarzeiten zu überdecken
    mutating func move(_ personId: String, _ index: Int, from: Int, to: Int) {
        var spans = spans(of: personId)
        guard spans.indices.contains(index) else { return }
        let low = index > 0 ? spans[index - 1].to : ClockSpan.dayStart
        let high = index + 1 < spans.count ? spans[index + 1].from : ClockSpan.dayEnd
        guard from >= low, to <= high, to - from >= ClockSpan.step else { return }
        spans[index].from = from
        spans[index].to = to
        if to - from <= 60 { spans[index].pause = 0 }
        set(spans, for: personId)
    }

    /// Platz für eine weitere Zeit: eine Stunde nach der letzten, sonst vor der ersten; nil = Tag ist voll
    func freeSpan(for personId: String) -> ClockSpan? {
        let spans = spans(of: personId)
        guard let first = spans.first, let last = spans.last else { return nil }
        for gap in [30, 0] {
            let from = last.to + gap
            if ClockSpan.dayEnd - from >= 30 { return ClockSpan(from: from, to: min(from + 60, ClockSpan.dayEnd)) }
        }
        guard first.from - ClockSpan.dayStart >= 30 else { return nil }
        return ClockSpan(from: max(ClockSpan.dayStart, first.from - 60), to: first.from)
    }

    var dateValue: Date { ISODate.parseDay(date) ?? Date() }
    /// „Do 14.01.“
    var shortText: String {
        dateValue.formatted(.dateTime.weekday(.short).locale(Locale(identifier: "de_DE"))).replacingOccurrences(of: ".", with: "") + " " + WorkDay.dayMonth(dateValue)
    }
    static func dayMonth(_ d: Date) -> String {
        d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(Locale(identifier: "de_DE")))
    }
}

struct PersonTimes: Codable, Hashable {
    let personId: String
    var spans: [ClockSpan]
}

/// Alle mit genau derselben Zeit an einem Tag: ab zwei Personen ein Team
struct TimeGroup: Hashable {
    let date: String
    let span: ClockSpan
    var people: [NotePerson]

    /// „5,5 Teamstunden“, „1 Helferstunde“, „2 Einzelstunden“
    var title: String {
        let helpers = people.allSatisfy(\.isHelper)
        let kind = people.count > 1 ? (helpers ? "Helfer-Teamstunde" : "Teamstunde") : helpers ? "Helferstunde" : "Einzelstunde"
        return "\(Hours.text(span.minutes)) \(kind)" + (span.minutes == 60 ? "" : "n")
    }
    var names: String { people.map(\.name).joined(separator: ", ") }
}

enum Hours {
    /// 330 → „5,5“
    static func text(_ minutes: Int) -> String { number(Double(minutes) / 60) }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "de_DE")))
    }
}

struct NoteWork: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var text: String
    /// Aus diesem Auftrag übernommen
    var order: NoteOrderRef?

    /// Eine Zeile je Arbeit; beim Diktieren trennt „neue Zeile“
    static func lines(_ text: String) -> [NoteWork] {
        text.replacing(#/\s*[,.]?\s*\b(?:neue Zeile|nächste Zeile|nächster Punkt)\b[,.]?\s*/#.ignoresCase(), with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { NoteWork(text: $0.prefix(1).uppercased() + $0.dropFirst()) }
    }
}

/// Position eines HIW-Auftrags
struct NoteOrderRef: Codable, Hashable {
    var auftragsnr: Int
    var pos: Int
}

struct NoteProduct: Codable, Hashable, Identifiable {
    enum Unit: String, Codable, CaseIterable, Identifiable {
        case piece = "Stk", meter = "m"
        var id: String { rawValue }
    }

    var id = UUID().uuidString
    var name: String
    var amount: Double = 1
    var unit = Unit.piece
    /// Aus diesem Auftrag übernommen
    var order: NoteOrderRef?

    /// Für das PDF: „6“ oder „25 m“
    var amountText: String { Hours.number(amount) + (unit == .meter ? " m" : "") }

    private static let words: [String: Double] = [
        "ein": 1, "eine": 1, "einen": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
        "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12,
    ]

    /// „6 HDMI-Kabel, 25 m Koaxkabel“ → zwei Produkte. Maße wie „77 Zoll Fernseher“ bleiben Teil des Namens.
    static func parse(_ text: String) -> [NoteProduct] {
        NoteWork.lines(text.replacing(#/,\s+(?=\d+\s)|\s+und\s+(?=\d+\s)/#, with: "\n")).compactMap { line in
            guard let m = line.text.firstMatch(of: #/^(\d+(?:[.,]\d+)?|\p{L}+)(?:\s*(meter|m|stück|stk\.?|x|mal)\s+|\s+)(.+)$/#.ignoresCase()),
                  let amount = words[m.1.lowercased()] ?? Double(m.1.replacing(",", with: ".")), amount > 0, amount < 100_000,
                  m.3.firstMatch(of: #/^(?:zoll|cm|mm|he|kanal|port|watt|x)\b/#.ignoresCase()) == nil
            else { return NoteProduct(name: line.text) }
            let unit = m.2?.lowercased() ?? ""
            return NoteProduct(name: String(m.3), amount: amount, unit: unit == "m" || unit == "meter" ? .meter : .piece)
        }
    }
}

struct NoteSketch: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    /// `PKDrawing` als Daten
    var drawing: Data
}

/// Abschluss vor Ort: Unterschrift oder „Kunde nicht da“
struct NoteClosing: Codable, Hashable {
    var date = Date()
    /// Name neben der Unterschrift; nil = Kunde war nicht da
    var signedBy: String?
    /// Unterschrift als `PKDrawing`-Daten
    var signature: Data?
}

// MARK: Server

/// Vorschläge zum Antippen, das Häufigste und Neueste zuerst
struct NoteSuggestions: Codable, Hashable {
    struct Product: Codable, Hashable {
        var name: String
        var unit: NoteProduct.Unit
    }
    var products: [Product] = []
    var works: [String] = []
}

/// Menge einer Auftragsposition, die schon auf einem Lieferschein steht
struct OrderDelivery: Codable, Hashable {
    var auftragsnr: Int
    var pos: Int
    var menge: Double
    var noteId: String
    /// nil = Entwurf ohne Nummer
    var number: String?

    var ref: NoteOrderRef { NoteOrderRef(auftragsnr: auftragsnr, pos: pos) }
}

/// Firmenangaben für das PDF und Stand des E-Mail-Versands
struct DeliveryNoteInfo: Codable, Hashable {
    struct Company: Codable, Hashable {
        var name: String
        var street: String
        var city: String
        var phone: String
        var email: String
        var website: String
        var manager: String
        var vatId: String
        var register: String?
        var termsUrl: String
    }
    var company: Company
    var officeEmail: String
    var mailReady: Bool
}

struct DeliveryNoteRow: Decodable, Identifiable, Hashable {
    struct SentMail: Decodable, Hashable { let to: String }
    let id: String
    var number: String?
    var customerName: String
    var status: String
    var projectId: String?
    var signedBy: String?
    var finishedAt: String?
    var createdByName: String?
    var updatedAt: String
    var mails: [SentMail] = []

    var isDraft: Bool { status == "entwurf" }
    var updated: Date { ISODate.parse(updatedAt) ?? .distantPast }
    var finished: Date? { finishedAt.flatMap(ISODate.parse) }
}

struct DeliveryNoteDetail: Decodable { let status: String; let data: DeliveryNote }
struct DeliveryNoteDraft: Encodable { let customerName: String; let data: DeliveryNote }

struct DeliveryNoteSend: Encodable {
    var customerEmail: String?
    var office: Bool
    var withTerms: Bool
}
struct DeliveryNoteSent: Decodable {
    struct Mail: Decodable { let to: String }
    struct Failure: Decodable { let to: String; let error: String }
    let sent: [Mail]
    let failed: [Failure]
    /// AGB waren gewünscht, ließen sich aber nicht laden
    let termsMissing: Bool
}
