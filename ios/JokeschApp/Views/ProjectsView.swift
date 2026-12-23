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
        // iPad: Liste links, Projekt rechts. iPhone: klappt automatisch zu einer normalen Navigation zusammen.
        NavigationSplitView {
            Group {
                switch section {
                case .projekte: projectList
                case .daten: FilesView(areaId: datenAreaId, path: "", section: $section, selection: $selectedFolder)
                }
            }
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
        .searchable(text: $search, prompt: "Kunde oder Projekt")
        .refreshable { await load() }
        .task { if !loaded { await load() } }
        .toolbar {
            if auth.user?.managesProjects == true {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Neues Projekt")
            }
        }
        .sheet(isPresented: $showNew) {
            NewProjectView { created in
                projects.insert(created, at: 0)
                selectedId = created.id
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
