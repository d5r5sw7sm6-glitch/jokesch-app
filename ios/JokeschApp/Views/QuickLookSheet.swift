import QuickLook
import SwiftUI

/// Dateien (Fotos, PDFs …) ansehen und bearbeiten. Anders als `.quickLookPreview` meldet diese Ansicht
/// Änderungen (z. B. Markierungen auf einem Foto) zurück, damit die App sie wieder auf den Server lädt,
/// statt dass iOS „In Dateien sichern“ anbietet.
/// Wohin eine bearbeitete Datei (z. B. Foto mit Zeichnung) auf dem Server gespeichert wird.
/// Gleiches Format wie das Original: das Original wird überschrieben (Boss-Wunsch).
/// Anderes Format (RAW wird als JPEG gezeigt und bearbeitet): neue Datei „Name.jpg“ daneben,
/// damit keine JPEG-Daten unter der Endung .dng landen.
struct EditedTarget: Equatable {
    let path: String
    let replace: Bool
}

func editedTarget(for serverPath: String, ext newExt: String) -> EditedTarget {
    let ns = serverPath as NSString
    func family(_ e: String) -> String {
        switch e.lowercased() {
        case "jpg", "jpeg": return "jpeg"
        case "heic", "heif": return "heic"
        case "tif", "tiff": return "tiff"
        default: return e.lowercased()
        }
    }
    if newExt.isEmpty || ns.pathExtension.isEmpty || family(newExt) == family(ns.pathExtension) {
        return EditedTarget(path: serverPath, replace: true)
    }
    let stem = (ns.lastPathComponent as NSString).deletingPathExtension
    let dir = ns.deletingLastPathComponent
    let name = "\(stem).\(newExt)"
    return EditedTarget(path: dir.isEmpty ? name : "\(dir)/\(name)", replace: false)
}

struct PreviewRequest: Identifiable {
    let id = UUID()
    /// Lokale Kopien der Dateien
    let urls: [URL]
    /// Die zuerst gezeigte Datei
    let start: Int
    /// Lokale Datei → Pfad im Projektordner auf dem Server
    let serverPaths: [URL: String]
}

struct QuickLookSheet: UIViewControllerRepresentable {
    let request: PreviewRequest
    /// Wird nach dem Bearbeiten aufgerufen: lokale Datei (mit Änderungen) und ihr Pfad auf dem Server
    let onEdited: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        preview.delegate = context.coordinator
        preview.currentPreviewItemIndex = min(max(request.start, 0), max(request.urls.count - 1, 0))
        preview.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { _ in context.coordinator.parent.dismiss() }
        )
        return UINavigationController(rootViewController: preview)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        var parent: QuickLookSheet

        init(_ parent: QuickLookSheet) { self.parent = parent }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { parent.request.urls.count }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            parent.request.urls[index] as NSURL
        }

        /// Änderungen in die lokale Kopie schreiben (statt „In Dateien sichern“)
        func previewController(_ controller: QLPreviewController, editingModeFor previewItem: QLPreviewItem) -> QLPreviewItemEditingMode {
            guard let url = previewItem.previewItemURL, parent.request.serverPaths[url] != nil else { return .disabled }
            return .updateContents
        }

        func previewController(_ controller: QLPreviewController, didUpdateContentsOf previewItem: QLPreviewItem) {
            guard let url = previewItem.previewItemURL, let path = parent.request.serverPaths[url] else { return }
            let onEdited = parent.onEdited
            DispatchQueue.main.async { onEdited(url, path) }
        }

        /// Manche Formate (z. B. HEIC vom iPhone) kann die Vorschau nicht an Ort und Stelle ändern.
        /// Dann legt sie eine bearbeitete Kopie an einer eigenen Stelle ab; die holen wir hier ab.
        func previewController(_ controller: QLPreviewController, didSaveEditedCopyOf previewItem: QLPreviewItem,
                               at modifiedContentsURL: URL) {
            guard let url = previewItem.previewItemURL, let path = parent.request.serverPaths[url] else { return }
            // sofort lesen: die Kopie ist nur kurz verfügbar
            let access = modifiedContentsURL.startAccessingSecurityScopedResource()
            defer { if access { modifiedContentsURL.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: modifiedContentsURL) else { return }
            let ext = modifiedContentsURL.pathExtension.isEmpty ? url.pathExtension : modifiedContentsURL.pathExtension
            let local = url.deletingPathExtension().appendingPathExtension("bearbeitet").appendingPathExtension(ext)
            guard (try? data.write(to: local, options: .atomic)) != nil else { return }
            let onEdited = parent.onEdited
            DispatchQueue.main.async { onEdited(local, path) }
        }
    }
}
