import SwiftUI

/// Gemeinsamer Firmenkalender. Die Termine kommen aus dem Google-Kalender, den auch HIW abgleicht:
/// Was hier angelegt wird, landet nach wenigen Minuten auch in HIW (und umgekehrt).
struct CalendarView: View {
    @Environment(APIClient.self) private var api
    @State private var events: [CalendarEvent] = []
    @State private var error: String?
    @State private var showNew = false
    @State private var editing: CalendarEvent?
    @State private var deleting: CalendarEvent?
    @State private var loaded = false

    private struct Day: Identifiable {
        let day: Date
        let events: [CalendarEvent]
        var id: Date { day }
    }

    private var days: [Day] {
        let cal = Calendar.current
        return Dictionary(grouping: events) { cal.startOfDay(for: $0.start) }
            .map { Day(day: $0.key, events: $0.value.sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }) }
            .sorted { $0.day < $1.day }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    ContentUnavailableView("Kalender", systemImage: "calendar", description: Text(error))
                        .listRowBackground(Color.clear)
                }
                ForEach(days) { group in
                    Section {
                        ForEach(group.events) { e in
                            Button { if e.editable { editing = e } } label: { EventRow(event: e) }
                                .buttonStyle(.plain)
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
                if loaded && events.isEmpty && error == nil {
                    ContentUnavailableView("Keine Termine", systemImage: "calendar",
                                           description: Text("In den nächsten zwei Monaten steht nichts im Kalender."))
                }
            }
            .jkReadableWidth()
            .jkScreen()
            .navigationTitle("Kalender")
            .jkLogoToolbar()
            .toolbar {
                if error == nil {
                    Button { showNew = true } label: { Image(systemName: "plus") }.accessibilityLabel("Neuer Termin")
                }
            }
            .sheet(isPresented: $showNew) {
                EventFormView(event: nil) { input in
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
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        do { events = try await api.events(); error = nil } catch { self.error = error.localizedDescription }
        loaded = true
    }

    private func delete(_ e: CalendarEvent) async {
        do {
            try await api.deleteEvent(e.id)
            events.removeAll { $0.id == e.id }
        } catch { self.error = error.localizedDescription }
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Heute" }
        if cal.isDateInTomorrow(day) { return "Morgen" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "de_DE")))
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
            .frame(width: 64, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(Color.jkBlue).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(JKFont.medium(15))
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
            }
            Spacer(minLength: 0)
            if let nr = event.hiwNr {
                Text("HIW \(nr)")
                    .font(JKFont.medium(11))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().stroke(Color.jkMuted.opacity(0.5)))
                    .foregroundStyle(Color.jkMuted)
                    .accessibilityLabel("HIW-Termin \(nr)")
            }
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

    init(event: CalendarEvent?, onSave: @escaping (EventInput) async throws -> Void) {
        self.event = event
        self.onSave = onSave
        if let e = event {
            _title = State(initialValue: e.title)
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
                    TextField("Titel, z. B. Montage TV-Lift", text: $title)
                    TextField("Ort", text: $location)
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    Toggle("Ganztägig", isOn: $allDay)
                    DatePicker("Beginn", selection: $start, displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                    DatePicker("Ende", selection: $end, in: start..., displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                }
                .listRowBackground(Color.jkSurface)
                Section("Notiz") {
                    TextField("Optional", text: $notes, axis: .vertical).lineLimit(2...6)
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
            .navigationTitle(event == nil ? "Neuer Termin" : "Bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: start) { old, new in
                // Ende mitschieben, damit die Dauer gleich bleibt
                end = end.addingTimeInterval(new.timeIntervalSince(old))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        let trimmedLocation = location.trimmingCharacters(in: .whitespaces)
                        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        let input = EventInput(title: title.trimmingCharacters(in: .whitespaces), start: start, end: end,
                                               allDay: allDay,
                                               location: trimmedLocation.isEmpty ? nil : trimmedLocation,
                                               description: trimmedNotes.isEmpty ? nil : trimmedNotes)
                        saving = true
                        Task {
                            do { try await onSave(input); dismiss() } catch { self.error = error.localizedDescription }
                            saving = false
                        }
                    }
                    .disabled(!valid || saving)
                }
            }
        }
    }
}
