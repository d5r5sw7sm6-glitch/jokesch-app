import SwiftUI

/// Lädt Dateien nacheinander hoch und merkt sich jede, bei der es nicht geklappt hat, bis sie doch oben ist oder jemand den
/// Hinweis ausblendet. Neu geladene Listen lassen die Merkliste in Ruhe.
@MainActor
@Observable
final class Uploads {
    struct Job: Identifiable {
        let id = UUID()
        let name: String
        let send: @MainActor () async throws -> Void
    }

    struct Failure: Identifiable {
        let id = UUID()
        let name: String
        let reason: String
        /// nil: Die Datei war nicht lesbar, noch einmal versuchen hilft nicht
        let job: Job?
    }

    private(set) var failures: [Failure] = []
    /// Name der Datei, die gerade läuft
    private(set) var current: String?

    var status: String? { current.map { "„\($0)“ wird hochgeladen …" } }

    /// Liefert, wie viele Dateien auf dem Server angekommen sind
    @discardableResult
    func run(_ jobs: [Job]) async -> Int {
        var done = 0
        var offline: String?
        for job in jobs {
            // Ohne Verbindung nicht bei jeder weiteren Datei erneut auf den Server warten
            if let offline { failures.append(Failure(name: job.name, reason: offline, job: job)); continue }
            current = job.name
            do {
                try await job.send()
                done += 1
            } catch {
                if case APIError.offline = error { offline = "Keine Verbindung zum Server." }
                failures.append(Failure(name: job.name, reason: offline ?? error.localizedDescription, job: job))
            }
        }
        current = nil
        return done
    }

    @discardableResult
    func retry() async -> Int {
        let jobs = failures.compactMap(\.job)
        failures = []
        return await run(jobs)
    }

    func unreadable(_ names: [String]) {
        failures += names.map { Failure(name: $0, reason: "Die Datei ließ sich nicht lesen.", job: nil) }
    }

    func dismissFailures() { failures = [] }
}

/// Nicht hochgeladene Dateien mit Grund und „Noch einmal versuchen“
struct UploadFailures: View {
    let uploads: Uploads
    /// Nach dem erneuten Versuch, z. B. die Liste neu laden
    var onRetried: () async -> Void = {}

    private static let shown = 5

    private var title: String {
        uploads.failures.count == 1 ? "1 Datei ist nicht hochgeladen" : "\(uploads.failures.count) Dateien sind nicht hochgeladen"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.triangle.fill").font(JKFont.semibold(15)).foregroundStyle(.red)
            ForEach(uploads.failures.prefix(Self.shown)) { f in
                Text("„\(f.name)“: \(f.reason)").font(JKFont.regular(14)).foregroundStyle(Color.jkText)
            }
            if uploads.failures.count > Self.shown {
                Text("und \(uploads.failures.count - Self.shown) weitere").font(JKFont.regular(14)).foregroundStyle(Color.jkMuted)
            }
            HStack(spacing: 20) {
                if uploads.failures.contains(where: { $0.job != nil }) {
                    Button("Noch einmal versuchen") {
                        Task {
                            await uploads.retry()
                            await onRetried()
                        }
                    }
                }
                Button("Ausblenden") { uploads.dismissFailures() }.foregroundStyle(Color.jkMuted)
            }
            .font(JKFont.medium(15))
            // Sonst löst in einer Liste ein Tippen auf die Zeile beide Knöpfe aus
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
            .disabled(uploads.current != nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
