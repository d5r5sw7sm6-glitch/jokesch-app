import SwiftUI

/// Ansichten des Kalenders. Die zuletzt gewählte merkt sich die App.
enum CalendarMode: String, CaseIterable, Identifiable {
    case liste, woche, monat, plantafel
    var id: String { rawValue }
    var title: String {
        switch self {
        case .liste: "Liste"
        case .woche: "Woche"
        case .monat: "Monat"
        case .plantafel: "Übersicht"
        }
    }
}

/// Gemeinsamer Firmenkalender. Die Termine kommen aus dem Google-Kalender, den auch HIW abgleicht:
/// Was hier angelegt wird, landet nach wenigen Minuten auch in HIW (und umgekehrt).
struct CalendarView: View {
    @Environment(APIClient.self) private var api
    @AppStorage("kalender.ansicht") private var modeRaw = CalendarMode.woche.rawValue
    /// iPhone quer: wenig Höhe, daher kompakte Kopfzeile und Raster 8–20 Uhr auf einen Blick
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var anchor = Calendar.jk.startOfDay(for: Date())
    /// „Heute“ – wird beim Zurückkehren in die App und um Mitternacht nachgeführt,
    /// sonst stünde die Liste nach einer Nacht im Hintergrund noch beim Vortag
    @State private var today = Calendar.jk.startOfDay(for: Date())
    @State private var events: [CalendarEvent] = []
    /// Schalter „Nur meine“, gilt in allen Ansichten und bleibt gemerkt
    @AppStorage("kalender.nurMeine") private var onlyMine = false
    @State private var me: AppUser?
    @State private var missingColor = false
    @State private var error: String?
    @State private var draft: NewDraft?
    @State private var editing: CalendarEvent?
    @State private var showing: CalendarEvent?
    @State private var searching = false
    @State private var deleting: CalendarEvent?
    @State private var loaded = false
    @State private var loading = false
    /// Wochenansicht wie ein Foto vergrößert
    @State private var weekZoomed = false
    @State private var weekZoomReset = 0

    private let cal = Calendar.jk

    /// Neuer Termin, optional mit vorgegebener Uhrzeit (langes Drücken im Raster)
    private struct NewDraft: Identifiable {
        let id = UUID()
        var start: Date?
    }

    private struct Day: Identifiable {
        let day: Date
        let events: [CalendarEvent]
        var id: Date { day }
    }

    /// Der Filter greift nur, wenn bekannt ist, welche Farbe der Benutzer in HIW hat
    private var filtered: Bool { onlyMine && me?.hiwCategory != nil }

    /// Termine, die gerade angezeigt werden
    private var shown: [CalendarEvent] {
        guard onlyMine, let me, let person = me.hiwCategory else { return events }
        return events.filter { EventConflicts.isOwn($0, person: person, displayName: me.displayName) }
    }

    private var mode: CalendarMode {
        get { CalendarMode(rawValue: modeRaw) ?? .woche }
    }

    /// Wischen wechselt Woche/Monat – nicht in der Liste, nicht in der Übersicht (dort wird seitlich
    /// zu den weiteren Tagen geschoben, Wochenwechsel über die Pfeile) und nicht in der gezoomten Woche.
    private var swipeChangesPeriod: Bool {
        switch mode {
        case .liste, .plantafel: return false
        // am Mac wäre das ein Ziehen mit der Maus, dort gibt es die Pfeile
        case .woche: return !weekZoomed && !JKPlatform.isMac
        case .monat: return !JKPlatform.isMac
        }
    }

    /// Liste ab heute; Termine, die früher begonnen haben und noch laufen, stehen unter „Heute“
    private var days: [Day] {
        Dictionary(grouping: shown.filter { $0.end > today || $0.start >= today }) { max(cal.startOfDay(for: $0.start), today) }
            .map { Day(day: $0.key, events: $0.value.sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }) }
            .sorted { $0.day < $1.day }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let dense = verticalSizeClass == .compact
                // Quer auf dem iPhone immer Mo–Sa (neben der Leiste bleiben ca. 680 Punkte)
                let wide = geo.size.width >= 700 || dense
                VStack(spacing: 0) {
                    if JKPlatform.isMac {
                        macHeader
                    } else if dense {
                        // Quer: Ansicht-Auswahl und Zeitraum in einer schmalen Zeile
                        HStack(spacing: 12) {
                            modePicker
                                .controlSize(.small)
                                .frame(maxWidth: 300)
                            if mode != .liste { periodControls(wide: wide, dense: true) }
                            else { Spacer(minLength: 0); mineToggle }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                    } else {
                        // „Aktualisieren“ steht hier statt oben: Dort reicht der Platz neben Logo und Glocke nicht
                        HStack(spacing: 14) {
                            modePicker
                            searchButton
                            reloadButton
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 560)
                        if mode != .liste {
                            periodControls(wide: wide, dense: false)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 6)
                        }
                        else {
                            HStack { Spacer(); mineToggle }
                                .padding(.horizontal, 16)
                                .padding(.bottom, 6)
                        }
                    }

                    if let error, mode != .liste {
                        ContentUnavailableView("Kalender", systemImage: "calendar", description: Text(error))
                        Spacer(minLength: 0)
                    } else {
                        content(wide: wide, width: geo.size.width - (JKPlatform.isMac ? 2 * JKMac.pt(24) : 0), dense: dense)
                            .modifier(MacCalendarCard())
                    }
                }
                .frame(maxWidth: .infinity)
                .simultaneousGesture(swipe(wide: wide), including: swipeChangesPeriod ? .all : .subviews)
            }
            .jkScreen()
            .navigationTitle("Kalender")
            .navigationBarTitleDisplayMode(.inline)
            .jkLogoToolbar()
            .jkMacHideBar()
            .toolbar {
                if verticalSizeClass == .compact {
                    searchButton
                    reloadButton
                }
                if error == nil || mode != .liste {
                    Button { draft = NewDraft() } label: { Image(systemName: "plus") }.accessibilityLabel("Neuer Termin")
                }
            }
            .sheet(isPresented: $searching) {
                EventSearchView(onEdit: { e in after { editing = e } }, onDelete: { e in after { deleting = e } })
            }
            .sheet(item: $draft, onDismiss: { Task { await load() } }) { d in
                EventFormView(event: nil, defaultStart: d.start) { input in
                    try await api.addEvent(input)
                    await load()
                }
            }
            .sheet(item: $editing) { e in
                EventFormView(event: e) { input in
                    try await api.updateEvent(e.id, input)
                    await load()
                }
            }
            .sheet(item: $showing) { e in
                EventDetailView(event: e,
                                onEdit: e.editable ? { showing = nil; Task { try? await Task.sleep(for: .milliseconds(400)); editing = e } } : nil,
                                onDelete: e.editable ? { showing = nil; deleting = e } : nil)
                    .presentationDetents([.medium, .large])
            }
            .alert("Noch keine Farbe hinterlegt", isPresented: $missingColor) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Die App erkennt deine Termine an deiner Farbe im HIW-Kalender. Ein Admin stellt sie unter „Mehr“ bei „Mitarbeiter und Rollen“ ein.")
            }
            .alert("Termin löschen?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { e in
                Button("Abbrechen", role: .cancel) {}
                Button("Löschen", role: .destructive) { Task { await delete(e) } }
            } message: { e in
                Text(api.isDemo ? "„\(e.title)“ wird aus dem Demo-Kalender entfernt."
                     : e.hiwNr != nil ? "„\(e.title)“ wird auch in Google Kalender und in HIW gelöscht."
                     : "„\(e.title)“ wird auch in Google Kalender gelöscht.")
            }
            .task(id: loadKey) { await load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { followToday() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                followToday()
            }
        }
    }

    // MARK: Ansichten

    /// Erst die Suche schließen, dann das nächste Fenster öffnen
    private func after(_ next: @escaping () -> Void) {
        searching = false
        Task { try? await Task.sleep(for: .milliseconds(600)); next() }
    }

    private var searchButton: some View {
        Button { searching = true } label: { Image(systemName: "magnifyingglass") }
            .accessibilityLabel("Termine suchen")
    }

    private var reloadButton: some View {
        Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
            .accessibilityLabel("Aktualisieren")
            .disabled(loading)
    }

    private var modePicker: some View {
        Picker("Ansicht", selection: $modeRaw) {
            ForEach(CalendarMode.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
    }

    /// Mac: alles in einer Zeile, in schmalen Fenstern in zweien
    private var macHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: JKMac.pt(12)) { macPeriod; Spacer(minLength: JKMac.pt(12)); macTools }
            VStack(alignment: .leading, spacing: JKMac.pt(10)) { macPeriod; macTools }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, JKMac.pt(24))
        .padding(.vertical, JKMac.pt(14))
    }

    private var macPeriod: some View {
        HStack(spacing: JKMac.pt(12)) {
            Text(mode == .liste ? "Kalender" : anchor.formatted(.dateTime.month(.wide).year().locale(JKDate.de)))
                .font(JKMac.heavy(19)).foregroundStyle(Color.jkText)
                .lineLimit(1).fixedSize()
            if mode == .woche || mode == .plantafel {
                Text("KW \(cal.component(.weekOfYear, from: anchor))").font(JKMac.regular(13)).foregroundStyle(Color.jkMuted).fixedSize()
            }
            if mode != .liste {
                HStack(spacing: JKMac.pt(4)) {
                    Button { step(-1, wide: true) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Zurück")
                    Button("Heute") { anchor = cal.startOfDay(for: Date()) }
                        .disabled(isTodayVisible(wide: true))
                    Button { step(1, wide: true) } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Weiter")
                }
                .buttonStyle(MacButtonStyle(height: 32))
            }
            if loading { ProgressView().controlSize(.small) }
        }
    }

    private var macTools: some View {
        HStack(spacing: JKMac.pt(12)) {
            modePicker.frame(width: JKMac.pt(280))
            Button { searching = true } label: { Label("Termine suchen", systemImage: "magnifyingglass").foregroundStyle(Color.jkMuted) }
            Button { Task { await toggleMine() } } label: { Text("Nur meine") }
                .buttonStyle(MacButtonStyle(prominent: filtered, height: 32))
                .accessibilityLabel("Nur meine Termine")
                .accessibilityAddTraits(filtered ? .isSelected : [])
            Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Aktualisieren")
                .disabled(loading)
                .keyboardShortcut("r")
            Button { draft = NewDraft() } label: { Image(systemName: "plus") }
                .buttonStyle(MacButtonStyle(prominent: true, height: 32))
                .accessibilityLabel("Neuer Termin")
                .keyboardShortcut("n")
        }
        .buttonStyle(MacButtonStyle(height: 32))
    }

    /// Schalter „Nur meine“: zeigt in jeder Ansicht nur die Termine des angemeldeten Benutzers
    private var mineToggle: some View {
        Button { Task { await toggleMine() } } label: {
            HStack(spacing: 5) {
                Image(systemName: filtered ? "checkmark" : "person")
                    .font(.system(size: 11, weight: .bold))
                Text("Nur meine").font(JKFont.medium(13)).lineLimit(1)
            }
            .foregroundStyle(filtered ? Color.white : Color.jkText)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(filtered ? Color.jkBlue : Color.jkSurface2, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Nur meine Termine")
        .accessibilityAddTraits(filtered ? .isSelected : [])
    }

    @ViewBuilder private func content(wide: Bool, width: CGFloat, dense: Bool = false) -> some View {
        switch mode {
        case .liste:
            list
        case .woche:
            // mit zwei Fingern wie ein Foto vergrößern, gezoomt mit einem Finger verschieben
            ZoomContainer(isZoomed: $weekZoomed, resetToken: weekZoomReset) {
                TimelineGrid(days: weekDays(wide: wide), events: shown, dense: dense,
                             onSelect: select) { start in
                    draft = NewDraft(start: start)
                }
            }
            .overlay(alignment: .topTrailing) {
                if weekZoomed {
                    Button {
                        weekZoomReset += 1
                    } label: {
                        Label("Normalgröße", systemImage: "minus.magnifyingglass")
                            .font(JKFont.medium(13))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .foregroundStyle(Color.jkText)
                    .padding(8)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: weekZoomed)
            // andere Woche oder Ansicht: wieder normal groß
            .onChange(of: anchor) { _, _ in weekZoomReset += 1 }
            .onDisappear { weekZoomed = false }
        case .monat:
            let grid = MonthGrid(anchor: anchor, events: shown, showTitles: wide) { anchor = $0 }
            if wide {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { grid.padding(.horizontal, 8) }
                    Rectangle().fill(Color.jkLine).frame(width: 1)
                    dayList.frame(width: min(360, width * 0.38))
                }
            } else {
                ScrollView {
                    grid.padding(.horizontal, 4)
                    dayRows.padding(.horizontal, 16).padding(.top, 12)
                }
            }
        case .plantafel:
            BoardView(days: cal.days(from: cal.startOfWeek(anchor), count: 7), events: shown,
                      width: width, onSelect: select)
        }
    }

    private var list: some View {
        List {
            if let error {
                ContentUnavailableView("Kalender", systemImage: "calendar", description: Text(error))
                    .listRowBackground(Color.clear)
            }
            ForEach(days) { group in
                Section {
                    ForEach(group.events) { e in
                        EventRow(event: e)
                            .onTapGesture { select(e) }
                            .swipeActions {
                                if e.editable {
                                    Button("Löschen", role: .destructive) { deleting = e }
                                        .tint(.red)
                                }
                            }
                    }
                } header: {
                    Text(dayTitle(group.day)).font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
                }
                .listRowBackground(Color.jkSurface)
            }
        }
        .overlay {
            if loaded && days.isEmpty && error == nil {
                ContentUnavailableView("Keine Termine", systemImage: "calendar",
                                       description: Text(filtered ? "In den nächsten zwei Monaten steht für dich nichts im Kalender."
                                                         : "In den nächsten zwei Monaten steht nichts im Kalender."))
            }
        }
        .refreshable { await load() }
        .jkReadableWidth()
        .scrollContentBackground(.hidden)
    }

    /// Termine des gewählten Tags (Monatsansicht, iPad rechts)
    private var dayList: some View {
        ScrollView { dayRows.padding(16) }
    }

    private var dayRows: some View {
        let dayEvents = shown.on(anchor)
        return VStack(alignment: .leading, spacing: 10) {
            Text(dayTitle(anchor)).font(JKFont.semibold(15)).foregroundStyle(Color.jkBlue)
            if dayEvents.isEmpty {
                Text("Keine Termine").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            ForEach(dayEvents) { e in
                EventRow(event: e)
                    .padding(10)
                    .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 14))
                    .onTapGesture { select(e) }
            }
            Button { draft = NewDraft(start: cal.date(bySettingHour: 9, minute: 0, second: 0, of: anchor)) } label: {
                Label("Termin an diesem Tag", systemImage: "plus")
                    .font(JKFont.medium(14))
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func periodControls(wide: Bool, dense: Bool) -> some View {
        HStack(spacing: dense ? 8 : 12) {
            Button { step(-1, wide: wide) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Zurück")
            // die längste Schreibweise, die neben „Nur meine“ und „Heute“ passt
            ViewThatFits(in: .horizontal) {
                Text(periodTitle(wide: wide)).lineLimit(1)
                Text(shortPeriodTitle(wide: wide)).lineLimit(1)
                Text(shortPeriodTitle(wide: wide)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
            }
            .font(dense ? JKFont.medium(13) : JKFont.semibold(16))
            .foregroundStyle(dense ? Color.jkMuted : Color.jkText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(periodTitle(wide: wide))
            Button { step(1, wide: wide) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Weiter")
            if loading { ProgressView().controlSize(.small) }
            Spacer(minLength: 4)
            mineToggle
            Button("Heute") { anchor = cal.startOfDay(for: Date()) }
                .font(JKFont.medium(dense ? 13 : 14))
                .disabled(isTodayVisible(wide: wide))
        }
        .font(.system(size: dense ? 13 : 17, weight: .semibold))
    }

    // MARK: Navigation

    private func weekDays(wide: Bool) -> [Date] {
        // Ohne Sonntag: breit Montag bis Samstag, iPhone 3 Tage am Stück (Sonntag wird übersprungen)
        wide ? cal.days(from: cal.startOfWeek(anchor), count: 6) : cal.workDays(from: anchor, count: 3)
    }

    private func step(_ dir: Int, wide: Bool) {
        switch mode {
        case .liste: break
        case .woche:
            if wide {
                anchor = cal.addDays(dir * 7, to: anchor)
            } else if dir > 0 {
                anchor = cal.addDays(1, to: weekDays(wide: false).last ?? anchor)
            } else {
                anchor = cal.workDays(from: weekDays(wide: false).first ?? anchor, count: 3, direction: -1).first ?? anchor
            }
        case .plantafel: anchor = cal.addDays(dir * 7, to: anchor)
        case .monat:
            let next = cal.date(byAdding: .month, value: dir, to: anchor) ?? anchor
            anchor = cal.dateInterval(of: .month, for: next)?.start ?? next
        }
    }

    private func swipe(wide: Bool) -> some Gesture {
        DragGesture(minimumDistance: 40)
            .onEnded { v in
                let dx = v.translation.width, dy = v.translation.height
                guard abs(dx) > 70, abs(dx) > abs(dy) * 1.8 else { return }
                withAnimation(.easeOut(duration: 0.2)) { step(dx < 0 ? 1 : -1, wide: wide) }
            }
    }

    private func isTodayVisible(wide: Bool) -> Bool {
        let today = cal.startOfDay(for: Date())
        switch mode {
        case .liste: return true
        case .woche: return weekDays(wide: wide).contains(today) && (wide || anchor == today)
        case .plantafel: return cal.isDate(today, equalTo: anchor, toGranularity: .weekOfYear)
        case .monat: return cal.isDate(today, inSameDayAs: anchor)
        }
    }

    private func periodTitle(wide: Bool) -> String {
        let de = JKDate.de
        switch mode {
        case .liste: return ""
        case .monat:
            return anchor.formatted(.dateTime.month(.wide).year().locale(de))
        case .woche, .plantafel:
            let shown = mode == .woche ? weekDays(wide: wide) : cal.days(from: cal.startOfWeek(anchor), count: 7)
            let first = shown.first ?? anchor, last = shown.last ?? anchor
            let kw = cal.component(.weekOfYear, from: first)
            let from = first.formatted(.dateTime.day().month(.abbreviated).locale(de))
            let to = last.formatted(.dateTime.day().month(.abbreviated).locale(de))
            return "KW \(kw) · \(from) – \(to)"
        }
    }

    /// Kurzform: „KW 52 · 22.–24.12.“ oder „Dez. 2026“
    private func shortPeriodTitle(wide: Bool) -> String {
        switch mode {
        case .liste: return ""
        case .monat: return anchor.formatted(.dateTime.month(.abbreviated).year().locale(JKDate.de))
        case .woche, .plantafel:
            let shown = mode == .woche ? weekDays(wide: wide) : cal.days(from: cal.startOfWeek(anchor), count: 7)
            let first = shown.first ?? anchor, last = shown.last ?? anchor
            func part(_ c: Calendar.Component, _ d: Date) -> Int { cal.component(c, from: d) }
            let month = part(.month, first) == part(.month, last) ? "" : "\(part(.month, first))."
            return "KW \(part(.weekOfYear, first)) · \(part(.day, first)).\(month)–\(part(.day, last)).\(part(.month, last))."
        }
    }

    // MARK: Laden

    /// Geladener Zeitraum. Ändert er sich, lädt die Ansicht neu.
    private var range: (from: Date, to: Date) {
        switch mode {
        case .liste:
            return (cal.addDays(-1, to: today), cal.addDays(61, to: today))
        case .woche, .plantafel:
            let week = cal.startOfWeek(anchor)
            return (cal.addDays(-7, to: week), cal.addDays(14, to: week))
        case .monat:
            let month = cal.dateInterval(of: .month, for: anchor)?.start ?? anchor
            let gridStart = cal.startOfWeek(month)
            return (gridStart, cal.addDays(42, to: gridStart))
        }
    }

    private var loadKey: String {
        let r = range
        return "\(r.from.timeIntervalSince1970)-\(r.to.timeIntervalSince1970)"
    }

    /// Ein: nur die eigenen Termine zeigen. Die Farbe wird dabei neu geholt, falls ein Admin sie geändert hat.
    private func toggleMine() async {
        if filtered { onlyMine = false; return }
        if let fresh = try? await api.me() { me = fresh }
        guard let me else { return }
        if me.hiwCategory == nil { missingColor = true } else { onlyMine = true }
    }

    private func load() async {
        let r = range
        loading = true
        defer { loading = false; loaded = true }
        // vor den Terminen, sonst blitzen beim Öffnen kurz alle auf
        if onlyMine, me == nil { me = try? await api.me() }
        do {
            events = try await api.events(from: r.from, to: r.to)
            // Farbe nachführen, falls ein Admin sie inzwischen geändert oder entfernt hat
            if onlyMine, let fresh = try? await api.me() { me = fresh }
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Neuer Tag: „Heute“ nachführen; wer gerade beim alten Heute war, springt mit
    private func followToday() {
        let now = cal.startOfDay(for: Date())
        guard now != today else { return }
        if anchor == today { anchor = now }
        today = now
    }

    private func select(_ e: CalendarEvent) { showing = e }

    private func delete(_ e: CalendarEvent) async {
        do {
            try await api.deleteEvent(e.id)
            events.removeAll { $0.id == e.id }
        } catch { self.error = error.localizedDescription }
    }

    private func dayTitle(_ day: Date) -> String {
        if cal.isDateInToday(day) { return "Heute" }
        if cal.isDateInTomorrow(day) { return "Morgen" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(JKDate.de))
    }
}

/// Mac: Kalender als weiße Karte mit Abstand zum Fensterrand
private struct MacCalendarCard: ViewModifier {
    func body(content: Content) -> some View {
        if JKPlatform.isMac {
            let shape = RoundedRectangle(cornerRadius: JKMac.pt(14))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.jkSurface)
                .clipShape(shape)
                .overlay(shape.stroke(Color.jkLine))
                .padding(.horizontal, JKMac.pt(24))
                .padding(.bottom, JKMac.pt(20))
        } else {
            content
        }
    }
}

/// Termin ansehen: Notiz mit antippbaren Telefonnummern, Bearbeiten und Löschen für Berechtigte.
struct EventDetailView: View {
    let event: CalendarEvent
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    private var timeText: String {
        let de = JKDate.de
        let cal = Calendar.jk
        if event.allDay {
            let last = cal.addDays(-1, to: event.end)
            let first = event.start.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(de))
            return cal.isDate(last, inSameDayAs: event.start) || last < event.start
                ? "\(first), ganztägig"
                : "\(first) – \(last.formatted(.dateTime.day().month(.wide).locale(de))), ganztägig"
        }
        let day = event.start.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(de))
        if cal.isDate(event.start, inSameDayAs: event.end) {
            return "\(day), \(JKDate.time(event.start)) – \(JKDate.time(event.end)) Uhr"
        }
        return "\(day) \(JKDate.time(event.start)) – "
            + event.end.formatted(.dateTime.day().month(.wide).locale(de)) + " \(JKDate.time(event.end)) Uhr"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.boardTitle).font(JKFont.semibold(18))
                        if let person = event.boardPerson {
                            Label(person, systemImage: "person.fill").font(JKFont.medium(14)).foregroundStyle(Color.jkBlue)
                        }
                        Text(timeText).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                    }
                    .padding(.vertical, 4)
                    if let location = event.location, let url = MapLinks.url(for: location) {
                        Link(destination: url) {
                            Label(location, systemImage: "mappin.and.ellipse").font(JKFont.regular(15))
                        }
                    }
                    ForEach(Array(MapLinks.find(in: event.description ?? "")
                        .filter { $0.text != event.location }.enumerated()), id: \.offset) { _, m in
                        Link(destination: m.url) {
                            Label(m.text, systemImage: "map").font(JKFont.regular(15))
                        }
                    }
                    if let project = event.projectName {
                        Label(project, systemImage: "folder").font(JKFont.regular(15))
                    }
                    if !event.attendees.isEmpty {
                        Label(event.attendees.joined(separator: ", "), systemImage: "person.2").font(JKFont.regular(15))
                    }
                }
                .listRowBackground(Color.jkSurface)

                let phones = PhoneLinks.find(in: event.description ?? "")
                if !phones.isEmpty {
                    Section("Anrufen") {
                        ForEach(Array(phones.enumerated()), id: \.offset) { _, m in
                            Link(destination: m.url) {
                                Label(m.text, systemImage: "phone.fill").font(JKFont.medium(16))
                            }
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }

                if let notes = event.description, !notes.isEmpty {
                    Section("Notiz") {
                        Text(PhoneLinks.attributed(notes))
                            .font(JKFont.light(14))
                            .textSelection(.enabled)
                    }
                    .listRowBackground(Color.jkSurface)
                }

                Section {
                    Label("Herkunft: \(event.originLabel)", systemImage: event.originLabel == "HIW" ? "building.2" : "globe")
                        .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                    if let by = event.createdBy {
                        Label("Angelegt von \(by)", systemImage: "person").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                    }
                    if let onDelete {
                        Button("Termin löschen", role: .destructive) { onDelete() }
                    }
                }
                .listRowBackground(Color.jkSurface)
            }
            .jkScreen()
            .navigationTitle("Termin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
                if let onEdit {
                    ToolbarItem(placement: .primaryAction) { Button("Bearbeiten") { onEdit() } }
                }
            }
        }
    }
}

struct EventRow: View {
    let event: CalendarEvent

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if event.allDay {
                    Text("ganztägig").font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Text(event.start, format: .dateTime.hour().minute()).font(JKFont.medium(14))
                    Text(event.end, format: .dateTime.hour().minute()).font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
            }
            .frame(width: 70, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(event.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.boardTitle).font(JKFont.medium(15))
                if let person = event.boardPerson {
                    Label(person, systemImage: "person.fill").font(JKFont.light(13)).foregroundStyle(Color.jkBlue)
                }
                if let location = event.location {
                    Label(location, systemImage: "mappin.and.ellipse").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                if let project = event.projectName {
                    Label(project, systemImage: "folder").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                if !event.attendees.isEmpty {
                    Text(event.attendees.joined(separator: ", ")).font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
                if let by = event.createdBy, event.attendees.isEmpty {
                    Text("Angelegt von \(by)").font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
                if let phone = PhoneLinks.find(in: event.description ?? "").first {
                    Label(phone.text, systemImage: "phone").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
            }
            Spacer(minLength: 0)
            Text(event.originLabel)
                .font(JKFont.medium(11))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .overlay(Capsule().stroke((event.originLabel == "HIW" ? Color.jkMuted : Color.jkBlue).opacity(0.6)))
                .foregroundStyle(event.originLabel == "HIW" ? Color.jkMuted : Color.jkBlue)
                .accessibilityLabel("Herkunft: \(event.originLabel)")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// Termin anlegen (event = nil) oder ändern.
struct EventFormView: View {
    let event: CalendarEvent?
    let onSave: (EventInput) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var location = ""
    @State private var notes = ""
    @State private var allDay = false
    @State private var start = Calendar.current.date(bySetting: .minute, value: 0, of: Date().addingTimeInterval(3600)) ?? Date()
    @State private var end = (Calendar.current.date(bySetting: .minute, value: 0, of: Date().addingTimeInterval(3600)) ?? Date())
        .addingTimeInterval(3600)
    @State private var error: String?
    @State private var saving = false
    @State private var customer: HiwCustomer?
    @State private var pickingCustomer = false
    @State private var order: HiwOrder?
    /// Was der gewählte Auftrag in die Notiz geschrieben hat; wird beim Wechsel wieder entfernt
    @State private var orderNote = ""
    @State private var pickingOrder = false
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    /// Farbe in HIW (Unterkategorie); bei neuen Terminen vorgewählt: die des Benutzers
    @State private var hiwCat: HiwCategory?
    @State private var hiwCatTouched = false
    @State private var categories: [HiwCategory] = []
    @State private var categoriesError: String?
    /// Termine rund um den gewählten Tag, für die Belegt-Prüfung
    @State private var nearby: [CalendarEvent] = []
    @State private var nearbyFrom: Date?
    @State private var confirmDouble = false
    @State private var requestId = UUID().uuidString

    /// Farbe wählbar bei neuen Terminen und bei Terminen, die nicht aus HIW kommen
    private var canChooseColor: Bool { event == nil || event?.originLabel != "HIW" }

    /// customer: neuer Termin für diesen HIW-Kunden (Adresse und Kundennummer schon eingetragen)
    init(event: CalendarEvent?, defaultStart: Date? = nil, customer: HiwCustomer? = nil,
         onSave: @escaping (EventInput) async throws -> Void) {
        self.event = event
        self.onSave = onSave
        if event == nil, let customer {
            _customer = State(initialValue: customer)
            _notes = State(initialValue: customer.noteBlock)
            _location = State(initialValue: customer.address ?? "")
        }
        if event == nil, let defaultStart {
            _start = State(initialValue: defaultStart)
            _end = State(initialValue: defaultStart.addingTimeInterval(3600))
        }
        if let e = event {
            _title = State(initialValue: e.title)
            if let nr = e.hiwKategorie {
                // „[Name] “ zeigt das Formular als Farbe, nicht im Titel; der Server setzt es beim Sichern wieder davor
                _title = State(initialValue: HiwCategory.stripPrefix(e.title))
                let name = e.title.range(of: #"^\s*\[([^\]]*)\]"#, options: .regularExpression)
                    .map { String(e.title[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " []")) } ?? "Nr. \(nr)"
                _hiwCat = State(initialValue: HiwCategory(nr: nr, name: name, color: nil))
            }
            _location = State(initialValue: e.location ?? "")
            _notes = State(initialValue: e.description ?? "")
            _allDay = State(initialValue: e.allDay)
            _start = State(initialValue: e.start)
            // Ganztägig: Google speichert das Ende als Folgetag, im Formular zeigen wir den letzten Tag
            _end = State(initialValue: e.allDay ? Calendar.current.date(byAdding: .day, value: -1, to: e.end) ?? e.end : e.end)
        }
    }

    private var valid: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && (allDay ? Calendar.current.startOfDay(for: end) >= Calendar.current.startOfDay(for: start) : end > start)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let customer {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(customer.name).font(JKFont.medium(16))
                                if let firma = customer.firma { Text(firma).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                                if let address = customer.address { Text(address).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                                Text(verbatim: "Kd.-Nr. \(String(customer.kundnr))").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                            }
                            Spacer()
                            Button("Ändern") { pickingCustomer = true }.font(JKFont.medium(14))
                        }
                    } else {
                        Button { pickingCustomer = true } label: {
                            Label("Kunde aus HIW wählen", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                } header: {
                    Text("Kunde")
                } footer: {
                    if customer != nil {
                        Text("Adresse und Telefon sind in Ort und Notiz eingetragen und lassen sich noch ändern.")
                    }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    if let order {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "Auftrag \(order.auftragsnr)").font(JKFont.medium(16))
                                Text(order.summary).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).lineLimit(2)
                            }
                            Spacer()
                            Button("Ändern") { pickingOrder = true }.font(JKFont.medium(14))
                                .accessibilityLabel("Auftrag ändern")
                        }
                    } else {
                        Button { pickingOrder = true } label: {
                            Label("Offenen Auftrag suchen", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                } header: {
                    Text("Auftrag")
                } footer: {
                    if order != nil { Text("Die offenen Positionen stehen in der Notiz und lassen sich dort ändern.") }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    TextField("Titel, z. B. Montage TV-Lift", text: $title)
                    TextField("Ort", text: $location)
                }
                .listRowBackground(Color.jkSurface)
                if canChooseColor {
                    Section {
                        NavigationLink {
                            HiwCategoryPickerPage(categories: categories, selected: hiwCat?.nr) { picked in
                                hiwCat = picked
                                hiwCatTouched = true
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text("Farbe")
                                Spacer()
                                if let hiwCat {
                                    HiwColorDot(color: hiwCat.color ?? categories.first { $0.nr == hiwCat.nr }?.color)
                                    Text(hiwCat.name).foregroundStyle(Color.jkMuted)
                                } else {
                                    Text("Keine").foregroundStyle(Color.jkMuted)
                                }
                            }
                        }
                        .disabled(categories.isEmpty)
                    } header: {
                        Text("HIW-Kalender")
                    } footer: {
                        if let categoriesError, categories.isEmpty {
                            Text(categoriesError)
                        } else if event == nil, hiwCat != nil, !hiwCatTouched {
                            Text("Deine Farbe ist vorgewählt. Der Termin erscheint in HIW in dieser Farbe.")
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                Section {
                    Toggle("Ganztägig", isOn: $allDay)
                    DatePicker("Beginn", selection: $start, displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                    DatePicker("Ende", selection: $end, in: start..., displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                }
                .listRowBackground(Color.jkSurface)
                if let person = hiwCat, !conflicts.isEmpty {
                    Section {
                        ForEach(conflicts.prefix(3)) { c in
                            Label {
                                Text(verbatim: "\(c.allDay ? "ganztägig" : "\(JKDate.time(c.start))–\(JKDate.time(c.end))"): \(c.boardTitle)")
                                    .font(JKFont.regular(15))
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                        }
                        if conflicts.count > 3 {
                            Text("und \(conflicts.count - 3) weitere").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                        }
                        if let free = freeSlot {
                            Button {
                                applyFree(free)
                            } label: {
                                Label("Nächste freie Zeit: \(freeLabel(free))", systemImage: "calendar.badge.clock")
                            }
                        }
                    } header: {
                        Text("\(person.name) ist schon belegt")
                    } footer: {
                        Text("Du kannst den Termin trotzdem parallel eintragen.")
                    }
                    .listRowBackground(Color.jkSurface)
                }
                Section("Notiz") {
                    TextField("Optional", text: $notes, axis: .vertical).lineLimit(2...12)
                }
                .listRowBackground(Color.jkSurface)
                if event?.hiwNr != nil {
                    Text("Dieser Termin ist mit HIW verknüpft. Änderungen kommen nach wenigen Minuten auch dort an.")
                        .font(JKFont.light(13)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            // Eine nur vorgewählte Farbe zählt nicht als Eingabe
            .jkDiscardGuard([title, location, notes, allDay, start, end, customer?.kundnr, order?.auftragsnr, hiwCatTouched])
            .navigationTitle(event == nil ? "Neuer Termin" : "Bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $pickingCustomer) {
                HiwCustomerPicker { picked in choose(picked) }
            }
            .sheet(isPresented: $pickingOrder) {
                HiwOrderPicker(customer: customer) { picked in choose(picked) }
            }
            .task { await loadCategories() }
            .onChange(of: start) { old, new in
                // Ende mitschieben, damit die Dauer gleich bleibt
                end = end.addingTimeInterval(new.timeIntervalSince(old))
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        if !conflicts.isEmpty { confirmDouble = true } else { save() }
                    }
                    .disabled(!valid || saving)
                }
            }
            .alert("\(hiwCat?.name ?? "Der Mitarbeiter") ist um diese Zeit schon belegt", isPresented: $confirmDouble) {
                Button("Trotzdem eintragen") { save() }
                if let free = freeSlot {
                    Button("Freie Zeit übernehmen (\(freeLabel(free)))") { applyFree(free) }
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Zwei Termine gleichzeitig sind möglich, wenn das so gewollt ist.")
            }
            .task(id: start) { await loadNearby() }
        }
    }

    private func save() {
        let trimmedLocation = location.trimmingCharacters(in: .whitespaces)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        var input = EventInput(title: title.trimmingCharacters(in: .whitespaces), start: start, end: end,
                               allDay: allDay,
                               location: trimmedLocation.isEmpty ? nil : trimmedLocation,
                               description: trimmedNotes.isEmpty ? nil : trimmedNotes)
        if event == nil { input.id = requestId }
        if canChooseColor {
            // Neu und nicht geändert: weglassen, dann nimmt der Server die aktuelle Farbe des Benutzers.
            // Ändern: mitschicken, damit „[Name]“ vor dem Titel erhalten bleibt.
            if hiwCatTouched || event?.hiwKategorie != nil { input.hiwKategorie = .some(hiwCat?.nr) }
        }
        saving = true
        Task {
            do { try await onSave(input); dismiss() } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

extension EventFormView {
    /// Überschneidungen beim gewählten Mitarbeiter (nur wenn die Zeit neu ist oder geändert wurde)
    fileprivate var conflicts: [CalendarEvent] {
        let timesOK = allDay ? Calendar.jk.startOfDay(for: end) >= Calendar.jk.startOfDay(for: start) : end > start
        guard let person = hiwCat, timesOK else { return [] }
        if let e = event, e.start == start, e.allDay == allDay, (e.allDay || e.end == end) { return [] }
        let (s, en) = range
        return EventConflicts(events: nearby).conflicts(for: person, start: s, end: en, ignoring: event?.id)
    }

    /// Gewählter Zeitraum; ganztägig von 0 Uhr bis 0 Uhr nach dem letzten Tag
    fileprivate var range: (Date, Date) {
        let cal = Calendar.jk
        guard allDay else { return (start, end) }
        let s = cal.startOfDay(for: start)
        return (s, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(end, start)))!)
    }

    fileprivate var freeSlot: Date? {
        guard let person = hiwCat, !allDay else { return nil }
        return EventConflicts(events: nearby).nextFree(for: person, start: start, duration: end.timeIntervalSince(start),
                                                       ignoring: event?.id)
    }

    fileprivate func freeLabel(_ d: Date) -> String {
        let dur = end.timeIntervalSince(start)
        let day = Calendar.jk.isDate(d, inSameDayAs: start) ? "" : "\(JKDate.weekdayShort(d)) \(d.formatted(.dateTime.day().month(.twoDigits))) "
        return "\(day)\(JKDate.time(d))–\(JKDate.time(d.addingTimeInterval(dur)))"
    }

    fileprivate func applyFree(_ d: Date) {
        start = d   // onChange(of: start) schiebt das Ende mit, die Dauer bleibt
    }

    /// Termine von einem Tag vorher bis 15 Tage nach dem Beginn; neu laden, wenn der Beginn den Bereich verlässt
    fileprivate func loadNearby() async {
        let day = Calendar.jk.startOfDay(for: start)
        if let from = nearbyFrom, day >= from.addingTimeInterval(86_400), day < from.addingTimeInterval(8 * 86_400) { return }
        let from = day.addingTimeInterval(-86_400)
        if let list = try? await api.events(from: from, to: from.addingTimeInterval(16 * 86_400)) {
            nearby = list
            nearbyFrom = from
        }
    }

    fileprivate func loadCategories() async {
        guard canChooseColor else { return }
        if event == nil, !hiwCatTouched, hiwCat == nil { hiwCat = auth.user?.hiwCategory }
        do {
            categories = try await api.hiwCategories()
            // Farbe nachtragen, wenn sie nur aus dem Titel bekannt war
            if let nr = hiwCat?.nr, let full = categories.first(where: { $0.nr == nr }) { hiwCat = full }
        } catch {
            categoriesError = event == nil
                ? "Farben aus HIW gerade nicht abrufbar. Der Termin bekommt deine eingestellte Farbe."
                : "Farben aus HIW gerade nicht abrufbar. Die Farbe bleibt, wie sie ist."
        }
    }

    /// Kunde übernehmen: Adresse ins Ortsfeld, Nummer/Name/Telefon oben in die Notiz (ersetzt einen vorher gewählten Kunden)
    fileprivate func choose(_ picked: HiwCustomer) {
        // Ein Auftrag des vorherigen Kunden passt nicht mehr
        if let order, order.kunde.kundnr != picked.kundnr { removeOrder() }
        var body = notes
        if let old = customer {
            if body.hasPrefix(old.noteBlock) { body.removeFirst(old.noteBlock.count) }
            if location == old.address { location = "" }
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        notes = body.isEmpty ? picked.noteBlock : picked.noteBlock + "\n\n" + body
        if location.trimmingCharacters(in: .whitespaces).isEmpty, let address = picked.address { location = address }
        customer = picked
    }

    /// Auftrag übernehmen: seinen Kunden samt Adresse (falls noch nicht eingetragen), die offenen Positionen unten in die Notiz
    fileprivate func choose(_ picked: HiwOrder) {
        removeOrder()
        // Termine aus HIW beginnen mit „Kunde: …“; davor darf nichts stehen, sonst erkennt der Abgleich den Kopf nicht
        let hiwHeader = notes.hasPrefix("Kunde:")
        if !hiwHeader, customer?.kundnr != picked.kunde.kundnr {
            if notes.contains("HIW-Kunde \(picked.kunde.kundnr):") { customer = picked.kunde } else { choose(picked.kunde) }
        }
        if location.trimmingCharacters(in: .whitespaces).isEmpty, let address = picked.kunde.address { location = address }
        orderNote = picked.noteBlock(withCustomer: hiwHeader)
        let body = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        notes = body.isEmpty ? orderNote : body + "\n\n" + orderNote
        order = picked
    }

    private func removeOrder() {
        if !orderNote.isEmpty, let r = notes.range(of: orderNote) {
            notes.removeSubrange(r)
            notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        orderNote = ""
        order = nil
    }
}

extension HiwOrder {
    /// „15.12.2026 · Epson Laser-Beamer 4K, Montage und 2 weitere“
    var summary: String {
        let names = positionen.map { [$0.fabrikat, $0.bezeichnung].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        var text = names.prefix(3).joined(separator: ", ")
        if positionen.count > 3 { text += " und \(positionen.count - 3) weitere" }
        return [dateText, text.isEmpty ? nil : text].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Suche in den offenen Aufträgen aus HIW. Ist schon ein Kunde gewählt, stehen ohne Suchwort dessen Aufträge da.
struct HiwOrderPicker: View {
    let customer: HiwCustomer?
    let onPick: (HiwOrder) -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var orders: [HiwOrder] = []
    @State private var more = false
    @State private var searching = true
    @State private var error: String?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var currentTitle: String {
        if trimmed.count >= 2 { return "Gefunden" }
        return customer.map { "Offen für \($0.name)" } ?? "Neueste offene Aufträge"
    }

    private var emptyText: String {
        if trimmed.count >= 2 { return "Kein offener Auftrag gefunden." }
        return customer.map { "Für \($0.name) ist kein Auftrag offen. Oben kannst du alle offenen Aufträge durchsuchen." } ?? "Kein Auftrag offen."
    }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else if orders.isEmpty && !searching {
                    Text(emptyText).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
                section(currentTitle, orders.filter(\.isRecent))
                section("Älter, vor \(String(HiwOrder.recentYear))", orders.filter { !$0.isRecent })
                if more {
                    Text(trimmed.count >= 2 ? "Es gibt noch mehr Treffer. Bitte genauer suchen."
                         : "Es gibt noch mehr offene Aufträge. Oben nach Name, Nummer oder Gerät suchen.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
            }
            .overlay { if searching && orders.isEmpty { ProgressView() } }
            .jkScreen()
            .navigationTitle("Offene Aufträge")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, Auftragsnummer oder Gerät")
            .autocorrectionDisabled()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
            .task(id: query) { await search() }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [HiwOrder]) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { o in
                    Button {
                        onPick(o)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(o.kunde.name).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                                Spacer()
                                Text(verbatim: "Auftrag \(o.auftragsnr)").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                            }
                            if let firma = o.kunde.firma { Text(firma).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                            if let address = o.kunde.address { Text(address).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                            Text(o.summary).font(JKFont.regular(14)).foregroundStyle(Color.jkText).lineLimit(3)
                        }
                        .multilineTextAlignment(.leading)
                    }
                }
            } header: {
                Text(title).font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
            }
            .listRowBackground(Color.jkSurface)
        }
    }

    private func search() async {
        let q = trimmed
        if q.count >= 2 {
            // kurz warten, bis das Tippen pausiert
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }
        searching = true
        defer { searching = false }
        do {
            let page = if q.count < 2, let customer { try await api.hiwOrders(of: customer.kundnr) }
                       else { try await api.hiwOrders(matching: q.count < 2 ? "" : q) }
            guard !Task.isCancelled else { return }
            orders = page.orders
            more = page.more
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            orders = []
            more = false
            self.error = error.localizedDescription
        }
    }
}

/// Suche in den HIW-Kunden: tippen, Treffer erscheinen sofort.
struct HiwCustomerPicker: View {
    let onPick: (HiwCustomer) -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [HiwCustomer] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else if query.trimmingCharacters(in: .whitespaces).count < 2 {
                    Text("Name, Firma, Straße, Ort, PLZ, Telefon oder Kundennummer eingeben. Mehrere Wörter grenzen ein, z. B. „Müller Bahnhof“.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else if results.isEmpty && !searching {
                    Text("Kein Kunde gefunden.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
                ForEach(results.prefix(300)) { c in
                    Button {
                        onPick(c)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(c.name).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                                Spacer()
                                Text(verbatim: String(c.kundnr)).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                            }
                            if let firma = c.firma { Text(firma).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                            if let address = c.address { Text(address).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                // Server liefert höchstens 300 Treffer (beste zuerst) und einen mehr, wenn es weitere gibt
                if results.count > 300 {
                    Text("Es gibt noch mehr Treffer. Bitte genauer suchen, z. B. mit Vorname, Straße oder Ort.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
            }
            .overlay { if searching && results.isEmpty { ProgressView() } }
            .jkScreen()
            .navigationTitle("Kunde aus HIW")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Kunde suchen")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
            .task(id: query) { await search() }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; error = nil; return }
        // kurz warten, bis das Tippen pausiert
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await api.hiwCustomers(matching: q)
            guard !Task.isCancelled else { return }
            results = found
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            results = []
            self.error = error.localizedDescription
        }
    }
}

/// Farbauswahl im Terminformular; schließt nach dem Antippen
private struct HiwCategoryPickerPage: View {
    let categories: [HiwCategory]
    let selected: Int?
    let onPick: (HiwCategory?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HiwCategoryList(categories: categories, selected: selected, noneLabel: "Keine (Standard in HIW)") { c in
            onPick(c)
            dismiss()
        }
        .navigationTitle("Farbe in HIW")
        .navigationBarTitleDisplayMode(.inline)
    }
}
