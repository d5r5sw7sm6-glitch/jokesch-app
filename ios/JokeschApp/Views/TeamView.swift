import SwiftUI

/// Benutzerverwaltung für Admins: Rollen vergeben, Konten sperren.
/// Neue Mitarbeiter erscheinen hier nach ihrer ersten Anmeldung mit ihrem OpenCloud-Konto.
struct TeamView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State private var users: [AppUser] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            ForEach($users) { $u in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(u.displayName).font(JKFont.medium(16))
                        if !u.active { Text("gesperrt").font(JKFont.light(12)).foregroundStyle(.orange) }
                    }
                    HStack {
                        Picker("Rolle", selection: Binding(get: { u.role }, set: { r in update(u, UserUpdate(role: r)) })) {
                            ForEach(Role.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                        Spacer()
                        Toggle("Aktiv", isOn: Binding(get: { u.active }, set: { a in update(u, UserUpdate(active: a)) }))
                            .labelsHidden()
                    }
                    .disabled(u.id == auth.user?.id)
                }
                .listRowBackground(Color.jkSurface)
            }
        }
        .font(JKFont.regular(16))
        .jkScreen()
        .navigationTitle("Mitarbeiter")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { users = try await api.users() } catch { self.error = error.localizedDescription }
    }

    private func update(_ u: AppUser, _ change: UserUpdate) {
        Task {
            do {
                let updated = try await api.updateUser(u.id, change)
                if let i = users.firstIndex(where: { $0.id == updated.id }) { users[i] = updated }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
