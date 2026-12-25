import SwiftUI
import UserNotifications

/// Wohin eine angetippte Mitteilung oder Neuigkeit führt; die Reiter hören darauf.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    /// Reiter, der geöffnet werden soll
    var tab: AppTab?
    /// Chat, der im Chat-Reiter geöffnet werden soll
    var chatId: String?
    /// Projekt, das im Reiter „Projekte“ geöffnet werden soll (Mac: Knopf „Projekt öffnen“ im Chat)
    var projectId: String?
    /// Unter „Mehr“ die Seite „Sicherheit“ öffnen
    var security = false
    /// Unter „Mehr“ den Bereich „Urlaub“ öffnen, auf dieser Seite
    var leave: LeaveView.Page?
    /// Chat, der gerade zu sehen ist: dafür keine Mitteilung einblenden
    @ObservationIgnored var visibleChatId: String?

    func open(_ kind: NewsItem.Kind, ref: String) {
        switch kind {
        case .chat:
            chatId = ref
            tab = .chat
        case .termin: tab = .kalender
        case .projekt: tab = .projekte
        case .ueberstunden: tab = .mehr
        case .antraege:
            if ref == "urlaub" { leave = .antraege }
            tab = .mehr
        case .urlaub:
            leave = .mein
            tab = .mehr
        case .sicherheit:
            security = true
            tab = .mehr
        case .sonstiges: break
        }
    }
}

/// Mitteilungen von Apple und die Hinweiszahl am App-Symbol.
/// Ist die App zu, setzt der Server die Zahl mit jeder Mitteilung; ist sie offen, setzt die App sie selbst.
@MainActor
final class PushCenter {
    static let shared = PushCenter()
    weak var api: APIClient?

    /// Nach der Anmeldung: um Erlaubnis fragen (nur beim ersten Mal sichtbar) und das Gerät anmelden
    func start(_ api: APIClient) async {
        guard !api.isDemo else { return }
        self.api = api
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Beim Abmelden: keine Mitteilungen mehr auf diesem Gerät, auch wenn der Server gerade nicht erreichbar ist
    func stop() {
        UIApplication.shared.unregisterForRemoteNotifications()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        setBadge(0)
        api = nil
    }

    func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(count)
    }

    func received(_ token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        Task { await api?.registerDevice(token: hex, sandbox: Self.usesSandbox) }
    }

    /// Direkt aus Xcode installierte Apps hängen an Apples Testumgebung, TestFlight und App Store nicht
    /// (dort fehlt das eingebettete Profil).
    private static let usesSandbox: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        guard let key = text.range(of: "<key>aps-environment</key>") else { return false }
        return text[key.upperBound...].prefix(60).contains("development")
    }()
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushCenter.shared.received(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Im Simulator ohne Signatur normal; die Zahl stimmt dann nur, solange die App offen ist
        print("Mitteilungen nicht verfügbar: \(error.localizedDescription)")
    }

    /// App ist offen: einblenden, außer der Chat ist gerade zu sehen
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let ref = notification.request.content.userInfo["ref"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let visible = ref != nil && ref == AppRouter.shared.visibleChatId
                completionHandler(visible ? [] : [.banner, .list, .sound, .badge])
                Task { await PushCenter.shared.api?.refreshNews() }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let kind = (info["art"] as? String).flatMap { NewsItem.Kind(rawValue: $0) } ?? .sonstiges
        let ref = info["ref"] as? String ?? ""
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                AppRouter.shared.open(kind, ref: ref)
                completionHandler()
            }
        }
    }
}
