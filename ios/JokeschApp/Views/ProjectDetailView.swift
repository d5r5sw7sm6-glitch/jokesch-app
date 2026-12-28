import PhotosUI
import SwiftUI

struct ProjectDetailView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State var project: Project
    /// Zugeordnete Mappen aus ProMap
    var journals: [ProMapJournal] = []
    var onJournalChange: (ProMapJournal.ID, ProMapJournal?) -> Void = { _, _ in }
    /// Archiviert oder wiederhergestellt: die Übersicht zieht nach
    var onArchiveChange: (Project) -> Void = { _ in }
    @State private var users: [AppUser] = []
    @State private var editMembers = false
    @State private var editContacts = false
    @State private var photos: [ProjectPhoto] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var photoUploads = Uploads()
    @State private var docUploads = Uploads()
    @State private var photoError: String?
    /// Großansicht: Fotos als Dateien für die Vorschau (Zoomen, Wischen, Teilen)
    @State private var photoPreview: PreviewRequest?
    /// Dokumente: erst auswählen, dann Zielordner wählen
    @State private var showDocImporter = false
    @State private var pendingDocs: [DroppedFile] = []
    @State private var folders: [String] = []
    @State private var docStatus: String?
    @State private var confirmArchive = false
    @State private var archiving = false
    @State private var archiveError: String?
    // Mac: Tabelle „Dokumente und Pläne“
    @State private var documents: [ProjectFile] = []
    @State private var documentsLoaded = false
    @State private var showPhotoPicker = false
    @State private var dropTargeted = false
    @State private var opening = false

    private var members: [AppUser] {
        project.allMembers ? users.filter(\.active) : users.filter { project.memberIds.contains($0.id) }
    }

    var body: some View {
        Group {
            if JKPlatform.isMac { macPage } else { phoneList }
        }
        .font(JKFont.regular(16))
        .jkScreen()
        .navigationBarTitleDisplayMode(.inline)
        .alert("Projekt archivieren?", isPresented: $confirmArchive) {
            Button("Abbrechen", role: .cancel) {}
            Button("Archivieren") { Task { await setArchived(true) } }
        } message: {
            Text("„\(project.name)“ verschwindet aus der Übersicht, der Ordner wandert auf dem Server ins Archiv. Über die Projektsuche bleibt es auffindbar und lässt sich wiederherstellen.")
        }
        .fullScreenCover(item: $photoPreview) { req in
            QuickLookSheet(request: req) { url, serverPath in
                Task {
                    guard !project.archived else { photoError = "Das Projekt ist archiviert, die Zeichnung wurde nicht gespeichert."; return }
                    // Gleich lesen: Bis zum nächsten Versuch kann die Kopie auf dem Gerät weg sein
                    let name = (serverPath as NSString).lastPathComponent
                    guard let data = try? Data(contentsOf: url) else { return photoUploads.unreadable([name]) }
                    await photoUploads.run([Uploads.Job(name: name) { try await saveEditedPhoto(data, ext: url.pathExtension, to: serverPath) }])
                }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showDocImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { readDocs(urls) }
        }
        .confirmationDialog(pendingDocs.count == 1 ? "„\(pendingDocs[0].name)“ ablegen in …" : "\(pendingDocs.count) Dateien ablegen in …",
                            isPresented: Binding(get: { !pendingDocs.isEmpty }, set: { if !$0 { pendingDocs = [] } }),
                            titleVisibility: .visible) {
            ForEach(folders, id: \.self) { folder in
                Button(folder) { let docs = pendingDocs; pendingDocs = []; Task { await uploadDocs(docs, to: folder) } }
            }
            Button("Hauptordner des Projekts") { let docs = pendingDocs; pendingDocs = []; Task { await uploadDocs(docs, to: "") } }
            Button("Abbrechen", role: .cancel) { pendingDocs = [] }
        }
        .task {
            users = (try? await api.users()) ?? []
            if JKPlatform.isMac { await loadDocuments() }
            do { photos = try await api.photos(in: project.id) } catch { photoError = error.localizedDescription }
        }
        .sheet(isPresented: $editContacts) {
            ContactsEditorSheet(contacts: project.contacts) { list in
                project = try await api.updateContacts(project.id, list)
            }
        }
        .onChange(of: pickerItems) {
            let items = pickerItems
            guard !items.isEmpty else { return }
            pickerItems = []
            Task { await upload(items) }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 20, matching: .images)
        .sheet(isPresented: $editMembers) {
            MemberPickerSheet(users: users, allMembers: project.allMembers, selected: Set(project.memberIds)) { all, ids in
                project = try await api.updateMembers(project.id, MemberUpdate(allMembers: all, memberIds: Array(ids)))
            }
        }
    }

    private var phoneList: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(project.customerName.uppercased())
                        .font(JKFont.medium(12)).foregroundStyle(Color.jkBlue)
                    Text(project.name).font(JKFont.heavy(28)).foregroundStyle(Color.jkText)
                    if project.archived {
                        Label("Archiviert, nur zum Ansehen", systemImage: "archivebox")
                            .font(JKFont.medium(14)).foregroundStyle(Color.jkMuted)
                    }
                    if let d = project.description, !d.isEmpty {
                        Text(d).font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(Color.clear)

            Section {
                NavigationLink {
                    ProjectChatView(project: project)
                } label: {
                    Label("Projekt-Chat", systemImage: "bubble.left.and.bubble.right")
                }
                NavigationLink {
                    FilesView(areaId: project.id, path: "", readOnly: project.archived)
                } label: {
                    Label("Dateien", systemImage: "folder")
                }
                // auch im Archiv: Kunden-Links gelten weiter und müssen sich zurückziehen lassen
                if auth.user?.managesProjects == true {
                    NavigationLink {
                        SharesView(project: project)
                    } label: {
                        Label("Kunden-Links", systemImage: "link")
                    }
                }
            }
            .listRowBackground(Color.jkSurface)

            if !journals.isEmpty {
                Section("Projektmappen") {
                    ForEach(journals) { j in
                        NavigationLink { journalView(j) } label: { ProMapRow(journal: j) }
                    }
                }
                .listRowBackground(Color.jkSurface)
            }

            Section {
                if !project.archived {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                        Label(uploading ? "Wird hochgeladen …" : "Fotos hinzufügen", systemImage: "camera")
                    }
                    .disabled(uploading)
                } else if photos.isEmpty {
                    Text("Keine Fotos").foregroundStyle(Color.jkMuted)
                }
                if !photoUploads.failures.isEmpty { UploadFailures(uploads: photoUploads) }
                if let photoError {
                    Text(photoError).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                if !photos.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], spacing: 6) {
                        ForEach(photos) { photo in
                            if let image = UIImage(data: photo.data) {
                                Button { showPhoto(photo) } label: {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(minWidth: 0, maxWidth: .infinity)
                                        .frame(height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .contentShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Foto groß anzeigen")
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            } header: {
                Text("Fotos (Ordner „Fotos“)")
            }
            .listRowBackground(Color.jkSurface)

            if !project.archived {
                Section {
                    Button { showDocImporter = true } label: {
                        Label("Dokument hinzufügen", systemImage: "doc.badge.plus")
                    }
                    if !docUploads.failures.isEmpty { UploadFailures(uploads: docUploads) { await docsUploaded() } }
                    if let status = docUploads.status ?? docStatus {
                        Text(status).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                    }
                } header: {
                    Text("Dokumente, Pläne, PDFs")
                } footer: {
                    Text("Nach der Auswahl fragt die App, in welchen Projektordner die Datei soll.")
                        .font(JKFont.light(12))
                }
                .listRowBackground(Color.jkSurface)
            }

            Section {
                if project.contacts.isEmpty {
                    Text("Noch keine Beteiligten eingetragen").foregroundStyle(Color.jkMuted)
                }
                ForEach(project.contacts) { ContactRow(contact: $0) }
            } header: {
                HStack {
                    Text("Architekt und Handwerker")
                    Spacer()
                    if auth.user?.managesProjects == true && !project.archived {
                        Button("Bearbeiten") { editContacts = true }.font(JKFont.medium(13))
                    }
                }
            }
            .listRowBackground(Color.jkSurface)

            // Mitglieder: dezent zugeklappt am Ende, bearbeiten nur für Admins und Werkstattleiter
            Section {
                DisclosureGroup {
                    ForEach(members) { u in
                        Text(u.displayName).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                    }
                    if auth.user?.managesMembers == true {
                        Button("Mitglieder bearbeiten") { editMembers = true }.font(JKFont.medium(14))
                    }
                } label: {
                    Text(project.allMembers ? "Mitglieder: alle Mitarbeiter" : "Mitglieder (\(members.count))")
                        .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
            }
            .listRowBackground(Color.jkSurface)

            // Ohne Recht (Ersteller oder Admin) fehlt der Knopf ganz
            if project.canArchive {
                Section {
                    Button { if project.archived { Task { await setArchived(false) } } else { confirmArchive = true } } label: {
                        Label(project.archived ? "Projekt wiederherstellen" : "Projekt archivieren",
                              systemImage: project.archived ? "arrow.uturn.backward" : "archivebox")
                    }
                    .disabled(archiving)
                    if let archiveError {
                        Text(archiveError).font(JKFont.light(13)).foregroundStyle(.red)
                    }
                }
                .listRowBackground(Color.jkSurface)
            }
        }
    }
}

extension ProjectDetailView {
    fileprivate func journalView(_ journal: ProMapJournal) -> some View {
        ProMapJournalView(journal: journal, projectName: project.name, inProject: true) { onJournalChange(journal.id, $0) }
    }

    fileprivate func setArchived(_ archived: Bool) async {
        archiving = true
        defer { archiving = false }
        do {
            project = try await api.setArchived(archived, project: project.id)
            archiveError = nil
            onArchiveChange(project)
        } catch {
            archiveError = error.localizedDescription
        }
    }

    /// Fotos als temporäre Dateien ablegen und die Vorschau beim angetippten Foto öffnen
    fileprivate func showPhoto(_ photo: ProjectPhoto) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "projekt-fotos-\(project.id)")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var urls: [URL] = []
        var paths: [URL: String] = [:]
        var start = 0
        for (i, p) in photos.enumerated() {
            var name = (p.id as NSString).lastPathComponent
            if (name as NSString).pathExtension.isEmpty { name += ".jpg" }
            // Vorschau braucht die zum Inhalt passende Endung (z. B. RAW, das als .heic hochgeladen wurde)
            let shown = ImageFormat.forPreview(name, p.data)
            let sub = dir.appending(path: "\(i)")
            try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let url = sub.appending(path: shown.name)
            guard (try? shown.data.write(to: url)) != nil else { continue }
            if p.id == photo.id { start = urls.count }
            urls.append(url)
            paths[url] = p.id
        }
        guard !urls.isEmpty else { return }
        photoPreview = PreviewRequest(urls: urls, start: start, serverPaths: paths)
    }

    /// Bearbeitetes Foto (Zeichnung) auf den Server: ersetzt das Original, bei anderem Format neue Datei daneben
    fileprivate func saveEditedPhoto(_ data: Data, ext: String, to serverPath: String) async throws {
        let target = editedTarget(for: serverPath, ext: ext)
        let file = try await api.upload(data, to: project.id, path: target.path, replace: target.replace)
        guard serverPath.hasPrefix("Fotos/") || photos.contains(where: { $0.id == serverPath }) else {
            docStatus = "Änderung gespeichert: \((file.path as NSString).lastPathComponent)"
            await loadDocuments()
            return
        }
        let photo = ProjectPhoto(id: file.path, data: data, uploadedBy: auth.user?.displayName ?? "", createdAt: Date())
        if let i = photos.firstIndex(where: { $0.id == file.path }) {
            photos[i] = photo
        } else {
            photos.insert(photo, at: 0)
        }
        photoError = "Zeichnung gespeichert: \((file.path as NSString).lastPathComponent)"
    }

    /// Ausgewählte Dateien sofort einlesen (der Zugriff gilt nur kurz) und dann nach dem Zielordner fragen
    fileprivate func readDocs(_ urls: [URL]) {
        askForFolder(urls.map { url in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return DroppedFile(name: url.lastPathComponent, data: try? Data(contentsOf: url))
        })
    }

    /// Fragt, in welchen Projektordner die Dateien sollen; die Antwort lädt sie hoch
    fileprivate func askForFolder(_ docs: [DroppedFile]) {
        docUploads.unreadable(docs.filter { $0.data == nil }.map(\.name))
        let readable = docs.filter { $0.data != nil }
        guard !readable.isEmpty else { return }
        Task {
            let top = (try? await api.files(in: project.id, path: "")) ?? []
            folders = top.filter(\.isFolder).map(\.name).sorted { $0.localizedCompare($1) == .orderedAscending }
            pendingDocs = readable
        }
    }

    fileprivate func uploadDocs(_ docs: [DroppedFile], to folder: String) async {
        docStatus = nil
        let done = await docUploads.run(docs.compactMap { doc in
            doc.data.map { data in
                Uploads.Job(name: doc.name) {
                    _ = try await api.upload(data, to: project.id, path: folder.isEmpty ? doc.name : "\(folder)/\(doc.name)")
                }
            }
        })
        let place = folder.isEmpty ? "den Hauptordner" : "„\(folder)“"
        if done > 0 { docStatus = done == 1 ? "1 Datei in \(place) hochgeladen." : "\(done) Dateien in \(place) hochgeladen." }
        await docsUploaded()
    }

    private func docsUploaded() async {
        // Bilder, die in „Fotos“ landen, gleich in der Vorschau zeigen
        if folders.contains("Fotos") { photos = (try? await api.photos(in: project.id)) ?? photos }
        if JKPlatform.isMac { await loadDocuments() }
    }

    /// Dateien aus dem Hauptordner und allen Ordnern außer „Fotos“, neueste zuerst
    fileprivate func loadDocuments() async {
        guard let top = try? await api.files(in: project.id, path: "") else { documentsLoaded = true; return }
        var found = top.filter { !$0.isFolder }
        for folder in top where folder.isFolder && folder.name != "Fotos" {
            found += ((try? await api.files(in: project.id, path: folder.path)) ?? []).filter { !$0.isFolder }
        }
        documents = Array(found.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }.prefix(30))
        documentsLoaded = true
    }

    fileprivate func openDocument(_ f: ProjectFile) async {
        opening = true
        defer { opening = false }
        do {
            photoPreview = try await api.previewRequest(for: f, in: project.id)
            docStatus = nil
        } catch {
            docStatus = error.localizedDescription
        }
    }

    /// Mac: vom Projekt in den Reiter „Chat“ wechseln
    fileprivate func openChat() async {
        guard let chat = try? await api.chat(for: project) else { return }
        AppRouter.shared.open(.chat, ref: chat.id)
    }

    fileprivate var uploading: Bool { photoUploads.current != nil }

    fileprivate func upload(_ items: [PhotosPickerItem]) async {
        photoError = nil
        await photoUploads.run(items.enumerated().map { i, item in
            Uploads.Job(name: items.count == 1 ? "Foto" : "Foto \(i + 1)") {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw APIError.http(0, "Das Foto ließ sich nicht lesen.") }
                photos.insert(try await api.uploadPhoto(data, to: project.id), at: 0)
            }
        })
    }
}

// MARK: Mac

extension ProjectDetailView {
    private var manages: Bool { auth.user?.managesProjects == true }

    fileprivate var macPage: some View {
        MacPage { width in
            if width >= JKMac.pt(640) {
                HStack(alignment: .top, spacing: JKMac.pt(20)) {
                    macTitle.frame(maxWidth: .infinity, alignment: .leading)
                    macButtons
                }
            } else {
                VStack(alignment: .leading, spacing: JKMac.pt(14)) { macTitle; macButtons }
            }
            if width >= JKMac.pt(700) {
                HStack(alignment: .top, spacing: JKMac.pt(24)) {
                    VStack(alignment: .leading, spacing: JKMac.pt(22)) { macJournals; macPhotos; macDocuments }.frame(maxWidth: .infinity)
                    macAside.frame(width: JKMac.pt(280))
                }
            } else {
                macJournals
                macPhotos
                macDocuments
                macAside
            }
        }
        .jkMacHideBar()
        .jkFileDrop(enabled: !project.archived, targeted: $dropTargeted) { files in askForFolder(files) }
    }

    private var macTitle: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(2)) {
            Text(project.customerName).font(JKMac.medium(13)).foregroundStyle(Color.jkBlue)
            Text(project.name).font(JKMac.heavy(26)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
            if project.archived {
                Label("Archiviert, nur zum Ansehen", systemImage: "archivebox").font(JKMac.medium(13)).foregroundStyle(Color.jkMuted)
            }
            if let d = project.description, !d.isEmpty {
                Text(d).font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
            }
        }
    }

    private var macButtons: some View {
        HStack(spacing: JKMac.pt(8)) {
            Button("Chat") { Task { await openChat() } }
            if manages {
                NavigationLink("Kunden-Link") { SharesView(project: project) }
            }
            if !project.archived {
                Menu {
                    Button { showDocImporter = true } label: { Label("Dateien auswählen", systemImage: "doc.badge.plus") }
                    Button { showPhotoPicker = true } label: { Label("Fotos aus der Mediathek", systemImage: "photo.on.rectangle") }
                } label: {
                    Text(uploading ? "Wird hochgeladen …" : "Hochladen")
                }
                .menuStyle(.button)
                .buttonStyle(MacButtonStyle(prominent: true))
                .disabled(uploading)
            }
        }
        .buttonStyle(MacButtonStyle())
    }

    @ViewBuilder
    private var macJournals: some View {
        if !journals.isEmpty {
            VStack(alignment: .leading, spacing: JKMac.pt(10)) {
                MacSectionTitle("Projektmappen")
                VStack(spacing: 0) {
                    ForEach(journals) { j in
                        NavigationLink { journalView(j) } label: {
                            ProMapRow(journal: j)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, JKMac.pt(16))
                                .padding(.vertical, JKMac.pt(8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if j.id != journals.last?.id { Rectangle().fill(Color.jkLine).frame(height: 1) }
                    }
                }
                .macCard()
            }
        }
    }

    private var macPhotos: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(10)) {
            MacSectionTitle("Fotos")
            if !photoUploads.failures.isEmpty { UploadFailures(uploads: photoUploads) }
            if let photoError { Text(photoError).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
            if photos.isEmpty {
                Text("Noch keine Fotos").font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: JKMac.pt(132)), spacing: JKMac.pt(10))], spacing: JKMac.pt(10)) {
                ForEach(photos) { photo in
                    if let image = UIImage(data: photo.data) {
                        Button { showPhoto(photo) } label: {
                            Color.clear
                                .aspectRatio(4 / 3, contentMode: .fit)
                                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                                .clipShape(RoundedRectangle(cornerRadius: JKMac.pt(12)))
                                .contentShape(RoundedRectangle(cornerRadius: JKMac.pt(12)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Foto groß anzeigen")
                    }
                }
            }
        }
    }

    private var macDocuments: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(10)) {
            HStack {
                MacSectionTitle("Dokumente und Pläne")
                if opening { ProgressView().controlSize(.small) }
                Spacer()
                NavigationLink("Alle Ordner") { FilesView(areaId: project.id, path: "", readOnly: project.archived) }
                    .font(JKMac.medium(13)).foregroundStyle(Color.jkBlue).buttonStyle(.plain)
            }
            if !docUploads.failures.isEmpty { UploadFailures(uploads: docUploads) { await docsUploaded() } }
            if let status = docUploads.status ?? docStatus { Text(status).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
            VStack(spacing: 0) {
                ForEach(documents) { f in
                    MacDocumentRow(file: f) { Task { await openDocument(f) } }
                    Rectangle().fill(Color.jkLine).frame(height: 1)
                }
                if documentsLoaded && documents.isEmpty {
                    Text("Noch keine Dokumente").font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
                        .frame(maxWidth: .infinity).padding(.top, JKMac.pt(16))
                }
                if !project.archived {
                    Text(dropTargeted ? "Loslassen zum Hochladen" : "Dateien aus dem Finder einfach hierher ziehen")
                        .font(dropTargeted ? JKMac.semibold(13) : JKMac.regular(13))
                        .foregroundStyle(dropTargeted ? Color.jkBlue : Color.jkMuted)
                        .frame(maxWidth: .infinity)
                        .padding(JKMac.pt(16))
                        .background(dropTargeted ? Color.jkBlue.opacity(0.12) : Color.clear)
                } else if documents.isEmpty {
                    Color.clear.frame(height: JKMac.pt(16))
                }
            }
            .macCard()
        }
    }

    private var macAside: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(22)) {
            VStack(alignment: .leading, spacing: JKMac.pt(10)) {
                HStack {
                    MacSectionTitle("Beteiligte")
                    Spacer()
                    if manages && !project.archived {
                        Button("Bearbeiten") { editContacts = true }.font(JKMac.medium(13)).foregroundStyle(Color.jkBlue).buttonStyle(.plain)
                            .accessibilityLabel("Beteiligte bearbeiten")
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if project.contacts.isEmpty {
                        Text("Noch keine Beteiligten").font(JKMac.regular(13)).foregroundStyle(Color.jkMuted).padding(.vertical, JKMac.pt(10))
                    }
                    ForEach(Array(project.contacts.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Rectangle().fill(Color.jkLine).frame(height: 1) }
                        macContact(c)
                    }
                }
                .padding(.horizontal, JKMac.pt(16))
                .padding(.vertical, JKMac.pt(4))
                .macCard()
            }
            VStack(alignment: .leading, spacing: JKMac.pt(10)) {
                HStack {
                    MacSectionTitle("Mitglieder")
                    Spacer()
                    if auth.user?.managesMembers == true {
                        Button("Bearbeiten") { editMembers = true }.font(JKMac.medium(13)).foregroundStyle(Color.jkBlue).buttonStyle(.plain)
                            .accessibilityLabel("Mitglieder bearbeiten")
                    }
                }
                Text(project.allMembers ? "Alle Mitarbeiter" : members.map(\.displayName).joined(separator: "\n"))
                    .font(JKMac.regular(13)).foregroundStyle(Color.jkText)
                    .padding(.horizontal, JKMac.pt(16)).padding(.vertical, JKMac.pt(12))
                    .macCard()
            }
            // Ohne Recht (Ersteller oder Admin) fehlt der Knopf ganz
            if project.canArchive {
                Button(project.archived ? "Projekt wiederherstellen" : "Projekt archivieren") {
                    if project.archived { Task { await setArchived(false) } } else { confirmArchive = true }
                }
                .font(JKMac.regular(13)).foregroundStyle(Color.jkMuted).buttonStyle(.plain)
                .disabled(archiving)
                if let archiveError { Text(archiveError).font(JKMac.regular(12)).foregroundStyle(.red) }
            }
        }
    }

    private func macContact(_ c: ProjectContact) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(c.name).font(JKMac.medium(13)).foregroundStyle(Color.jkText)
            Text([c.role.title, c.company].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", "))
                .font(JKMac.regular(12)).foregroundStyle(Color.jkMuted)
            if let phone = c.phone, !phone.isEmpty, let url = PhoneLinks.url(for: phone) {
                Link(phone, destination: url).font(JKMac.regular(12)).foregroundStyle(Color.jkBlue)
            }
        }
        .padding(.vertical, JKMac.pt(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MacDocumentRow: View {
    let file: ProjectFile
    let action: () -> Void
    @State private var hovering = false

    private var folder: String {
        let dir = (file.path as NSString).deletingLastPathComponent
        return dir.isEmpty ? "Hauptordner" : dir
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: JKMac.pt(12)) {
                Text(file.name).font(JKMac.medium(13)).foregroundStyle(Color.jkText).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(folder).foregroundStyle(Color.jkMuted).lineLimit(1).frame(width: JKMac.pt(110), alignment: .leading)
                Text(file.modified.map { $0.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(JKDate.de)) } ?? "")
                    .foregroundStyle(Color.jkMuted).lineLimit(1).frame(width: JKMac.pt(90), alignment: .trailing)
            }
            .font(JKMac.regular(13))
            .padding(.horizontal, JKMac.pt(16))
            .padding(.vertical, JKMac.pt(10))
            .background(hovering ? Color.macHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Beteiligte eines bestehenden Projekts bearbeiten.
struct ContactsEditorSheet: View {
    @State var contacts: [ProjectContact]
    let onSave: ([ProjectContact]) async throws -> Void
    @State private var editing: ProjectContact?
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                ContactsSection(contacts: $contacts, editing: $editing).listRowBackground(Color.jkSurface)
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            }
            .contactEditor(editing: $editing, contacts: $contacts)
            .font(JKFont.regular(16))
            .jkScreen()
            .jkDiscardGuard([contacts])
            .navigationTitle("Beteiligte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        saving = true
                        Task {
                            do { try await onSave(contacts); dismiss() } catch { self.error = error.localizedDescription }
                            saving = false
                        }
                    }
                    .disabled(saving)
                }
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
            .jkDiscardGuard([allMembers, selected])
            .navigationTitle("Mitglieder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
