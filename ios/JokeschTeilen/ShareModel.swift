import Foundation
import Observation

/// Zustand der Teilen-Ansicht: geladene Dateien, Ziel und Fortschritt
@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable { case choosing, uploading, done, signedOut }

    private(set) var phase = Phase.choosing
    /// Dateien werden noch aus der anderen App geholt (Videos aus iCloud dauern)
    private(set) var loadingFiles = true
    private(set) var files: [SharedFile] = []
    /// So viele Dateien ließen sich nicht übernehmen
    private(set) var unreadable = 0
    private(set) var target: ShareTarget?
    private(set) var savedCount = 0
    private(set) var progress = 0.0
    var error: String?

    @ObservationIgnored private(set) var client: ShareClient?
    @ObservationIgnored var finish: () -> Void = {}
    @ObservationIgnored private var upload: Task<Void, Never>?

    func start(_ providers: [NSItemProvider]) async {
        client = ShareClient.current()
        guard client != nil else { phase = .signedOut; loadingFiles = false; return }
        SharedFile.cleanUp()
        for p in providers {
            if let f = await SharedFile.load(from: p) { files.append(f) } else { unreadable += 1 }
        }
        loadingFiles = false
    }

    var totalCount: Int { files.count }

    /// Lädt alle noch nicht gespeicherten Dateien hoch (nach einem Fehler geht es bei dieser Datei weiter)
    func save(to target: ShareTarget) {
        guard let client, phase == .choosing, !files.isEmpty else { return }
        // Neues Ziel nach einem Fehler: schon gespeicherte Dateien bleiben, wo sie sind
        self.target = target
        error = nil
        phase = .uploading
        upload = Task {
            while savedCount < files.count {
                progress = 0
                do {
                    try await client.upload(files[savedCount], to: target) { [weak self] value in
                        Task { @MainActor in self?.progress = value }
                    }
                    savedCount += 1
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                    phase = .choosing
                    return
                }
            }
            phase = .done
            try? await Task.sleep(for: .seconds(1.6))
            close()
        }
    }

    func close() {
        upload?.cancel()
        SharedFile.cleanUp()
        finish()
        finish = {}
    }
}
