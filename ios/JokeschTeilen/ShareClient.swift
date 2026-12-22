import Foundation

/// Projekt, so weit die Teilen-Ansicht es braucht
struct ShareProject: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let customerName: String
}

struct ShareFolder: Decodable, Identifiable, Hashable {
    let name: String
    let path: String
    let isFolder: Bool
    var id: String { path }
}

/// Ziel auf dem Server: Ordner in einem Projekt oder im Bereich „Daten“
struct ShareTarget: Hashable {
    /// Projekt-ID, nil = Bereich „Daten“
    let projectId: String?
    let title: String
    let path: String

    var area: String { projectId.map { "projects/\($0)" } ?? "daten" }
    var name: String { path.isEmpty ? title : (path as NSString).lastPathComponent }
    /// „Heimkino › Fotos“
    var fullName: String { ([title] + path.split(separator: "/").map(String.init)).joined(separator: " › ") }

    func child(_ folder: ShareFolder) -> ShareTarget { ShareTarget(projectId: projectId, title: title, path: folder.path) }
}

struct ShareError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static let signedOut = ShareError(message: "Bitte öffne zuerst die Jokesch-App und melde dich an.")
}

/// Kleiner Zugang zum App-Server für die Teilen-Erweiterung, mit der Anmeldung aus der App.
struct ShareClient {
    /// Obergrenze des Servers (MAX_UPLOAD_MB)
    static let maxBytes = 500 * 1024 * 1024

    let token: String
    let demo: Bool

    /// nil, wenn in der App niemand angemeldet ist
    static func current() -> ShareClient? {
        if let s = Keychain.load(StoredSession.self, for: StoredSession.key) { return ShareClient(token: s.token, demo: false) }
        if Keychain.load(StoredSession.self, for: StoredSession.demoKey) != nil { return ShareClient(token: "", demo: true) }
        return nil
    }

    func projects() async throws -> [ShareProject] {
        if demo {
            return [ShareProject(id: "demo-1", name: "Heimkino Untergeschoss", customerName: "Familie Beispiel"),
                    ShareProject(id: "demo-2", name: "Lichtsteuerung", customerName: "Musterbau GmbH")]
        }
        return try JSONDecoder().decode([ShareProject].self, from: await send(request("GET", "projects")))
    }

    func folders(in target: ShareTarget) async throws -> [ShareFolder] {
        if demo {
            guard target.path.isEmpty else { return [] }
            return (target.projectId == nil ? ["Preislisten", "Schulungen", "Vorlagen"] : ["Dokumente", "Fotos", "Kunde", "Pläne"])
                .map { ShareFolder(name: $0, path: $0, isFolder: true) }
        }
        let data = try await send(request("GET", "\(target.area)/files", query: ["path": target.path]))
        return try JSONDecoder().decode([ShareFolder].self, from: data).filter(\.isFolder)
    }

    func createFolder(_ name: String, in target: ShareTarget) async throws {
        if demo { return }
        var req = request("POST", "\(target.area)/folders")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["path": target.path.isEmpty ? name : "\(target.path)/\(name)"])
        _ = try await send(req)
    }

    /// Direkt von der Platte hochladen; `progress` meldet 0…1. Gibt es den Namen schon, hängt der Server „(2)“ an.
    func upload(_ file: SharedFile, to target: ShareTarget, progress: @escaping @Sendable (Double) -> Void) async throws {
        if demo {
            for step in 1...4 {
                try await Task.sleep(for: .milliseconds(150))
                progress(Double(step) / 4)
            }
            return
        }
        guard file.size <= Self.maxBytes else {
            throw ShareError(message: "„\(file.name)“ ist zu groß (\(file.sizeText)). Möglich sind höchstens 500 MB.")
        }
        var req = request("PUT", "\(target.area)/files",
                          query: ["path": target.path.isEmpty ? file.name : "\(target.path)/\(file.name)"])
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await URLSession.shared.upload(for: req, fromFile: file.url,
                                                                      delegate: UploadProgress(report: progress))
            try check(data, response)
        } catch let e as URLError {
            throw offline(e)
        }
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate {
        let report: @Sendable (Double) -> Void
        init(report: @escaping @Sendable (Double) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if totalBytesExpectedToSend > 0 { report(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
        }
    }

    private func request(_ method: String, _ path: String, query: [String: String] = [:]) -> URLRequest {
        var req = URLRequest(url: AppConfig.serverURL.appending(path: "api").appending(path: path).withQuery(query))
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }

    private func send(_ req: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            try check(data, response)
            return data
        } catch let e as URLError {
            throw offline(e)
        }
    }

    private func offline(_ e: URLError) -> Error {
        e.code == .cancelled ? e : ShareError(message: "Keine Verbindung zum Server. Bitte prüfe das Netz und versuche es noch einmal.")
    }

    private struct ErrorBody: Decodable { let error: String }

    private func check(_ data: Data, _ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return }
        if status == 401 { throw ShareError.signedOut }
        throw ShareError(message: (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "Serverfehler (\(status))")
    }
}
