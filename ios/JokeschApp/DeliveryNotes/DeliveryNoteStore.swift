import Foundation
import Observation

/// Angefangene Lieferscheine auf diesem Gerät. Jede Änderung liegt zuerst hier und geht dann zum Server,
/// damit beim Kunden ohne Netz nichts verloren geht. Was noch nicht auf dem Server liegt, bleibt auch nach dem Abmelden
/// auf dem Gerät, sichtbar nur für die Person, die es ausgefüllt hat (`clear`).
@MainActor
@Observable
final class DeliveryNoteStore {
    static let shared = DeliveryNoteStore()

    struct Entry: Codable {
        var note: DeliveryNote
        /// Dieser Stand liegt auch auf dem Server
        var synced: Bool
        /// Zeitstempel des Servers dazu; ist er dort neuer, wurde auf einem anderen Gerät weitergearbeitet
        var version: String?
        /// Benutzer-ID; nil: von einer App-Version vor 0.1.7, siehe `adopt`
        var owner: String?
    }

    static let demoOwner = "demo"

    /// Auch die Lieferscheine anderer, die sich auf diesem Gerät abgemeldet haben, bevor alles übertragen war
    private var all: [String: Entry] = [:]
    /// Angemeldeter Benutzer (setzt `AuthStore`)
    var owner: String? {
        didSet { if let owner, owner != oldValue, owner != Self.demoOwner { adopt(for: owner) } }
    }
    /// Lieferscheine des angemeldeten Benutzers
    var entries: [String: Entry] {
        guard let owner else { return [:] }
        return all.filter { $0.value.owner == owner }
    }
    /// Noch nicht auf dem Server
    var pending: [DeliveryNote] { entries.values.filter { !$0.synced }.map(\.note) }
    /// Gerade im Editor offen: Der überträgt selbst
    @ObservationIgnored var openId: String?
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Lieferscheine", directoryHint: .isDirectory)

    private init() {
        for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode(Entry.self, from: data) { all[e.note.id] = e }
        }
    }

    var notes: [DeliveryNote] { entries.values.map(\.note).sorted { $0.updatedAt > $1.updatedAt } }

    /// `owner`: wer ihn ausfüllt; der Editor kann noch sichern, wenn die Anmeldung gerade abgelaufen ist
    func save(_ note: DeliveryNote, synced: Bool = false, version: String? = nil, owner: String? = nil) {
        write(Entry(note: note, synced: synced, version: version, owner: owner ?? all[note.id]?.owner ?? self.owner))
    }

    private func write(_ entry: Entry) {
        all[entry.note.id] = entry
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entry).write(to: file(entry.note.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    var hasUnowned: Bool { all.values.contains { $0.owner == nil } }

    /// Frühere Versionen haben den Benutzer nicht vermerkt. Sie haben beim Abmelden alles gelöscht, was noch da ist, gehört
    /// also dem Benutzer der gespeicherten Anmeldung.
    func adopt(for user: String) {
        for var e in all.values where e.owner == nil {
            e.owner = user
            write(e)
        }
    }

    /// Alles übertragen, was nur auf diesem Gerät liegt. Läuft beim Start, bei der Rückkehr in die App und sobald das Netz wieder da ist.
    func sync(_ api: APIClient) async {
        if let syncing { return await syncing.value }
        let task = Task { await upload(api) }
        syncing = task
        await task.value
        syncing = nil
    }

    private func upload(_ api: APIClient) async {
        let user = owner
        for id in pending.map(\.id) {
            guard user == owner, id != openId, let e = all[id], !e.synced else { continue }
            do {
                markSynced(e.note, version: try await api.saveDeliveryNote(e.note))
            } catch APIError.http(409, _) {
                // Schon abgeschlossen, nur die Antwort kam damals nicht an
                remove(id)
            } catch APIError.offline {
                return
            } catch {}
        }
    }

    /// Nur als übertragen merken, wenn inzwischen nichts Neues dazugekommen ist
    func markSynced(_ note: DeliveryNote, version: String) {
        if all[note.id]?.note == note { save(note, synced: true, version: version) }
    }

    func remove(_ id: String) {
        all[id] = nil
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Beim Abmelden: Was nur auf diesem Gerät liegt, bleibt, sonst ginge ein unterschriebener Lieferschein verloren
    func clear() {
        for (id, e) in all where e.synced || e.owner == Self.demoOwner { remove(id) }
        NoteMemory.clear()
    }

    /// „2 Lieferscheine sind noch nicht auf dem Server. …“
    static func pendingText(_ count: Int) -> String {
        (count == 1 ? "1 Lieferschein ist noch nicht auf dem Server. Er bleibt auf diesem Gerät und wird übertragen"
            : "\(count) Lieferscheine sind noch nicht auf dem Server. Sie bleiben auf diesem Gerät und werden übertragen")
            + ", sobald du dich hier wieder anmeldest."
    }

    private func file(_ id: String) -> URL { dir.appending(path: "\(id).json") }
}

/// Was sich die App für den nächsten Lieferschein merkt: Helfer, zuletzt eingesetzte Kollegen, letzte Vorschläge vom Server
@MainActor
enum NoteMemory {
    private static let helpersKey = "lieferschein.helfer", crewKey = "lieferschein.team", suggestionsKey = "lieferschein.vorschlaege"

    static var helpers: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: helpersKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: helpersKey) }
    }
    static var crew: [String] { UserDefaults.standard.stringArray(forKey: crewKey) ?? [] }
    /// Für Lieferscheine ohne Netz
    static var suggestions: NoteSuggestions {
        get { UserDefaults.standard.data(forKey: suggestionsKey).flatMap { try? JSONDecoder().decode(NoteSuggestions.self, from: $0) } ?? NoteSuggestions() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: suggestionsKey) }
    }

    /// Nach dem Abschluss: Neues nach vorn
    static func remember(_ note: DeliveryNote) {
        let worked = note.days.flatMap(\.entries).map(\.personId).filter { !$0.hasPrefix("gast-") }
        var seen = Set<String>()
        UserDefaults.standard.set(Array((worked + crew).filter { seen.insert($0).inserted }.prefix(30)), forKey: crewKey)
    }

    static func clear() {
        for key in [helpersKey, crewKey, suggestionsKey] { UserDefaults.standard.removeObject(forKey: key) }
    }
}
