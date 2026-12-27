import Foundation

/// Alles, was die App außer der Anmeldung selbst auf dem Gerät ablegt. Es gehört zum angemeldeten Benutzer
/// und verschwindet mit ihm: beim Abmelden, und wenn die App lange keinen Kontakt zum Server hatte.
/// Ausnahme: Lieferscheine, die noch nicht auf dem Server liegen, siehe `DeliveryNoteStore.clear`.
@MainActor
enum DeviceData {
    /// Merker der letzten Verbindung zum Server
    static let lastOnlineKey = "offline.letzteVerbindung"
    /// So viele Tage bleibt der Offline-Stand ohne Kontakt zum Server lesbar
    static let offlineDays = 7

    /// Zu lange kein Kontakt: Ob das Konto noch freigeschaltet ist, weiß die App dann nicht mehr.
    static var expired: Bool {
        #if DEBUG
        if UserDefaults.standard.integer(forKey: "test-tage-offline") > offlineDays { return true }
        #endif
        guard let last = UserDefaults.standard.object(forKey: lastOnlineKey) as? Date else { return false }
        return Date().timeIntervalSince(last) > Double(offlineDays) * 86_400
    }

    /// Kunden, übertragene Lieferscheine, Vorschauen, geöffnete Dateien und Offline-Stand löschen
    static func wipe() async {
        RecentCustomers.clear()
        DeliveryNoteStore.shared.clear()
        FileThumbnails.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        UserDefaults.standard.removeObject(forKey: lastOnlineKey)
        removeOpenedFiles()
        await OfflineCache.shared.clear()
    }

    /// Kopien geöffneter Dateien (Vorschau, Chat-Anhänge, Excel). Auch bei jedem Start, dann ist keine mehr offen.
    static func removeOpenedFiles() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: url)
        }
    }
}
