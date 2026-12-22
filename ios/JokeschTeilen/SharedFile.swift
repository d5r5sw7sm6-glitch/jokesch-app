import Foundation
import UIKit
import UniformTypeIdentifiers

/// Eine geteilte Datei als eigene Kopie auf der Platte. Der Inhalt kommt nie ganz in den Arbeitsspeicher,
/// denn iOS beendet Erweiterungen schon bei gut 100 MB.
struct SharedFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let size: Int

    var name: String { url.lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    var icon: String {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        return "doc"
    }

    static let folder = FileManager.default.temporaryDirectory.appending(path: "Teilen", directoryHint: .isDirectory)

    static func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// Holt die Datei aus der anderen App; nil, wenn sie sich nicht als Datei laden lässt.
    static func load(from provider: NSItemProvider) async -> SharedFile? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // Fotos und Videos zuerst (Original, z. B. HEIC), dann jede andere Datei. Adressen sind keine Dateien.
        let best = types.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
            ?? types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        if let best, let file = await loadFile(from: provider, type: best) { return file }
        return await loadItem(from: provider, type: best ?? .fileURL)
    }

    private static func loadFile(from provider: NSItemProvider, type: UTType) async -> SharedFile? {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                // iOS löscht die Datei nach diesem Aufruf, deshalb sofort kopieren
                done.resume(returning: url.flatMap { copy($0, suggested: suggested, type: type) })
            }
        }
    }

    /// Manche Apps geben statt einer Datei nur eine Adresse, Daten oder ein Bild heraus (z. B. frische Bildschirmfotos)
    private static func loadItem(from provider: NSItemProvider, type: UTType) async -> SharedFile? {
        guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { return nil }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                switch item {
                case let url as URL where url.isFileURL:
                    done.resume(returning: copy(url, suggested: suggested, type: nil))
                case let data as Data:
                    done.resume(returning: write(data, suggested: suggested, type: type))
                case let image as UIImage:
                    done.resume(returning: image.jpegData(compressionQuality: 0.9)
                        .flatMap { write($0, suggested: suggested, type: .jpeg) })
                default:
                    done.resume(returning: nil)
                }
            }
        }
    }

    private static func copy(_ source: URL, suggested: String?, type: UTType?) -> SharedFile? {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        // Ordner (z. B. Pakete) lassen sich nicht als eine Datei hochladen
        guard (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { return nil }
        let ext = source.pathExtension.isEmpty ? type?.preferredFilenameExtension : source.pathExtension
        guard let target = makeTarget(suggested ?? source.lastPathComponent, ext: ext),
              (try? FileManager.default.copyItem(at: source, to: target)) != nil else { return nil }
        return file(at: target)
    }

    private static func write(_ data: Data, suggested: String?, type: UTType) -> SharedFile? {
        guard let target = makeTarget(suggested ?? "Datei", ext: type.preferredFilenameExtension),
              (try? data.write(to: target)) != nil else { return nil }
        return file(at: target)
    }

    /// Eigener Unterordner je Datei, damit gleiche Namen sich nicht überschreiben
    private static func makeTarget(_ name: String, ext: String?) -> URL? {
        let dir = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        var clean = name.replacingOccurrences(of: "/", with: "-")
        if clean.isEmpty { clean = "Datei" }
        if let ext, !ext.isEmpty, (clean as NSString).pathExtension.lowercased() != ext.lowercased() { clean += ".\(ext)" }
        return dir.appending(path: clean)
    }

    private static func file(at url: URL) -> SharedFile {
        SharedFile(url: url, size: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}
