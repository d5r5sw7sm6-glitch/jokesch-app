import SwiftUI
import UIKit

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
    /// Höhe einer Stunde; quer auf dem iPhone kleiner, damit 8–20 Uhr auf einen Blick passen
    var hourHeight: CGFloat = 52
    /// Kompakte Kopfzeile (iPhone quer)
    var dense = false
    let onSelect: (CalendarEvent) -> Void
    let onCreate: (Date) -> Void

    private let gutter: CGFloat = 46
    private let cal = Calendar.jk

    /// Zoom mit zwei Fingern, getrennt für hochkant und quer gemerkt
    @AppStorage("kalender.zoom.hoch") private var zoomPortrait: Double = 1
    @AppStorage("kalender.zoom.quer") private var zoomLandscape: Double = 1
    /// Zoom während die Finger noch auf dem Bildschirm sind
    @State private var liveZoom: CGFloat?
    @State private var pinch = PinchState()
    @State private var resetCount = 0

    private var compact: Bool { days.count > 3 }
    private var storedZoom: CGFloat { CGFloat(dense ? zoomLandscape : zoomPortrait) }
    /// Kleinste Stundenhöhe zeigt den ganzen Tag, größte etwa zwei Stunden pro Bildschirm
    private var minRow: CGFloat { 12 }
    private var maxRow: CGFloat { dense ? 140 : 220 }
    private func clampZoom(_ z: CGFloat) -> CGFloat {
        min(max(z, minRow / hourHeight), maxRow / hourHeight)
    }
    /// Tatsächliche Höhe einer Stunde (Grundhöhe × Zoom)
    private var rowHeight: CGFloat { hourHeight * clampZoom(liveZoom ?? storedZoom) }

    var body: some View {
        VStack(spacing: 0) {
            header
            allDayRow
            Rectangle().fill(Color.jkLine).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        hourLines
                        HStack(spacing: 0) {
                            Color.clear.frame(width: gutter)
                            ForEach(days, id: \.self) { day in
                                DayColumn(day: day, events: events, hourHeight: rowHeight, compact: compact,
                                          onSelect: onSelect) { start in
                                    // langes Drücken während/kurz nach dem Zoomen legt keinen Termin an
                                    guard !pinch.active, Date().timeIntervalSince(pinch.endedAt) > 0.8 else { return }
                                    onCreate(start)
                                }
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(Color.jkLine).frame(width: 1)
                                }
                            }
                        }
                        .padding(.trailing, 6)
                    }
                    .frame(height: rowHeight * 24)
                    .background(ScrollViewFinder { pinch.scrollView = $0 })
                    .simultaneousGesture(zoomGesture)
                    .padding(.bottom, 12)
                }
                // beim Zoomen bleibt die Uhrzeit unter den Fingern stehen
                .onChange(of: rowHeight) { _, newRow in
                    guard pinch.active else { return }
                    keepFocus(row: newRow)
                }
                // nach dem Drehen (andere Stundenhöhe) und nach „Zoom zurücksetzen“ wieder auf den Arbeitstag springen
                .task(id: "\(dense)-\(resetCount)") {
                    try? await Task.sleep(for: .milliseconds(80))
                    proxy.scrollTo(dense ? "h8" : "h7", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        if dense { denseHeader } else { fullHeader }
    }

    private var isZoomed: Bool { abs(clampZoom(storedZoom) - 1) > 0.05 }

    /// Kalenderwoche; nach dem Zoomen ein Knopf, der zur normalen Größe zurückspringt
    @ViewBuilder private var kwCell: some View {
        let kw = Text("KW \(cal.component(.weekOfYear, from: days.first ?? Date()))")
            .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
        if isZoomed {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    if dense { zoomLandscape = 1 } else { zoomPortrait = 1 }
                }
                resetCount += 1
            } label: {
                if dense {
                    Image(systemName: "minus.magnifyingglass").font(.system(size: 12, weight: .semibold))
                } else {
                    VStack(spacing: 2) {
                        kw
                        Image(systemName: "minus.magnifyingglass").font(.system(size: 13, weight: .semibold))
                    }
                }
            }
            .foregroundStyle(Color.jkBlue)
            .frame(width: gutter)
            .accessibilityLabel("Zoom zurücksetzen")
        } else {
            kw.frame(width: gutter)
        }
    }

    /// Zwei Finger auseinander: Stunden werden höher, Termine zeigen mehr Text
    private var zoomGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                if !pinch.active {
                    pinch.active = true
                    pinch.startZoom = clampZoom(storedZoom)
                    // Stelle unter den Fingern: als Uhrzeit (Anteil am 24-Stunden-Raster)
                    // und als Abstand vom oberen Rand des sichtbaren Bereichs
                    pinch.focusHour = min(max(value.startAnchor.y, 0), 1) * 24
                    let offset = pinch.scrollView?.contentOffset.y ?? 0
                    pinch.viewportY = pinch.focusHour * rowHeight - offset
                }
                liveZoom = clampZoom(pinch.startZoom * value.magnification)
            }
            .onEnded { _ in
                let z = Double(liveZoom ?? storedZoom)
                if dense { zoomLandscape = z } else { zoomPortrait = z }
                liveZoom = nil
                pinch.active = false
                pinch.endedAt = Date()
            }
    }

    /// Scrollt so, dass die Uhrzeit unter den Fingern an derselben Stelle bleibt.
    /// Normalerweise schon im selben Bild über die Beobachtung der Inhaltshöhe (PinchState);
    /// hier nur zur Sicherheit noch einmal nach dem Layout.
    private func keepFocus(row: CGFloat) {
        DispatchQueue.main.async { [pinch] in
            pinch.applyFocus(row: row)
        }
    }

    /// Eine Zeile „Mo 21“ statt Wochentag und großer Zahl übereinander
    private var denseHeader: some View {
        HStack(spacing: 0) {
            kwCell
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
            kwCell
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
                Text("ganzt.").font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                    .frame(width: gutter).padding(.top, 4)
                ForEach(Array(days.enumerated()), id: \.offset) { i, _ in
                    VStack(spacing: 2) {
                        ForEach(perDay[i].prefix(3)) { e in
                            Text(e.boardPerson.map { "\($0): \(e.boardTitle)" } ?? e.title)
                                .font(JKFont.medium(compact ? 10 : 11))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4).padding(.vertical, 3)
                                .background(Color.jkBlue.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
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

    private var hourLines: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { h in
                HStack(alignment: .top, spacing: 4) {
                    Text(String(format: "%02d:00", h))
                        .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                        .frame(width: gutter - 6, alignment: .trailing)
                        .offset(y: -6)
                        // ganz klein gezoomt nur jede zweite Uhrzeit, sonst überlappen die Zahlen
                        .opacity(h == 0 || (rowHeight < 18 && !h.isMultiple(of: 2)) ? 0 : 1)
                    Rectangle().fill(Color.jkLine).frame(height: 1)
                }
                .frame(height: rowHeight, alignment: .top)
                .id("h\(h)")
            }
        }
    }
}

/// Merkt sich Werte für das Zoomen, ohne bei jedem Scrollen neu zu zeichnen
private final class PinchState {
    var active = false
    var startZoom: CGFloat = 1
    var focusHour: CGFloat = 0
    var viewportY: CGFloat = 0
    var endedAt = Date.distantPast
    /// Unterer Abstand unter dem Raster (siehe .padding(.bottom, 12))
    let bottomPadding: CGFloat = 12
    private var sizeObservation: NSKeyValueObservation?

    /// Das UIScrollView hinter der SwiftUI-ScrollView, für die genaue Scrollposition
    weak var scrollView: UIScrollView? {
        didSet {
            guard scrollView !== oldValue else { return }
            sizeObservation = scrollView?.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
                // läuft während des Layouts: neue Höhe und passende Position erscheinen im selben Bild
                guard let self, self.active else { return }
                let row = (sv.contentSize.height - self.bottomPadding) / 24
                if row > 0 { self.applyFocus(row: row) }
            }
        }
    }

    /// Setzt die Scrollposition so, dass `focusHour` bei `viewportY` im sichtbaren Bereich liegt.
    func applyFocus(row: CGFloat) {
        guard let sv = scrollView else { return }
        let top = -sv.adjustedContentInset.top
        let maxY = max(sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height, top)
        let y = min(max(focusHour * row - viewportY, top), maxY)
        if abs(sv.contentOffset.y - y) > 0.5 {
            sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: y)
        }
    }
}

/// Findet das UIScrollView, in dem dieser (unsichtbare) View liegt.
private struct ScrollViewFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void

    func makeUIView(context: Context) -> FinderView {
        let v = FinderView()
        v.found = found
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: FinderView, context: Context) {
        uiView.found = found
    }

    final class FinderView: UIView {
        var found: ((UIScrollView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var v: UIView? = superview
            while let current = v {
                if let sv = current as? UIScrollView { found?(sv); return }
                v = current.superview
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
            let placed = TimelineLayout.place(events, day: day, cal: cal)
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
                    EventBlock(event: p.event, start: p.start, end: p.end, compact: compact, hourHeight: hourHeight)
                        .frame(width: max(width - 2, 4), height: max(y(p.end) - y(p.start) - 1, 18))
                        .offset(x: width * CGFloat(p.column) + 1, y: y(p.start))
                        .onTapGesture { onSelect(p.event) }
                }
                if cal.isDateInToday(day) {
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
        let minutes = date.timeIntervalSince(cal.startOfDay(for: day)) / 60
        return CGFloat(min(max(minutes, 0), 24 * 60)) / 60 * hourHeight
    }

    private func create(at yPos: CGFloat) {
        // auf die halbe Stunde runden
        let halfHours = Int((yPos / hourHeight * 2).rounded(.down))
        let minutes = min(max(halfHours, 0), 47) * 30
        onCreate(cal.startOfDay(for: day).addingTimeInterval(TimeInterval(minutes * 60)))
    }
}

private struct EventBlock: View {
    let event: CalendarEvent
    let start: Date
    let end: Date
    let compact: Bool
    var hourHeight: CGFloat = 52

    /// Platz im Raster: bestimmt, wie viele Zeilen hineinpassen
    private var height: CGFloat { CGFloat(end.timeIntervalSince(start) / 3600) * hourHeight }

    var body: some View {
        // Text immer oben im Termin, auch wenn er hineingezoomt sehr hoch ist
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(Color.jkBlue).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.boardTitle)
                    .font(JKFont.medium(compact ? 10 : 11))
                    .foregroundStyle(Color.jkText)
                    // je höher der Block (z. B. hineingezoomt), desto mehr Zeilen
                    .lineLimit(height >= 50 ? min(max(3, Int(height / 22)), 8) : 1)
                    // lange Wörter lieber etwas kleiner als mitten im Wort umbrechen
                    .minimumScaleFactor(0.7)
                if height >= 34 {
                    Text("\(JKDate.time(start))–\(JKDate.time(end))")
                        .font(JKFont.light(compact ? 9 : 10))
                        .foregroundStyle(Color.jkMuted)
                        .lineLimit(1)
                }
                if let person = event.boardPerson, height >= 66 {
                    Text(person)
                        .font(JKFont.light(compact ? 9 : 10))
                        .foregroundStyle(Color.jkBlue)
                        .lineLimit(1)
                }
                if let place = event.location, !place.isEmpty, height >= 110 {
                    Text(place)
                        .font(JKFont.light(compact ? 9 : 10))
                        .foregroundStyle(Color.jkMuted)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 3).padding(.vertical, 2)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.jkBlue.opacity(0.22))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Verteilt überlappende Termine eines Tages auf nebeneinanderliegende Spalten.
enum TimelineLayout {
    struct Placed: Identifiable {
        let event: CalendarEvent
        let start: Date
        let end: Date
        var column = 0
        var columns = 1
        var id: String { event.id }
    }

    static func place(_ events: [CalendarEvent], day: Date, cal: Calendar = .jk) -> [Placed] {
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.addDays(1, to: dayStart)
        let items = events
            .filter { !$0.allDay && $0.start < dayEnd && $0.end > dayStart }
            .map { e in
                Placed(event: e, start: max(e.start, dayStart),
                       end: min(max(e.end, e.start.addingTimeInterval(15 * 60)), dayEnd))
            }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }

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
            if p.start >= clusterEnd, !cluster.isEmpty { flush() }
            let used = Set(cluster.filter { $0.end > p.start }.map(\.column))
            var c = 0
            while used.contains(c) { c += 1 }
            p.column = c
            cluster.append(p)
            clusterEnd = max(clusterEnd, p.end)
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
                            .background(Color.jkBlue.opacity(e.allDay ? 0.35 : 0.18), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if dayEvents.count > 3 {
                        Text("+\(dayEvents.count - 3)").font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                    }
                } else {
                    HStack(spacing: 3) {
                        ForEach(0..<min(dayEvents.count, 3), id: \.self) { _ in
                            Circle().fill(Color.jkBlue).frame(width: 5, height: 5)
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
                        ForEach(days, id: \.self) { day in
                            let today = cal.isDateInToday(day)
                            Text("\(JKDate.weekdayShort(day)) \(JKDate.dayNumber(day)).")
                                .font(JKFont.semibold(13))
                                .foregroundStyle(today ? Color.jkBlue : Color.jkText)
                                .frame(width: dayWidth)
                        }
                    }
                    .padding(.vertical, 8)
                    ForEach(people, id: \.self) { person in
                        row(person)
                    }
                }
                .padding(.bottom, 12)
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
            ForEach(days, id: \.self) { day in
                VStack(spacing: 3) {
                    ForEach(mine.on(day)) { e in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.allDay ? "ganztägig" : JKDate.time(e.start))
                                .font(JKFont.light(10)).foregroundStyle(Color.jkMuted)
                            Text(e.boardTitle).font(JKFont.medium(11)).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                        .background(Color.jkBlue.opacity(e.allDay ? 0.32 : 0.18), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect(e) }
                    }
                }
                .padding(3)
                .frame(width: dayWidth, alignment: .top)
                .frame(minHeight: 44, alignment: .top)
                .background(cal.isDateInToday(day) ? Color.jkBlue.opacity(0.05) : Color.clear)
                .overlay(alignment: .leading) { Rectangle().fill(Color.jkLine).frame(width: 1) }
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }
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
            var digits = raw.filter(\.isNumber)
            guard digits.count >= 6 else { return nil }
            if raw.hasPrefix("+") { digits = "+" + digits }
            else if digits.hasPrefix("00") { digits = "+" + digits.dropFirst(2) }
            else if digits.hasPrefix("0") { digits = "+49" + digits.dropFirst() }
            guard let url = URL(string: "tel:\(digits)") else { return nil }
            return Match(range: r, text: raw.trimmingCharacters(in: .whitespaces), url: url)
        }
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
