import SwiftUI

@main
struct JokeschApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var auth: AuthStore
    @State private var api: APIClient

    init() {
        // Zähler am Chat-Tab in Jokesch-Blau statt System-Rot
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        for item in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            item.normal.badgeBackgroundColor = UIColor(Color.jkBlue)
        }
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance

        let auth = AuthStore()
        _auth = State(initialValue: auth)
        _api = State(initialValue: APIClient(auth: auth))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(auth)
                .environment(api)
                .environment(\.locale, Locale(identifier: "de_DE"))
                .modifier(AppearanceModifier())
                .tint(.jkBlue)
                .task { await auth.restore() }
        }
    }
}

/// Hell/Dunkel nach Mehr › Darstellung. Zusätzlich direkt am Fenster gesetzt, damit auch
/// Blätter, Vorschauen und „Wie iPhone“ nach einem Wechsel sofort stimmen.
struct AppearanceModifier: ViewModifier {
    @AppStorage(Appearance.storageKey) private var raw = Appearance.system.rawValue

    func body(content: Content) -> some View {
        let appearance = Appearance(rawValue: raw) ?? .system
        content
            .preferredColorScheme(appearance.colorScheme)
            .onAppear { apply(appearance) }
            .onChange(of: raw) { _, _ in apply(Appearance(rawValue: raw) ?? .system) }
    }

    private func apply(_ appearance: Appearance) {
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.overrideUserInterfaceStyle = appearance.uiStyle
            }
        }
    }
}

struct RootView: View {
    @Environment(AuthStore.self) private var auth

    var body: some View {
        switch auth.state {
        case .loading:
            ZStack { Color.jkBackground.ignoresSafeArea(); ProgressView() }
        case .signedOut:
            LoginView()
        case .signedIn:
            MainTabView()
        }
    }
}
