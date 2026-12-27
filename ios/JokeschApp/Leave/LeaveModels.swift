import SwiftUI

enum LeaveKind: String, Codable, Hashable, CaseIterable, Identifiable {
    case urlaub, ueberstunden, sonderurlaub, unbezahlt
    var id: String { rawValue }
    var title: String {
        switch self {
        case .urlaub: "Erholungsurlaub"
        case .ueberstunden: "Überstunden abbauen"
        case .sonderurlaub: "Sonderurlaub"
        case .unbezahlt: "Unbezahlt frei"
        }
    }
}

enum LeaveStatus: String, Codable, Hashable {
    case offen, genehmigt, abgelehnt, storniert
    var title: String {
        switch self {
        case .offen: "Offen"
        case .genehmigt: "Genehmigt"
        case .abgelehnt: "Abgelehnt"
        case .storniert: "Storniert"
        }
    }
    var color: Color {
        switch self {
        case .offen: OvertimeStatus.offen.color
        case .genehmigt: OvertimeStatus.freigegeben.color
        case .abgelehnt: OvertimeStatus.abgelehnt.color
        case .storniert: .jkMuted
        }
    }
}

/// Bei einem einzelnen Tag: ganz, halb oder (nur Überstunden) einzelne Stunden
enum LeavePortion: String, Codable, Hashable {
    case ganz, vormittag, nachmittag, stunden
}

struct LeaveRequest: Codable, Identifiable, Hashable {
    let id: String
    let userId: String
    let userName: String
    var kind: LeaveKind
    /// yyyy-MM-dd
    var from: String
    var to: String
    var portion: LeavePortion
    var minutes: Int?
    /// Mehrere Tage: erster Tag nur nachmittags, letzter nur vormittags frei
    var firstHalf: Bool
    var lastHalf: Bool
    var note: String?
    var status: LeaveStatus
    /// Genehmigt, der Mitarbeiter möchte stornieren
    var cancelRequested: Bool
    var rejectReason: String?
    var decidedByName: String?
    var version: Int
    /// Arbeitstage ohne Feiertage, freie Tage und Betriebsferien
    var days: Double
    /// Nur beim Abbau von Überstunden
    var overtimeMinutes: Int?

    var period: String { LeaveText.period(from, to) }
    var amount: String {
        guard let overtimeMinutes else { return LeaveText.days(days) }
        let hours = OvertimeText.duration(overtimeMinutes)
        return portion == .stunden ? hours : "\(LeaveText.days(days)) (\(hours))"
    }
    var half: String? { LeaveText.half(portion, minutes: minutes, first: firstHalf, last: lastHalf) }
    var statusTitle: String { cancelRequested ? "Storno offen" : status.title }
    var statusColor: Color { cancelRequested ? LeaveStatus.offen.color : status.color }
}

struct LeaveHours: Codable, Hashable {
    /// Stand des Stundenkontos in Minuten
    var balance: Int
    /// Beantragt, noch nicht abgezogen
    var open: Int
}

/// Urlaubskonto eines Jahres in Tagen, dazu der Stand des Stundenkontos
struct LeaveAccount: Codable, Identifiable, Hashable {
    let userId: String
    let userName: String
    var year: Int
    /// nil = noch kein Anspruch eingetragen
    var claim: Double?
    var claimInherited: Bool
    var carry: Double
    var carryAutomatic: Bool
    var corrections: Double
    var taken: Double
    var planned: Double
    var closureDays: Double
    var open: Double
    var rest: Double
    var hours: LeaveHours
    var id: String { userId }
    var total: Double { (claim ?? 0) + carry + corrections }
}

struct LeaveOverview: Codable {
    var account: LeaveAccount
    var requests: [LeaveRequest]
}

struct LeaveRequests: Codable {
    var open: [LeaveRequest]
    var decided: [LeaveRequest]
}

/// Eigene Rechte und Zahl der Anträge, die auf mich warten
struct LeavePending: Codable, Equatable {
    var canApprove = false
    var canApproveTimeOff = false
    var canManage = false
    var canEditRules = false
    var count = 0
}

struct LeaveInput: Encodable, Equatable {
    /// Beim Absenden: feste Kennung je Formular, siehe `NewChatMessage`
    var id: String?
    var kind: LeaveKind
    var from: String
    var to: String
    var portion: LeavePortion
    var minutes: Int?
    var firstHalf: Bool
    var lastHalf: Bool
    var note: String?
    /// Die Buchhaltung trägt für diesen Mitarbeiter ein
    var userId: String?
}

/// Was der Antrag kostet und was dagegen spricht; gespeichert ist damit noch nichts
struct LeaveCheck: Codable {
    struct YearRest: Codable, Hashable { var year: Int; var rest: Double }
    var days: Double
    var overtimeMinutes: Int?
    var freeDays: Int
    var holidays: [String]
    var closureDays: Int
    var restAfter: [YearRest]
    var hoursAfter: Int?
    var stops: [String]
    var warnings: [String]
}

struct LeaveLogEntry: Codable, Hashable {
    /// Zeitpunkt nach ISO 8601
    var date: String
    var actorName: String
    var text: String
    var when: String { ISODate.parse(date).map { LeaveText.stamp($0) } ?? date }
}

struct LeaveDetail: Codable {
    struct Rest: Codable, Hashable { var year: Int; var before: Double; var after: Double }
    struct Hours: Codable { var before: Int; var after: Int }
    struct Planned: Codable, Identifiable {
        var id: String
        var title: String
        var start: String
        var end: String
        var allDay: Bool
        var location: String?
        var when: String {
            guard let d = allDay ? ISODate.parseDay(String(start.prefix(10))) : ISODate.parse(start) else { return start }
            return allDay ? LeaveText.day(ISODate.day(d)) : LeaveText.stamp(d) + " Uhr"
        }
    }
    var request: LeaveRequest
    var own: Bool
    var mayDecide: Bool
    var mayWithdraw: Bool
    var mayRequestCancel: Bool
    var freeDays: Int
    var holidays: [String]
    var closureDays: Int
    var rests: [Rest]
    var hours: Hours?
    var colleagues: [String]
    var log: [LeaveLogEntry]
    /// Termine, für die der Mitarbeiter in dieser Zeit eingeplant ist
    var events: [Planned]
    var eventsNote: String?
}

struct LeaveDecision: Encodable {
    var status: LeaveStatus
    var reason: String?
    var version: Int
}

struct LeaveMaster: Codable, Equatable {
    var claim: Double?
    /// nil = Rest des Vorjahres
    var carry: Double?
    /// 1 = Montag … 7 = Sonntag
    var days: [Int]
    var daysFrom: String?
    var entryDate: String?
    var exitDate: String?
}

struct LeaveAccountDetail: Codable {
    var account: LeaveAccount
    var master: LeaveMaster
    var requests: [LeaveRequest]
    var log: [LeaveLogEntry]
}

struct LeaveAccountInput: Encodable {
    /// Kennung der Korrektur, damit sie nicht doppelt gebucht wird, siehe `NewChatMessage`
    var id: String
    var year: Int
    var claim: Double
    var carry: Double?
    var days: [Int]
    var daysFrom: String
    var entryDate: String?
    var exitDate: String?
    var correction: Double
    var reason: String?
}

struct LeaveBlock: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, Hashable { case ferien, sperre }
    let id: String
    var kind: Kind
    var name: String
    var from: String
    var to: String
}

struct LeaveBlockInput: Encodable {
    /// Feste Kennung bis zum Speichern, siehe `NewChatMessage`
    var id: String
    var kind: LeaveBlock.Kind
    var name: String
    var from: String
    var to: String
}

struct LeaveHoliday: Codable, Hashable {
    var date: String
    var name: String

    /// Feiertage in NRW, gerechnet wie auf dem Server (`server/src/leave-days.ts`)
    static func nrw(_ year: Int) -> [LeaveHoliday] {
        let a = year % 19, b = year / 100, c = year % 100
        let g = (b - (b + 8) / 25 + 1) / 3
        let h = (19 * a + b - b / 4 - g + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let n = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114
        let easter = ISODate.parseDay(String(format: "%04d-%02d-%02d", year, n / 31, n % 31 + 1))!
        func e(_ offset: Int) -> String { ISODate.day(Calendar.current.date(byAdding: .day, value: offset, to: easter)!) }
        return [("\(year)-01-01", "Neujahr"), (e(-2), "Karfreitag"), (e(1), "Ostermontag"), ("\(year)-05-01", "Tag der Arbeit"),
                (e(39), "Christi Himmelfahrt"), (e(50), "Pfingstmontag"), (e(60), "Fronleichnam"), ("\(year)-10-03", "Tag der Deutschen Einheit"),
                ("\(year)-11-01", "Allerheiligen"), ("\(year)-12-25", "1. Weihnachtstag"), ("\(year)-12-26", "2. Weihnachtstag")]
            .map { LeaveHoliday(date: $0.0, name: $0.1) }.sorted { $0.date < $1.date }
    }

    /// Heute oder der nächste Tag von Montag bis Freitag ohne Feiertag
    static func nextWorkday(from start: Date = Date()) -> Date {
        let cal = Calendar.current
        return (0..<14).lazy.compactMap { cal.date(byAdding: .day, value: $0, to: start) }.first { day in
            !cal.isDateInWeekend(day) && !nrw(cal.component(.year, from: day)).contains { $0.date == ISODate.day(day) }
        } ?? start
    }
}

/// Wer ist wann nicht da? `kind` fehlt, wenn einen der Grund nichts angeht.
struct LeaveAbsence: Codable, Identifiable, Hashable {
    let id: String
    let userId: String
    let userName: String
    var from: String
    var to: String
    var portion: LeavePortion
    var firstHalf: Bool
    var lastHalf: Bool
    var status: LeaveStatus
    var kind: LeaveKind?

    var initials: String { userName.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }
}

struct LeaveCalendarData: Codable {
    var absences: [LeaveAbsence]
    var blocks: [LeaveBlock]
    var holidays: [LeaveHoliday]
}

struct LeaveRules: Codable {
    var blocks: [LeaveBlock]
    var holidays: [LeaveHoliday]
    var log: [LeaveLogEntry]
}

enum LeaveText {
    private static let german = Locale(identifier: "de_DE")

    private static func format(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = german
        f.dateFormat = pattern
        return f.string(from: d)
    }

    /// 2.5 → „2,5“, −1 → „−1“
    static func number(_ n: Double) -> String {
        (n < 0 ? "−" : "") + abs(n).formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(german))
    }
    static func days(_ n: Double) -> String { "\(number(n)) \(abs(n) == 1 ? "Tag" : "Tage")" }

    /// „Mo., 3. Mai 2027“
    static func day(_ iso: String) -> String { ISODate.parseDay(iso).map { format($0, "EE, d. MMMM yyyy") } ?? iso }

    /// „3. bis 7. Mai 2027“; ein einzelner Tag mit Wochentag
    static func period(_ from: String, _ to: String) -> String {
        guard from != to, let a = ISODate.parseDay(from), let b = ISODate.parseDay(to) else { return day(from) }
        let start = from.prefix(7) == to.prefix(7) ? "d." : from.prefix(4) == to.prefix(4) ? "d. MMMM" : "d. MMMM yyyy"
        return "\(format(a, start)) bis \(format(b, "d. MMMM yyyy"))"
    }

    static func stamp(_ d: Date) -> String { format(d, "dd.MM.yyyy, HH:mm") }
    static func month(_ d: Date) -> String { format(d, "LLLL yyyy") }

    static func half(_ portion: LeavePortion, minutes: Int? = nil, first: Bool, last: Bool) -> String? {
        switch portion {
        case .vormittag: return "vormittags"
        case .nachmittag: return "nachmittags"
        case .stunden: return minutes.map { OvertimeText.duration($0) } ?? "einzelne Stunden"
        case .ganz:
            let parts = [first ? "erster Tag ab mittags" : nil, last ? "letzter Tag bis mittags" : nil].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
    }

    /// „28“ oder „2,5“; nur ganze und halbe Tage
    static func parseDays(_ text: String) -> Double? {
        let clean = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "–", with: "-")
        guard let n = Double(clean), abs(n) <= 200, (n * 2).rounded() == n * 2 else { return nil }
        return n
    }

    static let weekdays = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]
}
