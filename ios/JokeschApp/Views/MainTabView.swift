import SwiftUI

struct MainTabView: View {
    var body: some View {
        TabView {
            ProjectsView()
                .tabItem { Label("Projekte", systemImage: "folder") }
            ComingSoonView(title: "Chat", text: "Projekt-Chats und der Firmen-Chat kommen in Phase 3.", icon: "bubble.left.and.bubble.right")
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
            ComingSoonView(title: "Kalender", text: "Der gemeinsame Google-Kalender kommt in Phase 4.", icon: "calendar")
                .tabItem { Label("Kalender", systemImage: "calendar") }
            MoreView()
                .tabItem { Label("Mehr", systemImage: "ellipsis.circle") }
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

    var body: some View {
        NavigationStack {
            List {
                if let user = auth.user {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.displayName).font(JKFont.semibold(17))
                            Text(user.role.title).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                    if user.role == .admin {
                        Section {
                            NavigationLink("Mitarbeiter und Rollen") { TeamView() }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                }
                Section {
                    Button("Abmelden", role: .destructive) { auth.signOut() }
                }
                .listRowBackground(Color.jkSurface)
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Mehr")
        }
    }
}
