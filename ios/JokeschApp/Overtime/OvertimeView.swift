import SwiftUI

extension OvertimeStatus {
    var color: Color {
        switch self {
        case .offen: Color(dark: 0xF2B950, light: 0x8A5A00)
        case .freigegeben: Color(dark: 0x5FCF92, light: 0x1B7A45)
        case .abgelehnt: Color(dark: 0xFF8D80, light: 0xB3372B)
        }
    }
}

/// Eigenes Stundenkonto: Stand, Einträge und neuer Eintrag von Hand oder per Sprache.
struct OvertimeView: View {
    @Environment(APIClient.self) private var api
    @State private var overview: OvertimeOverview?
    @State private var error: String?
    @State private var form: OvertimeDraft?
    @State private var speaking = false
    /// Aus der Spracheingabe; das Formular öffnet sich, sobald das Sprachblatt zu ist
    @State private var spoken: OvertimeDraft?
    /// Überstunden als Freizeit nehmen: derselbe Antrag wie unter „Urlaub“
    @State private var timeOff: OvertimeDraft?
    @State private var requests: [LeaveRequest] = []
    @State private var opened: LeaveRef?
    @State private var question: JKQuestion?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            if let overview {
                Section {
                    OvertimeBalance(title: "Dein Stand", account: overview.account)
                    if api.leavePending != nil {
                        Button { timeOff = OvertimeDraft() } label: { Label("Als Freizeit nehmen", systemImage: "sun.max") }
                    }
                }
                .listRowBackground(Color.jkSurface)
                if !requests.isEmpty {
                    Section {
                        ForEach(requests) { r in
                            Button { opened = LeaveRef(id: r.id) } label: { LeaveRow(request: r) }.buttonStyle(.plain)
                        }
                    } header: { Text("Beantragte Freizeit") }
                    .listRowBackground(Color.jkSurface)
                }
                Section {
                    if overview.entries.isEmpty {
                        Text("Noch keine Einträge.").foregroundStyle(Color.jkMuted)
                    }
                    ForEach(overview.entries) { e in
                        if e.isEditable {
                            Button { form = OvertimeDraft(e) } label: { OvertimeRow(entry: e) }
                                .buttonStyle(.plain)
                                .swipeActions { Button("Löschen") { askDelete(e) }.tint(.red) }
                        } else {
                            OvertimeRow(entry: e)
                        }
                    }
                } footer: {
                    Text("Offene und abgelehnte Einträge kannst du antippen und ändern. Zum Löschen nach links wischen.")
                        .font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Überstunden")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button { speaking = true } label: {
                    Label("Sprechen", systemImage: "mic.fill")
                        .font(JKFont.medium(15))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background(Color.jkSurface2, in: Capsule())
                }
                .foregroundStyle(Color.jkText)
                Button("Eintragen") { form = OvertimeDraft() }.buttonStyle(JKPrimaryButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .jkReadableWidth()
            .background(.bar)
        }
        .sheet(item: $form, onDismiss: { Task { await load() } }) { draft in
            OvertimeFormView(draft: draft, balance: overview?.account.balance ?? 0) { await load() }
        }
        .sheet(isPresented: $speaking, onDismiss: {
            // Gesprochene Freizeit geht denselben Weg wie der Knopf „Als Freizeit nehmen“
            if spoken?.isTimeOff == true, api.leavePending != nil { timeOff = spoken } else { form = spoken }
            spoken = nil
        }) {
            OvertimeSpeechView { spoken = $0 }
        }
        .sheet(item: $timeOff) { d in
            LeaveFormView(kind: .ueberstunden, date: d.date, minutes: d.minutes) { await load() }
        }
        .sheet(item: $opened) { ref in LeaveDetailView(id: ref.id) { await load() } }
        .jkQuestion($question)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            overview = try await api.overtime()
            error = nil
            if api.leavePending != nil {
                requests = ((try? await api.leave(year: LeaveYearPicker.thisYear))?.requests ?? requests)
                    .filter { $0.kind == .ueberstunden && ($0.status == .offen || $0.cancelRequested) }
            }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func askDelete(_ e: OvertimeEntry) {
        question = JKQuestion(title: "Eintrag löschen?", message: e.deleteText, button: "Löschen") { delete(e) }
    }

    private func delete(_ e: OvertimeEntry) {
        Task {
            do { try await api.deleteOvertime(e.id) } catch { self.error = error.localizedDescription; return }
            await load()
        }
    }
}

extension OvertimeEntry {
    /// Woran man den Eintrag in der Rückfrage erkennt: Dauer, Tag, Kunde und Notiz
    var deleteText: String { "\(OvertimeText.duration(minutes)), \(OvertimeText.day(date))\(details.isEmpty ? "" : ", \(details)")" }
}

/// Großer Stand mit Hinweis auf offene Anträge
struct OvertimeBalance: View {
    let title: String
    let account: OvertimeAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            Text(OvertimeText.duration(account.balance)).font(JKFont.semibold(32, relativeTo: .largeTitle))
            if account.openOvertime > 0 {
                Text("\(OvertimeText.duration(account.openOvertime)) Überstunden warten auf Freigabe")
                    .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            if account.openTimeOff > 0 {
                Text("\(OvertimeText.duration(account.openTimeOff)) Freizeit beantragt")
                    .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Zeile auf dem Stundenkonto
struct OvertimeRow: View {
    let entry: OvertimeEntry
    var showsName = false

    private var title: String {
        switch entry.kind {
        case .ueberstunden: OvertimeText.signed(entry.minutes)
        case .freizeit: "Freizeit " + OvertimeText.signed(-entry.minutes)
        case .anfangsstand: "Anfangsstand " + OvertimeText.duration(entry.minutes)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsName { Text(entry.userName).font(JKFont.semibold(16)) }
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(showsName ? JKFont.medium(16) : JKFont.semibold(16))
                Spacer()
                if entry.kind != .anfangsstand {
                    Text(entry.isBooking ? "Gebucht" : entry.status.title)
                        .font(JKFont.medium(13)).foregroundStyle(entry.status.color)
                        .lineLimit(1).fixedSize()
                }
            }
            Text(OvertimeText.day(entry.date)).font(JKFont.light(14))
            if !entry.details.isEmpty {
                Text(entry.details).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            if entry.isBooking {
                Text("Eingetragen von \(entry.createdByName)").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
            if let reason = entry.rejectReason {
                Text("Grund: \(reason)").font(JKFont.light(14)).foregroundStyle(OvertimeStatus.abgelehnt.color)
            }
        }
        .foregroundStyle(Color.jkText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Inhalt des Formulars: neu, zum Ändern oder aus der Spracheingabe
struct OvertimeDraft: Identifiable {
    let id = UUID()
    var entryId: String?
    var isTimeOff = false
    var date = Date()
    var minutes = 0
    var customer = ""
    var kundnr: Int?
    var note = ""
    /// Gesprochener Satz, damit man ihn mit dem Formular vergleichen kann
    var heard: String?

    init() {}

    init(_ e: OvertimeEntry) {
        entryId = e.id
        isTimeOff = e.kind == .freizeit
        date = ISODate.parseDay(e.date) ?? Date()
        minutes = e.minutes
        customer = e.customerName ?? ""
        kundnr = e.hiwKundnr
        note = e.note ?? ""
    }

    init(spoken text: String) {
        let s = SpokenOvertime.parse(text)
        isTimeOff = s.isTimeOff
        date = s.date
        minutes = s.minutes ?? 0
        customer = s.customer ?? ""
        note = s.note
        heard = text
    }

    var input: OvertimeInput {
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let name = isTimeOff ? nil : clean(customer)
        return OvertimeInput(id: entryId == nil ? id.uuidString : nil, kind: isTimeOff ? .freizeit : .ueberstunden, date: ISODate.day(date), minutes: minutes,
                             customerName: name, hiwKundnr: name == nil ? nil : kundnr, note: clean(note))
    }
}

/// Dauer in Viertelstunden wählen, mit Knöpfen für häufige Werte
struct DurationPicker: View {
    @Binding var minutes: Int
    var presets = [30, 60, 90, 120, 180]
    var range = 0...1440

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                step("minus", -15, "15 Minuten weniger").disabled(minutes <= range.lowerBound)
                Spacer()
                Text(minutes > 0 ? OvertimeText.duration(minutes) : "Wählen")
                    .font(JKFont.semibold(24, relativeTo: .title2))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                step("plus", 15, "15 Minuten mehr").disabled(minutes >= range.upperBound)
            }
            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { m in
                    Button { minutes = m } label: {
                        Text(label(m))
                            .font(JKFont.medium(14))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(minutes == m ? Color(hex: 0x1C74B3) : Color.jkSurface2, in: Capsule())
                            .foregroundStyle(minutes == m ? Color.white : Color.jkText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(OvertimeText.duration(m))
                    .accessibilityAddTraits(minutes == m ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func label(_ m: Int) -> String {
        switch m {
        case 30: "½ h"
        case 90: "1½ h"
        default: "\(m / 60) h"
        }
    }

    private func step(_ icon: String, _ by: Int, _ name: String) -> some View {
        Button { minutes = min(range.upperBound, max(range.lowerBound, minutes + by)) } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 48, height: 48)
                .background(Color.jkSurface2, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// Überstunden eintragen oder Freizeit beantragen. Pflicht sind nur Datum und Dauer.
struct OvertimeFormView: View {
    let balance: Int
    let onSaved: () async -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var draft: OvertimeDraft
    @State private var pickingCustomer = false
    @State private var saving = false
    @State private var error: String?

    init(draft: OvertimeDraft, balance: Int, onSaved: @escaping () async -> Void) {
        self.balance = balance
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let heard = draft.heard {
                    Section {
                        Text("Verstanden: „\(heard)“. Bitte kurz prüfen.").font(JKFont.light(14)).foregroundStyle(Color.jkBlue)
                        if draft.minutes == 0 {
                            Text("Die Dauer habe ich nicht verstanden. Bitte wähle sie unten aus.").foregroundStyle(.orange)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                // Neue Freizeit wird unter „Urlaub“ beantragt; nur ältere App-Server kennen das noch nicht
                if draft.entryId == nil && api.leavePending == nil {
                    Section {
                        Picker("Art", selection: $draft.isTimeOff) {
                            Text("Überstunden").tag(false)
                            Text("Freizeit").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if draft.isTimeOff {
                        DatePicker("Datum", selection: $draft.date, displayedComponents: .date)
                    } else {
                        DatePicker("Datum", selection: $draft.date, in: ...Date(), displayedComponents: .date)
                    }
                    DurationPicker(minutes: $draft.minutes, presets: draft.isTimeOff ? [60, 120, 240, 360, 480] : [30, 60, 90, 120, 180])
                } footer: {
                    if draft.isTimeOff { Text("Dein Stand: \(OvertimeText.duration(balance))").font(JKFont.light(13)) }
                }
                .listRowBackground(Color.jkSurface)
                if !draft.isTimeOff {
                    Section {
                        TextField("Name", text: Binding(get: { draft.customer }, set: {
                            // Von Hand geändert: gehört nicht mehr sicher zum gewählten HIW-Kunden
                            if $0 != draft.customer { draft.kundnr = nil }
                            draft.customer = $0
                        }))
                        if let nr = draft.kundnr {
                            Text(verbatim: "HIW-Kunde \(nr)").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                        }
                        Button { pickingCustomer = true } label: {
                            Label("Kunde aus HIW wählen", systemImage: "person.crop.circle.badge.plus")
                        }
                    } header: { Text("Kunde (freiwillig)") }
                    .listRowBackground(Color.jkSurface)
                }
                Section {
                    TextField(draft.isTimeOff ? "z. B. ab Mittag frei" : "z. B. Montage fertiggestellt", text: $draft.note, axis: .vertical)
                        .lineLimit(2...5)
                } header: { Text(draft.isTimeOff ? "Bemerkung (freiwillig)" : "Tätigkeit (freiwillig)") }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .jkDiscardGuard([draft.isTimeOff, draft.date, draft.minutes, draft.customer, draft.kundnr, draft.note], dirty: draft.heard != nil)
            .navigationTitle(draft.entryId != nil ? "Ändern" : draft.isTimeOff ? "Freizeit" : "Eintragen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { Task { await save() } }.disabled(draft.minutes == 0 || saving)
                }
            }
            .sheet(isPresented: $pickingCustomer) {
                HiwCustomerPicker { c in
                    draft.customer = c.name
                    draft.kundnr = c.kundnr
                }
            }
            .onChange(of: draft.isTimeOff) { _, timeOff in
                if !timeOff, draft.date > Date() { draft.date = Date() }
            }
            .task { await matchSpokenCustomer() }
        }
    }

    /// Gesprochenen Kundennamen in HIW suchen; nur bei genau einem Treffer übernehmen.
    private func matchSpokenCustomer() async {
        guard draft.heard != nil, draft.kundnr == nil, !draft.customer.isEmpty else { return }
        let spoken = draft.customer
        guard let hits = try? await api.hiwCustomers(matching: SpokenOvertime.searchTerm(for: spoken)),
              hits.count == 1, draft.customer == spoken else { return }
        draft.customer = hits[0].name
        draft.kundnr = hits[0].kundnr
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await api.saveOvertime(draft.input, id: draft.entryId)
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Spracheingabe: sprechen (oder tippen), dann ins Formular übernehmen
struct OvertimeSpeechView: View {
    let onTake: (OvertimeDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var speech = SpeechInput()

    private var said: String { speech.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Button { speech.toggle() } label: {
                        Image(systemName: speech.isListening ? "stop.fill" : "mic.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.white)
                            .frame(width: 104, height: 104)
                            .background(Color(hex: 0x1C74B3), in: Circle())
                            .overlay(Circle().stroke(Color.jkBlue.opacity(speech.isListening ? 0.4 : 0), lineWidth: 12).padding(-10))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 20)
                    .accessibilityLabel(speech.isListening ? "Aufnahme beenden" : "Aufnahme starten")
                    Text(speech.isListening ? "Ich höre zu. Zum Beenden antippen." : "Antippen und lossprechen.")
                    if let e = speech.errorMessage {
                        Text(e).foregroundStyle(.orange).multilineTextAlignment(.center)
                    }
                    TextField("Hier erscheint, was du sagst", text: $speech.text, axis: .vertical)
                        .lineLimit(3...6)
                        .jkInputField()
                    Button("Übernehmen") {
                        onTake(OvertimeDraft(spoken: said))
                        dismiss()
                    }
                    .buttonStyle(JKPrimaryButtonStyle())
                    .disabled(said.isEmpty)
                    .opacity(said.isEmpty ? 0.5 : 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Zum Beispiel").font(JKFont.semibold(14))
                        Text("„Heute zweieinhalb Stunden bei Familie Beispiel, Lautsprecher eingebaut“")
                        Text("„Gestern 45 Minuten“")
                        Text("„Übermorgen vier Stunden Freizeit“")
                    }
                    .font(JKFont.light(14))
                    .foregroundStyle(Color.jkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .navigationTitle("Spracheingabe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
            .onDisappear { speech.cancel() }
        }
    }
}
