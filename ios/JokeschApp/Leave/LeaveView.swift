import SwiftUI

/// Bereich „Urlaub“ unter „Mehr“: eigenes Konto, Anträge, Konten und Kalender, je nach Recht
struct LeaveView: View {
    enum Page: Hashable {
        case mein, antraege, konten, kalender
    }

    /// Aus einer Mitteilung: gleich die passende Seite zeigen
    var start: Page?
    @Environment(APIClient.self) private var api
    @State private var page: Page?
    @State private var showRules = false

    private var rights: LeavePending { api.leavePending ?? LeavePending() }

    /// Vorne steht, was die Person am häufigsten braucht
    private var pages: [Page] {
        if rights.canEditRules { return [.antraege, .konten, .kalender, .mein] }
        if rights.canManage { return rights.canApproveTimeOff ? [.konten, .antraege, .kalender, .mein] : [.konten, .kalender, .mein] }
        return rights.canApproveTimeOff ? [.mein, .antraege, .kalender] : [.mein, .kalender]
    }

    private func title(_ p: Page) -> String {
        switch p {
        case .mein: pages.count > 2 ? "Mein" : "Mein Urlaub"
        case .antraege: rights.count > 0 ? "Anträge \(rights.count)" : "Anträge"
        case .konten: "Konten"
        case .kalender: "Kalender"
        }
    }

    private var current: Page {
        if let wanted = page ?? start, pages.contains(wanted) { return wanted }
        return pages[0]
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Bereich", selection: Binding(get: { current }, set: { page = $0 })) {
                ForEach(pages, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .jkReadableWidth()
            Group {
                switch current {
                case .mein: LeaveMineView()
                case .antraege: LeaveRequestsView()
                case .konten: LeaveAccountsView()
                case .kalender: LeaveCalendarView()
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
        }
        .font(JKFont.regular(16))
        .background(Color.jkBackground.ignoresSafeArea())
        .navigationTitle("Urlaub")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if rights.canEditRules { Button("Regeln") { showRules = true } }
        }
        .sheet(isPresented: $showRules) { LeaveRulesView() }
        .task { await api.refreshLeavePending() }
    }
}

// MARK: Bausteine

/// Rest groß, darunter die Rechnung, und der Stand des Stundenkontos
struct LeaveAccountSection: View {
    let account: LeaveAccount

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Resturlaub \(account.year)").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                Text(LeaveText.days(account.rest)).font(JKFont.semibold(32, relativeTo: .largeTitle))
                if account.open > 0 {
                    Text("\(LeaveText.days(account.open)) beantragt, noch nicht abgezogen").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
            }
            .accessibilityElement(children: .combine)
            if let claim = account.claim {
                line("Anspruch", LeaveText.number(claim))
                line("Übertrag aus \(account.year - 1)", signed(account.carry))
                if account.corrections != 0 { line("Korrektur", signed(account.corrections)) }
                line("Genommen", signed(-account.taken))
                line("Geplant", signed(-account.planned))
                if account.closureDays > 0 {
                    line("Darin Betriebsferien", LeaveText.number(account.closureDays)).foregroundStyle(Color.jkMuted)
                }
            } else {
                Text(verbatim: "Für \(account.year) ist noch kein Urlaubsanspruch eingetragen. Das macht die Buchhaltung unter „Konten“.")
                    .foregroundStyle(LeaveStatus.offen.color)
            }
        }
        .listRowBackground(Color.jkSurface)
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Überstunden").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                Text(OvertimeText.duration(account.hours.balance)).font(JKFont.semibold(24, relativeTo: .title))
                Text(hoursHint).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(Color.jkSurface)
    }

    /// Halbe Tage, die mit den freien Stunden möglich sind (ein Tag = 8 Stunden)
    private var hoursHint: String {
        let half = Double(max(0, account.hours.balance - account.hours.open) / 240) / 2
        let reach = half > 0 ? "Reicht für \(LeaveText.days(half)) frei" : "Reicht nicht für einen halben Tag"
        return account.hours.open > 0 ? "\(reach), \(OvertimeText.duration(account.hours.open)) sind schon beantragt" : reach
    }

    private func signed(_ n: Double) -> String { (n > 0 ? "+" : "") + LeaveText.number(n) }

    private func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(JKFont.regular(15))
        .accessibilityElement(children: .combine)
    }
}

struct LeaveRow: View {
    let request: LeaveRequest
    var showsName = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(showsName ? request.userName : request.period).font(JKFont.semibold(16))
                Spacer()
                Text(request.statusTitle).font(JKFont.medium(13)).foregroundStyle(request.statusColor).lineLimit(1).fixedSize()
            }
            if showsName { Text(request.period).font(JKFont.regular(15)) }
            Text([request.kind.title, request.amount, request.portion == .stunden ? nil : request.half].compactMap { $0 }.joined(separator: ", "))
                .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            if let reason = request.rejectReason {
                Text("Grund: \(reason)").font(JKFont.light(14)).foregroundStyle(LeaveStatus.abgelehnt.color)
            }
        }
        .foregroundStyle(Color.jkText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Hinweis mit Symbol: rot = geht nicht, gelb = bitte beachten, grün = alles gut
struct LeaveHint: View {
    enum Style { case stop, warning, good }
    let style: Style
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(JKFont.regular(15)).foregroundStyle(Color.jkText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(color.opacity(0.14))
    }

    private var icon: String {
        switch style {
        case .stop: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .good: "checkmark.circle.fill"
        }
    }
    private var color: Color {
        switch style {
        case .stop: LeaveStatus.abgelehnt.color
        case .warning: LeaveStatus.offen.color
        case .good: LeaveStatus.genehmigt.color
        }
    }
}

struct LeaveLogSection: View {
    let log: [LeaveLogEntry]

    var body: some View {
        Section {
            if log.isEmpty { Text("Noch keine Änderungen.").foregroundStyle(Color.jkMuted) }
            ForEach(Array(log.enumerated()), id: \.offset) { _, e in
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.text).font(JKFont.regular(15))
                    Text("\(e.actorName), \(e.when) Uhr").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                .accessibilityElement(children: .combine)
            }
        } header: { Text("Verlauf") }
        .listRowBackground(Color.jkSurface)
    }
}

/// Auswahl des Jahres über einer Liste
struct LeaveYearPicker: View {
    static var thisYear: Int { Calendar.current.component(.year, from: Date()) }
    @Binding var year: Int
    var past = false

    var body: some View {
        Picker("Jahr", selection: $year) {
            ForEach((Self.thisYear - (past ? 1 : 0))...(Self.thisYear + 1), id: \.self) { Text(verbatim: "\($0)").tag($0) }
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}

/// Lange Listen laden ihren Inhalt gleich: Fehler, Ladeanzeige oder Inhalt
struct LeaveLoadState: View {
    let error: String?
    let loaded: Bool

    var body: some View {
        if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
        if !loaded && error == nil { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
    }
}

struct LeaveRef: Identifiable, Hashable { let id: String }

// MARK: Mein Urlaub

struct LeaveMineView: View {
    @Environment(APIClient.self) private var api
    @State private var year = LeaveYearPicker.thisYear
    @State private var overview: LeaveOverview?
    @State private var error: String?
    @State private var creating = false
    @State private var opened: LeaveRef?

    /// Bis dahin sollte der Übertrag genommen sein
    private var carryHint: String? {
        guard let a = overview?.account, a.year == LeaveYearPicker.thisYear, a.carry > 0, a.taken + a.planned < a.carry,
              Calendar.current.component(.month, from: Date()) <= 3 else { return nil }
        return "\(LeaveText.days(a.carry)) Übertrag aus \(a.year - 1) bitte bis 31. März nehmen."
    }

    var body: some View {
        List {
            LeaveYearPicker(year: $year)
            LeaveLoadState(error: error, loaded: overview != nil)
            if let overview {
                LeaveAccountSection(account: overview.account)
                if let carryHint { LeaveHint(style: .warning, text: carryHint) }
                Section {
                    if overview.requests.isEmpty { Text("Noch keine Anträge.").foregroundStyle(Color.jkMuted) }
                    ForEach(overview.requests) { r in
                        Button { opened = LeaveRef(id: r.id) } label: { LeaveRow(request: r) }.buttonStyle(.plain)
                    }
                } header: { Text("Meine Anträge") }
                .listRowBackground(Color.jkSurface)
            }
        }
        .jkReadableWidth()
        .jkScreen()
        .safeAreaInset(edge: .bottom) {
            Button("Urlaub beantragen") { creating = true }
                .buttonStyle(JKPrimaryButtonStyle())
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .jkReadableWidth()
                .background(.bar)
        }
        .sheet(isPresented: $creating, onDismiss: { Task { await load() } }) { LeaveFormView { await load() } }
        .sheet(item: $opened) { ref in LeaveDetailView(id: ref.id) { await load() } }
        .task(id: year) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            overview = try await api.leave(year: year)
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Antrag stellen

/// Neuer Antrag. Kosten und Hinderungsgründe rechnet der Server bei jeder Änderung neu aus.
struct LeaveFormView: View {
    /// Die Buchhaltung trägt für jemand anderen ein
    var userId: String?
    var userName: String?
    let onSaved: () async -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var kind: LeaveKind
    @State private var from: Date
    @State private var to: Date
    @State private var portion: LeavePortion
    @State private var minutes: Int
    @State private var firstHalf = false
    @State private var lastHalf = false
    @State private var note = ""
    @State private var check: LeaveCheck?
    @State private var checked: LeaveInput?
    @State private var requestId = UUID().uuidString
    @State private var error: String?
    @State private var saving = false

    /// `minutes`: gewünschte Dauer beim Abbau von Überstunden; ab 8 Stunden wird ein ganzer Tag daraus
    init(kind: LeaveKind = .urlaub, date: Date = Date(), minutes: Int = 0, userId: String? = nil, userName: String? = nil,
         onSaved: @escaping () async -> Void) {
        self.userId = userId
        self.userName = userName
        self.onSaved = onSaved
        let hours = kind == .ueberstunden && (1..<480).contains(minutes)
        _kind = State(initialValue: kind)
        // Heute kann Wochenende oder Feiertag sein, dann beginnt der Vorschlag am nächsten Arbeitstag
        let start = Calendar.current.isDateInToday(date) ? LeaveHoliday.nextWorkday(from: date) : date
        _from = State(initialValue: start)
        _to = State(initialValue: start)
        _portion = State(initialValue: hours ? .stunden : .ganz)
        _minutes = State(initialValue: hours ? max(15, minutes / 15 * 15) : 120)
    }

    private var oneDay: Bool { Calendar.current.isDate(from, inSameDayAs: to) }
    private var manages: Bool { api.leavePending?.canManage == true }

    private var input: LeaveInput {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // Einzelne Stunden gibt es nur an einem Tag und nur mit Überstunden
        let part: LeavePortion = !oneDay || (portion == .stunden && kind != .ueberstunden) ? .ganz : portion
        return LeaveInput(kind: kind, from: ISODate.day(from), to: ISODate.day(to), portion: part, minutes: part == .stunden ? minutes : nil,
                          firstHalf: !oneDay && firstHalf, lastHalf: !oneDay && lastHalf, note: text.isEmpty ? nil : text, userId: userId)
    }
    /// Ohne Notiz, sonst würde bei jedem Buchstaben neu gerechnet
    private var question: LeaveInput {
        var q = input
        q.note = nil
        return q
    }
    private var maySend: Bool { checked == question && check?.stops.isEmpty == true && !saving }

    var body: some View {
        NavigationStack {
            Form {
                if let userName {
                    Text("Für \(userName). Vergangene Tage zählen sofort, alles andere wird wie sonst genehmigt.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
                Section {
                    Picker("Art", selection: $kind) { ForEach(LeaveKind.allCases) { Text($0.title).tag($0) } }
                    // Vergangenes trägt nur die Buchhaltung nach
                    if manages {
                        DatePicker("Von", selection: $from, displayedComponents: .date)
                    } else {
                        DatePicker("Von", selection: $from, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                    }
                    DatePicker("Bis", selection: $to, in: Calendar.current.startOfDay(for: from)..., displayedComponents: .date)
                    if oneDay {
                        Picker("Umfang", selection: $portion) {
                            Text("Ganzer Tag").tag(LeavePortion.ganz)
                            Text("Vormittag").tag(LeavePortion.vormittag)
                            Text("Nachmittag").tag(LeavePortion.nachmittag)
                            if kind == .ueberstunden { Text("Stunden").tag(LeavePortion.stunden) }
                        }
                        if kind == .ueberstunden && portion == .stunden {
                            DurationPicker(minutes: $minutes, presets: [60, 120, 180, 240, 360], range: 15...480)
                        }
                    } else {
                        Toggle("Erster Tag erst ab mittags", isOn: $firstHalf)
                        Toggle("Letzter Tag nur bis mittags", isOn: $lastHalf)
                    }
                }
                .listRowBackground(Color.jkSurface)
                result
                Section {
                    TextField("Notiz (freiwillig)", text: $note, axis: .vertical).lineLimit(1...4)
                }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .jkDiscardGuard([kind, from, to, portion, minutes, firstHalf, lastHalf, note])
            .navigationTitle(userId == nil ? "Neuer Antrag" : "Eintragen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(userId == nil ? "Senden" : "Sichern") { Task { await save() } }.disabled(!maySend)
                }
            }
            .onChange(of: from) { old, new in
                // Ein einzelner Tag bleibt ein einzelner Tag, sonst rückt das Ende nur nach, wenn es davor läge
                if Calendar.current.isDate(old, inSameDayAs: to) || to < new { to = new }
            }
            .onChange(of: kind) { _, new in
                if new != .ueberstunden && portion == .stunden { portion = .ganz }
            }
            .task(id: question) { await run(question) }
        }
    }

    @ViewBuilder
    private var result: some View {
        if let check {
            Section {
                HStack(alignment: .top) {
                    if let used = check.overtimeMinutes {
                        figure("Überstunden", OvertimeText.signed(-used))
                        if let after = check.hoursAfter { figure("Konto danach", OvertimeText.duration(after)) }
                    } else {
                        figure("Arbeitstage", LeaveText.number(check.days))
                        ForEach(check.restAfter, id: \.self) { r in
                            figure(check.restAfter.count > 1 ? "Rest \(r.year)" : "Rest danach", LeaveText.number(r.rest))
                        }
                    }
                }
                if let skipped = skipped(check) {
                    Text("Nicht gezählt: \(skipped)").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
                if kind == .ueberstunden {
                    Text("Dein Urlaub bleibt unberührt. Ein Arbeitstag zählt 8 Stunden.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                } else if kind != .urlaub {
                    Text("\(kind.title) geht nicht vom Urlaubskonto ab.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
            }
            .listRowBackground(Color.jkSurface)
            .opacity(checked == question ? 1 : 0.5)
            if checked == question, !check.stops.isEmpty || !check.warnings.isEmpty {
                Section {
                    ForEach(check.stops, id: \.self) { LeaveHint(style: .stop, text: $0) }
                    ForEach(check.warnings, id: \.self) { LeaveHint(style: .warning, text: $0) }
                }
            }
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            Text(value).font(JKFont.semibold(20)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func skipped(_ c: LeaveCheck) -> String? {
        LeaveDetailView.skipped(free: c.freeDays, holidays: c.holidays, closure: c.closureDays)
    }

    private func run(_ q: LeaveInput) async {
        // Kurz warten, damit schnelles Ändern nicht jedes Mal den Server fragt
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        do {
            let c = try await api.checkLeave(q)
            guard !Task.isCancelled else { return }
            check = c
            checked = q
            error = nil
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            var sent = input
            sent.id = requestId
            try await api.requestLeave(sent)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Antrag ansehen und entscheiden

struct LeaveDetailView: View {
    let id: String
    let onChanged: () async -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var detail: LeaveDetail?
    @State private var error: String?
    @State private var busy = false
    /// Diese Entscheidung braucht noch einen Grund
    @State private var asking: LeaveStatus?
    @State private var reason = ""
    @State private var question: JKQuestion?

    private var cleanReason: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// „2 freie Tage, Christi Himmelfahrt, 3 Tage Betriebsferien“
    static func skipped(free: Int, holidays: [String], closure: Int) -> String? {
        let parts = [free > 0 ? "\(free) \(free == 1 ? "freier Tag" : "freie Tage")" : nil] + holidays.map { $0 }
            + [closure > 0 ? "\(LeaveText.days(Double(closure))) Betriebsferien" : nil]
        let text = parts.compactMap { $0 }.joined(separator: ", ")
        return text.isEmpty ? nil : text
    }

    var body: some View {
        NavigationStack {
            List {
                LeaveLoadState(error: error, loaded: detail != nil)
                if let d = detail { content(d) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .navigationTitle("Antrag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .jkQuestion($question)
            .task { await load() }
        }
    }

    @ViewBuilder
    private func content(_ d: LeaveDetail) -> some View {
        let r = d.request
        let waits = r.status == .offen || r.cancelRequested
        Section {
            LeaveRow(request: r, showsName: true)
            if let skipped = Self.skipped(free: d.freeDays, holidays: d.holidays, closure: d.closureDays) {
                Text("Nicht gezählt: \(skipped)").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            if let note = r.note { Text("„\(note)“").font(JKFont.regular(15)) }
        }
        .listRowBackground(Color.jkSurface)

        if d.mayDecide && waits {
            if r.cancelRequested {
                LeaveHint(style: .warning, text: "\(d.own ? "Du möchtest" : "\(r.userName) möchte") diese genehmigten freien Tage zurückgeben.")
            }
            if !d.rests.isEmpty || d.hours != nil {
                Section {
                    ForEach(d.rests, id: \.self) { x in
                        change(d.rests.count > 1 ? "Resturlaub \(x.year)" : "Resturlaub", LeaveText.number(x.before), LeaveText.number(x.after))
                    }
                    if let h = d.hours { change("Überstunden", OvertimeText.duration(h.before), OvertimeText.duration(h.after)) }
                } header: { Text("Konto jetzt und danach") }
                .listRowBackground(Color.jkSurface)
            }
            if r.status == .offen { planning(d) }
            decision(d)
        } else if d.mayDecide && r.status == .genehmigt {
            if asking == .storniert {
                reasonSection(send: "Stornierung sichern")
            } else {
                Section {
                    Button("Stornieren") {
                        // Den eigenen Urlaub storniert der Chef ohne Begründung
                        if d.own {
                            question = JKQuestion(title: "Freie Tage stornieren?", message: "\(LeaveText.period(r.from, r.to)) stehen dir dann nicht mehr als frei im Kalender.",
                                                  button: "Stornieren") { decide(.storniert) }
                        } else { asking = .storniert }
                    }
                    .foregroundStyle(LeaveStatus.abgelehnt.color).disabled(busy)
                }
                .listRowBackground(Color.jkSurface)
            }
        }
        if d.mayWithdraw || d.mayRequestCancel {
            Section {
                if d.mayWithdraw {
                    Button(r.cancelRequested ? "Stornierung zurückziehen" : "Antrag zurückziehen") {
                        // Die Stornierung zurückzuziehen lässt die Tage nur, wie sie sind
                        if r.cancelRequested { return withdraw() }
                        question = JKQuestion(title: "Antrag zurückziehen?", message: "Brauchst du die Tage doch, musst du sie neu beantragen.",
                                              button: "Zurückziehen", action: withdraw)
                    }
                } else {
                    Button("Stornierung beantragen") { act { try await api.cancelLeave(id) } }
                }
            }
            .foregroundStyle(LeaveStatus.abgelehnt.color)
            .disabled(busy)
            .listRowBackground(Color.jkSurface)
        }
        LeaveLogSection(log: d.log)
    }

    /// Eingeplante Termine und wer sonst noch fehlt
    @ViewBuilder
    private func planning(_ d: LeaveDetail) -> some View {
        Section {
            ForEach(d.events) { e in
                LeaveHint(style: .warning, text: "Eingeplant: \(e.title)\n\(e.when)\(e.location.map { ", \($0)" } ?? "")")
            }
            if !d.colleagues.isEmpty { LeaveHint(style: .warning, text: "Gleichzeitig nicht da: \(d.colleagues.joined(separator: ", "))") }
            if d.events.isEmpty && d.colleagues.isEmpty && d.eventsNote == nil {
                LeaveHint(style: .good, text: "Keine Termine und niemand sonst fehlt in dieser Zeit.")
            }
            if let note = d.eventsNote {
                Text(note).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder
    private func decision(_ d: LeaveDetail) -> some View {
        if asking == .abgelehnt {
            reasonSection(send: "Ablehnung senden")
        } else {
            Section {
                HStack(spacing: 10) {
                    Button { asking = .abgelehnt } label: {
                        Text("Ablehnen").font(JKFont.medium(15)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
                            .padding(.vertical, 14).background(Color.jkSurface2, in: Capsule())
                    }
                    Button { decide(d.request.cancelRequested ? .storniert : .genehmigt) } label: {
                        Text(d.request.cancelRequested ? "Storno bestätigen" : "Genehmigen").font(JKFont.semibold(15)).lineLimit(1).minimumScaleFactor(0.6)
                            .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 14).background(Color(hex: 0x1C74B3), in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func reasonSection(send: String) -> some View {
        Section {
            TextField("Grund, den der Mitarbeiter sieht", text: $reason, axis: .vertical).lineLimit(2...5)
            Button(send) { if let asking { decide(asking, reason: cleanReason) } }
                .foregroundStyle(LeaveStatus.abgelehnt.color).disabled(cleanReason.isEmpty || busy)
            Button("Zurück") { asking = nil }
        }
        .listRowBackground(Color.jkSurface)
    }

    private func change(_ title: String, _ before: String, _ after: String) -> some View {
        let values = HStack {
            Text(before).foregroundStyle(Color.jkMuted)
            Image(systemName: "arrow.right").font(.system(size: 12)).foregroundStyle(Color.jkMuted).accessibilityLabel("danach")
            Text(after).font(JKFont.semibold(16))
        }
        // Passt es nicht nebeneinander (große Schrift), stehen die Werte unter dem Namen
        return ViewThatFits(in: .horizontal) {
            HStack { Text(title); Spacer(); values }.lineLimit(1)
            VStack(alignment: .leading, spacing: 4) { Text(title); values.lineLimit(1) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text("Jetzt: \(before)").foregroundStyle(Color.jkMuted)
                Text("Danach: \(after)").font(JKFont.semibold(16))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func withdraw() { act { try await api.withdrawLeave(id) } }

    private func decide(_ status: LeaveStatus, reason: String? = nil) {
        guard let version = detail?.request.version else { return }
        act { try await api.decideLeave(id, LeaveDecision(status: status, reason: reason, version: version)) }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
                await onChanged()
                dismiss()
            } catch {
                let message = error.localizedDescription
                await load()
                self.error = message
            }
        }
    }

    private func load() async {
        do {
            detail = try await api.leaveDetail(id)
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}
