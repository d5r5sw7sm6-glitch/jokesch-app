import SwiftUI

struct MainTabView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            ProjectsView()
                .offlineBanner()
                .tabItem { Label("Projekte", systemImage: "folder") }
            ChatListView()
                .offlineBanner()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                .badge(api.unreadTotal)
            CalendarView()
                .offlineBanner()
                .tabItem { Label("Kalender", systemImage: "calendar") }
            MoreView()
                .offlineBanner()
                .tabItem { Label("Mehr", systemImage: "ellipsis.circle") }
        }
        .task {
            // Markierung am Chat-Tab aktuell halten (Demo: einmal genügt)
            _ = try? await api.chats()
            guard !api.isDemo else { return }
            // Projekte und Termine für unterwegs ohne Netz auf dem iPhone speichern
            await api.prefetchForOffline()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                _ = try? await api.chats()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Beim Zurückkehren in die App den gespeicherten Stand auffrischen (höchstens alle 10 Minuten)
            if phase == .active { Task { await api.prefetchForOffline() } }
        }
    }
}

/// Hinweis oben, solange der Server nicht erreichbar ist und gespeicherte Inhalte angezeigt werden.
struct OfflineBanner: ViewModifier {
    @Environment(APIClient.self) private var api

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if api.isOffline {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                    Text(text).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(JKFont.semibold(13))
                .foregroundStyle(Color.jkText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.35))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: api.isOffline)
    }

    private var text: String {
        guard let last = api.lastOnline else { return "Offline – gespeicherter Stand" }
        let time = last.formatted(.dateTime.hour().minute())
        if Calendar.current.isDateInToday(last) { return "Offline – Stand von heute, \(time) Uhr" }
        return "Offline – Stand vom \(last.formatted(.dateTime.day().month(.twoDigits))) \(time) Uhr"
    }
}

extension View {
    func offlineBanner() -> some View { modifier(OfflineBanner()) }
}

struct ComingSoonView: View {
    let title: String
    let text: String
    let icon: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label(title, systemImage: icon)
            } description: {
                Text(text).font(JKFont.light(15))
            }
            .jkScreen()
            .navigationTitle(title)
        }
    }
}

struct MoreView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(APIClient.self) private var api
    @State private var changePassword = false

    var body: some View {
        NavigationStack {
            List {
                if auth.isDemo {
                    Section {
                        Label("Demo-Modus: Beispieldaten, nichts wird gespeichert.", systemImage: "sparkles")
                            .font(JKFont.light(14))
                            .foregroundStyle(Color.jkBlue)
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if let user = auth.user {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.displayName).font(JKFont.semibold(17))
                            Text(user.role.title).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                    if !auth.isDemo {
                        Section {
                            Button { changePassword = true } label: { Label("Passwort ändern", systemImage: "key") }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    if user.role == .admin {
                        Section {
                            NavigationLink("Mitarbeiter und Rollen") { TeamView() }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                }
                Section {
                    Button(auth.isDemo ? "Demo beenden" : "Abmelden", role: .destructive) { auth.signOut() }
                }
                .listRowBackground(Color.jkSurface)
            }
            .font(JKFont.regular(16))
            .jkReadableWidth()
            .jkScreen()
            .navigationTitle("Mehr")
            .sheet(isPresented: $changePassword) {
                PasswordSheet(title: "Passwort ändern",
                              hint: "Andere Geräte, auf denen du angemeldet bist, werden abgemeldet.",
                              askCurrent: true) { current, new in
                    try await api.changeOwnPassword(current: current, new: new)
                }
            }
            .jkLogoToolbar()
        }
    }
}
