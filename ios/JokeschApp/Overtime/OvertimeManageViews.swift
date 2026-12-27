import SwiftUI

/// Übersicht aller Stundenkonten, für Admins und Personen mit dem Recht „Übersicht sehen“ oder „Freizeit buchen“.
struct OvertimeAccountsView: View {
    @Environment(APIClient.self) private var api
    @State private var accounts: [OvertimeAccount]?
    @State private var error: String?
    @State private var exporting = false
    @State private var excel: PreviewRequest?

    private var highest: Int { max(1, accounts?.map(\.balance).max() ?? 1) }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            if let accounts {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Alle zusammen").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                        Text(OvertimeText.duration(accounts.reduce(0) { $0 + $1.balance }))
                            .font(JKFont.semibold(32, relativeTo: .largeTitle))
                    }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    ForEach(accounts) { a in
                        NavigationLink { OvertimeAccountView(userId: a.userId, name: a.userName) } label: { row(a) }
                    }
                }
                .listRowBackground(Color.jkSurface)
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Stundenkonten")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if exporting {
                ProgressView()
            } else {
                Menu {
                    Button("Dieser Monat") { export(.month, 0) }
                    Button("Letzter Monat") { export(.month, -1) }
                    Button("Dieses Jahr") { export(.year, 0) }
                    Button("Letztes Jahr") { export(.year, -1) }
                } label: { Label("Excel-Tabelle", systemImage: "tablecells") }
            }
        }
        .sheet(item: $excel) { QuickLookSheet(request: $0) { _, _ in }.ignoresSafeArea() }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ a: OvertimeAccount) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(a.userName).font(JKFont.medium(16))
                Spacer()
                Text(OvertimeText.duration(a.balance)).font(JKFont.semibold(16))
            }
            GeometryReader { g in
                Capsule().fill(Color.jkSurface2)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.jkBlue).frame(width: g.size.width * CGFloat(max(0, a.balance)) / CGFloat(highest))
                    }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
            if a.openOvertime > 0 {
                Text("\(OvertimeText.duration(a.openOvertime)) warten auf Freigabe").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
            if a.openTimeOff > 0 {
                Text("\(OvertimeText.duration(a.openTimeOff)) Freizeit beantragt").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            accounts = try await api.overtimeAccounts()
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    /// Tabelle laden und anzeigen; über „Teilen“ geht sie an Excel, Mail oder Dateien.
    private func export(_ unit: Calendar.Component, _ offset: Int) {
        let cal = Calendar.current
        guard let day = cal.date(byAdding: unit, value: offset, to: Date()), let range = cal.dateInterval(of: unit, for: day),
              let last = cal.date(byAdding: .day, value: -1, to: range.end) else { return }
        let from = ISODate.day(range.start)
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let data = try await api.overtimeExport(from: from, to: ISODate.day(last))
                let url = FileManager.default.temporaryDirectory
                    .appending(path: "Überstunden \(from.prefix(unit == .month ? 7 : 4)).xlsx")
                try data.write(to: url, options: .atomic)
                excel = PreviewRequest(urls: [url], start: 0, serverPaths: [:])
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Konto eines Mitarbeiters mit allen Bewegungen; mit dem Recht „Freizeit buchen“ auch Buchungen
struct OvertimeAccountView: View {
    let userId: String
    let name: String
    @Environment(APIClient.self) private var api
    @State private var overview: OvertimeOverview?
    @State private var error: String?
    @State private var booking = false
    @State private var settingStart = false
    @State private var question: JKQuestion?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            if let overview {
                Section { OvertimeBalance(title: "Aktueller Stand", account: overview.account) }
                    .listRowBackground(Color.jkSurface)
                if api.overtimePending.canBook {
                    Section {
                        Button { booking = true } label: { Label("Freizeit buchen", systemImage: "calendar.badge.minus") }
                        Button { settingStart = true } label: { Label("Anfangsstand eintragen", systemImage: "flag") }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                Section {
                    if overview.entries.isEmpty { Text("Noch keine Einträge.").foregroundStyle(Color.jkMuted) }
                    ForEach(overview.entries) { e in
                        OvertimeRow(entry: e)
                            .swipeActions {
                                if api.overtimePending.canBook, e.isBooking, e.kind == .freizeit, e.leaveRequestId == nil {
                                    Button("Löschen") {
                                        question = JKQuestion(title: "Buchung löschen?", message: e.deleteText + ". Die Stunden gehen zurück auf das Konto von \(name).",
                                                              button: "Löschen") { delete(e) }
                                    }
                                    .tint(.red)
                                }
                            }
                    }
                } header: { Text("Bewegungen") }
                .listRowBackground(Color.jkSurface)
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .jkQuestion($question)
        .sheet(isPresented: $booking, onDismiss: { Task { await load() } }) {
            TimeOffBookingView(userId: userId, name: name, balance: overview?.account.balance ?? 0) { await load() }
        }
        .sheet(isPresented: $settingStart) {
            OvertimeStartView(userId: userId, name: name,
                              current: overview?.entries.first { $0.kind == .anfangsstand }?.minutes) { await load() }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            overview = try await api.overtime(of: userId)
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func delete(_ e: OvertimeEntry) {
        Task {
            do { try await api.deleteTimeOffBooking(e.id) } catch { self.error = error.localizedDescription; return }
            await load()
        }
    }
}

/// Das Büro bucht Freizeit direkt, ohne Freigabe
private struct TimeOffBookingView: View {
    let userId: String
    let name: String
    let balance: Int
    let onSaved: () async -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var minutes = 60
    @State private var note = ""
    @State private var requestId = UUID().uuidString
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Datum", selection: $date, displayedComponents: .date)
                    DurationPicker(minutes: $minutes, presets: [60, 120, 240, 360, 480])
                } footer: {
                    Text("Die Buchung zählt sofort. Stand von \(name): \(OvertimeText.duration(balance))").font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
                Section { TextField("Bemerkung (freiwillig)", text: $note) }.listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .jkDiscardGuard([date, minutes, note])
            .navigationTitle("Freizeit buchen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Buchen") { Task { await save() } }.disabled(minutes == 0 || saving)
                }
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await api.bookTimeOff(TimeOffBooking(id: requestId, userId: userId, date: ISODate.day(date), minutes: minutes, note: note))
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Überstunden, die es schon vor der App gab
private struct OvertimeStartView: View {
    let userId: String
    let name: String
    let current: Int?
    let onSaved: () async -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var hours = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Stunden, z. B. 12,5", text: $hours).keyboardType(.numbersAndPunctuation)
                } footer: {
                    Text("Überstunden, die \(name) beim Start der App schon hatte. Ein neuer Wert ersetzt den alten.").font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Anfangsstand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { Task { await save() } }.disabled(OvertimeText.minutes(fromHours: hours) == nil || saving)
                }
            }
            .onAppear {
                if let current { hours = (Double(current) / 60).formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "de_DE"))) }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() async {
        guard let minutes = OvertimeText.minutes(fromHours: hours) else { return }
        saving = true
        defer { saving = false }
        do {
            try await api.setOvertimeStart(minutes, for: userId)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Anträge freigeben oder mit Grund ablehnen
struct OvertimeRequestsView: View {
    @Environment(APIClient.self) private var api
    @State private var requests: OvertimeRequests?
    @State private var error: String?
    @State private var busy = false
    @State private var rejecting: OvertimeEntry?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            if let requests {
                if requests.open.isEmpty {
                    Text("Alles erledigt. Es wartet kein Antrag.").foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                }
                ForEach(requests.open) { e in
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            OvertimeRow(entry: e, showsName: true)
                            HStack(spacing: 10) {
                                Button { rejecting = e } label: {
                                    Text("Ablehnen").font(JKFont.medium(15)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 12).frame(maxWidth: .infinity).padding(.vertical, 12)
                                        .background(Color.jkSurface2, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                Button { decide(e, .freigegeben) } label: {
                                    Text("Freigeben").font(JKFont.semibold(15)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 12).foregroundStyle(.white).frame(maxWidth: .infinity)
                                        .padding(.vertical, 12).background(Color(hex: 0x1C74B3), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .disabled(busy)
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if !requests.decided.isEmpty {
                    Section {
                        ForEach(requests.decided) { e in
                            OvertimeRow(entry: e, showsName: true)
                                .swipeActions {
                                    if e.status == .freigegeben {
                                        // Ohne role .destructive: Die Zeile bleibt stehen, sonst stürzt die Liste ab
                                        Button("Ablehnen") { rejecting = e }.tint(.red)
                                    } else {
                                        Button("Freigeben") { decide(e, .freigegeben) }.tint(.jkBlue)
                                    }
                                }
                        }
                    } header: { Text("Erledigt") } footer: {
                        Text("Nach links wischen, um eine Entscheidung zu korrigieren.").font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Anträge")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $rejecting) { e in
            RejectView(entry: e) { reason in
                rejecting = nil
                decide(e, .abgelehnt, reason: reason)
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            requests = try await api.overtimeRequests()
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
        await api.refreshOvertimePending()
    }

    private func decide(_ e: OvertimeEntry, _ status: OvertimeStatus, reason: String? = nil) {
        busy = true
        Task {
            defer { busy = false }
            var failure: String?
            do { try await api.decideOvertime(e.id, OvertimeDecision(status: status, reason: reason, version: e.version)) } catch {
                failure = error.localizedDescription
            }
            await load()
            if let failure { error = failure }
            // Der nächste Antrag rückt nach oben: kurz sperren, damit ein Doppeltipp ihn nicht mit entscheidet
            try? await Task.sleep(for: .milliseconds(700))
        }
    }
}

private struct RejectView: View {
    let entry: OvertimeEntry
    let onReject: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    private var clean: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section { OvertimeRow(entry: entry, showsName: true) }.listRowBackground(Color.jkSurface)
                Section { TextField("Grund, den der Mitarbeiter sieht", text: $reason, axis: .vertical).lineLimit(2...5) }
                    .listRowBackground(Color.jkSurface)
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Ablehnen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Ablehnen") { onReject(clean) }.disabled(clean.isEmpty) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Rechte rund um Überstunden und Urlaub; bei einem Werkstattleiter zusätzlich alle anderen Funktionen
struct RightsView: View {
    let onChanged: (AppUser) -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var user: AppUser
    @State private var email: String
    @State private var saving = false
    @State private var error: String?
    @State private var info: String?

    init(user: AppUser, onChanged: @escaping (AppUser) -> Void) {
        self.onChanged = onChanged
        _user = State(initialValue: user)
        _email = State(initialValue: user.email ?? "")
    }

    private var isAdmin: Bool { user.role == .admin }
    private var isLead: Bool { user.role == .werkstattleiter }
    private var approves: Bool { isAdmin || user.canApproveOvertime == true }

    private func flag(_ path: WritableKeyPath<AppUser, Bool?>) -> Binding<Bool> {
        Binding(get: { user[keyPath: path] ?? false }, set: { user[keyPath: path] = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                if isLead {
                    Section {
                        Toggle("Alle Projekte sehen", isOn: flag(\.canSeeAllProjects))
                        Toggle("Kunden und Projekte verwalten", isOn: flag(\.canManageProjects))
                        Toggle("Alle Termine ändern", isOn: flag(\.canEditCalendar))
                        Toggle("Mitarbeiter verwalten", isOn: flag(\.canManageUsers))
                    } header: {
                        Text("Funktionen")
                    } footer: {
                        Text("Sind alle Funktionen an, darf \(user.displayName) dasselbe wie ein Admin. Nur Konten von Admins, Werkstattleitern und Buchhaltung ändert weiterhin allein ein Admin.").font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                }
                Section {
                    if isAdmin {
                        Text("Admins sehen alle Stundenkonten, geben frei und buchen.").foregroundStyle(Color.jkMuted)
                    } else {
                        Toggle("Übersicht sehen", isOn: flag(\.canViewOvertime))
                        Toggle("Anträge freigeben", isOn: flag(\.canApproveOvertime))
                        Toggle("Freizeit buchen", isOn: flag(\.canBookTimeOff))
                    }
                } header: {
                    if !isAdmin { Text("Überstunden") }
                } footer: {
                    if !isAdmin { Text("Ohne Rechte sieht \(user.displayName) nur das eigene Stundenkonto. Eigene Anträge gibt immer jemand anderes frei.").font(JKFont.light(13)) }
                }
                .listRowBackground(Color.jkSurface)
                if !isAdmin {
                    Section {
                        Toggle("Urlaub genehmigen", isOn: flag(\.canApproveLeave))
                        Toggle("Urlaubskonten pflegen", isOn: flag(\.canManageLeave))
                    } header: {
                        Text("Urlaub")
                    } footer: {
                        Text("„Urlaub genehmigen“ ist für einen Stellvertreter des Chefs, „Urlaubskonten pflegen“ für die Buchhaltung. Den Abbau von Überstunden genehmigt, wer oben Anträge freigeben oder Freizeit buchen darf.").font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if approves {
                    Section {
                        Toggle("E-Mail bei neuen Anträgen", isOn: flag(\.notifyOvertime))
                        TextField("E-Mail-Adresse", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Sichern und Test-E-Mail senden") { Task { await test() } }
                            .disabled(saving || email.trimmingCharacters(in: .whitespaces).isEmpty)
                    } footer: {
                        Text("Die E-Mail enthält einen Link, über den der Antrag im Browser freigegeben werden kann.").font(JKFont.light(13))
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if let info { Label(info, systemImage: "checkmark.circle.fill").foregroundStyle(Color.jkBlue).listRowBackground(Color.clear) }
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle(user.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { Task { if await save() { dismiss() } } }.disabled(saving)
                }
            }
        }
    }

    private func save() async -> Bool {
        saving = true
        defer { saving = false }
        error = nil
        info = nil
        do {
            user = try await api.updateUser(user.id, UserUpdate(
                email: email.trimmingCharacters(in: .whitespaces),
                canSeeAllProjects: isLead ? user.canSeeAllProjects : nil, canManageProjects: isLead ? user.canManageProjects : nil,
                canEditCalendar: isLead ? user.canEditCalendar : nil, canManageUsers: isLead ? user.canManageUsers : nil,
                canViewOvertime: user.canViewOvertime,
                canApproveOvertime: user.canApproveOvertime, canBookTimeOff: user.canBookTimeOff,
                canApproveLeave: isAdmin ? nil : user.canApproveLeave, canManageLeave: isAdmin ? nil : user.canManageLeave,
                notifyOvertime: approves ? user.notifyOvertime : false))
            onChanged(user)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func test() async {
        guard await save() else { return }
        saving = true
        defer { saving = false }
        do {
            try await api.sendTestMail(to: user.id)
            info = "Test-E-Mail verschickt"
        } catch { self.error = error.localizedDescription }
    }
}
