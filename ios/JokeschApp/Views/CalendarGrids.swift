import SwiftUI

// Bausteine für die Kalenderansichten Woche, Monat und Plantafel.
// Alle Ansichten bekommen die geladenen Termine und melden nur zurück, was angetippt wurde.

extension Calendar {
    /// Deutscher Kalender: Woche beginnt am Montag, Kalenderwochen nach ISO 8601
    static let jk: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "de_DE")
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        c.timeZone = .current
        return c
    }()

    func startOfWeek(_ date: Date) -> Date {
        dateInterval(of: .weekOfYear, for: date)?.start ?? startOfDay(for: date)
    }

    func addDays(_ n: Int, to date: Date) -> Date {
        self.date(byAdding: .day, value: n, to: date) ?? date
    }

    func days(from start: Date, count: Int) -> [Date] {
        (0..<count).map { addDays($0, to: startOfDay(for: start)) }
    }

    func isSunday(_ date: Date) -> Bool { component(.weekday, from: date) == 1 }

    /// `count` Tage ab `start` ohne Sonntage (Wochenansicht zeigt Montag bis Samstag).
    /// Negatives `direction`: rückwärts ab dem Tag vor `start`, Ergebnis aufsteigend sortiert.
    func workDays(from start: Date, count: Int, direction: Int = 1) -> [Date] {
        var result: [Date] = []
        var day = startOfDay(for: start)
        if direction < 0 { day = addDays(-1, to: day) }
        while result.count < count {
            if !isSunday(day) { result.append(day) }
            day = addDays(direction < 0 ? -1 : 1, to: day)
        }
        return result.sorted()
    }
}

extension CalendarEvent {
    /// Liegt der Termin (ganz oder teilweise) an diesem Tag?
    func touches(_ day: Date, cal: Calendar = .jk) -> Bool {
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.addDays(1, to: dayStart)
        // Ganztägig: Ende ist bei Google der Folgetag (exklusiv)
        return start < dayEnd && end > dayStart
    }

    /// HIW schreibt den Mitarbeiter (Unterkategorie) in eckigen Klammern vor den Betreff: „[Name] Betreff“
    var boardPerson: String? {
        guard title.hasPrefix("["), let close = title.firstIndex(of: "]") else { return nil }
        let name = title[title.index(after: title.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Betreff ohne den Namen in Klammern
    var boardTitle: String {
        guard boardPerson != nil, let close = title.firstIndex(of: "]") else { return title }
        let rest = title[title.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? title : rest
    }
}

extension Array where Element == CalendarEvent {
    func on(_ day: Date, cal: Calendar = .jk) -> [CalendarEvent] {
        filter { $0.touches(day, cal: cal) }
            .sorted { ($0.allDay ? 0 : 1, $0.start, $0.title) < ($1.allDay ? 0 : 1, $1.start, $1.title) }
    }
}

enum JKDate {
    static let de = Locale(identifier: "de_DE")

    static func weekdayShort(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).locale(de)).replacingOccurrences(of: ".", with: "")
    }

    static func dayNumber(_ d: Date) -> String { "\(Calendar.jk.component(.day, from: d))" }

    static func time(_ d: Date) -> String { d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(de)) }
}

// MARK: - Stundenraster (Woche / 3 Tage)

struct TimelineGrid: View {
    let days: [Date]
    let events: [CalendarEvent]
    /// Kompakte Kopfzeile (iPhone quer)
    var dense = false
    let onSelect: (CalendarEvent) -> Void
    let onCreate: (Date) -> Void

    private let gutter: CGFloat = JKPlatform.isMac ? JKMac.pt(52) : 46
    /// Platz über 8 und unter 20 Uhr für die halbe Höhe der Uhrzeit
    private let edge: CGFloat = 8
    private let cal = Calendar.jk

    private var compact: Bool { days.count > 3 }

    var body: some View {
        VStack(spacing: 0) {
            header
            allDayRow
            Rectangle().fill(Color.jkLine).frame(height: 1)
            // Nur 8 bis 20 Uhr, auf die ganze Höhe verteilt. Reicht sie nicht (kleines iPhone), lässt sich schieben.
            GeometryReader { geo in
                let hourHeight = max(dense ? 15 : 38, (geo.size.height - 2 * edge) / CGFloat(TimelineLayout.hours))
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        hourLines(hourHeight)
                        HStack(spacing: 0) {
                            Color.clear.frame(width: gutter)
                            ForEach(days, id: \.self) { day in
                                DayColumn(day: day, events: events, hourHeight: hourHeight, compact: compact,
                                          onSelect: onSelect, onCreate: onCreate)
                                    .overlay(alignment: .leading) {
                                        Rectangle().fill(Color.jkLine).frame(width: 1)
                                    }
                            }
                        }
                        .padding(.trailing, 6)
                    }
                    .frame(height: hourHeight * CGFloat(TimelineLayout.hours))
                    .padding(.vertical, edge)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    @ViewBuilder private var header: some View {
        if JKPlatform.isMac { macHeader } else if dense { denseHeader } else { fullHeader }
    }

    /// Mac: „Mo 21.“ in einer Zeile, die Kalenderwoche steht schon darüber
    private var macHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(days, id: \.self) { day in
                Text("\(JKDate.weekdayShort(day)) \(JKDate.dayNumber(day)).")
                    .font(JKMac.medium(13))
                    .foregroundStyle(cal.isDateInToday(day) ? Color.jkBlue : Color.jkText)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.trailing, 6)
        .frame(height: JKMac.pt(44))
    }

    /// Eine Zeile „Mo 21“ statt Wochentag und großer Zahl übereinander
    private var denseHeader: some View {
        HStack(spacing: 0) {
            Text("KW \(cal.component(.weekOfYear, from: days.first ?? Date()))")
                .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                .frame(width: gutter)
            ForEach(days, id: \.self) { day in
                let today = cal.isDateInToday(day)
                Text("\(JKDate.weekdayShort(day)) \(JKDate.dayNumber(day))")
                    .font(JKFont.medium(12))
                    .foregroundStyle(today ? Color.jkBackground : Color.jkText)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(today ? Color.jkBlue : Color.clear))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.trailing, 6)
        .padding(.vertical, 3)
    }

    private var fullHeader: some View {
        HStack(spacing: 0) {
            Text("KW \(cal.component(.weekOfYear, from: days.first ?? Date()))")
                .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                .frame(width: gutter)
            ForEach(days, id: \.self) { day in
                let today = cal.isDateInToday(day)
                VStack(spacing: 2) {
                    Text(JKDate.weekdayShort(day)).font(JKFont.light(11)).foregroundStyle(Color.jkMuted)
                    Text(JKDate.dayNumber(day))
                        .font(JKFont.semibold(15))
                        .foregroundStyle(today ? Color.jkBackground : Color.jkText)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(today ? Color.jkBlue : Color.clear))
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.trailing, 6)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var allDayRow: some View {
        let perDay = days.map { day in events.filter { $0.allDay && $0.touches(day) } }
        if perDay.contains(where: { !$0.isEmpty }) {
            HStack(alignment: .top, spacing: 0) {
                Text("ganzt.").font(small).foregroundStyle(Color.jkMuted)
                    .frame(width: gutter).padding(.top, 4)
                ForEach(Array(days.enumerated()), id: \.offset) { i, _ in
                    VStack(spacing: 2) {
                        ForEach(perDay[i].prefix(3)) { e in
                            Text(e.boardPerson.map { "\($0): \(e.boardTitle)" } ?? e.title)
                                .font(JKPlatform.isMac ? JKMac.medium(11.5) : JKFont.medium(compact ? 10 : 11))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4).padding(.vertical, 3)
                                .background(e.tint.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                                .onTapGesture { onSelect(e) }
                        }
                        if perDay[i].count > 3 {
                            Text("+\(perDay[i].count - 3)").font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                        }
                    }
                    .padding(.horizontal, 1)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .padding(.bottom, 4)
        }
    }

    private var small: Font { JKPlatform.isMac ? JKMac.regular(11) : JKFont.light(10) }

    private func hourLines(_ hourHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(TimelineLayout.firstHour...TimelineLayout.lastHour, id: \.self) { h in
                HStack(spacing: 4) {
                    Text(String(format: "%02d:00", h))
                        .font(small).foregroundStyle(Color.jkMuted)
                        .frame(width: gutter - 6, alignment: .trailing)
                    Rectangle().fill(Color.jkLine).frame(height: 1)
                }
                .frame(height: 16)
                .offset(y: CGFloat(h - TimelineLayout.firstHour) * hourHeight - 8)
            }
        }
    }
}

/// Eine Tagesspalte im Stundenraster. Langes Drücken auf eine freie Stelle legt dort einen Termin an.
private struct DayColumn: View {
    let day: Date
    let events: [CalendarEvent]
    let hourHeight: CGFloat
    let compact: Bool
    let onSelect: (CalendarEvent) -> Void
    let onCreate: (Date) -> Void
    private let cal = Calendar.jk

    var body: some View {
        GeometryReader { geo in
            // Termine ganz außerhalb brauchen am Rand mindestens eine lesbare Zeile
            let placed = TimelineLayout.place(events, day: day, cal: cal, edgeSpan: max(1800, 3600 * 20 / Double(hourHeight)))
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        LongPressGesture(minimumDuration: 0.5)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onEnded { value in
                                if case .second(true, let drag?) = value { create(at: drag.location.y) }
                            }
                    )
                ForEach(placed) { p in
                    let width = geo.size.width / CGFloat(p.columns)
                    let height = max(y(p.bottom) - y(p.top) - 1, 18)
                    EventBlock(event: p.event, start: p.start, end: p.end, outside: p.outside, compact: compact, height: height)
                        .frame(width: max(width - 2, 4), height: height)
                        .offset(x: width * CGFloat(p.column) + 1, y: y(p.top))
                        .onTapGesture { onSelect(p.event) }
                }
                if TimelineLayout.window(day, cal: cal).contains(Date()) {
                    let now = y(Date())
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.red).frame(height: 1.5)
                        Circle().fill(Color.red).frame(width: 7, height: 7).offset(x: -3)
                    }
                    .offset(y: now - 1)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func y(_ date: Date) -> CGFloat {
        let hours = date.timeIntervalSince(TimelineLayout.window(day, cal: cal).lowerBound) / 3600
        return CGFloat(min(max(hours, 0), Double(TimelineLayout.hours))) * hourHeight
    }

    private func create(at yPos: CGFloat) {
        // auf die halbe Stunde runden
        let halfHours = min(max(Int((yPos / hourHeight * 2).rounded(.down)), 0), TimelineLayout.hours * 2 - 1)
        onCreate(TimelineLayout.window(day, cal: cal).lowerBound.addingTimeInterval(TimeInterval(halfHours * 1800)))
    }
}

private struct EventBlock: View {
    let event: CalendarEvent
    /// Echte Zeiten, auch wenn der Termin vor 8 Uhr beginnt oder nach 20 Uhr endet
    let start: Date
    let end: Date
    /// Liegt ganz vor 8 oder nach 20 Uhr und steht deshalb am Rand
    let outside: Bool
    let compact: Bool
    /// Platz im Raster: bestimmt, wie viele Zeilen hineinpassen
    let height: CGFloat

    private var detail: Font { JKPlatform.isMac ? JKMac.regular(11) : JKFont.light(compact ? 9 : 10) }
    private var times: String { "\(JKDate.time(start))–\(JKDate.time(end))" }

    var body: some View {
        // Text immer oben im Termin, auch bei langen Terminen
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(event.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                // am Rand stimmt die Lage nicht mit der Uhrzeit überein, deshalb steht sie immer dabei
                Text(outside && height < 34 ? "\(times) \(event.boardTitle)" : event.boardTitle)
                    .font(JKPlatform.isMac ? JKMac.semibold(12) : JKFont.medium(compact ? 10 : 11))
                    .foregroundStyle(Color.jkText)
                    // je höher der Block, desto mehr Zeilen
                    .lineLimit(height >= 50 ? min(max(3, Int(height / 22)), 8) : 1)
                    // lange Wörter lieber etwas kleiner als mitten im Wort umbrechen
                    .minimumScaleFactor(0.7)
                if height >= 34 {
                    Text(times)
                        .font(detail)
                        .foregroundStyle(Color.jkMuted)
                        .lineLimit(1)
                }
                if let person = event.boardPerson, height >= 66 {
                    Text(person)
                        .font(detail)
                        .foregroundStyle(Color.jkMuted)
                        .lineLimit(1)
                }
                if let place = event.location, !place.isEmpty, height >= 110 {
                    Text(place)
                        .font(detail)
                        .foregroundStyle(Color.jkMuted)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 3).padding(.vertical, 2)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(event.tint.opacity(0.22))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        // feiner Rand, damit auch Weiß (hell) oder Schwarz (dunkel) sichtbar bleibt
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.jkLine, lineWidth: 0.5))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Verteilt überlappende Termine eines Tages auf nebeneinanderliegende Spalten.
enum TimelineLayout {
    /// Gezeigt werden nur die Arbeitsstunden. Termine davor und danach stehen am oberen und unteren Rand.
    static let firstHour = 8, lastHour = 20
    static var hours: Int { lastHour - firstHour }

    static func window(_ day: Date, cal: Calendar = .jk) -> ClosedRange<Date> {
        let start = cal.startOfDay(for: day)
        let from = cal.date(bySettingHour: firstHour, minute: 0, second: 0, of: start) ?? start
        return from...from.addingTimeInterval(TimeInterval(hours * 3600))
    }

    struct Placed: Identifiable {
        let event: CalendarEvent
        /// Echte Zeiten an diesem Tag
        let start: Date
        let end: Date
        /// Lage im Raster, auf 8 bis 20 Uhr begrenzt
        let top: Date
        let bottom: Date
        let outside: Bool
        var column = 0
        var columns = 1
        var id: String { event.id }
    }

    static func place(_ events: [CalendarEvent], day: Date, cal: Calendar = .jk, edgeSpan: TimeInterval = 1800) -> [Placed] {
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.addDays(1, to: dayStart)
        let open = window(day, cal: cal)
        let items = events
            .filter { !$0.allDay && $0.start < dayEnd && $0.end > dayStart }
            .map { e -> Placed in
                let start = max(e.start, dayStart), end = min(e.end, dayEnd)
                let outside = end <= open.lowerBound || start >= open.upperBound
                let span = outside ? edgeSpan : 15 * 60
                let top = min(max(start, open.lowerBound), open.upperBound.addingTimeInterval(-span))
                return Placed(event: e, start: start, end: end, top: top,
                              bottom: max(min(end, open.upperBound), top.addingTimeInterval(span)), outside: outside)
            }
            .sorted { ($0.top, $0.bottom, $0.start) < ($1.top, $1.bottom, $1.start) }

        var result: [Placed] = []
        var cluster: [Placed] = []
        var clusterEnd = Date.distantPast
        func flush() {
            let n = (cluster.map(\.column).max() ?? 0) + 1
            result += cluster.map { var p = $0; p.columns = n; return p }
            cluster = []
        }
        for item in items {
            var p = item
            if p.top >= clusterEnd, !cluster.isEmpty { flush() }
            let used = Set(cluster.filter { $0.bottom > p.top }.map(\.column))
            var c = 0
            while used.contains(c) { c += 1 }
            p.column = c
            cluster.append(p)
            clusterEnd = max(clusterEnd, p.bottom)
        }
        flush()
        return result
    }
}

// MARK: - Monat

struct MonthGrid: View {
    let anchor: Date
    let events: [CalendarEvent]
    let showTitles: Bool
    let onPick: (Date) -> Void
    private let cal = Calendar.jk

    private var monthStart: Date {
        cal.dateInterval(of: .month, for: anchor)?.start ?? cal.startOfDay(for: anchor)
    }

    /// 6 Wochen ab dem Montag vor dem Monatsersten
    var gridDays: [Date] { cal.days(from: cal.startOfWeek(monthStart), count: 42) }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(gridDays.prefix(7)), id: \.self) { d in
                    Text(JKDate.weekdayShort(d)).font(JKFont.light(11)).foregroundStyle(Color.jkMuted)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 6)
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(gridDays, id: \.self) { day in cell(day) }
            }
        }
    }

    private func cell(_ day: Date) -> some View {
        let inMonth = cal.isDate(day, equalTo: monthStart, toGranularity: .month)
        let today = cal.isDateInToday(day)
        let selected = cal.isDate(day, inSameDayAs: anchor)
        let dayEvents = events.on(day)
        return Button { onPick(day) } label: {
            VStack(spacing: 2) {
                Text(JKDate.dayNumber(day))
                    .font(JKFont.medium(13))
                    .foregroundStyle(today ? Color.jkBackground : inMonth ? Color.jkText : Color.jkMuted.opacity(0.6))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(today ? Color.jkBlue : Color.clear))
                if showTitles {
                    ForEach(dayEvents.prefix(3)) { e in
                        Text(e.boardTitle)
                            .font(JKFont.light(10))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(e.tint.opacity(e.allDay ? 0.35 : 0.18), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if dayEvents.count > 3 {
                        Text("+\(dayEvents.count - 3)").font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                    }
                } else {
                    HStack(spacing: 3) {
                        ForEach(dayEvents.prefix(3)) { e in
                            Circle().fill(e.tint).frame(width: 5, height: 5)
                        }
                    }
                    .frame(height: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4).padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .frame(height: showTitles ? 96 : 52)
            .background(selected ? Color.jkSurface2 : Color.clear)
            .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(JKDate.de))
                            + (dayEvents.isEmpty ? "" : ", \(dayEvents.count) Termine"))
    }
}

// MARK: - Plantafel: Mitarbeiter als Zeilen, Tage als Spalten

struct BoardView: View {
    let days: [Date]
    let events: [CalendarEvent]
    let width: CGFloat
    let onSelect: (CalendarEvent) -> Void
    private let cal = Calendar.jk
    private let nameWidth: CGFloat = 104
    static let unassigned = "Ohne Zuordnung"
    /// Wie weit seitlich geschoben ist: die Namensspalte bleibt dadurch links stehen
    @State private var scrollX: CGFloat = 0

    private var people: [String] {
        let names = Set(events.filter { e in days.contains { e.touches($0) } }
            .map { $0.boardPerson ?? Self.unassigned })
        return names.sorted { a, b in
            if a == Self.unassigned { return false }
            if b == Self.unassigned { return true }
            return a.localizedCompare(b) == .orderedAscending
        }
    }

    private var dayWidth: CGFloat {
        let fit = (width - nameWidth) / CGFloat(max(days.count, 1))
        return max(fit, 118)
    }

    var body: some View {
        if people.isEmpty {
            ContentUnavailableView("Keine Termine", systemImage: "person.2",
                                   description: Text("In dieser Woche ist niemand eingeplant."))
        } else {
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Text("Mitarbeiter").font(JKFont.light(11)).foregroundStyle(Color.jkMuted)
                            .frame(width: nameWidth, alignment: .leading).padding(.leading, 8)
                            .frame(maxHeight: .infinity)
                            .modifier(StickyColumn(x: scrollX))
                        ForEach(days, id: \.self) { day in
                            let today = cal.isDateInToday(day)
                            Text("\(JKDate.weekdayShort(day)) \(JKDate.dayNumber(day)).")
                                .font(JKFont.semibold(13))
                                .foregroundStyle(today ? Color.jkBlue : Color.jkText)
                                .frame(width: dayWidth)
                        }
                    }
                    .padding(.vertical, 8)
                    // alle Zellen einer Zeile gleich hoch, damit die feste Namensspalte ganz deckt
                    .fixedSize(horizontal: false, vertical: true)
                    ForEach(people, id: \.self) { person in
                        row(person)
                    }
                }
                .padding(.bottom, 12)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: BoardOffsetKey.self, value: g.frame(in: .named("board")).minX)
                    }
                )
            }
            .coordinateSpace(name: "board")
            // iOS 18+: Scrollposition direkt; iOS 17: über die Lage des Inhalts (Rückfall)
            .modifier(HorizontalScrollTracker(x: $scrollX))
            .onPreferenceChange(BoardOffsetKey.self) { minX in
                if #available(iOS 18.0, *) { return }
                let x = max(0, -minX)
                if abs(x - scrollX) > 0.5 { scrollX = x }
            }
        }
    }

    private func row(_ person: String) -> some View {
        let mine = events.filter { ($0.boardPerson ?? Self.unassigned) == person }
        return HStack(alignment: .top, spacing: 0) {
            Text(person)
                .font(JKFont.medium(13))
                .lineLimit(2)
                .foregroundStyle(person == Self.unassigned ? Color.jkMuted : Color.jkText)
                .frame(width: nameWidth, alignment: .leading)
                .padding(.leading, 8)
                .padding(.vertical, 6)
                .frame(maxHeight: .infinity, alignment: .top)
                .modifier(StickyColumn(x: scrollX))
            ForEach(days, id: \.self) { day in
                VStack(spacing: 3) {
                    ForEach(mine.on(day)) { e in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.allDay ? "ganztägig" : JKDate.time(e.start))
                                .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                            Text(e.boardTitle).font(JKFont.medium(11)).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4).padding(.leading, 9).padding(.trailing, 4)
                        .background(e.tint.opacity(e.allDay ? 0.32 : 0.18), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(e.tint).frame(width: 3).padding(.vertical, 3) }
                        // feiner Rand, damit auch Weiß (hell) oder Schwarz (dunkel) sichtbar bleibt
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.jkLine, lineWidth: 0.5))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect(e) }
                    }
                }
                .padding(3)
                .frame(width: dayWidth, alignment: .top)
                .frame(minHeight: 44, maxHeight: .infinity, alignment: .top)
                .background(cal.isDateInToday(day) ? Color.jkBlue.opacity(0.05) : Color.clear)
                .overlay(alignment: .leading) { Rectangle().fill(Color.jkLine).frame(width: 1) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }
}

/// Hält eine Spalte beim seitlichen Schieben links fest (deckend, über den Tagen)
private struct StickyColumn: ViewModifier {
    let x: CGFloat
    func body(content: Content) -> some View {
        content
            .background(Color.jkBackground)
            .overlay(alignment: .trailing) {
                if x > 0 { Rectangle().fill(Color.jkLine).frame(width: 1) }
            }
            .offset(x: x)
            .zIndex(1)
    }
}

/// Meldet, wie weit eine ScrollView seitlich geschoben ist (ab iOS 18 zuverlässig beim Schieben)
private struct HorizontalScrollTracker: ViewModifier {
    @Binding var x: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentOffset.x + geo.contentInsets.leading)
            } action: { _, new in
                // ohne Schwelle: beim Ausrollen kommen Schritte von 1/3 pt
                x = new
            }
        } else {
            content
        }
    }
}

private struct BoardOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Telefonnummern im Termintext

enum PhoneLinks {
    // z. B. „0211/1234567“, „0211- 123456“, „+49 211 1234567“
    private static let pattern = try! NSRegularExpression(pattern: #"(?:\+49|0)[\d /()\-]{5,}\d"#)

    struct Match {
        let range: Range<String.Index>
        let text: String
        let url: URL
    }

    static func find(in text: String) -> [Match] {
        let ns = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: ns).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            let raw = String(text[r])
            guard let url = url(for: raw) else { return nil }
            return Match(range: r, text: raw.trimmingCharacters(in: .whitespaces), url: url)
        }
    }

    /// Nummer im internationalen Format für die Telefon-App („tel:“) oder SMS („sms:“)
    static func url(for raw: String, scheme: String = "tel") -> URL? {
        var digits = raw.filter(\.isNumber)
        guard digits.count >= 6 else { return nil }
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("+") { digits = "+" + digits }
        else if digits.hasPrefix("00") { digits = "+" + digits.dropFirst(2) }
        else if digits.hasPrefix("0") { digits = "+49" + digits.dropFirst() }
        return URL(string: "\(scheme):\(digits)")
    }

    /// Text mit antippbaren Nummern (öffnet die eingestellte Telefon-App, z. B. Placetel)
    /// und Adressen (öffnen Google Maps)
    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString()
        var cursor = text.startIndex
        let all = (find(in: text) + MapLinks.find(in: text)).sorted { $0.range.lowerBound < $1.range.lowerBound }
        var matches: [Match] = []
        for m in all where matches.last.map({ $0.range.upperBound <= m.range.lowerBound }) ?? true { matches.append(m) }
        for m in matches {
            result += AttributedString(String(text[cursor..<m.range.lowerBound]))
            var link = AttributedString(String(text[m.range]))
            link.link = m.url
            link.swiftUI.foregroundColor = Color.jkBlue
            result += link
            cursor = m.range.upperBound
        }
        result += AttributedString(String(text[cursor...]))
        return result
    }
}

// MARK: - E-Mail → Spark

enum MailLinks {
    /// Neue E-Mail immer in Spark; ist Spark nicht installiert, in der eingestellten Mail-App
    @MainActor
    static func url(for address: String) -> URL? {
        let mail = address.trimmingCharacters(in: .whitespaces)
        // „+“ und Sonderzeichen in der Adresse dürfen den Link nicht verändern
        guard let safe = mail.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@.-_"))) else { return nil }
        if let spark = URL(string: "readdle-spark://compose?recipient=\(safe)"), UIApplication.shared.canOpenURL(spark) { return spark }
        return URL(string: "mailto:\(safe)")
    }
}

// MARK: - Adressen → Google Maps

enum MapLinks {
    // z. B. „Königsallee 12, 40212 Düsseldorf“ oder „Am Wehrhahn 3a, 40211 Düsseldorf“
    private static let pattern = try! NSRegularExpression(
        pattern: #"[A-ZÄÖÜ][A-Za-zÄÖÜäöüß.\- ]{2,40}\s\d{1,4}\s?[a-zA-Z]?(?:\s?-\s?\d{1,4})?,\s*\d{5}\s+[A-ZÄÖÜ][A-Za-zÄÖÜäöüß.\- ]*[A-Za-zäöüß]"#)

    /// Öffnet Google Maps (App, falls installiert, sonst im Browser)
    static func url(for address: String) -> URL? {
        var c = URLComponents(string: "https://www.google.com/maps/search/")
        c?.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "query", value: address)]
        return c?.url
    }

    static func find(in text: String) -> [PhoneLinks.Match] {
        let ns = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: ns).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            var raw = String(text[r]).trimmingCharacters(in: .whitespaces)
            for suffix in [" Tel", " Telefon", " Mobil", " Handy"] where raw.hasSuffix(suffix) {
                raw = String(raw.dropLast(suffix.count))
            }
            guard let url = url(for: raw) else { return nil }
            return PhoneLinks.Match(range: r, text: raw, url: url)
        }
    }
}
