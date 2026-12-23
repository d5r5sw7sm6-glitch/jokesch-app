import SwiftUI

/// Die beiden Bereiche der Unraid-Freigabe: Projekte und frei angelegte Ordner
enum ProjectsSection: String, CaseIterable, Identifiable {
    case projekte = "Projekte", daten = "Daten"
    var id: String { rawValue }
}

/// Umschalter „Projekte | Daten“ als erste Zeile unter der Überschrift
struct ProjectsSectionPicker: View {
    @Binding var section: ProjectsSection

    var body: some View {
        Picker("Bereich", selection: $section) {
            ForEach(ProjectsSection.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }
}

struct ProjectsView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State private var projects: [Project] = []
    @State private var search = ""
    @State private var error: String?
    @State private var showNew = false
    @State private var loaded = false
    @State private var selectedId: Project.ID?
    @State private var section = ProjectsSection.projekte
    /// Gewählter Ordner auf der obersten Ebene von „Daten“
    @State private var selectedFolder: String?
    /// Suchtext im Bereich „Daten“, unabhängig von der Projektsuche
    @State private var fileSearch = ""
    @State private var macFolder = MacFolderSelection()

    private struct CustomerGroup: Identifiable {
        let customer: String
        let projects: [Project]
        var id: String { customer }
    }

    private var active: [Project] { projects.filter { !$0.archived } }

    private var grouped: [CustomerGroup] {
        // Archivierte Projekte findet nur die Suche
        let query = search.trimmingCharacters(in: .whitespaces)
        let filtered = query.isEmpty ? active : projects.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.customerName.localizedCaseInsensitiveContains(query)
        }
        return Dictionary(grouping: filtered, by: \.customerName)
            .map { CustomerGroup(customer: $0.key, projects: $0.value.sorted { ($0.archived ? 1 : 0, $0.name) < ($1.archived ? 1 : 0, $1.name) }) }
            .sorted { $0.customer.localizedCompare($1.customer) == .orderedAscending }
    }

    var body: some View {
        Group {
            if JKPlatform.isMac { macBody } else { splitView }
        }
        .sheet(isPresented: $showNew) {
            NewProjectView { created in
                projects.insert(created, at: 0)
                selectedId = created.id
            }
        }
    }

    private var splitView: some View {
        // iPad: Liste links, Projekt rechts. iPhone: klappt automatisch zu einer normalen Navigation zusammen.
        NavigationSplitView {
            Group {
                switch section {
                case .projekte: projectList
                case .daten: FilesView(areaId: datenAreaId, path: "", section: $section, selection: $selectedFolder, search: fileSearch)
                }
            }
            // ein Suchfeld für beide Bereiche, damit beim Umschalten nichts springt
            .searchable(text: section == .projekte ? $search : $fileSearch,
                        prompt: Text(section == .projekte ? "Kunde oder Projekt" : "Ordner oder Datei"))
            .jkLogoToolbar(inSidebar: true)
            .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
        } detail: {
            switch section {
            case .projekte: projectDetail
            case .daten: folderDetail
            }
        }
        .tint(Color.jkBlue)
    }

    private var projectList: some View {
        List(selection: $selectedId) {
            ProjectsSectionPicker(section: $section)
            if let error {
                Text(error).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            ForEach(grouped) { group in
                Section(group.customer) {
                    ForEach(group.projects) { p in
                        NavigationLink(value: p.id) { ProjectRow(project: p) }
                            .listRowBackground(p.id == selectedId ? Color.jkBlue.opacity(0.30) : Color.jkSurface)
                    }
                }
            }
        }
        .overlay {
            if loaded && active.isEmpty && search.isEmpty && error == nil {
                ContentUnavailableView("Noch keine Projekte", systemImage: "folder",
                                       description: Text("Projekte, denen du zugeordnet bist, erscheinen hier."))
                    .allowsHitTesting(false) // Umschalter darunter bleibt bedienbar
            }
        }
        .jkScreen()
        .navigationTitle("Projekte")
        .refreshable { await load() }
        .task { if !loaded { await load() } }
        .toolbar {
            if auth.user?.managesProjects == true {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Neues Projekt")
            }
        }
    }

    @ViewBuilder
    private var projectDetail: some View {
        if let project = projects.first(where: { $0.id == selectedId }) {
            NavigationStack {
                ProjectDetailView(project: project) { changed in
                    if let i = projects.firstIndex(where: { $0.id == changed.id }) { projects[i] = changed }
                    // Archiviert: zurück zur Übersicht, dort steht es nicht mehr
                    if changed.archived { selectedId = nil }
                }
            }
                .id(project.id)
        } else {
            ContentUnavailableView("Kein Projekt ausgewählt", systemImage: "folder",
                                   description: Text("Wähle links ein Projekt aus."))
                .jkScreen()
        }
    }

    @ViewBuilder
    private var folderDetail: some View {
        if let selectedFolder {
            NavigationStack { FilesView(areaId: datenAreaId, path: selectedFolder) }
                .id(selectedFolder)
        } else {
            ContentUnavailableView("Kein Ordner ausgewählt", systemImage: "folder",
                                   description: Text("Wähle links einen Ordner aus."))
                .jkScreen()
        }
    }

    private func load() async {
        do {
            projects = try await api.projects()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

// MARK: Mac

extension ProjectsView {
    fileprivate var macBody: some View {
        HStack(spacing: 0) {
            switch section {
            case .projekte: macProjects
            case .daten: MacFolderList(section: $section, search: $fileSearch, selected: $macFolder)
            }
            Group {
                switch section {
                case .projekte: projectDetail
                case .daten:
                    NavigationStack { FilesView(areaId: datenAreaId, path: macFolder.path, openPath: macFolder.file) }
                        .id(macFolder)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Color.jkBlue)
        .task {
            // bei jedem Öffnen des Reiters: am Mac gibt es kein Ziehen zum Aktualisieren
            await load()
            openRequestedProject()
            if selectedId == nil { selectedId = grouped.first?.projects.first?.id }
        }
        .onChange(of: AppRouter.shared.projectId) { openRequestedProject() }
    }

    /// „Projekt öffnen“ im Chat
    private func openRequestedProject() {
        guard let id = AppRouter.shared.projectId, loaded else { return }
        AppRouter.shared.projectId = nil
        section = .projekte
        selectedId = id
    }

    private var macProjects: some View {
        MacListColumn(title: "Projekte", prompt: "Kunde oder Projekt", search: $search) {
            if auth.user?.managesProjects == true {
                Button { showNew = true } label: { Image(systemName: "plus").foregroundStyle(Color.jkBlue) }
                    .buttonStyle(MacButtonStyle(height: 30))
                    .accessibilityLabel("Neues Projekt")
                    .keyboardShortcut("n")
            }
        } extra: {
            MacSectionPicker(section: $section)
        } rows: {
            if let error { Text(error).font(JKMac.regular(12)).foregroundStyle(.red).padding(JKMac.pt(10)) }
            ForEach(grouped.flatMap(\.projects)) { p in
                MacListRow(title: p.name, subtitle: p.archived ? "\(p.customerName), archiviert" : p.customerName,
                           selected: p.id == selectedId) { selectedId = p.id } leading: { MacInitials(name: p.customerName) }
            }
            if loaded && grouped.isEmpty && error == nil {
                Text(search.isEmpty ? "Noch keine Projekte" : "Nichts gefunden")
                    .font(JKMac.regular(13)).foregroundStyle(Color.jkMuted).padding(JKMac.pt(10))
            }
        }
    }
}

struct MacSectionPicker: View {
    @Binding var section: ProjectsSection
    var body: some View {
        Picker("Bereich", selection: $section) {
            ForEach(ProjectsSection.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Auswahl im Bereich „Daten“: Ordner und, bei einem Treffer der Suche, die Datei darin
struct MacFolderSelection: Hashable {
    var path = ""
    var file: String?
}

/// Mac: oberste Ordner von „Daten“ in der Listenspalte; Hochladen, Anlegen und Löschen geht rechts im geöffneten Ordner
private struct MacFolderList: View {
    @Environment(APIClient.self) private var api
    @Binding var section: ProjectsSection
    @Binding var search: String
    @Binding var selected: MacFolderSelection
    @State private var folders: [ProjectFile] = []
    @State private var results: [ProjectFile] = []
    @State private var searchedFor = ""
    @State private var error: String?

    private var query: String {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.count < 2 ? "" : q
    }

    var body: some View {
        MacListColumn(title: "Daten", prompt: "Ordner oder Datei", search: $search) {
            EmptyView()
        } extra: {
            MacSectionPicker(section: $section)
        } rows: {
            if let error { Text(error).font(JKMac.regular(12)).foregroundStyle(.red).padding(JKMac.pt(10)) }
            if query.isEmpty {
                row("Alle Ordner", "", "externaldrive", MacFolderSelection())
                ForEach(folders) { f in row(f.name, "", f.icon, MacFolderSelection(path: f.path)) }
            } else {
                ForEach(results) { f in
                    row(f.name, FileRow.place(of: f), f.icon,
                        f.isFolder ? MacFolderSelection(path: f.path)
                            : MacFolderSelection(path: (f.path as NSString).deletingLastPathComponent, file: f.path))
                }
                if results.isEmpty && searchedFor == query {
                    Text("Nichts gefunden. Gesucht wird nach Ordner- und Dateinamen.")
                        .font(JKMac.regular(13)).foregroundStyle(Color.jkMuted).padding(JKMac.pt(10))
                }
            }
        }
        // auch nach einem Wechsel des Ordners: rechts kann ein Ordner angelegt oder gelöscht worden sein
        .task(id: selected) {
            do {
                folders = try await api.files(in: datenAreaId, path: "").filter(\.isFolder)
                error = nil
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
        .task(id: query) {
            guard !query.isEmpty else { results = []; searchedFor = ""; return }
            let q = query
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                let found = try await api.searchFiles(in: datenAreaId, q)
                guard !Task.isCancelled else { return }
                results = found.files
                searchedFor = q
                error = nil
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ title: String, _ subtitle: String, _ icon: String, _ target: MacFolderSelection) -> some View {
        MacListRow(title: title, subtitle: subtitle, selected: selected == target) { selected = target } leading: {
            Image(systemName: icon).font(.system(size: 15 * JKMac.scale)).foregroundStyle(Color.jkBlue)
        }
    }
}

struct ProjectRow: View {
    let project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(project.name).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
            if project.archived {
                Label("Archiviert", systemImage: "archivebox").font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            } else {
                Text(project.allMembers ? "Alle Mitarbeiter" : "\(project.memberIds.count) Mitglieder")
                    .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
        }
        .padding(.vertical, 2)
    }
}
