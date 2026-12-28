import SwiftUI

// MARK: Anträge entscheiden

struct LeaveRequestsView: View {
    @Environment(APIClient.self) private var api
    @State private var requests: LeaveRequests?
    @State private var error: String?
    @State private var opened: LeaveRef?

    private var onlyTimeOff: Bool { api.leavePending.map { !$0.canApprove } ?? false }

    var body: some View {
        List {
            LeaveLoadState(error: error, loaded: requests != nil)
            if onlyTimeOff {
                Text("Hier entscheidest du über den Abbau von Überstunden. Urlaub genehmigt der Chef.")
                    .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
            }
            if let requests {
                if requests.open.isEmpty { LeaveHint(style: .good, text: "Alles erledigt. Es wartet kein Antrag.") } else { section("Offen", requests.open) }
                if !requests.decided.isEmpty { section("Entschieden", requests.decided) }
            }
        }
        .jkReadableWidth()
        .jkScreen()
        .sheet(item: $opened) { ref in LeaveDetailView(id: ref.id) { await load() } }
        .task { await load() }
        .refreshable { await load() }
    }

    private func section(_ title: String, _ list: [LeaveRequest]) -> some View {
        Section {
            ForEach(list) { r in
                Button { opened = LeaveRef(id: r.id) } label: { LeaveRow(request: r, showsName: true) }.buttonStyle(.plain)
            }
        } header: { Text(title) }
        .listRowBackground(Color.jkSurface)
    }

    private func load() async {
        do {
            requests = try await api.leaveRequests()
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
        await api.refreshLeavePending()
    }
}

// MARK: Konten

struct LeaveAccountsView: View {
    @Environment(APIClient.self) private var api
    @State private var year = LeaveYearPicker.thisYear
    @State private var accounts: [LeaveAccount]?
    @State private var error: String?
    @State private var opened: LeaveAccount?

    var body: some View {
        List {
            LeaveYearPicker(year: $year, past: true)
            LeaveLoadState(error: error, loaded: accounts != nil)
            if let accounts {
                Section {
                    ForEach(accounts) { a in
                        Button { opened = a } label: { row(a) }.buttonStyle(.plain)
                    }
                } header: { Text(verbatim: "Resturlaub \(year)") } footer: {
                    Text("Zum Ansehen und Ändern antippen.").font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
            }
        }
        .jkReadableWidth()
        .jkScreen()
        .sheet(item: $opened) { a in LeaveAccountView(userId: a.userId, name: a.userName, year: a.year) { await load() } }
        .task(id: year) { await load() }
        .refreshable { await load() }
    }

    private func row(_ a: LeaveAccount) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(a.userName).font(JKFont.semibold(16))
                Spacer()
                Text(a.claim == nil ? "Kein Anspruch" : LeaveText.days(a.rest)).font(JKFont.semibold(16))
                    .foregroundStyle(a.claim == nil ? LeaveStatus.offen.color : a.rest < 0 ? LeaveStatus.abgelehnt.color : Color.jkText)
            }
            if a.claim != nil {
                Text("\(LeaveText.number(a.total)) gesamt, \(LeaveText.number(a.taken)) genommen, \(LeaveText.number(a.planned)) geplant"
                     + (a.open > 0 ? ", \(LeaveText.number(a.open)) offen" : ""))
                    .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            Text("Überstunden: \(OvertimeText.duration(a.hours.balance))").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            accounts = try await api.leaveAccounts(year: year)
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Konto eines Mitarbeiters: Stammdaten, Korrekturen und Verlauf
struct LeaveAccountView: View {
    let userId: String
    let name: String
    let year: Int
    let onChanged: () async -> Void
    @Environment(APIClient.self) private var api
    @State private var detail: LeaveAccountDetail?
    @State private var claim = ""
    @State private var carry = ""
    @State private var days: Set<Int> = []
    @State private var daysFrom = Date()
    @State private var entry: Date?
    @State private var exit: Date?
    @State private var correction = ""
    @State private var reason = ""
    @State private var error: String?
    @State private var saving = false
    @State private var saved = false
    @State private var adding = false
    @State private var opened: LeaveRef?

    @State private var correctionId = UUID().uuidString

    /// Alles, was sich hier eintragen lässt
    private struct Inputs: Equatable {
        var claim = "", carry = "", days: Set<Int> = []
        var entry: Date?, exit: Date?
        var correction = "", reason = ""
    }
    /// Stand vom Server; weicht `inputs` ab, ist etwas noch nicht gesichert
    @State private var loadedInputs = Inputs()
    private var inputs: Inputs { Inputs(claim: claim, carry: carry, days: days, entry: entry, exit: exit, correction: correction, reason: reason) }

    private var daysChanged: Bool { detail.map { Set($0.master.days) != days } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                LeaveLoadState(error: detail == nil ? error : nil, loaded: detail != nil)
                if let detail {
                    LeaveAccountSection(account: detail.account)
                    if detail.account.claimInherited && detail.master.claim == nil {
                        LeaveHint(style: .warning, text: "Der Anspruch ist aus einem früheren Jahr übernommen. Bitte prüfen und sichern.")
                    }
                    master
                    corrections
                    if let error { LeaveHint(style: .stop, text: error) }
                    if saved { LeaveHint(style: .good, text: "Gesichert") }
                    Section {
                        Button("Freie Tage für \(name) eintragen") { adding = true }
                    }
                    .listRowBackground(Color.jkSurface)
                    Section {
                        if detail.requests.isEmpty { Text("Noch keine Anträge.").foregroundStyle(Color.jkMuted) }
                        ForEach(detail.requests) { r in
                            Button { opened = LeaveRef(id: r.id) } label: { LeaveRow(request: r) }.buttonStyle(.plain)
                        }
                    } header: { Text("Anträge") }
                    .listRowBackground(Color.jkSurface)
                    LeaveLogSection(log: detail.log)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .jkDiscardGuard(dirty: inputs != loadedInputs, button: "Schließen")
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { Task { await save() } }.disabled(detail == nil || saving)
                }
            }
            .sheet(isPresented: $adding) { LeaveFormView(userId: userId, userName: name) { await reload() } }
            .sheet(item: $opened) { ref in LeaveDetailView(id: ref.id) { await reload() } }
            .task { await load() }
        }
    }

    private var master: some View {
        Section {
            field("Anspruch \(year)", "z. B. 28", $claim)
            field("Übertrag aus \(year - 1)", "automatisch", $carry)
            VStack(alignment: .leading, spacing: 8) {
                Text("Arbeitstage").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                HStack(spacing: 6) {
                    ForEach(1...7, id: \.self) { d in
                        let on = days.contains(d)
                        Button { if on { days.remove(d) } else { days.insert(d) } } label: {
                            Text(LeaveText.weekdays[d - 1]).font(JKFont.medium(14)).lineLimit(1).minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(on ? Color(hex: 0x1C74B3) : Color.jkSurface2, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(on ? Color.white : Color.jkText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            if daysChanged { DatePicker("Neue Arbeitstage ab", selection: $daysFrom, displayedComponents: .date) }
            optionalDate("Eintritt", $entry)
            optionalDate("Austritt", $exit)
        } header: { Text("Stammdaten, Angaben in Tagen") } footer: {
            Text("Bleibt der Übertrag leer, nimmt die App den Rest des Vorjahres. Neue Arbeitstage ändern früheren Urlaub nicht.").font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private var corrections: some View {
        Section {
            field("Tage", "z. B. −1 oder 0,5", $correction)
            TextField("Grund", text: $reason)
        } header: { Text("Korrektur") } footer: {
            Text("Der Grund steht im Verlauf und lässt sich nicht löschen.").font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private func field(_ title: String, _ hint: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(verbatim: title).layoutPriority(1).accessibilityHidden(true)
            TextField(hint, text: text).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private func optionalDate(_ title: String, _ date: Binding<Date?>) -> some View {
        Toggle("\(title) eintragen", isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Date() : nil }))
        if let value = date.wrappedValue {
            DatePicker(title, selection: Binding(get: { value }, set: { date.wrappedValue = $0 }), displayedComponents: .date)
        }
    }

    private func show(_ d: LeaveAccountDetail) {
        detail = d
        let inherited = d.account.claimInherited ? d.account.claim : nil
        claim = (d.master.claim ?? inherited).map { LeaveText.number($0) } ?? ""
        carry = d.master.carry.map { LeaveText.number($0) } ?? ""
        days = Set(d.master.days)
        entry = d.master.entryDate.flatMap { ISODate.parseDay($0) }
        exit = d.master.exitDate.flatMap { ISODate.parseDay($0) }
        correction = ""
        reason = ""
        loadedInputs = inputs
    }

    private func load() async {
        do {
            let new = try await api.leaveAccount(of: userId, year: year)
            // Nach einem Unterblatt: Konto und Verlauf auffrischen, noch nicht Gesichertes aber stehen lassen
            if detail != nil, inputs != loadedInputs { detail = new } else { show(new) }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func reload() async {
        await load()
        await onChanged()
    }

    private func save() async {
        saved = false
        func parse(_ text: String) -> Double?? { text.trimmingCharacters(in: .whitespaces).isEmpty ? .some(nil) : LeaveText.parseDays(text).map { .some($0) } }
        guard let newClaim = LeaveText.parseDays(claim), newClaim >= 0, let newCarry = parse(carry), let fix = parse(correction) else {
            error = "Bitte ganze oder halbe Tage eintragen, zum Beispiel 28 oder 2,5."
            return
        }
        saving = true
        defer { saving = false }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            show(try await api.saveLeaveAccount(of: userId, LeaveAccountInput(
                id: correctionId, year: year, claim: newClaim, carry: newCarry, days: days.sorted(), daysFrom: ISODate.day(daysFrom),
                entryDate: entry.map { ISODate.day($0) }, exitDate: exit.map { ISODate.day($0) },
                correction: fix ?? 0, reason: why.isEmpty ? nil : why)))
            error = nil
            saved = true
            correctionId = UUID().uuidString
            await onChanged()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Kalender

/// Monat mit allen Abwesenden, Feiertagen, Betriebsferien und Sperrzeiten
struct LeaveCalendarView: View {
    @Environment(APIClient.self) private var api
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())!.start
    @State private var data: LeaveCalendarData?
    @State private var error: String?

    /// Montag zuerst, unabhängig von den Einstellungen des iPhones
    private var cal: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }
    private var days: [Date] {
        (0..<cal.range(of: .day, in: .month, for: month)!.count).compactMap { cal.date(byAdding: .day, value: $0, to: month) }
    }
    private var leading: Int { (cal.component(.weekday, from: month) + 5) % 7 }

    var body: some View {
        List {
            LeaveLoadState(error: error, loaded: data != nil)
            Section {
                HStack {
                    step("chevron.left", -1, "Voriger Monat")
                    Spacer()
                    Text(LeaveText.month(month)).font(JKFont.semibold(18))
                    Spacer()
                    step("chevron.right", 1, "Nächster Monat")
                }
                grid
            }
            .listRowBackground(Color.jkSurface)
            .listRowSeparator(.hidden)
            if let data { legend(data) }
        }
        .jkReadableWidth()
        .jkScreen()
        .task(id: month) { await load() }
        .refreshable { await load() }
    }

    private func step(_ icon: String, _ by: Int, _ label: String) -> some View {
        Button { month = cal.date(byAdding: .month, value: by, to: month) ?? month } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44).background(Color.jkSurface2, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(LeaveText.weekdays, id: \.self) { Text($0).font(JKFont.medium(12)).foregroundStyle(Color.jkMuted).accessibilityHidden(true) }
            ForEach(0..<leading, id: \.self) { i in Color.clear.frame(height: 1).id("leer-\(i)") }
            ForEach(days, id: \.self) { cell($0) }
        }
    }

    private func cell(_ date: Date) -> some View {
        let iso = ISODate.day(date)
        let weekend = cal.isDateInWeekend(date)
        let holiday = data?.holidays.first { $0.date == iso }
        let block = data?.blocks.first { $0.from <= iso && iso <= $0.to }
        // An freien Tagen fehlt niemand
        let away = weekend || holiday != nil ? [] : data?.absences.filter { $0.from <= iso && iso <= $0.to } ?? []
        return VStack(spacing: 2) {
            Text("\(cal.component(.day, from: date))")
                .font(cal.isDateInToday(date) ? JKFont.semibold(13) : JKFont.regular(13))
                .foregroundStyle(holiday != nil ? LeaveStatus.abgelehnt.color : weekend ? Color.jkMuted : Color.jkText)
            ForEach(away.prefix(2)) { LeaveBadge(absence: $0, size: 20) }
            if away.count > 2 { Text("+\(away.count - 2)").font(JKFont.medium(10)).foregroundStyle(Color.jkMuted) }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, minHeight: 66)
        .background(background(block, weekend), in: RoundedRectangle(cornerRadius: 10))
        .overlay { if cal.isDateInToday(date) { RoundedRectangle(cornerRadius: 10).stroke(Color.jkBlue, lineWidth: 1.5) } }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([LeaveText.day(iso), holiday?.name, block?.name].compactMap { $0 } + away.map { "\($0.userName) nicht da" }).joined(separator: ", "))
    }

    private func background(_ block: LeaveBlock?, _ weekend: Bool) -> Color {
        switch block?.kind {
        case .ferien: Color.jkBlue.opacity(0.22)
        case .sperre: LeaveStatus.offen.color.opacity(0.22)
        case nil: weekend ? .clear : .jkSurface2
        }
    }

    @ViewBuilder
    private func legend(_ data: LeaveCalendarData) -> some View {
        Section {
            if data.absences.isEmpty { Text("In diesem Monat fehlt niemand.").foregroundStyle(Color.jkMuted) }
            ForEach(data.absences) { a in
                HStack(spacing: 10) {
                    LeaveBadge(absence: a, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.userName).font(JKFont.medium(16))
                        Text([LeaveText.period(a.from, a.to), LeaveText.half(a.portion, first: a.firstHalf, last: a.lastHalf), a.kind?.title,
                              a.status == .offen ? "noch offen" : nil].compactMap { $0 }.joined(separator: ", "))
                            .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: { Text("Nicht da") }
        .listRowBackground(Color.jkSurface)
        if !data.holidays.isEmpty || !data.blocks.isEmpty {
            Section {
                ForEach(data.holidays, id: \.self) { h in entry(LeaveText.day(h.date), h.name, LeaveStatus.abgelehnt.color) }
                ForEach(data.blocks) { b in
                    entry(LeaveText.period(b.from, b.to), b.kind == .ferien ? "Betriebsferien: \(b.name)" : "Urlaubssperre: \(b.name)",
                          b.kind == .ferien ? .jkBlue : LeaveStatus.offen.color)
                }
            } header: { Text("Feiertage und Sperrzeiten") }
            .listRowBackground(Color.jkSurface)
        }
    }

    private func entry(_ date: String, _ name: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 6, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(JKFont.regular(15))
                Text(date).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard let last = days.last else { return }
        do {
            data = try await api.leaveCalendar(from: ISODate.day(month), to: ISODate.day(last))
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Kürzel eines Mitarbeiters; offene Anträge nur umrandet
struct LeaveBadge: View {
    let absence: LeaveAbsence
    let size: CGFloat
    private static let palette: [UInt32] = [0xB0327F, 0x1C74B3, 0x1B7A45, 0xA35400, 0x5B4BB5, 0x0B7285, 0xB3372B, 0x6B5B00]

    /// Immer dieselbe Farbe je Person (`hashValue` wechselt bei jedem Start)
    private var color: Color {
        Color(hex: Self.palette[absence.userId.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % Self.palette.count])
    }

    var body: some View {
        let open = absence.status == .offen
        Text(absence.initials)
            .font(.custom("Poppins-SemiBold", fixedSize: size * 0.45))
            .foregroundStyle(open ? Color.jkText : .white)
            .frame(width: size * 1.35, height: size)
            .background(open ? Color.clear : color, in: Capsule())
            .overlay { Capsule().strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: open ? [3, 2] : [])) }
            .accessibilityHidden(true)
    }
}

// MARK: Regeln (nur Chef)

struct LeaveRulesView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var rules: LeaveRules?
    @State private var deputies: [AppUser] = []
    @State private var error: String?
    @State private var busy = false
    @State private var kind = LeaveBlock.Kind.ferien
    @State private var name = ""
    @State private var blockId = UUID().uuidString
    @State private var question: JKQuestion?
    @State private var from = Date()
    @State private var to = Date()

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                LeaveLoadState(error: error, loaded: rules != nil)
                if let rules {
                    Section {
                        if deputies.isEmpty { Text("Es gibt noch keinen Werkstattleiter.").foregroundStyle(Color.jkMuted) }
                        ForEach(deputies) { u in
                            Toggle("\(u.displayName) darf Urlaub genehmigen", isOn: Binding(get: { u.canApproveLeave == true }, set: { setDeputy(u, $0) }))
                        }
                    } header: { Text("Stellvertreter") } footer: {
                        Text("Gilt, solange der Schalter an ist. Eigene Anträge entscheidet immer der Chef. Den Abbau von Überstunden genehmigen Werkstattleiter und Buchhaltung auch ohne diesen Schalter.")
                            .font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                    Section {
                        if rules.blocks.isEmpty { Text("Noch nichts eingetragen.").foregroundStyle(Color.jkMuted) }
                        ForEach(rules.blocks) { b in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.name)
                                    Text("\(LeaveText.period(b.from, b.to))\n\(b.kind == .ferien ? "Geht bei allen vom Konto ab" : "Keine Anträge möglich")")
                                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                                }
                                Spacer()
                                Button { askRemove(b) } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                                    .buttonStyle(.borderless).foregroundStyle(LeaveStatus.abgelehnt.color)
                                    .accessibilityLabel("\(b.name) entfernen")
                            }
                        }
                    } header: { Text("Betriebsferien und Sperrzeiten") }
                    .listRowBackground(Color.jkSurface)
                    Section {
                        Picker("Art", selection: $kind) {
                            Text("Betriebsferien").tag(LeaveBlock.Kind.ferien)
                            Text("Sperrzeit").tag(LeaveBlock.Kind.sperre)
                        }
                        .pickerStyle(.segmented)
                        TextField("Name, z. B. Weihnachten", text: $name)
                        DatePicker("Von", selection: $from, displayedComponents: .date)
                        DatePicker("Bis", selection: $to, in: Calendar.current.startOfDay(for: from)..., displayedComponents: .date)
                        Button("Hinzufügen") { add() }.disabled(cleanName.isEmpty)
                    } header: { Text("Neu") } footer: {
                        Text("Betriebsferien zählen bei allen als geplanter Urlaub. Schon genehmigter Urlaub in dieser Zeit wird nicht doppelt abgezogen.")
                            .font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                    Section {
                        ForEach(rules.holidays, id: \.self) { h in
                            LabeledContent(h.name) { Text(LeaveText.day(h.date)) }.font(JKFont.regular(14))
                        }
                    } header: { Text("Feiertage in NRW") } footer: { Text("Rechnet die App selbst aus.").font(JKFont.light(13)) }
                    .listRowBackground(Color.jkSurface)
                    LeaveLogSection(log: rules.log)
                }
            }
            .disabled(busy)
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .navigationTitle("Regeln")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .jkQuestion($question)
            .onChange(of: from) { _, new in if to < new { to = new } }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            rules = try await api.leaveRules()
            deputies = try await api.users().filter { $0.active && $0.role != .admin && ($0.role == .werkstattleiter || $0.canApproveLeave == true) }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func askRemove(_ b: LeaveBlock) {
        question = JKQuestion(title: "„\(b.name)“ entfernen?",
                              message: b.kind == .ferien ? "Die Tage vom \(LeaveText.period(b.from, b.to)) gehen bei allen zurück auf das Urlaubskonto."
                                  : "In dieser Zeit sind dann wieder Anträge möglich.",
                              button: "Entfernen") { change { try await api.removeLeaveBlock(b.id) } }
    }

    private func add() {
        let input = LeaveBlockInput(id: blockId, kind: kind, name: cleanName, from: ISODate.day(from), to: ISODate.day(to))
        change {
            let new = try await api.addLeaveBlock(input)
            name = ""
            blockId = UUID().uuidString
            return new
        }
    }

    private func change(_ work: @escaping () async throws -> LeaveRules) {
        busy = true
        Task {
            defer { busy = false }
            do {
                rules = try await work()
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func setDeputy(_ u: AppUser, _ on: Bool) {
        Task {
            do {
                let updated = try await api.updateUser(u.id, UserUpdate(canApproveLeave: on))
                if let i = deputies.firstIndex(where: { $0.id == updated.id }) { deputies[i] = updated }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}
