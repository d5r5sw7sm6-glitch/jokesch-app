import Foundation
import UIKit

/// Erkennt das Bildformat am Inhalt statt an der Endung (z. B. RAW/DNG, das als „.heic“ gespeichert wurde).
enum ImageFormat {
    /// Passende Endung für den Inhalt, oder nil, wenn es kein bekanntes Bild ist.
    static func fileExtension(of data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 4 else { return nil }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        // TIFF-Kopf: so beginnen RAW-Fotos (DNG) vom iPhone
        if b.starts(with: [0x49, 0x49, 0x2A, 0x00]) || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "dng" }
        if b.count >= 12, String(bytes: b[4..<8], encoding: .ascii) == "ftyp",
           let brand = String(bytes: b[8..<12], encoding: .ascii) {
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "heim", "heis"].contains(brand) { return "heic" }
            if brand == "avif" { return "avif" }
        }
        return nil
    }

    /// Dateiname mit der Endung, die zum Inhalt passt (nur bei Bildern, deren Endung nicht stimmt).
    static func fixedName(_ name: String, for data: Data) -> String {
        guard let real = fileExtension(of: data) else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension.lowercased()
        if ext == real || (real == "jpg" && ext == "jpeg") || (real == "dng" && ["tif", "tiff"].contains(ext)) { return name }
        return ns.deletingPathExtension + "." + real
    }

    /// Für die große Ansicht: Formate, mit denen die iOS-Vorschau nicht zurechtkommt (RAW/DNG),
    /// als JPEG zeigen. Liefert Dateiname und Inhalt für die temporäre Datei.
    static func forPreview(_ name: String, _ data: Data) -> (name: String, data: Data) {
        let fixed = fixedName(name, for: data)
        guard fileExtension(of: data) == "dng",
              let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) else { return (fixed, data) }
        return ((fixed as NSString).deletingPathExtension + ".jpg", jpeg)
    }

    /// Foto für den Projektordner: JPEG und HEIC bleiben, alles andere (z. B. RAW) wird zu JPEG.
    static func forUpload(_ data: Data) -> (data: Data, ext: String) {
        let detected = fileExtension(of: data)
        if detected == "jpg" || detected == "heic" { return (data, detected ?? "jpg") }
        if let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) { return (jpeg, "jpg") }
        return (data, detected ?? "jpg")
    }
}
