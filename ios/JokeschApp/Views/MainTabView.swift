import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case projekte, chat, kalender, kunden, lieferscheine, mehr

    /// Eigener Reiter für Lieferscheine nur auf dem iPad. Die Leiste des iPhones fasst nur fünf, dort stehen sie unter „Mehr“
    @MainActor static var shown: [AppTab] {
        let hasNotes = UIDevice.current.userInterfaceIdiom == .pad && !JKPlatform.isMac
        return allCases.filter { $0 != .lieferscheine || hasNotes }
    }

    var title: String {
        switch self {
        case .projekte: "Projekte"
        case .chat: "Chat"
        case .kalender: "Kalender"
        case .kunden: "Kunden"
        // Kurz, sonst passen auf dem iPad hochkant nicht alle Reiter in die Leiste
        case .lieferscheine: "LS"
        case .mehr: "Mehr"
        }
    }

    var icon: String {
        switch self {
        case .projekte: "folder"
        case .chat: "bubble.left.and.bubble.right"
        case .kalender: "calendar"
        case .kunden: "person.crop.rectangle.stack"
        case .lieferscheine: "signature"
        case .mehr: "ellipsis.circle"
        }
    }

    /// Symbol in der Leiste unten: Ab iOS 26 bringt „Mehr“ seinen Kreis schon mit
    var barIcon: String {
        if self == .mehr, #available(iOS 26.0, *) { return "ellipsis" }
        return icon
    }

    /// „Mehr“ steht ab iOS 26 ganz rechts in einer eigenen runden Blase, nur mit Symbol.
    /// iOS 26 trennt dafür den Reiter mit der Rolle „Suche“ ab, seit iOS 27 gibt es dafür `.prominent`.
    @available(iOS 18.0, *)
    var role: TabRole? {
        guard self == .mehr else { return nil }
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        if #available(iOS 26.0, *) { return .search }
        return nil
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

    /// Zahl offener Dinge je Bereich
    private var badges: [AppTab: Int] { [.chat: api.unreadTotal, .mehr: api.overtimePending.count + (api.leavePending?.count ?? 0)] }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $tab) {
                ForEach(AppTab.shown, id: \.self) { t in
                    Tab(value: t, role: t.role) { page(t) } label: { barLabel(t) }
                        .badge(badges[t] ?? 0)
                }
            }
        } else {
            TabView(selection: $tab) {
                ForEach(AppTab.shown, id: \.self) { t in
                    page(t)
                        .tabItem { barLabel(t) }
                        .badge(badges[t] ?? 0)
                        .tag(t)
                }
            }
        }
    }

    /// In der Leiste unten steht nur das Symbol, den Namen liest VoiceOver vor.
    /// Das iPad hat die Leiste oben und zeigt dort nur Namen, die bleiben.
    @ViewBuilder
    private func barLabel(_ t: AppTab) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            Label(t.title, systemImage: t.barIcon)
        } else {
            Image(systemName: t.barIcon).accessibilityLabel(t.title)
        }
    }

    private func page(_ tab: AppTab) -> some View {
        Group {
            switch tab {
            case .projekte: ProjectsView()
            case .chat: ChatListView()
            case .kalender: CalendarView()
            case .kunden: CustomersView()
            case .lieferscheine: NavigationStack { DeliveryNotesView().jkLogoToolbar() }
            case .mehr: MoreView()
            }
        }
        .offlineBanner()
        .toolbar(sideRail || JKPlatform.isMac ? .hidden : .automatic, for: .tabBar)
    }

    var body: some View {
        HStack(spacing: 0) {
            if JKPlatform.isMac { MacSidebar(selection: $tab, badges: badges) }
            else if sideRail { SideTabRail(selection: $tab, badges: badges) }
            tabs
        }
        .task {
            if let user = auth.user, user.role == .admin { PrivateCalendar.shared.start(userId: user.id, demo: auth.isDemo) }
            // Markierung am Chat-Tab aktuell halten (Demo: einmal genügt)
            _ = try? await api.chats()
            await api.refreshOvertimePending()
            await api.refreshNews()
            guard !api.isDemo else { return }
            await DeliveryNoteStore.shared.sync(api)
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
        .onAppear {
            openRequestedTab()
            MacWindow.limitSize()
        }
        .onChange(of: AppRouter.shared.tab) { openRequestedTab() }
        // Netz wieder da: ohne Netz ausgefüllte Lieferscheine sofort übertragen
        .onChange(of: api.isOffline) { _, offline in
            if !offline { Task { await DeliveryNoteStore.shared.sync(api) } }
        }
        .onChange(of: scenePhase) { _, phase in
            // Beim Zurückkehren in die App den gespeicherten Stand auffrischen (höchstens alle 10 Minuten)
            if phase == .background { PrivateCalendar.shared.scheduleRefresh() }
            if phase == .active {
                Task { await PrivateCalendar.shared.sync() }
                Task { await api.prefetchForOffline() }
                Task { await api.refreshNews() }
                Task { await DeliveryNoteStore.shared.sync(api) }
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
            ForEach(AppTab.shown, id: \.self) { t in
                Button { selection = t } label: {
                    Image(systemName: t.icon)
                        .font(.system(size: 22))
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

/// Versionsnummer der App, klein in Jokesch-Blau auf schwarz (auch im hellen Modus)
struct AppVersionLabel: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        Text("Version: \(version)")
            .font(JKFont.regular(11))
            // auf Schwarz immer das hellere Blau, das dunkle aus dem hellen Modus wäre schlecht lesbar
            .foregroundStyle(Color(hex: 0x4FA8E4))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MoreView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(APIClient.self) private var api
    @State private var changePassword = false
    @State private var signingOut = false
    @State private var question: JKQuestion?
    @State private var showSecurity = false
    /// Aus einer Mitteilung geöffnet, auf dieser Seite
    @State private var leavePage: LeaveView.Page?
    @State private var showLeave = false
    private var lock: AppLock { .shared }
    /// Hell/Dunkel gilt nur für dieses Gerät
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system.rawValue

    var body: some View {
        NavigationStack {
            List {
                if JKPlatform.isMac {
                    // Überschrift über den Karten statt in der Leiste ganz links
                    Text("Mehr").font(JKMac.heavy(26)).foregroundStyle(Color.jkText)
                        .accessibilityAddTraits(.isHeader)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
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
                    if NoteLayout.isPhone {
                        Section {
                            NavigationLink { DeliveryNotesView() } label: { Label("Lieferscheine", systemImage: AppTab.lieferscheine.icon).dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    Section {
                        NavigationLink { OvertimeView() } label: { Label("Meine Überstunden", systemImage: "clock").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        if api.overtimePending.canApprove {
                            NavigationLink { OvertimeRequestsView() } label: { Label("Anträge freigeben", systemImage: "checkmark.circle").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                                .badge(api.overtimePending.count)
                        }
                        if api.overtimePending.canManage {
                            NavigationLink { OvertimeAccountsView() } label: { Label("Stundenkonten", systemImage: "person.2").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        }
                        if let leave = api.leavePending {
                            NavigationLink { LeaveView() } label: { Label("Urlaub", systemImage: "sun.max").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                                .badge(leave.count)
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                    if user.role == .admin {
                        Section {
                            NavigationLink { PrivateCalendarView() } label: { Label("Privater Kalender", systemImage: "eye.slash").dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    if !auth.isDemo {
                        Section {
                            Button { changePassword = true } label: { Label("Passwort ändern", systemImage: "key") }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    if user.managesUsers {
                        Section {
                            NavigationLink("Mitarbeiter und Rollen") { TeamView() }
                            if user.role == .admin {
                                NavigationLink("Sicherheit") { SecurityView() }
                            }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                }
                Section {
                    Toggle("App mit \(lock.method) sperren",
                           isOn: Binding(get: { lock.enabled }, set: { on in Task { await lock.setEnabled(on) } }))
                } footer: {
                    Text(lock.error ?? "Beim Start und nach einer Minute im Hintergrund muss die App entsperrt werden. Gilt nur für dieses Gerät.")
                        .font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    Picker("Darstellung", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                } header: {
                    Text("Darstellung").font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
                } footer: {
                    Text(JKPlatform.isMac ? "„Wie Mac“ wechselt mit dem Mac zwischen hell und dunkel."
                         : "„Wie iPhone“ wechselt mit dem iPhone zwischen hell und dunkel. Die Schriftgröße folgt der Textgröße aus den iPhone-Einstellungen (Anzeige & Helligkeit › Textgröße).")
                        .font(JKFont.light(13))
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    Button(auth.isDemo ? "Demo beenden" : "Abmelden", role: .destructive) { Task { await signOut() } }
                        .disabled(signingOut)
                } footer: {
                    if signingOut { Text("Lieferscheine werden noch übertragen …").font(JKFont.light(13)) }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    AppVersionLabel()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .listRowInsets(EdgeInsets())
                }
                .listRowBackground(Color.clear)
            }
            .font(JKFont.regular(16))
            .frame(maxWidth: JKPlatform.isMac ? JKMac.pt(560) : 760)
            .frame(maxWidth: .infinity)
            .jkScreen()
            .navigationTitle("Mehr")
            .jkMacHideBar()
            .navigationDestination(isPresented: $showSecurity) { SecurityView() }
            .navigationDestination(isPresented: $showLeave) { LeaveView(start: leavePage) }
            .jkQuestion($question)
            .onAppear { openSecurity(); openLeave() }
            .onChange(of: AppRouter.shared.leave) { openLeave() }
            .onChange(of: AppRouter.shared.security) { openSecurity() }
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

    /// Vorher übertragen, was nur auf diesem Gerät liegt; klappt das nicht, nachfragen
    private func signOut() async {
        let store = DeliveryNoteStore.shared
        if !auth.isDemo && !store.pending.isEmpty {
            let session = auth.sessionId
            signingOut = true
            await store.sync(api)
            signingOut = false
            guard session == auth.sessionId else { return }
            if !store.pending.isEmpty {
                question = JKQuestion(title: "Trotzdem abmelden?", message: DeliveryNoteStore.pendingText(store.pending.count), button: "Abmelden") { auth.signOut() }
                return
            }
        }
        auth.signOut()
    }

    /// Aus einer Mitteilung oder Neuigkeit zum Urlaub
    private func openLeave() {
        guard let page = AppRouter.shared.leave else { return }
        AppRouter.shared.leave = nil
        leavePage = page
        showLeave = true
    }

    /// Aus der Mitteilung „Internetadresse gesperrt“
    private func openSecurity() {
        guard AppRouter.shared.security else { return }
        AppRouter.shared.security = false
        if auth.user?.role == .admin { showSecurity = true }
    }
}
