import Foundation

enum OvertimeKind: String, Codable, Hashable {
    case ueberstunden, freizeit, anfangsstand
}

enum OvertimeStatus: String, Codable, Hashable {
    case offen, freigegeben, abgelehnt
    var title: String {
        switch self {
        case .offen: "Offen"
        case .freigegeben: "Freigegeben"
        case .abgelehnt: "Abgelehnt"
        }
    }
}

/// Eintrag auf dem Stundenkonto: Überstunden, Freizeit oder Anfangsstand.
struct OvertimeEntry: Codable, Identifiable, Hashable {
    let id: String
    let userId: String
    let userName: String
    var kind: OvertimeKind
    /// yyyy-MM-dd
    var date: String
    var minutes: Int
    var customerName: String?
    var hiwKundnr: Int?
    var note: String?
    var status: OvertimeStatus
    let createdById: String
    let createdByName: String
    var decidedByName: String?
    var rejectReason: String?
    /// Freizeit aus einem Antrag unter „Urlaub“
    var leaveRequestId: String?
    var version: Int

    /// Vom Büro gebucht (nicht vom Mitarbeiter eingetragen)
    var isBooking: Bool { kind == .anfangsstand || createdById != userId }
    /// Der Mitarbeiter darf ändern und löschen, solange nichts freigegeben ist
    var isEditable: Bool { !isBooking && status != .freigegeben }
    /// Wirkung auf das Konto: Freizeit zählt minus
    var signedMinutes: Int { kind == .freizeit ? -minutes : minutes }
    var details: String { [customerName, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// Stundenkonto eines Mitarbeiters (alles in Minuten)
struct OvertimeAccount: Codable, Identifiable, Hashable {
    let userId: String
    let userName: String
    var balance: Int
    var openOvertime: Int
    var openTimeOff: Int
    var id: String { userId }
}

struct OvertimeOverview: Codable {
    var account: OvertimeAccount
    var entries: [OvertimeEntry]
}

struct OvertimeRequests: Codable {
    var open: [OvertimeEntry]
    var decided: [OvertimeEntry]
}

/// Eigene Rechte und Zahl der Anträge, die auf mich warten
struct OvertimePending: Codable, Equatable {
    var canView = false
    var canApprove = false
    var canBook = false
    var count = 0
    var canManage: Bool { canView || canBook }
}

struct OvertimeInput: Encodable {
    /// Nur bei neuen Einträgen: feste Kennung je Formular, siehe `NewChatMessage`
    var id: String?
    var kind: OvertimeKind
    var date: String
    var minutes: Int
    var customerName: String?
    var hiwKundnr: Int?
    var note: String?
}

struct OvertimeDecision: Encodable {
    var status: OvertimeStatus
    var reason: String?
    var version: Int
}

struct TimeOffBooking: Encodable {
    /// Feste Kennung je Formular, siehe `NewChatMessage`
    var id: String
    var userId: String
    var date: String
    var minutes: Int
    var note: String?
}

enum OvertimeText {
    /// 150 → „2 Std. 30 Min.“
    static func duration(_ minutes: Int) -> String {
        let a = abs(minutes)
        var parts: [String] = []
        if a >= 60 { parts.append("\(a / 60) Std.") }
        if a % 60 > 0 || a < 60 { parts.append("\(a % 60) Min.") }
        return (minutes < 0 ? "−" : "") + parts.joined(separator: " ")
    }

    /// Mit Vorzeichen: „+2 Std.“ oder „−4 Std.“
    static func signed(_ minutes: Int) -> String { (minutes > 0 ? "+" : "") + duration(minutes) }

    /// „Heute“, „Gestern“, „Morgen“ oder „Fr., 18.12.2026“
    static func day(_ iso: String) -> String {
        guard let d = ISODate.parseDay(iso) else { return iso }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Heute" }
        if cal.isDateInYesterday(d) { return "Gestern" }
        if cal.isDateInTomorrow(d) { return "Morgen" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EE, dd.MM.yyyy"
        return f.string(from: d)
    }

    /// „12,5“ → 750 Minuten; auch negativ
    static func minutes(fromHours text: String) -> Int? {
        let clean = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
        guard let h = Double(clean), abs(h) <= 10_000 else { return nil }
        return Int((h * 60).rounded())
    }
}
