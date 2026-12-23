import SwiftUI

/// Kunden-Links eines Projekts: Ordner per Link freigeben (optional mit Passwort und Ablaufdatum).
struct SharesView: View {
    @Environment(APIClient.self) private var api
    let project: Project

    @State private var shares: [ProjectShare] = []
    @State private var error: String?
    @State private var showNew = false
    @State private var copied: String?
    @State private var revoking: ProjectShare?

    var body: some View {
        List {
            Section {
                Text("Mit einem Kunden-Link sieht der Kunde die Dateien eines Ordners im Browser und kann sie herunterladen. Er braucht dafür kein Konto.")
                    .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            .listRowBackground(Color.clear)
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            ForEach(shares) { s in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Ordner „\(s.folder)“", systemImage: "folder").font(JKFont.medium(15))
                        Spacer()
                        if s.hasPassword { Image(systemName: "lock.fill").foregroundStyle(Color.jkMuted).accessibilityLabel("mit Passwort") }
                    }
                    Text(s.url).font(JKFont.light(12)).foregroundStyle(Color.jkBlue).lineLimit(1).truncationMode(.middle)
                    Text(s.expires.map { "Gültig bis \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Ohne Ablaufdatum")
                        .font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                    HStack(spacing: 10) {
                        if let url = URL(string: s.url) {
                            ShareLink(item: url, subject: Text("\(project.customerName) – \(project.name)"),
                                      message: Text("Hier findest du die Dateien zu deinem Projekt bei Jokesch:")) {
                                Label("Teilen", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = s.url
                            copied = s.id
                        } label: {
                            Label(copied == s.id ? "Kopiert" : "Kopieren", systemImage: copied == s.id ? "checkmark" : "doc.on.doc")
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.jkBlue)
                    .font(JKFont.medium(13))
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.jkSurface)
                .swipeActions {
                    Button("Zurückziehen", role: .destructive) { revoking = s }
                        .tint(.red)
                }
            }
        }
        .overlay {
            if shares.isEmpty && error == nil {
                ContentUnavailableView("Noch keine Kunden-Links", systemImage: "link",
                                       description: Text(project.archived ? "Das Projekt ist archiviert." : "Über + erstellst du einen Link, z. B. auf den Ordner „Kunde“."))
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Kunden-Links")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // im Archiv nur noch ansehen und zurückziehen
            if !project.archived {
                Button { showNew = true } label: { Image(systemName: "plus") }.accessibilityLabel("Neuer Kunden-Link")
            }
        }
        .confirmationDialog("Link zurückziehen?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible) {
            Button("Zurückziehen", role: .destructive) {
                if let s = revoking { Task { await delete(s) } }
            }
        } message: {
            Text("Der Kunde kann den Ordner über diesen Link danach nicht mehr öffnen.")
        }
        .sheet(isPresented: $showNew) {
            NewShareSheet(project: project) { share in shares.insert(share, at: 0) }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { shares = try await api.shares(of: project.id); error = nil } catch { self.error = error.localizedDescription }
    }

    private func delete(_ s: ProjectShare) async {
        do {
            try await api.deleteShare(s.id, of: project.id)
            shares.removeAll { $0.id == s.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct NewShareSheet: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let onCreated: (ProjectShare) -> Void

    @State private var folders: [String] = ["Kunde"]
    @State private var folder = "Kunde"
    @State private var usePassword = false
    @State private var password = ""
    @State private var expiry = 30
    @State private var error: String?
    @State private var saving = false

    private let expiryOptions = [(7, "1 Woche"), (30, "30 Tage"), (90, "90 Tage"), (365, "1 Jahr"), (0, "Unbegrenzt")]

    var body: some View {
        NavigationStack {
            Form {
                Section("Ordner") {
                    Picker("Ordner", selection: $folder) {
                        ForEach(folders, id: \.self) { Text($0).tag($0) }
                    }
                }
                .listRowBackground(Color.jkSurface)
                Section {
                    Toggle("Mit Passwort schützen", isOn: $usePassword)
                    if usePassword {
                        SecureField("Passwort (mind. 6 Zeichen)", text: $password)
                    }
                    Picker("Gültig", selection: $expiry) {
                        ForEach(expiryOptions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } footer: {
                    Text("Das Passwort schickst du dem Kunden am besten getrennt vom Link, z. B. per SMS.")
                }
                .listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Neuer Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Erstellen") { Task { await create() } }
                        .disabled(saving || (usePassword && password.count < 6))
                }
            }
            .task {
                let list = (try? await api.files(in: project.id, path: "")) ?? []
                let names = list.filter(\.isFolder).map(\.name)
                if !names.isEmpty { folders = names; if !names.contains(folder) { folder = names[0] } }
            }
        }
    }

    private func create() async {
        saving = true
        defer { saving = false }
        do {
            let share = try await api.createShare(
                NewShare(folder: folder, password: usePassword ? password : nil, expiresInDays: expiry == 0 ? nil : expiry),
                for: project.id)
            onCreated(share)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
