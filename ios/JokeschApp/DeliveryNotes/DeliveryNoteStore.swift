import Foundation
import Observation

/// Angefangene Lieferscheine auf diesem iPad. Jede Änderung liegt zuerst hier und geht dann zum Server,
/// damit beim Kunden ohne Netz nichts verloren geht. Beim Abmelden wird alles gelöscht (`DeviceData`).
@MainActor
@Observable
final class DeliveryNoteStore {
    static let shared = DeliveryNoteStore()

    struct Entry: Codable {
        var note: DeliveryNote
        /// Dieser Stand liegt auch auf dem Server
        var synced: Bool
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

    func save(_ note: DeliveryNote, synced: Bool = false) {
        entries[note.id] = Entry(note: note, synced: synced)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries[note.id]).write(to: file(note.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Nur als übertragen merken, wenn inzwischen nichts Neues dazugekommen ist
    func markSynced(_ note: DeliveryNote) {
        if entries[note.id]?.note == note { save(note, synced: true) }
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

/// Was sich die App für den nächsten Lieferschein merkt: Helfer, zuletzt eingesetzte Kollegen, schon benutzte Produkte
@MainActor
enum NoteMemory {
    private static let helpersKey = "lieferschein.helfer", crewKey = "lieferschein.team", productsKey = "lieferschein.produkte"

    static var helpers: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: helpersKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: helpersKey) }
    }
    static var crew: [String] { UserDefaults.standard.stringArray(forKey: crewKey) ?? [] }
    static var products: [String] { UserDefaults.standard.stringArray(forKey: productsKey) ?? [] }

    /// Nach dem Abschluss: Neues nach vorn
    static func remember(_ note: DeliveryNote) {
        func merged(_ new: [String], _ old: [String], _ limit: Int) -> [String] {
            var seen = Set<String>()
            return Array((new + old).filter { seen.insert($0).inserted }.prefix(limit))
        }
        let worked = note.days.flatMap(\.entries).map(\.personId).filter { !$0.hasPrefix("gast-") }
        UserDefaults.standard.set(merged(worked, crew, 30), forKey: crewKey)
        UserDefaults.standard.set(merged(note.filledProducts.map(\.name), products, 300), forKey: productsKey)
    }

    static func clear() {
        for key in [helpersKey, crewKey, productsKey] { UserDefaults.standard.removeObject(forKey: key) }
    }
}
