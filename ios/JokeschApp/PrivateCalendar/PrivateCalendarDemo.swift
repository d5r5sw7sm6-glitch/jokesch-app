import SwiftUI

/// Erfundene iPhone-Kalender für die Demo
enum PrivateCalendarDemo {
    static let calendars = [
        DeviceCalendar(id: "family", title: "Family", account: "iCloud", color: .purple),
        DeviceCalendar(id: "privat", title: "Privat", account: "iCloud", color: .orange),
    ]

    static func events(in ids: Set<String>) -> [DeviceEvent] {
        let cal = Calendar.current
        func event(_ key: String, _ calendar: String, _ title: String, day: Int, from: Int, to: Int, allDay: Bool = false, repeats: Bool = false) -> DeviceEvent {
            let base = cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: Date()))!
            return DeviceEvent(key: key, calendarId: calendar, title: title, start: cal.date(byAdding: .hour, value: from, to: base)!,
                               end: cal.date(byAdding: .hour, value: to, to: base)!, allDay: allDay, repeats: repeats, free: false)
        }
        return [
            event("f1", "family", "Elternabend", day: 1, from: 18, to: 20),
            event("f2", "family", "Reitstunde Mia", day: 2, from: 15, to: 16, repeats: true),
            event("f2", "family", "Reitstunde Mia", day: 9, from: 15, to: 16, repeats: true),
            event("f3", "family", "Oma hat Geburtstag", day: 3, from: 0, to: 24, allDay: true),
            event("p1", "privat", "Zahnarzt", day: 1, from: 11, to: 12),
        ].filter { ids.contains($0.calendarId) }
    }
}

extension DemoStore {
    private static let privatePrefix = "privat-"
    var privateBlockCount: Int { events.filter { $0.id.hasPrefix(Self.privatePrefix) }.count }

    /// Wie der Server: nur die Zeiten, in der Farbe des Benutzers
    func setPrivateBlocks(_ blocks: Set<PrivateBlock>) {
        events.removeAll { $0.id.hasPrefix(Self.privatePrefix) }
        for b in blocks {
            guard let start = ISODate.parse(b.start) ?? ISODate.parseDay(b.start), let end = ISODate.parse(b.end) ?? ISODate.parseDay(b.end) else { continue }
            var e = CalendarEvent(id: Self.privatePrefix + b.start + b.end, title: "[\(me.hiwKategorieName ?? me.displayName)] Termin privat",
                                  start: start, end: end, allDay: b.allDay, createdBy: me.displayName, editable: false)
            e.hiwKategorie = me.hiwKategorie
            e.color = me.hiwKategorieFarbe
            events.append(e)
        }
    }
}
