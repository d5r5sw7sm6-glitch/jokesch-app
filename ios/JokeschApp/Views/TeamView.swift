import SwiftUI

/// Benutzerverwaltung für Admins und Werkstattleiter mit diesem Recht: Konten anlegen, Rollen vergeben, Passwörter zurücksetzen, Konten sperren.
struct TeamView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State private var users: [AppUser] = []
    @State private var error: String?
    @State private var showNew = false
    @State private var resetFor: AppUser?
    @State private var rightsFor: AppUser?
    @State private var colorFor: AppUser?
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Sehr große Schrift: Rolle und Schalter untereinander, damit die Rolle nicht umbricht
    private var roleRow: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
    }

    /// Admins, Werkstattleiter und Buchhaltung ändert nur ein Admin
    private func locked(_ u: AppUser) -> Bool { auth.user?.role != .admin && u.role.isAdminOnly }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            ForEach($users) { $u in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.displayName).font(JKFont.medium(16))
                            Text(u.username).font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                            if let cat = u.hiwCategory {
                                HStack(spacing: 6) {
                                    HiwColorDot(color: cat.color, size: 10)
                                    Text("HIW: \(cat.name)").font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        if !u.active { Text("gesperrt").font(JKFont.light(12)).foregroundStyle(.orange) }
                        Spacer()
                        if !locked(u) {
                            Menu {
                                Button { colorFor = u } label: { Label("Farbe im HIW-Kalender", systemImage: "paintpalette") }
                                // Rechte für Überstunden und Funktionen vergibt nur ein Admin
                                if auth.user?.role == .admin {
                                    Button { rightsFor = u } label: {
                                        if u.role == .werkstattleiter {
                                            Label("Funktionen freischalten", systemImage: "switch.2")
                                        } else {
                                            Label("Rechte für Überstunden und Urlaub", systemImage: "clock.badge.checkmark")
                                        }
                                    }
                                }
                                if auth.user?.mayResetPassword(of: u) == true {
                                    Button { resetFor = u } label: { Label("Passwort neu setzen", systemImage: "key") }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(Color.jkMuted)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Weitere Aktionen für \(u.displayName)")
                        }
                    }
                    roleRow {
                        Picker("Rolle", selection: Binding(get: { u.role }, set: { r in update(u, UserUpdate(role: r)) })) {
                            ForEach(Role.allCases.filter { auth.user?.role == .admin || !$0.isAdminOnly || $0 == u.role }) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        Toggle("Aktiv", isOn: Binding(get: { u.active }, set: { a in update(u, UserUpdate(active: a)) }))
                            .labelsHidden()
                    }
                    .disabled(u.id == auth.user?.id || locked(u))
                    if u.role == .werkstattleiter && !locked(u) {
                        Button { rightsFor = u } label: {
                            Label("Funktionen freischalten", systemImage: "switch.2")
                                .lineLimit(nil)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(JKFont.medium(14))
                        .buttonStyle(.borderless)
                    }
                }
                // Trennlinie in jeder Zeile gleich weit links, auch unter dem Knopf mit Symbol
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .listRowBackground(Color.jkSurface)
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Mitarbeiter")
        .toolbar {
            Button { showNew = true } label: { Image(systemName: "person.badge.plus") }
                .accessibilityLabel("Neues Konto")
        }
        .sheet(isPresented: $showNew) {
            NewUserSheet { created in users.append(created) }
        }
        .sheet(item: $rightsFor) { u in
            RightsView(user: u) { updated in
                if let i = users.firstIndex(where: { $0.id == updated.id }) { users[i] = updated }
            }
        }
        .sheet(item: $colorFor) { u in
            HiwColorSheet(user: u) { updated in
                if let i = users.firstIndex(where: { $0.id == updated.id }) { users[i] = updated }
            }
        }
        .sheet(item: $resetFor) { u in
            PasswordSheet(title: "Neues Passwort",
                          hint: "Für \(u.displayName). Teile das neue Passwort dem Mitarbeiter persönlich mit. Bestehende Anmeldungen werden beendet.",
                          askCurrent: false) { _, new in
                try await api.resetPassword(of: u.id, to: new)
            }
        }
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

/// Neues Konto anlegen. Die Rollen Admin, Werkstattleiter und Buchhaltung vergibt nur ein Admin.
struct NewUserSheet: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    let onCreated: (AppUser) -> Void

    @State private var displayName = ""
    @State private var username = ""
    @State private var email = ""
    @State private var role: Role = .mitarbeiter
    @State private var password = ""
    @State private var error: String?
    @State private var saving = false

    private var valid: Bool {
        !displayName.trimmingCharacters(in: .whitespaces).isEmpty && username.count >= 2 && password.count >= 8
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, z. B. Max Keller", text: $displayName)
                        .textContentType(.name)
                        .onChange(of: displayName) { old, new in
                            // Benutzername automatisch vorschlagen, solange er nicht selbst geändert wurde
                            if username.isEmpty || username == Self.suggest(old) { username = Self.suggest(new) }
                        }
                    TextField("Benutzername", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("E-Mail (optional)", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    Picker("Rolle", selection: $role) {
                        ForEach(Role.allCases.filter { auth.user?.role == .admin || !$0.isAdminOnly }) { Text($0.title).tag($0) }
                    }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    SecureField("Start-Passwort (mind. 8 Zeichen)", text: $password)
                } footer: {
                    Text("Teile Benutzername und Passwort dem Mitarbeiter persönlich mit. Er kann das Passwort danach unter „Mehr“ ändern.")
                }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Neues Konto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anlegen") { Task { await save() } }.disabled(!valid || saving)
                }
            }
        }
    }

    /// "Max Keller" → "max.keller"
    static func suggest(_ name: String) -> String {
        let map: [Character: String] = ["ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"]
        return name.lowercased()
            .split(separator: " ")
            .map { part in part.map { map[$0] ?? String($0) }.joined() }
            .joined(separator: ".")
            .filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
            .folding(options: .diacriticInsensitive, locale: .current)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let created = try await api.createUser(NewUser(
                username: username.trimmingCharacters(in: .whitespaces),
                displayName: displayName.trimmingCharacters(in: .whitespaces),
                email: email.isEmpty ? nil : email, role: role, password: password))
            onCreated(created)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Passwort setzen: eigenes ändern (mit aktuellem Passwort) oder als Admin neu setzen.
struct PasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let hint: String
    let askCurrent: Bool
    let onSave: (String, String) async throws -> Void

    @State private var current = ""
    @State private var new = ""
    @State private var repeated = ""
    @State private var error: String?
    @State private var saving = false
    @State private var done = false

    private var valid: Bool { (!askCurrent || !current.isEmpty) && new.count >= 8 && new == repeated }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if askCurrent { SecureField("Aktuelles Passwort", text: $current).textContentType(.password) }
                    SecureField("Neues Passwort (mind. 8 Zeichen)", text: $new).textContentType(.newPassword)
                    SecureField("Neues Passwort wiederholen", text: $repeated).textContentType(.newPassword)
                } footer: {
                    Text(hint)
                }
                .listRowBackground(Color.jkSurface)
                if !repeated.isEmpty && new != repeated {
                    Text("Die Passwörter stimmen nicht überein.").foregroundStyle(.orange).listRowBackground(Color.clear)
                }
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
                if done {
                    Label("Passwort gespeichert", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.jkBlue).listRowBackground(Color.clear)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(done ? "Fertig" : "Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        saving = true
                        Task {
                            do {
                                try await onSave(current, new)
                                error = nil
                                done = true
                                try? await Task.sleep(for: .seconds(1))
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                            saving = false
                        }
                    }
                    .disabled(!valid || saving || done)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
