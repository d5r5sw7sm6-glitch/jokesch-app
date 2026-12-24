import Foundation
import CryptoKit

/// Speichert jede Server-Antwort zum Ansehen (Projekte, Kunden, Chats, Dateilisten, Fotos, Termine)
/// auf dem iPhone. Ist der Server nicht erreichbar, zeigt die App den zuletzt gespeicherten Stand.
/// Liegt im App-Speicher (bleibt auch bei knappem iPhone-Speicher, max. ca. 500 MB).
/// Gelöscht wird beim Abmelden und nach einer Woche ohne Kontakt zum Server, siehe `DeviceData`.
actor OfflineCache {
    static let shared = OfflineCache()

    private let dir: URL
    private var eventsURL: URL { dir.appending(path: "termine.json") }

    init() {
        // Nicht im Cache-Ordner: den darf iOS bei knappem Speicher leeren, dann fehlte offline alles.
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Offline", directoryHint: .isDirectory)
        Self.prepare(dir)
        // Frühere Versionen lagen im Cache-Ordner: dort nichts liegen lassen (wird beim Abmelden sonst nicht gelöscht)
        let old = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Offline")
        try? FileManager.default.removeItem(at: old)
    }

    /// Ordner anlegen und von der iCloud-Sicherung ausnehmen (Inhalte kommen jederzeit neu vom Server).
    private static func prepare(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = dir
        try? url.setResourceValues(values)
    }

    /// Schlüssel einer Anfrage: Pfad und Parameter (sortiert)
    nonisolated static func key(_ path: String, _ query: [String: String]) -> String {
        path + "?" + query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
    }

    private func url(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appending(path: hash)
    }

    func store(_ data: Data, for key: String) {
        try? data.write(to: url(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func load(_ key: String) -> Data? {
        try? Data(contentsOf: url(for: key))
    }

    /// Beim Abmelden: alles Gespeicherte löschen (nächster Benutzer sieht nichts davon).
    func clear() {
        try? FileManager.default.removeItem(at: dir)
        Self.prepare(dir)
    }

    /// Hält den Speicher klein: älteste Einträge löschen, wenn mehr als `maxBytes` belegt sind.
    func trim(maxBytes: Int = 500_000_000) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { f -> (URL, Int, Date)? in
            guard f != eventsURL, let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > maxBytes else { return }
        entries.sort { $0.2 < $1.2 }
        for (f, size, _) in entries where total > maxBytes * 8 / 10 {
            try? FileManager.default.removeItem(at: f)
            total -= size
        }
    }

    // MARK: Termine
    // Termine werden nicht pro Anfrage, sondern als eine Liste gespeichert: so sind offline auch Wochen
    // und Monate sichtbar, die mit einer anderen Ansicht geladen wurden.

    /// Frisch geladene Termine eines Zeitraums übernehmen (ersetzt den gespeicherten Stand dieses Zeitraums).
    func mergeEvents(_ data: Data, from: Date, to: Date) {
        guard let fresh = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        let ids = Set(fresh.compactMap { $0["id"] as? String })
        let cutoff = Date().addingTimeInterval(-120 * 86_400)
        var all = loadEvents()
        all.removeAll { e in
            (e["id"] as? String).map { ids.contains($0) } ?? true
                || Self.touches(e, from, to)
                || (Self.range(of: e)?.end ?? .distantPast) < cutoff
        }
        all += fresh
        if let out = try? JSONSerialization.data(withJSONObject: all) {
            try? out.write(to: eventsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Gespeicherte Termine eines Zeitraums, im selben Format wie die Server-Antwort.
    func events(from: Date, to: Date) -> Data? {
        guard FileManager.default.fileExists(atPath: eventsURL.path) else { return nil }
        let list = loadEvents().filter { Self.touches($0, from, to) }
        return try? JSONSerialization.data(withJSONObject: list)
    }

    private func loadEvents() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: eventsURL),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list
    }

    private static func range(of e: [String: Any]) -> (start: Date, end: Date)? {
        func date(_ key: String) -> Date? {
            (e[key] as? String).flatMap { ISODate.parse($0) ?? ISODate.parseDay($0) }
        }
        guard let start = date("start"), let end = date("end") else { return nil }
        return (start, end)
    }

    private static func touches(_ e: [String: Any], _ from: Date, _ to: Date) -> Bool {
        guard let r = range(of: e) else { return false }
        return r.start < to && (r.end > from || r.start >= from)
    }
}
