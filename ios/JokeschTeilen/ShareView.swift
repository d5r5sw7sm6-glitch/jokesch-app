import SwiftUI

/// Teilen-Ansicht: Projekt oder „Daten“ wählen, Ordner wählen, speichern.
struct ShareView: View {
    @Environment(ShareModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .choosing: ShareTargetsView()
            case .uploading: uploading
            case .done: done
            case .signedOut: signedOut
            }
        }
        .tint(Color.jkBlue)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }

    private var uploading: some View {
        VStack(spacing: 16) {
            Text(model.totalCount == 1 ? "Wird gespeichert …" : "Datei \(min(model.savedCount + 1, model.totalCount)) von \(model.totalCount) …")
                .font(JKFont.semibold(18)).foregroundStyle(Color.jkText)
            ProgressView(value: model.progress)
                .accessibilityLabel("Fortschritt")
            Text("Bitte geöffnet lassen, bis alles gespeichert ist.")
                .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).multilineTextAlignment(.center)
            Button("Abbrechen", role: .cancel) { model.close() }.font(JKFont.medium(16))
        }
        .padding(32)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.jkBackground.ignoresSafeArea())
    }

    private var done: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Color.jkBlue)
                .accessibilityHidden(true)
            Text(model.totalCount == 1 ? "Gespeichert" : "\(model.totalCount) Dateien gespeichert")
                .font(JKFont.semibold(18)).foregroundStyle(Color.jkText)
            Text(model.target?.fullName ?? "").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                .multilineTextAlignment(.center)
            Button("Fertig") { model.close() }.font(JKFont.medium(16)).padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.jkBackground.ignoresSafeArea())
    }

    private var signedOut: some View {
        ContentUnavailableView {
            Label("Nicht angemeldet", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text("Bitte öffne zuerst die Jokesch-App und melde dich an.").font(JKFont.light(15))
        } actions: {
            Button("Schließen") { model.close() }
        }
        .background(Color.jkBackground.ignoresSafeArea())
    }
}

/// Erste Seite: geteilte Dateien, „Daten“ und alle Projekte nach Kunde
private struct ShareTargetsView: View {
    @Environment(ShareModel.self) private var model
    @State private var projects: [ShareProject] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var search = ""

    private struct CustomerGroup: Identifiable {
        let customer: String
        let projects: [ShareProject]
        var id: String { customer }
    }

    private var grouped: [CustomerGroup] {
        let hits = search.isEmpty ? projects : projects.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.customerName.localizedCaseInsensitiveContains(search)
        }
        return Dictionary(grouping: hits, by: \.customerName)
            .map { CustomerGroup(customer: $0.key, projects: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.customer.localizedCompare($1.customer) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                ShareFilesSection()
                if search.isEmpty {
                    Section {
                        NavigationLink(value: ShareTarget(projectId: nil, title: "Daten", path: "")) {
                            ShareRow(icon: "externaldrive", title: "Daten", detail: "Ordner ohne Projekt")
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
                if let error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(JKFont.light(14)).foregroundStyle(.red)
                        Button("Erneut versuchen") { Task { await load() } }.font(JKFont.medium(15))
                    }
                    .listRowBackground(Color.clear)
                } else if !loaded {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
                ForEach(grouped) { group in
                    Section(group.customer) {
                        ForEach(group.projects) { p in
                            NavigationLink(value: ShareTarget(projectId: p.id, title: p.name, path: "")) {
                                ShareRow(icon: "folder", title: p.name)
                            }
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
            }
            .jkScreen()
            .navigationTitle("Wohin speichern?")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Kunde oder Projekt")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.close() } }
            }
            .navigationDestination(for: ShareTarget.self) { ShareFolderView(target: $0) }
            .task { if !loaded { await load() } }
        }
    }

    private func load() async {
        // Die Anmeldung wird beim Start gelesen; bis dahin kurz warten
        while model.client == nil && model.phase == .choosing {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard let client = model.client else { return }
        error = nil
        do {
            projects = try await client.projects()
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Ordner im Ziel: weiter hineingehen oder hier speichern
private struct ShareFolderView: View {
    @Environment(ShareModel.self) private var model
    let target: ShareTarget
    @State private var folders: [ShareFolder] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var showNewFolder = false
    @State private var newName = ""

    var body: some View {
        List {
            if let error {
                Text(error).font(JKFont.light(14)).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            Section {
                ForEach(folders) { f in
                    NavigationLink(value: target.child(f)) { ShareRow(icon: "folder.fill", title: f.name) }
                }
                if loaded && folders.isEmpty {
                    Text("Keine Unterordner").font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
                }
            } header: {
                Text("Unterordner")
            }
            .listRowBackground(Color.jkSurface)
        }
        .jkScreen()
        .navigationTitle(target.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { newName = ""; showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                .accessibilityLabel("Neuer Ordner")
        }
        .alert("Neuer Ordner", isPresented: $showNewFolder) {
            TextField("Name", text: $newName)
            Button("Abbrechen", role: .cancel) {}
            Button("Anlegen") { Task { await create() } }
        }
        .safeAreaInset(edge: .bottom) { saveBar }
        .task { await load() }
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            if let failed = model.error {
                Text(failed).font(JKFont.light(14)).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Button { model.save(to: target) } label: {
                Text(model.loadingFiles ? "Dateien werden vorbereitet …" : "In „\(target.name)“ speichern")
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .buttonStyle(JKPrimaryButtonStyle())
            .disabled(model.loadingFiles || model.files.isEmpty)
            .opacity(model.loadingFiles || model.files.isEmpty ? 0.5 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(Color.jkBackground)
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            folders = try await client.folders(in: target)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }

    private func create() async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let client = model.client else { return }
        do {
            try await client.createFolder(name, in: target)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Was gerade geteilt wird
private struct ShareFilesSection: View {
    @Environment(ShareModel.self) private var model
    private static let shown = 3

    var body: some View {
        Section {
            ForEach(model.files.prefix(Self.shown)) { f in
                ShareRow(icon: f.icon, title: f.name, detail: f.sizeText)
            }
            if model.files.count > Self.shown {
                Text("und \(model.files.count - Self.shown) weitere").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            if model.loadingFiles {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Dateien werden vorbereitet …").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
            } else if model.files.isEmpty {
                Text("Das lässt sich nicht als Datei speichern.").font(JKFont.light(14)).foregroundStyle(.red)
            } else if model.unreadable > 0 {
                Text(model.unreadable == 1 ? "1 Datei konnte nicht übernommen werden." : "\(model.unreadable) Dateien konnten nicht übernommen werden.")
                    .font(JKFont.light(14)).foregroundStyle(.red)
            }
            if let error = model.error {
                Text("\(model.savedCount) von \(model.totalCount) gespeichert. \(error)")
                    .font(JKFont.light(14)).foregroundStyle(.red)
                if let target = model.target {
                    Button("Erneut in „\(target.name)“ speichern") { model.save(to: target) }.font(JKFont.medium(15))
                }
            }
        } header: {
            Text(model.files.count == 1 ? "1 Datei" : "\(model.files.count) Dateien")
        }
        .listRowBackground(Color.jkSurface)
    }
}

private struct ShareRow: View {
    let icon: String
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17)).foregroundStyle(Color.jkBlue)
                .frame(width: 36, height: 36)
                .background(Color.jkBlue.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(JKFont.medium(15)).foregroundStyle(Color.jkText).lineLimit(2)
                if let detail { Text(detail).font(JKFont.light(12)).foregroundStyle(Color.jkMuted) }
            }
        }
    }
}
