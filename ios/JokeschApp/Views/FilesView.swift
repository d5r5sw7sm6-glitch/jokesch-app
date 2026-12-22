import SwiftUI
import UniformTypeIdentifiers

/// Projektordner auf dem Server durchsuchen: Ordner öffnen, Dateien ansehen, hochladen, löschen.
struct FilesView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    let project: Project
    let path: String

    @State private var files: [ProjectFile] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var busy: String?
    @State private var preview: PreviewRequest?
    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var deleting: ProjectFile?

    private var title: String { path.isEmpty ? "Dateien" : (path as NSString).lastPathComponent }
    private var canDelete: Bool { auth.user?.role.canManageProjects == true }

    var body: some View {
        List {
            if let error {
                Text(error).font(JKFont.light(13)).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            if let busy {
                HStack(spacing: 10) { ProgressView(); Text(busy).font(JKFont.light(14)) }
                    .listRowBackground(Color.jkSurface)
            }
            ForEach(files) { f in
                Group {
                    if f.isFolder {
                        NavigationLink { FilesView(project: project, path: f.path) } label: { FileRow(file: f) }
                    } else {
                        Button { Task { await open(f) } } label: { FileRow(file: f) }
                            .buttonStyle(.plain)
                    }
                }
                .listRowBackground(Color.jkSurface)
                .swipeActions {
                    if canDelete {
                        Button("Löschen", role: .destructive) { deleting = f }
                    }
                }
            }
        }
        .overlay {
            if loaded && files.isEmpty && error == nil {
                ContentUnavailableView("Ordner ist leer", systemImage: "folder",
                                       description: Text("Über + kannst du Dateien hochladen."))
            }
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button { showImporter = true } label: { Label("Datei hochladen", systemImage: "square.and.arrow.up") }
                Button { newFolderName = ""; showNewFolder = true } label: { Label("Neuer Ordner", systemImage: "folder.badge.plus") }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Hinzufügen")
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
        .task { if !loaded { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            files = try await api.files(in: project.id, path: path)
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
            let data = try await api.fileData(in: project.id, path: f.path)
            // eigener Unterordner, damit die Vorschau den echten Dateinamen zeigt
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
            if target.replace {
                // volle Auflösung bleibt in „…/Originale“ erhalten
                try await api.keepOriginal(in: project.id, path: serverPath)
            }
            _ = try await api.upload(data, to: project.id, path: target.path, replace: target.replace)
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
                try await api.upload(data, to: project.id, path: target)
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
            try await api.createFolder(in: project.id, path: path.isEmpty ? name : "\(path)/\(name)")
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ f: ProjectFile) async {
        deleting = nil
        do {
            try await api.deleteFile(in: project.id, path: f.path)
            files.removeAll { $0.id == f.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct FileRow: View {
    let file: ProjectFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: file.icon)
                .font(.system(size: 18))
                .foregroundStyle(Color.jkBlue)
                .frame(width: 36, height: 36)
                .background(Color.jkBlue.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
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
    }
}
