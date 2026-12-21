import QuickLook
import SwiftUI

/// Dateien (Fotos, PDFs …) ansehen und bearbeiten. Anders als `.quickLookPreview` meldet diese Ansicht
/// Änderungen (z. B. Markierungen auf einem Foto) zurück, damit die App sie wieder auf den Server lädt,
/// statt dass iOS „In Dateien sichern“ anbietet.
/// Zielpfad für eine bearbeitete Datei: Das Original bleibt, die Fassung mit Markierungen
/// kommt daneben als „Name bearbeitet.jpg“ (der Server hängt bei Bedarf „(2)“ usw. an).
/// `ext`: Endung der bearbeiteten Datei, falls sie anders ist als das Original (RAW wird als JPEG gezeigt).
func editedCopyPath(for serverPath: String, ext newExt: String? = nil) -> String {
    let ns = serverPath as NSString
    let ext = newExt.flatMap { $0.isEmpty ? nil : $0 } ?? ns.pathExtension
    let stem = (ns.lastPathComponent as NSString).deletingPathExtension
    let dir = ns.deletingLastPathComponent
    let name = ext.isEmpty ? "\(stem) bearbeitet" : "\(stem) bearbeitet.\(ext)"
    return dir.isEmpty ? name : "\(dir)/\(name)"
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
    }
}
