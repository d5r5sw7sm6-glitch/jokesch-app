import SwiftUI

/// Mehr › Privater Kalender: Welche Termine von diesem iPhone sollen als „Termin privat“ im Firmenkalender stehen?
struct PrivateCalendarView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.scenePhase) private var scenePhase
    @State private var calendars: [DeviceCalendar] = []
    @State private var events: [DeviceEvent] = []
    @State private var status: PrivateCalendarStatus?
    @State private var access = false
    @State private var error: String?
    @State private var confirmStop = false
    @State private var stopping = false
    private var center: PrivateCalendar { .shared }

    private var settings: PrivateCalendar.Settings? { center.settings }
    private var on: Bool { settings?.choices.isEmpty == false }
    /// Ein anderes Gerät überträgt gerade
    private var other: String? {
        guard let status, let device = status.device, device.lowercased() != settings?.device.lowercased() else { return nil }
        return status.deviceName
    }

    var body: some View {
        List {
            Section {
                Text("Im Firmenkalender und in HIW steht nur „Termin privat“ mit der Uhrzeit. Titel, Ort und Notizen bleiben auf diesem iPhone.")
                    .font(JKFont.light(14))
                if let message = error ?? center.error {
                    Text(message).font(JKFont.light(14)).foregroundStyle(.red)
                }
            }
            .listRowBackground(Color.jkSurface)
            if let other {
                Section {
                    Text("Zurzeit überträgt ein anderes Gerät („\(other)“). Wählst du hier Kalender aus, übernimmt dieses Gerät.")
                        .font(JKFont.light(14))
                }
                .listRowBackground(Color.jkSurface)
            }
            if access { choices } else { permission }
            if on || status?.device != nil { state }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Privater Kalender")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await center.sync(force: true); await load() }
        .onChange(of: settings) { Task { await load() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await load() } } }
        .confirmationDialog("Nichts mehr blocken?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Ausschalten", role: .destructive) { Task { await stop() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Alle Einträge „Termin privat“ von dir verschwinden aus dem Firmenkalender.")
        }
    }

    // MARK: Abschnitte

    private var permission: some View {
        Section {
            if center.denied {
                Text("Die App darf deinen Kalender nicht lesen. Erlaube in den Einstellungen unter „Kalender“ den vollen Zugriff.")
                    .font(JKFont.light(14))
                Button("Einstellungen öffnen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            } else {
                Button("Kalender auf diesem iPhone anzeigen") {
                    Task { _ = await center.requestAccess(); await load() }
                }
            }
        }
        .listRowBackground(Color.jkSurface)
    }

    @ViewBuilder private var choices: some View {
        Section {
            ForEach(calendars) { c in
                Picker(selection: Binding(get: { center.mode(of: c) }, set: { center.setMode($0, of: c) })) {
                    Text("Nicht blocken").tag(PrivateCalendar.Mode?.none)
                    Text("Alle Termine").tag(PrivateCalendar.Mode?.some(.alle))
                    Text("Einzelne Termine").tag(PrivateCalendar.Mode?.some(.einzeln))
                } label: {
                    HStack(spacing: 10) {
                        Circle().fill(c.color).frame(width: 10, height: 10).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.title)
                            if !c.account.isEmpty { Text(c.account).font(JKFont.light(13)).foregroundStyle(Color.jkMuted) }
                        }
                    }
                }
                .pickerStyle(.menu)
                if center.mode(of: c) == .einzeln {
                    NavigationLink { PrivateEventPicker(calendar: c) } label: {
                        LabeledContent("Termine auswählen") { Text(pickedText(c)) }
                    }
                    .padding(.leading, 20)
                }
            }
            ForEach(center.missing(from: calendars), id: \.id) { c in
                HStack {
                    Text("\(c.title) (nicht mehr da)").foregroundStyle(Color.jkMuted)
                    Spacer()
                    Button("Entfernen") { center.remove(c) }.buttonStyle(.borderless)
                }
            }
            if calendars.isEmpty { Text("Auf diesem iPhone sind keine Kalender eingerichtet.").foregroundStyle(Color.jkMuted) }
        } header: {
            header("Kalender auf diesem iPhone")
        } footer: {
            Text("„Einzelne Termine“ passt für gemeinsame Kalender wie „Family“: Es blockt nur, was du antippst. Den Firmenkalender selbst bitte nicht auswählen.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
        if settings?.choices.contains(where: { $0.mode == .alle }) == true {
            Section {
                Toggle("Ganztägige Termine auch blocken", isOn: Binding(get: { settings?.allDay ?? false }, set: { center.setAllDay($0) }))
            } footer: {
                Text("Gilt bei „Alle Termine“. Oft stehen Geburtstage und Erinnerungen ganztägig im Kalender. Als „frei“ eingetragene Termine blocken dort nie.")
                    .font(JKFont.light(13))
            }
            .listRowBackground(Color.jkSurface)
        }
    }

    private var state: some View {
        Section {
            LabeledContent("Geblockte Zeiten") { Text("\(status?.count ?? 0)") }
            if let last = settings?.lastSync {
                LabeledContent("Zuletzt übertragen") {
                    Text("\(last.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute().locale(JKDate.de))) Uhr")
                }
            }
            if on {
                Button(center.syncing ? "Wird übertragen …" : "Jetzt übertragen") {
                    Task { await center.sync(force: true); await load() }
                }
                .disabled(center.syncing)
            }
            Button("Ausschalten", role: .destructive) { confirmStop = true }.disabled(stopping)
        } footer: {
            Text("Geblockt werden die nächsten \(PrivateCalendar.days) Tage. Änderungen überträgt die App beim Öffnen und im Hintergrund, wann iOS es zulässt. Das kann einige Stunden dauern. Beendest du die App ganz, geht es erst beim nächsten Öffnen weiter.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private func header(_ text: String) -> some View {
        Text(text).font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
    }

    private func pickedText(_ c: DeviceCalendar) -> String {
        let picked = settings?.picked ?? []
        let count = Set(events.filter { $0.calendarId == c.id && picked.contains($0.key) }.map(\.key)).count
        return count == 0 ? "keiner" : "\(count)"
    }

    // MARK: Laden

    private func load() async {
        access = center.hasAccess
        if access {
            calendars = center.calendars()
            events = await center.events(in: Set((settings?.choices ?? []).filter { $0.mode == .einzeln }.map(\.id)))
        }
        do {
            status = try await api.privateCalendarStatus()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func stop() async {
        stopping = true
        defer { stopping = false }
        do {
            try await center.stop(api)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Termine eines gemeinsamen Kalenders einzeln antippen; Serien stehen einmal da und gelten ganz
struct PrivateEventPicker: View {
    let calendar: DeviceCalendar
    @State private var events: [DeviceEvent] = []
    @State private var loaded = false
    private var center: PrivateCalendar { .shared }

    var body: some View {
        List {
            Section {
                ForEach(events) { e in
                    let picked = center.settings?.picked.contains(e.key) == true
                    Button { center.toggle(e) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(picked ? Color.jkBlue : Color.jkMuted)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title.isEmpty ? "(ohne Titel)" : e.title).foregroundStyle(Color.jkText)
                                Text(when(e)).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
            } footer: {
                if !events.isEmpty {
                    Text("Tippe an, was dich betrifft. Neue Termine in diesem Kalender blocken erst, wenn du sie hier auswählst.")
                        .font(JKFont.light(13))
                }
            }
            .listRowBackground(Color.jkSurface)
        }
        .overlay {
            if loaded && events.isEmpty {
                ContentUnavailableView("Keine Termine", systemImage: "calendar",
                                       description: Text("In den nächsten \(PrivateCalendar.days) Tagen steht in „\(calendar.title)“ nichts."))
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle(calendar.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        var seen = Set<String>()
        events = await center.events(in: [calendar.id]).filter { seen.insert($0.key).inserted }
        loaded = true
    }

    private func when(_ e: DeviceEvent) -> String {
        let day = e.start.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).locale(JKDate.de))
        let time = e.allDay ? "ganztägig" : "\(JKDate.time(e.start)) bis \(JKDate.time(e.end)) Uhr"
        return "\(day), \(time)" + (e.repeats ? ", ganze Serie" : "")
    }
}
