import Foundation
import Observation

/// Angefangene Lieferscheine auf diesem Gerät. Jede Änderung liegt zuerst hier und geht dann zum Server,
/// damit beim Kunden ohne Netz nichts verloren geht. Beim Abmelden wird alles gelöscht (`DeviceData`).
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
    }

    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Lieferscheine", directoryHint: .isDirectory)

    private init() {
        for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode(Entry.self, from: data) { entries[e.note.id] = e }
        }
    }

    var notes: [DeliveryNote] { entries.values.map(\.note).sorted { $0.updatedAt > $1.updatedAt } }

    func save(_ note: DeliveryNote, synced: Bool = false, version: String? = nil) {
        entries[note.id] = Entry(note: note, synced: synced, version: version)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries[note.id]).write(to: file(note.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Nur als übertragen merken, wenn inzwischen nichts Neues dazugekommen ist
    func markSynced(_ note: DeliveryNote, version: String) {
        if entries[note.id]?.note == note { save(note, synced: true, version: version) }
    }

    func remove(_ id: String) {
        entries[id] = nil
        try? FileManager.default.removeItem(at: file(id))
    }

    func clear() {
        entries = [:]
        try? FileManager.default.removeItem(at: dir)
        NoteMemory.clear()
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
