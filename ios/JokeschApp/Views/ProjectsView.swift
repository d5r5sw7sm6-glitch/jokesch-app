import SwiftUI

struct ProjectsView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State private var projects: [Project] = []
    @State private var search = ""
    @State private var error: String?
    @State private var showNew = false
    @State private var loaded = false
    @State private var selectedId: Project.ID?

    private struct CustomerGroup: Identifiable {
        let customer: String
        let projects: [Project]
        var id: String { customer }
    }

    private var grouped: [CustomerGroup] {
        let filtered = search.isEmpty ? projects : projects.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.customerName.localizedCaseInsensitiveContains(search)
        }
        return Dictionary(grouping: filtered, by: \.customerName)
            .map { CustomerGroup(customer: $0.key, projects: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.customer.localizedCompare($1.customer) == .orderedAscending }
    }

    var body: some View {
        // iPad: Liste links, Projekt rechts. iPhone: klappt automatisch zu einer normalen Navigation zusammen.
        NavigationSplitView {
            List(selection: $selectedId) {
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
                if loaded && projects.isEmpty && error == nil {
                    ContentUnavailableView("Noch keine Projekte", systemImage: "folder",
                                           description: Text("Projekte, denen du zugeordnet bist, erscheinen hier."))
                }
            }
            .jkScreen()
            .navigationTitle("Projekte")
            .jkLogoToolbar(inSidebar: true)
            .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
            .searchable(text: $search, prompt: "Kunde oder Projekt")
            .refreshable { await load() }
            .task { if !loaded { await load() } }
            .toolbar {
                if auth.user?.role.canManageProjects == true {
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
        } detail: {
            if let project = projects.first(where: { $0.id == selectedId }) {
                NavigationStack { ProjectDetailView(project: project) }
                    .id(project.id)
            } else {
                ContentUnavailableView("Kein Projekt ausgewählt", systemImage: "folder",
                                       description: Text("Wähle links ein Projekt aus."))
                    .jkScreen()
            }
        }
        .tint(Color.jkBlue)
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
            Text(project.allMembers ? "Alle Mitarbeiter" : "\(project.memberIds.count) Mitglieder")
                .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
        }
        .padding(.vertical, 2)
    }
}
