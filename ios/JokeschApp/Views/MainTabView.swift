import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case projekte, chat, kalender, kunden, mehr

    var title: String {
        switch self {
        case .projekte: "Projekte"
        case .chat: "Chat"
        case .kalender: "Kalender"
        case .kunden: "Kunden"
        case .mehr: "Mehr"
        }
    }

    var icon: String {
        switch self {
        case .projekte: "folder"
        case .chat: "bubble.left.and.bubble.right"
        case .kalender: "calendar"
        case .kunden: "person.crop.rectangle.stack"
        case .mehr: "ellipsis.circle"
        }
    }
}

struct MainTabView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AuthStore.self) private var auth
    /// iPhone quer: Leiste links statt unten, damit mehr Höhe für die Inhalte bleibt
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var tab: AppTab = .projekte

    private var sideRail: Bool { verticalSizeClass == .compact }

    /// Reiter aus einer angetippten Mitteilung oder Neuigkeit öffnen
    private func openRequestedTab() {
        guard let requested = AppRouter.shared.tab else { return }
        AppRouter.shared.tab = nil
        tab = requested
    }

    var body: some View {
        HStack(spacing: 0) {
            if sideRail { SideTabRail(selection: $tab, badges: [.chat: api.unreadTotal, .mehr: api.overtimePending.count]) }
            TabView(selection: $tab) {
                ProjectsView()
                    .offlineBanner()
                    .toolbar(sideRail ? .hidden : .automatic, for: .tabBar)
                    .tabItem { Label(AppTab.projekte.title, systemImage: AppTab.projekte.icon) }
                    .tag(AppTab.projekte)
                ChatListView()
                    .offlineBanner()
                    .toolbar(sideRail ? .hidden : .automatic, for: .tabBar)
                    .tabItem { Label(AppTab.chat.title, systemImage: AppTab.chat.icon) }
                    .badge(api.unreadTotal)
                    .tag(AppTab.chat)
                CalendarView()
                    .offlineBanner()
                    .toolbar(sideRail ? .hidden : .automatic, for: .tabBar)
                    .tabItem { Label(AppTab.kalender.title, systemImage: AppTab.kalender.icon) }
                    .tag(AppTab.kalender)
                CustomersView()
                    .offlineBanner()
                    .toolbar(sideRail ? .hidden : .automatic, for: .tabBar)
                    .tabItem { Label(AppTab.kunden.title, systemImage: AppTab.kunden.icon) }
                    .tag(AppTab.kunden)
                MoreView()
                    .offlineBanner()
                    .toolbar(sideRail ? .hidden : .automatic, for: .tabBar)
                    .tabItem { Label(AppTab.mehr.title, systemImage: AppTab.mehr.icon) }
                    .badge(api.overtimePending.count)
                    .tag(AppTab.mehr)
            }
        }
        .task {
            // Markierung am Chat-Tab aktuell halten (Demo: einmal genügt)
            _ = try? await api.chats()
            await api.refreshOvertimePending()
            await api.refreshNews()
            guard !api.isDemo else { return }
            await PushCenter.shared.start(api)
            // Projekte und Termine für unterwegs ohne Netz auf dem iPhone speichern
            await api.prefetchForOffline()
            var round = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                _ = try? await api.chats()
                await api.refreshNews()
                // Überstunden-Anträge eilen weniger: einmal pro Minute
                round += 1
                if round % 3 == 0 { await api.refreshOvertimePending() }
            }
        }
        .onAppear { openRequestedTab() }
        .onChange(of: AppRouter.shared.tab) { openRequestedTab() }
        .onChange(of: scenePhase) { _, phase in
            // Beim Zurückkehren in die App den gespeicherten Stand auffrischen (höchstens alle 10 Minuten)
            if phase == .active {
                Task { await api.prefetchForOffline() }
                Task { await api.refreshNews() }
                // Neue Rolle oder umgeschaltete Funktionen ohne Neustart übernehmen
                Task { await auth.reloadUser() }
            }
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

/// Senkrechte Leiste links (iPhone quer) mit denselben Bereichen wie die Leiste unten
struct SideTabRail: View {
    @Binding var selection: AppTab
    /// Zahl offener Dinge je Bereich
    let badges: [AppTab: Int]

    var body: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { selection = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon)
                            .font(.system(size: 19))
                            .overlay(alignment: .topTrailing) {
                                if let count = badges[t], count > 0 {
                                    Text("\(count)")
                                        .font(JKFont.semibold(10))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .background(Capsule().fill(Color.jkBlue))
                                        .offset(x: 10, y: -6)
                                }
                            }
                        Text(t.title).font(JKFont.medium(10))
                    }
                    .foregroundStyle(selection == t ? Color.jkBlue : Color.jkMuted)
                    .frame(width: 64, height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(selection == t ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .frame(width: 68)
        .background(Color.jkBackground2.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Color.jkLine).frame(width: 1).ignoresSafeArea() }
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
    /// Hell/Dunkel gilt nur für dieses Gerät
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system.rawValue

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
                    Section {
                        NavigationLink { OvertimeView() } label: { Label("Meine Überstunden", systemImage: "clock").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        if api.overtimePending.canApprove {
                            NavigationLink { OvertimeRequestsView() } label: { Label("Anträge freigeben", systemImage: "checkmark.circle").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                                .badge(api.overtimePending.count)
                        }
                        if api.overtimePending.canManage {
                            NavigationLink { OvertimeAccountsView() } label: { Label("Stundenkonten", systemImage: "person.2").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                    if !auth.isDemo {
                        Section {
                            Button { changePassword = true } label: { Label("Passwort ändern", systemImage: "key") }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    if user.managesUsers {
                        Section {
                            NavigationLink("Mitarbeiter und Rollen") { TeamView() }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                }
                Section {
                    Picker("Darstellung", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                } header: {
                    Text("Darstellung").font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
                } footer: {
                    Text("„Wie iPhone“ wechselt mit dem iPhone zwischen hell und dunkel. Die Schriftgröße folgt der Textgröße aus den iPhone-Einstellungen (Anzeige & Helligkeit › Textgröße).")
                        .font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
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
            .task { await api.refreshOvertimePending() }
        }
    }
}
