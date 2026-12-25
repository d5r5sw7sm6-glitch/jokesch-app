import Foundation
import Observation

enum NoteStep: Int, CaseIterable, Identifiable {
    case customer, time, works, products, check
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .customer: "Kunde"
        case .time: "Zeit"
        case .works: "Arbeiten"
        case .products: "Produkte"
        case .check: "Abgleich"
        }
    }
    var next: NoteStep? { NoteStep(rawValue: rawValue + 1) }
    var previous: NoteStep? { NoteStep(rawValue: rawValue - 1) }
}

/// Ein Lieferschein in Bearbeitung: Speichern auf dem Gerät und dem Server, Nummer, Abschluss und Versand
@MainActor
@Observable
final class DeliveryNoteModel {
    var note: DeliveryNote
    var step: NoteStep
    private(set) var users: [AppUser] = []
    private(set) var projects: [Project] = []
    private(set) var info: DeliveryNoteInfo?
    /// PDF liegt auf dem Server, der Lieferschein ist dort gesperrt
    private(set) var finished: DeliveryNoteRow?
    var message: String?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let store = DeliveryNoteStore.shared
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var lastSaved: DeliveryNote

    init(_ note: DeliveryNote, api: APIClient) {
        self.note = note
        self.api = api
        lastSaved = note
        step = note.closing != nil ? .check : note.customer.isEmpty ? .customer : note.hasContent ? .works : .time
    }

    var isLocked: Bool { note.closing != nil }

    func load() async {
        async let users = api.users()
        async let projects = api.projects()
        async let info = api.deliveryNoteInfo()
        self.users = ((try? await users) ?? []).filter(\.active)
        self.projects = ((try? await projects) ?? []).filter { !$0.archived && $0.folder != nil }
        self.info = try? await info
        if note.projectId == nil, note.closing == nil { suggestProject() }
    }

    /// Genau ein aktives Projekt für diesen Kunden: als Ablageort vorschlagen
    private func suggestProject() {
        let name = note.customer.name.lowercased()
        let matches = projects.filter { $0.customerName.lowercased() == name }
        if matches.count == 1 { note.projectId = matches[0].id }
    }

    // MARK: Speichern

    /// Nach jeder Änderung: sofort auf dem iPad, kurz darauf auf dem Server
    func changed() {
        guard finished == nil, note.content != lastSaved.content, !note.customer.isEmpty else { return }
        note.updatedAt = Date()
        lastSaved = note
        store.save(note)
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // Ohne Netz bleibt der Stand auf dem iPad und geht beim nächsten Öffnen mit
            try? await push()
        }
    }

    private func push() async throws {
        let current = note
        try await api.saveDeliveryNote(current)
        store.markSynced(current)
    }

    func close() {
        changed()
        guard finished == nil, !note.customer.isEmpty else { return }
        pushTask?.cancel()
        Task { try? await push() }
    }

    /// Nummer vom Server holen, damit sie schon auf dem Blatt steht, das der Kunde unterschreibt
    func ensureNumber() async {
        guard note.number == nil, finished == nil else { return }
        message = nil
        do {
            changed()
            pushTask?.cancel()
            try await push()
            note.number = try await api.deliveryNoteNumber(note.id)
            changed()
        } catch {
            message = "Die Lieferscheinnummer fehlt noch: \(error.localizedDescription)"
        }
    }

    func pdf() -> Data? {
        guard let info else { return nil }
        return DeliveryNotePDF(note: note, company: info.company).data()
    }

    // MARK: Abschluss

    func sign(_ closing: NoteClosing) {
        note.closing = closing
        changed()
    }

    /// Solange nichts auf dem Server liegt, lässt sich die Unterschrift noch verwerfen
    func reopen() {
        guard finished == nil else { return }
        note.closing = nil
        changed()
    }

    /// PDF auf dem Server ablegen (nur beim ersten Mal) und verschicken
    func deliver(_ send: DeliveryNoteSend?) async throws -> DeliveryNoteSent? {
        if finished == nil {
            guard let pdf = pdf() else { throw APIError.http(0, "Die Firmenangaben für das PDF fehlen noch. Bitte mit dem Internet verbinden.") }
            pushTask?.cancel()
            do { try await push() } catch APIError.http(409, _) {
                // Beim letzten Versuch schon abgelegt, nur die Antwort ging verloren
            }
            finished = try await api.finishDeliveryNote(note.id, pdf: pdf, signedBy: note.closing?.signedBy, projectId: note.projectId)
            store.remove(note.id)
            NoteMemory.remember(note)
        }
        guard let send else { return nil }
        return try await api.sendDeliveryNote(note.id, send)
    }

    // MARK: Zeiten

    /// Zeilen der Zeitliste: aus dem Termin, schon eingetragene, zuletzt eingesetzte und man selbst
    func crew(extra: [String], me: String?) -> [NotePerson] {
        let all = users.map { NotePerson(id: $0.id, name: $0.displayName, isHelper: NoteMemory.helpers.contains($0.id)) }
        let suggested = all.filter { p in note.suggestedNames.contains { $0.localizedCaseInsensitiveContains(p.name) } }
        let recent = NoteMemory.crew.prefix(6).compactMap { id in all.first { $0.id == id } }
        var result: [NotePerson] = []
        func add(_ p: NotePerson) { if !result.contains(where: { $0.id == p.id }) { result.append(p) } }
        (suggested + all.filter { $0.id == me } + recent + (all.count <= 6 ? all : [])).forEach(add)
        note.people.forEach(add)
        all.filter { extra.contains($0.id) }.forEach(add)
        return result.map { p in note.person(p.id) ?? p }
    }

    func others(than crew: [NotePerson]) -> [NotePerson] {
        users.filter { u in !crew.contains { $0.id == u.id } }
            .map { NotePerson(id: $0.id, name: $0.displayName, isHelper: NoteMemory.helpers.contains($0.id)) }
    }

    /// Person mit der Zeit des Termins eintragen
    func addTime(for person: NotePerson, day: Int) {
        if note.person(person.id) == nil { note.people.append(person) }
        guard note.days.indices.contains(day), note.days[day].spans(of: person.id).isEmpty else { return }
        note.days[day].set([note.appointment ?? .standard], for: person.id)
    }

    func setHelper(_ helper: Bool, _ id: String) {
        guard let i = note.people.firstIndex(where: { $0.id == id }) else { return }
        note.people[i].isHelper = helper
        guard !id.hasPrefix("gast-") else { return }
        var all = NoteMemory.helpers
        if helper { all.insert(id) } else { all.remove(id) }
        NoteMemory.helpers = all
    }

    /// Nächsten Tag mit denselben Zeiten anlegen
    func addDay(copying day: Int) -> Int {
        var copy = note.days[day]
        copy.id = UUID().uuidString
        let last = note.days.map(\.dateValue).max() ?? Date()
        copy.date = ISODate.day(Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last)
        note.days.append(copy)
        return note.days.count - 1
    }
}
