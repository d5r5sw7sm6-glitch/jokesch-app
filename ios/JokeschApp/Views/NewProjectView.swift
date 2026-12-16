import SwiftUI

struct NewProjectView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    let onCreated: (Project) -> Void

    @State private var customers: [Customer] = []
    @State private var users: [AppUser] = []
    @State private var customerId: String?
    @State private var newCustomerName = ""
    @State private var name = ""
    @State private var description = ""
    @State private var allMembers = false
    @State private var memberIds = Set<String>()
    @State private var saving = false
    @State private var error: String?

    private var isNewCustomer: Bool { customerId == nil }
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!isNewCustomer || !newCustomerName.trimmingCharacters(in: .whitespaces).isEmpty)
            && !saving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Kunde") {
                    Picker("Kunde", selection: $customerId) {
                        Text("Neuer Kunde").tag(String?.none)
                        ForEach(customers) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if isNewCustomer {
                        TextField("Name des Kunden", text: $newCustomerName)
                    }
                }
                .listRowBackground(Color.jkSurface)

                Section("Projekt") {
                    TextField("Projektname, z. B. Heimkino Keller", text: $name)
                    TextField("Beschreibung", text: $description, axis: .vertical).lineLimit(2...5)
                }
                .listRowBackground(Color.jkSurface)

                Section {
                    Toggle("Alle Mitarbeiter", isOn: $allMembers)
                    if !allMembers {
                        ForEach(users.filter(\.active)) { u in
                            Toggle(u.displayName, isOn: Binding(
                                get: { memberIds.contains(u.id) },
                                set: { on in if on { _ = memberIds.insert(u.id) } else { _ = memberIds.remove(u.id) } }
                            ))
                        }
                    }
                } header: {
                    Text("Mitglieder")
                } footer: {
                    Text("Mitglieder sehen das Projekt, seinen Chat und den OpenCloud-Ordner.")
                }
                .listRowBackground(Color.jkSurface)

                if let error {
                    Text(error).foregroundStyle(.red).listRowBackground(Color.clear)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Neues Projekt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anlegen") { Task { await save() } }.disabled(!canSave)
                }
            }
            .task {
                async let c = api.customers()
                async let u = api.users()
                customers = (try? await c) ?? []
                users = (try? await u) ?? []
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            var cid = customerId
            if cid == nil {
                let c = try await api.createCustomer(NewCustomer(name: newCustomerName.trimmingCharacters(in: .whitespaces)))
                customers.append(c)
                customerId = c.id
                cid = c.id
            }
            let p = try await api.createProject(NewProject(
                customerId: cid!,
                name: name.trimmingCharacters(in: .whitespaces),
                description: description.isEmpty ? nil : description,
                allMembers: allMembers,
                memberIds: Array(memberIds)
            ))
            onCreated(p)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
