import SwiftUI

struct MainTabView: View {
    @Environment(APIClient.self) private var api

    var body: some View {
        TabView {
            ProjectsView()
                .tabItem { Label("Projekte", systemImage: "folder") }
            ChatListView()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                .badge(api.unreadTotal)
            CalendarView()
                .tabItem { Label("Kalender", systemImage: "calendar") }
            MoreView()
                .tabItem { Label("Mehr", systemImage: "ellipsis.circle") }
        }
        .task {
            // Markierung am Chat-Tab aktuell halten (Demo: einmal genügt)
            _ = try? await api.chats()
            guard !api.isDemo else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                _ = try? await api.chats()
            }
        }
    }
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
