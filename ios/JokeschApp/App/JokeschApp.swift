import SwiftUI

@main
struct JokeschApp: App {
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
                .preferredColorScheme(.dark)
                .tint(.jkBlue)
                .task { await auth.restore() }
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
