import SwiftUI

/// Volltextsuche im Kalender: Kunde, Stichwort oder Terminüberschrift, auch in vergangenen Terminen
struct EventSearchView: View {
    var onEdit: (CalendarEvent) -> Void
    var onDelete: (CalendarEvent) -> Void
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [CalendarEvent] = []
    /// Suchtext, zu dem `results` gehört
    @State private var found = ""
    @State private var searching = false
    @State private var error: String?
    @State private var showing: CalendarEvent?
    @FocusState private var focused: Bool

    private struct Day: Identifiable {
        let id: Date
        var events: [CalendarEvent]
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section { searchField }
                    .listRowBackground(Color.jkSurface)
                if trimmed.count < 2 {
                    Text("Kunde, Stichwort oder Terminüberschrift eingeben. Mehrere Wörter grenzen ein. Gesucht wird zwei Jahre zurück und ein Jahr voraus.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else if let error {
                    Text(error).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else if results.isEmpty && !searching && found == trimmed {
                    Text("Kein Termin gefunden.")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                } else {
                    let now = Date()
                    days(results.filter { $0.end > now }, past: false)
                    days(results.filter { $0.end <= now }, past: true)
                }
            }
            .overlay { if searching && results.isEmpty { ProgressView() } }
            .font(JKFont.regular(16))
            .jkReadableWidth()
            .jkScreen()
            .navigationTitle("Termine suchen")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
            .task(id: trimmed) { await search() }
            .onAppear { focused = true }
            .sheet(item: $showing) { e in
                EventDetailView(event: e,
                                onEdit: e.editable ? { showing = nil; onEdit(e) } : nil,
                                onDelete: e.editable ? { showing = nil; onDelete(e) } : nil)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    /// Treffer nach Tagen in der Reihenfolge des Servers, vor den vergangenen steht eine Überschrift
    @ViewBuilder private func days(_ events: [CalendarEvent], past: Bool) -> some View {
        let groups = grouped(events)
        ForEach(groups) { group in
            Section {
                ForEach(group.events) { e in
                    EventRow(event: e)
                        .opacity(past ? 0.7 : 1)
                        .onTapGesture { focused = false; showing = e }
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    if past && group.id == groups.first?.id {
                        Text("Vergangene Termine").font(JKFont.semibold(15)).foregroundStyle(Color.jkMuted)
                    }
                    Text(group.id.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(JKDate.de)))
                        .font(JKFont.semibold(14)).foregroundStyle(past ? Color.jkMuted : Color.jkBlue)
                }
            }
            .listRowBackground(Color.jkSurface)
        }
    }

    private func grouped(_ events: [CalendarEvent]) -> [Day] {
        var out: [Day] = []
        for e in events {
            let day = Calendar.jk.startOfDay(for: e.start)
            if out.last?.id == day { out[out.count - 1].events.append(e) } else { out.append(Day(id: day, events: [e])) }
        }
        return out
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.jkMuted)
            TextField("Kunde, Stichwort oder Titel", text: $query)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.jkMuted) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Suche löschen")
            }
        }
    }

    private func search() async {
        let text = trimmed
        guard text.count >= 2 else { results = []; found = ""; error = nil; searching = false; return }
        searching = true
        // erst suchen, wenn kurz nicht getippt wurde
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        do {
            let hits = try await api.searchEvents(text)
            guard !Task.isCancelled else { return }
            results = hits
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            self.error = error.localizedDescription
        }
        found = text
        searching = false
    }
}
