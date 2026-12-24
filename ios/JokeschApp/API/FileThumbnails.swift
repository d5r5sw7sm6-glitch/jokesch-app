import ImageIO
import QuickLookThumbnailing
import UIKit

/// Kleine Vorschaubilder für die Dateilisten: Fotos (auch HEIC und RAW), PDF, Office-Dateien, Texte und Videos.
/// Das iPhone lädt die Datei einmal, verkleinert sie und merkt sich nur für diesen Stand der Datei das Bild
/// (wird die Datei ersetzt, entsteht ein neues). Liegt im selben Speicher wie der Offline-Stand.
@MainActor
final class FileThumbnails {
    static let shared = FileThumbnails()

    /// Größere Dateien (meist Videos) nicht nur für die Vorschau laden
    nonisolated static let maxBytes = 40_000_000
    private static let maxParallel = 3

    private let memory = NSCache<NSString, UIImage>()
    /// Dateien, aus denen kein Bild wurde: in dieser Sitzung nicht noch einmal versuchen
    private var failed: Set<String> = []
    private var active = 0

    private init() { memory.countLimit = 300 }

    /// Beim Abmelden
    func clear() {
        memory.removeAllObjects()
        failed = []
    }

    /// Eindeutig für Projekt, Datei und deren Stand
    nonisolated static func key(_ file: ProjectFile, in projectId: String) -> String {
        "vorschau/\(projectId)/\(file.path)?\(file.size)-\(file.modifiedAt)"
    }

    /// Schon geladenes Bild, ohne zu warten
    func cached(_ file: ProjectFile, in projectId: String) -> UIImage? {
        memory.object(forKey: Self.key(file, in: projectId) as NSString)
    }

    /// Vorschaubild oder nil (dann bleibt das Symbol stehen)
    func image(for file: ProjectFile, in projectId: String, api: APIClient) async -> UIImage? {
        guard file.hasThumbnail, file.size <= Self.maxBytes else { return nil }
        let session = api.sessionId
        let key = Self.key(file, in: projectId)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        guard !failed.contains(key) else { return nil }
        if let stored = await OfflineCache.shared.load(key), let image = UIImage(data: stored) {
            memory.setObject(image, forKey: key as NSString)
            return image
        }

        // Nur wenige gleichzeitig; wer aus dem Bild gescrollt ist, gibt seinen Platz wieder frei
        while active >= Self.maxParallel {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return nil }
        }
        guard !Task.isCancelled else { return nil }
        active += 1
        defer { active -= 1 }

        guard let data = await content(of: file, in: projectId, api: api), !Task.isCancelled else { return nil }
        guard let jpeg = await Self.render(data, name: file.name), let image = UIImage(data: jpeg) else {
            if !Task.isCancelled, session == api.sessionId { failed.insert(key) }
            return nil
        }
        // Während des Verkleinerns abgemeldet: nichts mehr aufheben
        guard session == api.sessionId else { return nil }
        memory.setObject(image, forKey: key as NSString)
        if !api.isDemo { await OfflineCache.shared.store(jpeg, for: key) }
        return image
    }

    /// Dateiinhalt: möglichst der schon gespeicherte (z. B. aus der Fotoreihe des Projekts), sonst vom Server
    private func content(of file: ProjectFile, in projectId: String, api: APIClient) async -> Data? {
        if !api.isDemo {
            let key = OfflineCache.key("\(APIClient.area(projectId))/files/content", ["path": file.path])
            if let stored = await OfflineCache.shared.load(key), stored.count == file.size { return stored }
        }
        return try? await api.fileData(in: projectId, path: file.path)
    }

    /// Verkleinert auf höchstens 360 Pixel, als JPEG
    nonisolated private static func render(_ data: Data, name: String) async -> Data? {
        let name = ImageFormat.fixedName(name, for: data)
        if let photo = await Task.detached(priority: .utility, operation: { Self.downsample(data) }).value { return photo }
        // Alles andere (PDF, Word, Excel, Video …) wie in der Dateien-App von iOS erzeugen lassen
        let dir = FileManager.default.temporaryDirectory.appending(path: "Vorschau-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(path: "datei." + (name as NSString).pathExtension.lowercased())
            try data.write(to: url)
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 120, height: 120), scale: 3,
                                                       representationTypes: .thumbnail)
            let shot = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
            return onWhite(shot).jpegData(compressionQuality: 0.8)
        } catch {
            return nil
        }
    }

    nonisolated private static func downsample(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        // PDF hier nicht, das übernimmt der Generator (weißer Grund, richtige Seite)
        guard !data.starts(with: Data("%PDF".utf8)),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return onWhite(UIImage(cgImage: small)).jpegData(compressionQuality: 0.8)
    }

    /// JPEG kennt keine Durchsichtigkeit: Logos und Pläne auf Weiß statt auf Schwarz
    nonisolated private static func onWhite(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: image.size))
            image.draw(at: .zero)
        }
    }
}
