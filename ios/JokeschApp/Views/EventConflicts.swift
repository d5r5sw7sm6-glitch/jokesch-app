import Foundation

/// Belegt-Prüfung für einen Mitarbeiter: Wer ist gemeint, welche Termine überschneiden sich,
/// wann ist die nächste freie Zeit mit gleicher Dauer?
/// Der Mitarbeiter eines Termins ist seine HIW-Farbe (Unterkategorie): die Nummer oder „[Name]“ im Titel.
struct EventConflicts {
    let events: [CalendarEvent]
    let cal: Calendar
    /// Arbeitszeit für Vorschläge
    var dayStartHour = 7
    var dayEndHour = 18

    init(events: [CalendarEvent], cal: Calendar = .jk) {
        self.events = events
        self.cal = cal
    }

    /// Gehört der Termin zu diesem Mitarbeiter?
    static func belongs(_ e: CalendarEvent, to person: HiwCategory) -> Bool {
        if let nr = e.hiwKategorie { return nr == person.nr }
        guard let name = e.boardPerson else { return false }
        return name.compare(person.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Eigener Termin des Benutzers: seine HIW-Farbe, oder ohne Mitarbeiter und selbst in der App angelegt
    static func isOwn(_ e: CalendarEvent, person: HiwCategory, displayName: String) -> Bool {
        if belongs(e, to: person) { return true }
        return e.hiwKategorie == nil && e.boardPerson == nil && e.createdBy == displayName
    }

    /// Zeitraum eines Termins; ganztägige gelten von 0 Uhr des ersten bis 0 Uhr nach dem letzten Tag
    private func span(_ e: CalendarEvent) -> (Date, Date) {
        guard e.allDay else { return (e.start, e.end) }
        let s = cal.startOfDay(for: e.start)
        let end = max(cal.startOfDay(for: e.end), cal.date(byAdding: .day, value: 1, to: s)!)
        return (s, end)
    }

    /// Termine des Mitarbeiters, die sich mit start..<end überschneiden (ohne den Termin selbst)
    func conflicts(for person: HiwCategory, start: Date, end: Date, ignoring id: String? = nil) -> [CalendarEvent] {
        events.filter { e in
            guard e.id != id, Self.belongs(e, to: person) else { return false }
            let (s, en) = span(e)
            return s < end && en > start
        }
        .sorted { $0.start < $1.start }
    }

    /// Nächste freie Zeit gleicher Dauer ab `start` (innerhalb der Arbeitszeit, ohne Sonntag, höchstens 14 Tage)
    func nextFree(for person: HiwCategory, start: Date, duration: TimeInterval, ignoring id: String? = nil) -> Date? {
        guard duration > 0 else { return nil }
        var candidate = start
        let limit = cal.date(byAdding: .day, value: 14, to: start)!
        for _ in 0..<500 {
            guard candidate < limit else { return nil }
            // in die Arbeitszeit schieben
            let day = cal.startOfDay(for: candidate)
            let open = cal.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: day)!
            let close = cal.date(bySettingHour: dayEndHour, minute: 0, second: 0, of: day)!
            if cal.component(.weekday, from: day) == 1 || candidate.addingTimeInterval(duration) > close {
                candidate = cal.date(bySettingHour: dayStartHour, minute: 0, second: 0,
                                     of: cal.date(byAdding: .day, value: 1, to: day)!)!
                continue
            }
            if candidate < open { candidate = open }
            let hits = conflicts(for: person, start: candidate, end: candidate.addingTimeInterval(duration), ignoring: id)
            guard let latest = hits.map({ span($0).1 }).max() else { return candidate }
            candidate = latest
        }
        return nil
    }
}
