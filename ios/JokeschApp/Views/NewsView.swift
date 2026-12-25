import SwiftUI
import UserNotifications

/// Glocke oben rechts mit zwei Zahlen: orange = nur für dich, blau = Neues für alle
struct NewsBell: View {
    @Environment(APIClient.self) private var api
    @State private var showNews = false

    var body: some View {
        Button { showNews = true } label: {
            Image(systemName: api.news.total > 0 ? "bell.fill" : "bell")
                .frame(width: 44, height: 32)
                .overlay(alignment: .topTrailing) { count(api.news.personalCount, .jkPersonal) }
                .overlay(alignment: .bottomTrailing) { count(api.news.generalCount, .jkBlue) }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("Neuigkeiten")
        .sheet(isPresented: $showNews) { NewsView() }
    }

    private var label: String {
        guard api.news.total > 0 else { return "Neuigkeiten, nichts Neues" }
        return "Neuigkeiten, \(api.news.personalCount) nur für dich, \(api.news.generalCount) für alle"
    }

    @ViewBuilder
    private func count(_ n: Int, _ color: Color) -> some View {
        if n > 0 {
            Text(n > 99 ? "99+" : "\(n)")
                .font(.custom("Poppins-SemiBold", fixedSize: 10))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 15, minHeight: 15)
                .background(color, in: Capsule())
        }
    }
}

/// Alles Neue auf einen Blick, getrennt nach „Nur für dich“ und „Neues für alle“.
/// Termine, Projekte und Überstunden gelten danach als gelesen; Chats erst, wenn man sie öffnet.
struct NewsView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    /// Stand beim Öffnen, damit nichts verschwindet, während man liest
    @State private var items: [NewsItem] = []
    @State private var loaded = false
    @State private var notificationsOff = false

    var body: some View {
        NavigationStack {
            List {
                if notificationsOff {
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Mitteilungen sind ausgeschaltet. Hier in den Einstellungen erlauben, damit die Zahl am App-Symbol stimmt.",
                              systemImage: "bell.slash")
                            .font(JKFont.regular(14))
                    }
                    .listRowBackground(Color.jkSurface)
                }
                section("Nur für dich", items.filter(\.personal), .jkPersonal)
                section("Neues für alle", items.filter { !$0.personal }, .jkBlue)
            }
            .overlay {
                if loaded && items.isEmpty {
                    ContentUnavailableView("Nichts Neues", systemImage: "checkmark.circle",
                                           description: Text("Du bist auf dem neuesten Stand."))
                        .allowsHitTesting(false)
                }
            }
            .jkScreen()
            .navigationTitle("Neuigkeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .task {
                await api.refreshNews()
                items = api.news.items
                loaded = true
                if !api.isDemo {
                    notificationsOff = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
                }
            }
            .onDisappear {
                let seen = items.filter(\.readOnView).map(\.id)
                if !seen.isEmpty { Task { await api.markNewsRead(seen) } }
            }
        }
        .tint(.jkBlue)
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [NewsItem], _ color: Color) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { item in
                    Button {
                        dismiss()
                        AppRouter.shared.open(item.kind, ref: item.ref)
                    } label: { NewsRow(item: item, color: color) }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(title).font(JKFont.semibold(14)).foregroundStyle(color)
            }
            .listRowBackground(Color.jkSurface)
        }
    }
}

private struct NewsRow: View {
    let item: NewsItem
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.15), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(JKFont.semibold(15)).foregroundStyle(Color.jkText)
                Text(item.body).font(JKFont.regular(13)).foregroundStyle(Color.jkText).lineLimit(3)
                if let date = item.date {
                    Text(date, format: .relative(presentation: .named)).font(JKFont.regular(12)).foregroundStyle(Color.jkMuted)
                }
            }
            Spacer(minLength: 0)
            if item.count > 1 {
                Text("\(item.count)")
                    .font(JKFont.semibold(12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(color, in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch item.kind {
        case .chat: AppTab.chat.icon
        case .termin: AppTab.kalender.icon
        case .projekt: AppTab.projekte.icon
        case .ueberstunden: "clock"
        case .antraege: "checkmark.circle"
        case .sicherheit: "lock.shield"
        case .urlaub: "sun.max"
        case .sonstiges: "bell"
        }
    }
}
