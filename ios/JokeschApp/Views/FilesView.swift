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
                ForEach(files) { f in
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
                        if canDelete {
                            Button("Löschen", role: .destructive) { deleting = f }
                                .tint(.red)
                        }
                    }
                }
            }
        }
        .overlay {
            if loaded && files.isEmpty && error == nil {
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
        // Jedes Mal neu einlesen: im Büro ändern sich die Ordner auch über das Netzlaufwerk
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .refreshable { await load() }
    }

    private func row(_ f: ProjectFile) -> some View {
        // Ordner stehen nur dann eingerückt, wenn daneben Dateien mit Vorschaubild liegen
        FileRow(file: f, projectId: areaId, wide: files.contains { !$0.isFolder })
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
            // eigener Unterordner, damit die Vorschau den echten Dateinamen zeigt
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if f.size > FileThumbnails.maxBytes, !api.isDemo {
                let url = dir.appending(path: f.name)
                try await api.downloadFile(in: areaId, path: f.path, to: url)
                preview = PreviewRequest(urls: [url], start: 0, serverPaths: [url: f.path])
                return
            }
            let data = try await api.fileData(in: areaId, path: f.path)
            let shown = ImageFormat.forPreview(f.name, data)
            let url = dir.appending(path: shown.name)
            try shown.data.write(to: url)
            preview = PreviewRequest(urls: [url], start: 0, serverPaths: [url: f.path])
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
    @Environment(APIClient.self) private var api
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            leading.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(JKFont.medium(15)).foregroundStyle(Color.jkText).lineLimit(2)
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
