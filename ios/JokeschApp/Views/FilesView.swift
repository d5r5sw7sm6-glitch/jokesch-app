import SwiftUI
import UniformTypeIdentifiers

/// Ordner auf dem Server durchsuchen: Ordner öffnen, Dateien ansehen, hochladen, löschen.
/// Zeigt die Dateien eines Projekts oder den Bereich „Daten“ (`datenAreaId`).
struct FilesView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    /// Projekt-ID oder `datenAreaId`
    let areaId: String
    let path: String
    /// Nur auf der obersten Ebene von „Daten“ (linke Spalte): Umschalter und gewählter Ordner
    var section: Binding<ProjectsSection>?
    var selection: Binding<String?>?
    /// Archiviertes Projekt: nur ansehen
    var readOnly = false
    /// Suchtext aus dem Suchfeld über der Liste (nur oberste Ebene von „Daten“)
    var search = ""
    /// Nach dem Laden gleich diese Datei öffnen (Mac: Treffer der Suche)
    var openPath: String?

    @State private var results: [ProjectFile] = []
    @State private var complete = true
    @State private var searching = false
    /// Suchtext, zu dem `results` gehört
    @State private var searchedFor = ""
    @State private var opened = false
    @State private var dropTargeted = false
    @State private var files: [ProjectFile] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var busy: String?
    @State private var preview: PreviewRequest?
    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var deleting: ProjectFile?

    private var title: String { path.isEmpty ? (areaId == datenAreaId ? "Daten" : "Dateien") : (path as NSString).lastPathComponent }
    private var query: String {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.count < 2 ? "" : q
    }
    private var canDelete: Bool { auth.user?.managesProjects == true && !readOnly }

    var body: some View {
        List(selection: selection) {
            if let section { ProjectsSectionPicker(section: section) }
            // Eigener Abschnitt, damit die Karte unter dem Umschalter oben runde Ecken und Abstand hat
            Section {
                if let error {
                    Text(error).font(JKFont.light(13)).foregroundStyle(.red).listRowBackground(Color.clear)
                }
                if let busy {
                    HStack(spacing: 10) { ProgressView(); Text(busy).font(JKFont.light(14)) }
                        .listRowBackground(Color.jkSurface)
                }
                if !query.isEmpty { searchHint }
                ForEach(query.isEmpty ? files : results) { f in
                    Group {
                        if f.isFolder, selection != nil {
                            NavigationLink(value: f.path) { row(f) }
                        } else if f.isFolder {
                            NavigationLink { FilesView(areaId: areaId, path: f.path, readOnly: readOnly) } label: { row(f) }
                        } else {
                            Button { Task { await open(f) } } label: { row(f) }
                                .buttonStyle(.plain)
                                .selectionDisabled()
                        }
                    }
                    .listRowBackground(selection?.wrappedValue == f.path ? Color.jkBlue.opacity(0.30) : Color.jkSurface)
                    .swipeActions {
                        if canDelete && query.isEmpty {
                            Button("Löschen", role: .destructive) { deleting = f }
                                .tint(.red)
                        }
                    }
                }
            }
        }
        .overlay {
            if loaded && files.isEmpty && error == nil && query.isEmpty {
                ContentUnavailableView("Ordner ist leer", systemImage: "folder",
                                       description: Text(readOnly ? "Das Projekt ist archiviert." : "Über + kannst du Dateien hochladen."))
                    .allowsHitTesting(false) // Umschalter darunter bleibt bedienbar
            }
        }
        .font(JKFont.regular(16))
        .frame(maxWidth: section == nil ? 760 : .infinity)
        .frame(maxWidth: .infinity)
        .jkScreen()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(section == nil ? .inline : .large)
        .toolbar {
            if !readOnly {
                Menu {
                    Button { showImporter = true } label: { Label("Datei hochladen", systemImage: "square.and.arrow.up") }
                    Button { newFolderName = ""; showNewFolder = true } label: { Label("Neuer Ordner", systemImage: "folder.badge.plus") }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Hinzufügen")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await upload(urls) } }
        }
        .alert("Neuer Ordner", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Abbrechen", role: .cancel) {}
            Button("Anlegen") { Task { await createFolder() } }
        }
        .confirmationDialog("„\(deleting?.name ?? "")“ löschen?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                if let f = deleting { Task { await delete(f) } }
            }
        } message: {
            Text(deleting?.isFolder == true ? "Der Ordner und alle Dateien darin werden gelöscht." : "Die Datei wird gelöscht.")
        }
        .fullScreenCover(item: $preview) { req in
            QuickLookSheet(request: req) { url, serverPath in
                Task { await saveEdited(url, to: serverPath) }
            }
            .ignoresSafeArea()
        }
        .jkFileDrop(enabled: !readOnly, targeted: $dropTargeted) { dropped in
            Task { await upload(dropped) }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 20).strokeBorder(Color.jkBlue, style: StrokeStyle(lineWidth: 3, dash: [10]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .task(id: query) { await runSearch() }
        // Jedes Mal neu einlesen: im Büro ändern sich die Ordner auch über das Netzlaufwerk
        .task {
            await load()
            if !opened, let openPath, let f = files.first(where: { $0.path == openPath }) {
                opened = true
                await open(f)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .refreshable { await load() }
    }

    private func row(_ f: ProjectFile) -> some View {
        // Ordner stehen nur dann eingerückt, wenn daneben Dateien mit Vorschaubild liegen
        FileRow(file: f, projectId: areaId, wide: (query.isEmpty ? files : results).contains { !$0.isFolder },
                place: query.isEmpty ? nil : FileRow.place(of: f))
    }

    @ViewBuilder
    private var searchHint: some View {
        if searching && results.isEmpty {
            HStack(spacing: 10) { ProgressView(); Text("Wird gesucht …").font(JKFont.light(14)) }
                .listRowBackground(Color.clear)
        } else if results.isEmpty && searchedFor == query {
            Text("Nichts gefunden. Gesucht wird nach Ordner- und Dateinamen, nicht im Inhalt der Dateien.")
                .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
        } else if !complete {
            Text("Es gibt noch mehr Treffer. Bitte genauer suchen.")
                .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
        }
    }

    private func runSearch() async {
        let q = query
        guard !q.isEmpty else { results = []; complete = true; searchedFor = ""; return }
        // kurz warten, bis das Tippen pausiert
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await api.searchFiles(in: areaId, q)
            guard !Task.isCancelled else { return }
            results = found.files
            complete = found.complete
            searchedFor = q
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            results = []
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        do {
            files = try await api.files(in: areaId, path: path)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }

    private func open(_ f: ProjectFile) async {
        busy = "„\(f.name)“ wird geladen …"
        defer { busy = nil }
        do {
            preview = try await api.previewRequest(for: f, in: areaId)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Bearbeitete Datei (z. B. Zeichnung auf einem Foto) auf den Server: ersetzt das Original,
    /// bei anderem Format (RAW als JPEG bearbeitet) neue Datei daneben
    private func saveEdited(_ url: URL, to serverPath: String) async {
        busy = "Änderungen werden gespeichert …"
        defer { busy = nil }
        do {
            let data = try Data(contentsOf: url)
            let target = editedTarget(for: serverPath, ext: url.pathExtension)
            _ = try await api.upload(data, to: areaId, path: target.path, replace: target.replace)
            error = nil
            await load()
        } catch {
            self.error = "Speichern fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    private func upload(_ urls: [URL]) async {
        for url in urls {
            busy = "„\(url.lastPathComponent)“ wird hochgeladen …"
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let target = path.isEmpty ? url.lastPathComponent : "\(path)/\(url.lastPathComponent)"
                try await api.upload(data, to: areaId, path: target)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        busy = nil
        await load()
    }

    private func upload(_ dropped: [DroppedFile]) async {
        if dropped.isEmpty { error = "Die Dateien konnten nicht gelesen werden. Ordner bitte einzeln anlegen." }
        for f in dropped {
            busy = "„\(f.name)“ wird hochgeladen …"
            do {
                try await api.upload(f.data, to: areaId, path: path.isEmpty ? f.name : "\(path)/\(f.name)")
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        busy = nil
        await load()
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            try await api.createFolder(in: areaId, path: path.isEmpty ? name : "\(path)/\(name)")
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ f: ProjectFile) async {
        deleting = nil
        do {
            try await api.deleteFile(in: areaId, path: f.path)
            files.removeAll { $0.id == f.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Datei oder Ordner in der Liste; vorne ein Vorschaubild, wenn es eins gibt, sonst das Symbol
struct FileRow: View {
    let file: ProjectFile
    let projectId: String
    /// Platz für Vorschaubilder lassen (Liste mit Dateien), sonst kleine Symbole (nur Ordner)
    var wide = true
    /// Ordner, in dem der Treffer liegt (nur bei der Suche)
    var place: String?
    @Environment(APIClient.self) private var api
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            leading.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(JKFont.medium(15)).foregroundStyle(Color.jkText).lineLimit(2)
                if let place {
                    Text(place).font(JKFont.light(13)).foregroundStyle(Color.jkMuted).lineLimit(2)
                }
                if !file.isFolder {
                    HStack(spacing: 6) {
                        Text(file.sizeText)
                        if let d = file.modified { Text(d, format: .dateTime.day().month().year().hour().minute()) }
                    }
                    .font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .task(id: FileThumbnails.key(file, in: projectId)) {
            guard file.hasThumbnail else { return }
            let image = await FileThumbnails.shared.image(for: file, in: projectId, api: api)
            if !Task.isCancelled { thumbnail = image }
        }
    }

    static func place(of f: ProjectFile) -> String {
        let parts = f.path.split(separator: "/").dropLast()
        return parts.isEmpty ? "Daten" : parts.joined(separator: " › ")
    }

    @ViewBuilder
    private var leading: some View {
        if let image = thumbnail ?? FileThumbnails.shared.cached(file, in: projectId) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                // Dokumente von oben zeigen (Briefkopf, Überschrift), Fotos aus der Mitte
                .frame(width: 60, height: 60, alignment: file.isImage || file.isVideo ? .center : .top)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.jkLine))
                .overlay {
                    if file.isVideo {
                        Image(systemName: "play.circle.fill").font(.system(size: 22))
                            .foregroundStyle(.white).shadow(radius: 3)
                    }
                }
        } else {
            let side: CGFloat = file.isFolder || !wide ? 36 : 60
            Image(systemName: file.icon)
                .font(.system(size: side > 40 ? 24 : 18))
                .foregroundStyle(Color.jkBlue)
                .frame(width: side, height: side)
                .background(Color.jkBlue.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .frame(width: wide ? 60 : 36)
        }
    }
}
