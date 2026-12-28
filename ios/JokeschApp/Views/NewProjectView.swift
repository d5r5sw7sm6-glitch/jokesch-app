import SwiftUI
import UIKit

struct NewProjectView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    let onCreated: (Project) -> Void

    private enum Field: Hashable { case customerName, address, zip, city, phone, name, description }

    @State private var customers: [Customer] = []
    @State private var users: [AppUser] = []
    @State private var customerId: String?
    @State private var newCustomer = NewCustomer(name: "")
    @State private var requestId = UUID().uuidString
    @State private var name = ""
    @State private var description = ""
    @State private var allMembers = false
    @State private var memberIds = Set<String>()
    @State private var contacts: [ProjectContact] = []
    @State private var editingContact: ProjectContact?
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private var isNewCustomer: Bool { customerId == nil }
    private var selectedCustomer: Customer? { customers.first { $0.id == customerId } }
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!isNewCustomer || !newCustomer.name.trimmingCharacters(in: .whitespaces).isEmpty)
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
                        TextField("Name des Kunden", text: $newCustomer.name)
                            .textContentType(.name).focused($focus, equals: .customerName)
                            .submitLabel(.next).onSubmit { focus = .address }
                        TextField("Straße und Hausnummer", text: optional(\.address))
                            .textContentType(.fullStreetAddress).focused($focus, equals: .address)
                            .submitLabel(.next).onSubmit { focus = .zip }
                        HStack {
                            TextField("PLZ", text: optional(\.zip))
                                .keyboardType(.numberPad).textContentType(.postalCode)
                                .frame(width: 80).focused($focus, equals: .zip)
                            Divider()
                            TextField("Ort", text: optional(\.city))
                                .textContentType(.addressCity).focused($focus, equals: .city)
                                .submitLabel(.next).onSubmit { focus = .phone }
                        }
                        TextField("Telefonnummer", text: optional(\.phone))
                            .keyboardType(.phonePad).textContentType(.telephoneNumber).focused($focus, equals: .phone)
                    } else if let c = selectedCustomer {
                        if let a = c.fullAddress { Label(a, systemImage: "mappin.and.ellipse").foregroundStyle(Color.jkMuted) }
                        if let p = c.phone, !p.isEmpty { Label(p, systemImage: "phone").foregroundStyle(Color.jkMuted) }
                    }
                }
                .listRowBackground(Color.jkSurface)

                Section("Projekt") {
                    TextField("Projektname, z. B. Heimkino Keller", text: $name)
                        .focused($focus, equals: .name).submitLabel(.next).onSubmit { focus = .description }
                    TextField("Beschreibung", text: $description, axis: .vertical).lineLimit(2...5)
                        .focused($focus, equals: .description)
                }
                .listRowBackground(Color.jkSurface)

                ContactsSection(contacts: $contacts, editing: $editingContact)
                    .listRowBackground(Color.jkSurface)

                // Mitglieder legen nur Admins und Werkstattleiter fest
                if auth.user?.managesMembers == true {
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
                    Text("Mitglieder sehen das Projekt, seinen Chat und den Projektordner.")
                }
                .listRowBackground(Color.jkSurface)
                }

                if let error {
                    Text(error).foregroundStyle(.red).listRowBackground(Color.clear)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            // Tastatur: "Fertig" und Scrollen blenden sie aus, damit der untere Teil erreichbar bleibt
            .keyboardDismissable()
            .contactEditor(editing: $editingContact, contacts: $contacts)
            .jkDiscardGuard([customerId, newCustomer.name, newCustomer.address, newCustomer.zip, newCustomer.city, newCustomer.phone,
                             name, description, allMembers, memberIds, contacts])
            .navigationTitle("Neues Projekt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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

    private func optional(_ key: WritableKeyPath<NewCustomer, String?>) -> Binding<String> {
        Binding(get: { newCustomer[keyPath: key] ?? "" }, set: { newCustomer[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func save() async {
        UIApplication.shared.hideKeyboard()
        saving = true
        defer { saving = false }
        do {
            var cid = customerId
            if cid == nil {
                var nc = newCustomer
                nc.name = nc.name.trimmingCharacters(in: .whitespaces)
                let c = try await api.createCustomer(nc)
                customers.append(c)
                customerId = c.id
                cid = c.id
            }
            let p = try await api.createProject(NewProject(
                id: requestId,
                customerId: cid!,
                name: name.trimmingCharacters(in: .whitespaces),
                description: description.isEmpty ? nil : description,
                allMembers: allMembers,
                memberIds: Array(memberIds),
                contacts: contacts
            ))
            onCreated(p)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
