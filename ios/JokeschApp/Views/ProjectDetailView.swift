import SwiftUI

struct ProjectDetailView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State var project: Project
    @State private var users: [AppUser] = []
    @State private var editMembers = false

    private var members: [AppUser] {
        project.allMembers ? users.filter(\.active) : users.filter { project.memberIds.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(project.customerName.uppercased())
                        .font(JKFont.medium(12)).foregroundStyle(Color.jkBlue)
                    Text(project.name).font(JKFont.heavy(28)).foregroundStyle(Color.jkText)
                    if let d = project.description, !d.isEmpty {
                        Text(d).font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
                    }
                }
                .padding(.vertical, 6)
                if let e = project.syncError {
                    Label("OpenCloud-Abgleich fehlgeschlagen: \(e)", systemImage: "exclamationmark.triangle")
                        .font(JKFont.light(13)).foregroundStyle(.orange)
                }
            }
            .listRowBackground(Color.clear)

            Section("Dateien") {
                if let s = project.opencloudWebUrl, let url = URL(string: s) {
                    Link(destination: url) { Label("Ordner in OpenCloud öffnen", systemImage: "folder") }
                }
                Label("Fotos aufnehmen und hochladen (Phase 2)", systemImage: "camera")
                    .foregroundStyle(Color.jkMuted)
            }
            .listRowBackground(Color.jkSurface)

            Section {
                ForEach(members) { u in
                    Text(u.displayName)
                }
            } header: {
                HStack {
                    Text(project.allMembers ? "Mitglieder: alle Mitarbeiter" : "Mitglieder")
                    Spacer()
                    if auth.user?.role.canManageProjects == true {
                        Button("Bearbeiten") { editMembers = true }.font(JKFont.medium(13))
                    }
                }
            }
            .listRowBackground(Color.jkSurface)
        }
        .font(JKFont.regular(16))
        .jkScreen()
        .navigationBarTitleDisplayMode(.inline)
        .task { users = (try? await api.users()) ?? [] }
        .sheet(isPresented: $editMembers) {
            MemberPickerSheet(users: users, allMembers: project.allMembers, selected: Set(project.memberIds)) { all, ids in
                project = try await api.updateMembers(project.id, MemberUpdate(allMembers: all, memberIds: Array(ids)))
            }
        }
    }
}

/// Auswahl der Projektmitglieder: einzelne Mitarbeiter oder alle.
struct MemberPickerSheet: View {
    let users: [AppUser]
    @State var allMembers: Bool
    @State var selected: Set<String>
    let onSave: (Bool, Set<String>) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            List {
                Toggle("Alle Mitarbeiter", isOn: $allMembers).listRowBackground(Color.jkSurface)
                if !allMembers {
                    Section("Mitarbeiter") {
                        ForEach(users.filter(\.active)) { u in
                            Button {
                                if selected.contains(u.id) { _ = selected.remove(u.id) } else { _ = selected.insert(u.id) }
                            } label: {
                                HStack {
                                    Text(u.displayName).foregroundStyle(Color.jkText)
                                    Spacer()
                                    if selected.contains(u.id) { Image(systemName: "checkmark").foregroundStyle(Color.jkBlue) }
                                }
                            }
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Mitglieder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        saving = true
                        Task {
                            do { try await onSave(allMembers, selected); dismiss() }
                            catch { self.error = error.localizedDescription }
                            saving = false
                        }
                    }
                    .disabled(saving)
                }
            }
        }
    }
}
