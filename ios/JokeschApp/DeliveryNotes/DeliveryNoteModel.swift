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
    private(set) var suggestions = NoteMemory.suggestions
    /// Offene Aufträge des Kunden aus HIW, der gewählte zuerst
    private(set) var orders: [HiwOrder] = []
    private(set) var ordersLoading = false
    private(set) var ordersError: String?
    /// false: Was schon auf anderen Lieferscheinen steht, ließ sich nicht laden
    private(set) var deliveriesKnown = true
    private var allDeliveries: [OrderDelivery] = []

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let store = DeliveryNoteStore.shared
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var lastSaved: DeliveryNote
    /// Wer ihn ausfüllt, auch wenn die Anmeldung währenddessen abläuft
    @ObservationIgnored private let owner = DeliveryNoteStore.shared.owner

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
        async let suggestions = api.deliveryNoteSuggestions()
        self.users = ((try? await users) ?? []).filter(\.active)
        self.projects = ((try? await projects) ?? []).filter { !$0.archived && $0.folder != nil }
        self.info = try? await info
        if let new = try? await suggestions {
            self.suggestions = new
            NoteMemory.suggestions = new
        }
        if note.projectId == nil, note.closing == nil { suggestProject() }
    }

    /// Genau ein aktives Projekt für diesen Kunden: als Ablageort vorschlagen
    private func suggestProject() {
        let name = note.customer.name.lowercased()
        let matches = projects.filter { $0.customerName.lowercased() == name }
        if matches.count == 1 { note.projectId = matches[0].id }
    }

    // MARK: Speichern

    /// Nach jeder Änderung: sofort auf dem Gerät, kurz darauf auf dem Server
    func changed() {
        guard finished == nil, note.content != lastSaved.content, !note.customer.isEmpty else { return }
        note.updatedAt = Date()
        lastSaved = note
        store.save(note, owner: owner)
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // Ohne Netz bleibt der Stand auf dem Gerät und geht später mit (`DeliveryNoteStore.sync`)
            try? await push()
        }
    }

    private func push() async throws {
        guard store.owner == owner else { throw APIError.notSignedIn }
        let current = note
        store.markSynced(current, version: try await api.saveDeliveryNote(current))
    }

    func close() {
        changed()
        // Nur angesehen: nichts senden, sonst ginge neuerer Inhalt von einem anderen Gerät verloren
        guard finished == nil, !note.customer.isEmpty, store.entries[note.id]?.synced != true else { return }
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

    // MARK: Aufträge aus HIW

    func loadOrders() async {
        let kundnr = note.customer.hiwNr, wanted = note.orderNr
        ordersError = nil
        guard kundnr != nil || wanted != nil else {
            orders = []
            return
        }
        ordersLoading = true
        defer { ordersLoading = false }
        do {
            var found: [HiwOrder] = []
            if let kundnr { found = try await api.hiwOrders(of: kundnr).orders }
            if let wanted {
                if !found.contains(where: { $0.auftragsnr == wanted }) {
                    found += try await api.hiwOrders(matching: String(wanted)).orders.filter { $0.auftragsnr == wanted }
                }
                found = found.filter { $0.auftragsnr == wanted } + found.filter { $0.auftragsnr != wanted }
            }
            var known: [OrderDelivery]? = []
            if !found.isEmpty { known = try? await api.orderDeliveries(found.prefix(50).map(\.auftragsnr)) }
            guard !Task.isCancelled else { return }
            allDeliveries = known ?? []
            deliveriesKnown = known != nil
            orders = found
        } catch {
            guard !Task.isCancelled else { return }
            orders = []
            ordersError = error.localizedDescription
        }
    }

    /// Der gewählte Auftrag, sonst der einzige aktuelle: lässt sich mit einem Tipp ganz übernehmen
    var mainOrder: HiwOrder? {
        if let nr = note.orderNr, let o = orders.first(where: { $0.auftragsnr == nr }) { return o }
        let recent = orders.filter(\.isRecent)
        return recent.count == 1 ? recent[0] : nil
    }

    /// Lieferscheine, auf denen die Position schon steht, ohne diesen
    func deliveries(of ref: NoteOrderRef) -> [OrderDelivery] { allDeliveries.filter { $0.ref == ref && $0.noteId != note.id } }

    func amountHere(_ ref: NoteOrderRef) -> Double { note.products.filter { $0.order == ref }.reduce(0) { $0 + $1.amount } }

    /// Pauschalen und Arbeitszeit stehen bei den Arbeiten, ohne Menge
    func isInWorks(_ ref: NoteOrderRef) -> Bool { note.works.contains { $0.order == ref } }

    /// Noch zu liefernde Menge. HIW zieht nur ab, was das Büro dort schon gebucht hat; was darüber hinaus auf
    /// Lieferscheinen der App steht, kommt deshalb hier noch weg.
    func openAmount(_ order: HiwOrder, _ item: HiwOrder.Item) -> Double {
        let open = item.menge ?? 0
        let ref = NoteOrderRef(auftragsnr: order.auftragsnr, pos: item.pos)
        let booked = max(0, (item.bestellt ?? open) - open)
        let delivered = deliveries(of: ref).reduce(0) { $0 + $1.menge }
        let rest = open - max(0, delivered - booked) - amountHere(ref)
        return max(0, (rest * 1000).rounded() / 1000)
    }

    /// Alles, was von dem Auftrag noch zu liefern ist, ohne Arbeitszeit und Pauschalen
    func rest(of order: HiwOrder) -> [NoteOrderRef: Double] {
        var result: [NoteOrderRef: Double] = [:]
        for i in order.positionen where !i.isService {
            let amount = openAmount(order, i)
            if amount > 0 { result[NoteOrderRef(auftragsnr: order.auftragsnr, pos: i.pos)] = amount }
        }
        return result
    }

    func take(_ amounts: [NoteOrderRef: Double]) {
        for order in orders {
            for item in order.positionen {
                let ref = NoteOrderRef(auftragsnr: order.auftragsnr, pos: item.pos)
                guard let amount = amounts[ref], amount > 0 else { continue }
                if item.isService {
                    if !isInWorks(ref) { note.works.append(NoteWork(text: item.name, order: ref)) }
                    continue
                }
                if let i = note.products.firstIndex(where: { $0.order == ref }) {
                    note.products[i].amount += amount
                } else {
                    note.products.append(NoteProduct(name: item.name, amount: amount, unit: item.einheit == "m" ? .meter : .piece, order: ref))
                }
            }
        }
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
