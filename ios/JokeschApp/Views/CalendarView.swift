import SwiftUI

struct CalendarView: View {
    @Environment(APIClient.self) private var api
    @State private var events: [CalendarEvent] = []
    @State private var error: String?
    @State private var showNew = false

    private struct Day: Identifiable {
        let day: Date
        let events: [CalendarEvent]
        var id: Date { day }
    }

    private var days: [Day] {
        let cal = Calendar.current
        return Dictionary(grouping: events) { cal.startOfDay(for: $0.start) }
            .map { Day(day: $0.key, events: $0.value.sorted { $0.start < $1.start }) }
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
                        ForEach(group.events) { EventRow(event: $0) }
                    } header: {
                        Text(dayTitle(group.day)).font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
                    }
                    .listRowBackground(Color.jkSurface)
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
                NewEventView { e in
                    try await api.addEvent(e)
                    await load()
                }
            }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        do { events = try await api.events(); error = nil } catch { self.error = error.localizedDescription }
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
                Text(event.start, format: .dateTime.hour().minute()).font(JKFont.medium(14))
                Text(event.end, format: .dateTime.hour().minute()).font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
            }
            .frame(width: 52, alignment: .trailing)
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
            }
        }
        .padding(.vertical, 4)
    }
}

struct NewEventView: View {
    let onSave: (CalendarEvent) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var location = ""
    @State private var start = Calendar.current.date(bySetting: .minute, value: 0, of: Date().addingTimeInterval(3600)) ?? Date()
    @State private var durationHours = 1.0
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titel, z. B. Montage TV-Lift", text: $title)
                    TextField("Ort", text: $location)
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    DatePicker("Beginn", selection: $start)
                    Stepper("Dauer: \(durationHours.formatted()) Std.", value: $durationHours, in: 0.5...12, step: 0.5)
                }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Neuer Termin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        let e = CalendarEvent(id: UUID().uuidString, title: title, start: start,
                                              end: start.addingTimeInterval(durationHours * 3600),
                                              location: location.isEmpty ? nil : location, projectName: nil, attendees: [])
                        Task {
                            do { try await onSave(e); dismiss() } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
