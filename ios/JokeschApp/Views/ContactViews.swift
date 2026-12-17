import SwiftUI

/// Zeile für einen Beteiligten (Architekt, Handwerker) mit Rolle, Firma und Telefon.
struct ContactRow: View {
    let contact: ProjectContact

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: contact.role.icon)
                .foregroundStyle(Color.jkBlue)
                .frame(width: 32, height: 32)
                .background(Color.jkBlue.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name).font(JKFont.medium(15)).foregroundStyle(Color.jkText)
                Text([contact.role.title, contact.company].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                    .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
            Spacer()
            if let phone = contact.phone, !phone.isEmpty,
               let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                Link(destination: url) {
                    Image(systemName: "phone.fill").foregroundStyle(Color.jkBlue)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(contact.name) anrufen")
            }
        }
    }
}

/// Formular für einen Beteiligten: Rolle aus einer Auswahl, Name, Firma, Kontakt.
struct ContactEditorSheet: View {
    @State var contact: ProjectContact
    let onSave: (ProjectContact) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Rolle", selection: $contact.role) {
                        ForEach(ContactRole.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    TextField("Name", text: $contact.name).textContentType(.name).focused($focused)
                    TextField("Firma", text: binding(\.company)).textContentType(.organizationName).focused($focused)
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    TextField("Telefon", text: binding(\.phone)).keyboardType(.phonePad).textContentType(.telephoneNumber)
                        .focused($focused)
                    TextField("E-Mail", text: binding(\.email)).keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                    TextField("Notiz", text: binding(\.notes), axis: .vertical).lineLimit(1...4).focused($focused)
                }
                .listRowBackground(Color.jkSurface)
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .keyboardDismissable()
            .navigationTitle(contact.role.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Übernehmen") { onSave(contact); dismiss() }
                        .disabled(contact.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func binding(_ key: WritableKeyPath<ProjectContact, String?>) -> Binding<String> {
        Binding(get: { contact[keyPath: key] ?? "" }, set: { contact[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
}

/// Liste der Beteiligten bearbeiten (hinzufügen, ändern, löschen).
/// Das Formular öffnet `.contactEditor(...)` am umgebenden Form: ein Sheet direkt an der Section
/// schließt sonst das übergeordnete Sheet (z. B. „Neues Projekt“).
struct ContactsSection: View {
    @Binding var contacts: [ProjectContact]
    @Binding var editing: ProjectContact?

    var body: some View {
        Section {
            ForEach(contacts) { c in
                Button { editing = c } label: { ContactRow(contact: c) }
            }
            .onDelete { contacts.remove(atOffsets: $0) }
            Menu {
                ForEach(ContactRole.allCases) { role in
                    Button { editing = ProjectContact(role: role, name: "") } label: { Label(role.title, systemImage: role.icon) }
                }
            } label: {
                Label("Architekt oder Handwerker hinzufügen", systemImage: "plus.circle")
            }
        } header: {
            Text("Beteiligte")
        } footer: {
            Text("Zum Löschen nach links wischen.")
        }
    }
}

extension View {
    /// Formular für einen Beteiligten; gehört an das Form, nicht an die Section.
    func contactEditor(editing: Binding<ProjectContact?>, contacts: Binding<[ProjectContact]>) -> some View {
        sheet(item: editing) { c in
            ContactEditorSheet(contact: c) { saved in
                if let i = contacts.wrappedValue.firstIndex(where: { $0.id == saved.id }) {
                    contacts.wrappedValue[i] = saved
                } else {
                    contacts.wrappedValue.append(saved)
                }
            }
        }
    }
}
