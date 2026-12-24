import SwiftUI

// Projektmappen aus der iPad-App ProMap. Geändert wird nur dort, hier kann man sie ansehen.

/// Zeile in der Projektliste
struct ProMapRow: View {
    static let icon = "book.closed"
    let journal: ProMapJournal
    /// Nur in der Suche: das Projekt, in dem die Mappe steht
    var projectName: String?

    static func subtitle(_ j: ProMapJournal, in projectName: String? = nil) -> String {
        (projectName.map { "Projektmappe in „\($0)“, " } ?? "Projektmappe, ") + j.pagesText
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.icon).foregroundStyle(Color.jkBlue).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(journal.title).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                Text(Self.subtitle(journal, in: projectName)).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                if let hits = journal.hitText {
                    Text(hits).font(JKFont.light(13)).foregroundStyle(Color.jkBlue)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Eine Mappe: Angaben und alle Seiten als kleine Bilder
struct ProMapJournalView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    let journal: ProMapJournal
    /// Name des zugeordneten Projekts
    var projectName: String?
    /// Aus dem Projekt heraus geöffnet: nach einer Änderung gehört die Mappe nicht mehr hierher
    var inProject = false
    /// Zugeordnet oder (`nil`) abgeschlossen: die Übersicht zieht nach
    var onChange: (ProMapJournal?) -> Void = { _ in }
    @State private var assigning = false
    @State private var opened: ProMapPage?
    @State private var confirmClose = false
    @State private var closing = false
    @State private var error: String?

    /// Fotos und Skizzen im Verhältnis A4; quer liegende Seiten passen sich ein
    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if auth.user?.canEditProMap == true { assignButton }
                if journal.pages.isEmpty {
                    Text("Von dieser Mappe liegen noch keine Seiten auf dem Server.")
                        .font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
                }
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(journal.pages) { page in
                        Button { opened = page } label: { ProMapPageTile(page: page) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Seite \(page.number)\(page.hit ? ", Suchtext gefunden" : "")")
                    }
                }
                if auth.user?.canEditProMap == true { closeButton }
                if let error { Text(error).font(JKFont.light(13)).foregroundStyle(.red) }
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .jkScreen()
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $opened) { ProMapPagesViewer(pages: journal.pages, start: $0.id) }
        .sheet(isPresented: $assigning) {
            ProMapProjectPicker(current: journal.projectId) { projectId in
                try await api.assignPromap(journal.id, to: projectId)
                var changed = journal
                changed.projectId = projectId
                onChange(changed)
                if inProject && projectId != journal.projectId { dismiss() }
            }
        }
        .alert("Projektmappe abschließen?", isPresented: $confirmClose) {
            Button("Abbrechen", role: .cancel) {}
            Button("Abschließen") { Task { await close() } }
        } message: {
            Text("„\(journal.title)“ verschwindet aus der Jokesch-App, und das Häkchen in ProMap geht aus. In ProMap bleibt die Mappe unverändert.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !journal.customerName.isEmpty {
                Text(journal.customerName.uppercased()).font(JKFont.medium(12)).foregroundStyle(Color.jkBlue)
            }
            Text(journal.title).font(JKFont.heavy(28)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
            Label("\(ProMapRow.subtitle(journal)), nur zum Ansehen", systemImage: ProMapRow.icon)
                .font(JKFont.medium(14)).foregroundStyle(Color.jkMuted)
            if !journal.address.isEmpty {
                Text(journal.address).font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
            }
            if let nr = journal.hiwCustomerNo {
                Text("Kunden-Nr. \(String(nr))").font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
            }
            if let hits = journal.hitText {
                Text(hits).font(JKFont.medium(14)).foregroundStyle(Color.jkBlue)
            }
        }
    }

    /// Ob die Mappe in einem Projekt steht oder für alle sichtbar ist, sieht man direkt am Knopf
    private var assignButton: some View {
        Button { assigning = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder").foregroundStyle(Color.jkBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(projectName ?? "Keinem Projekt zugeordnet").font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                    Text(projectName == nil ? "Eigener Eintrag, sichtbar für alle Mitarbeiter" : "Sichtbar für die Mitglieder des Projekts")
                        .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                Spacer(minLength: 8)
                Text(projectName == nil ? "Zuordnen" : "Ändern").font(JKFont.medium(14)).foregroundStyle(Color.jkBlue)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(projectName.map { "Projekt \($0), Zuordnung ändern" } ?? "Projekt zuordnen")
    }

    private var closeButton: some View {
        Button { confirmClose = true } label: {
            Label("Projektmappe abschließen", systemImage: "checkmark.circle").font(JKFont.medium(15)).foregroundStyle(Color.jkBlue)
        }
        .disabled(closing)
        .padding(.top, 6)
    }

    private func close() async {
        closing = true
        defer { closing = false }
        do {
            try await api.hidePromap(journal.id)
            onChange(nil)
            if inProject { dismiss() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Projekt auswählen, zu dem eine Mappe gehört. Der Name darf vom Titel und Kunden in ProMap abweichen.
private struct ProMapProjectPicker: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    let current: String?
    let onPick: (String?) async throws -> Void
    @State private var projects: [Project] = []
    @State private var search = ""
    @State private var saving = false
    @State private var error: String?

    private var filtered: [Project] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return projects.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.customerName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
                Section {
                    row("Kein Projekt", "Eigener Eintrag, sichtbar für alle Mitarbeiter", nil)
                }
                .listRowBackground(Color.jkSurface)
                Section("Projekte") {
                    ForEach(filtered) { p in row(p.name, p.customerName, p.id) }
                }
                .listRowBackground(Color.jkSurface)
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .disabled(saving)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Projekt suchen")
            .navigationTitle("Projekt zuordnen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
            .task {
                do {
                    projects = try await api.projects().filter { !$0.archived }
                        .sorted { ($0.customerName, $0.name) < ($1.customerName, $1.name) }
                } catch { self.error = error.localizedDescription }
            }
        }
        .tint(Color.jkBlue)
    }

    private func row(_ title: String, _ subtitle: String, _ id: String?) -> some View {
        Button { Task { await pick(id) } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                    Text(subtitle).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
                Spacer()
                if id == current { Image(systemName: "checkmark").foregroundStyle(Color.jkBlue) }
            }
        }
        .accessibilityAddTraits(id == current ? .isSelected : [])
    }

    private func pick(_ id: String?) async {
        saving = true
        defer { saving = false }
        do {
            try await onPick(id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct ProMapPageTile: View {
    @Environment(APIClient.self) private var api
    let page: ProMapPage
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(spacing: 6) {
            ZStack {
                Color.jkSurface
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "doc").foregroundStyle(Color.jkMuted)
                }
            }
            .aspectRatio(1 / 1.414, contentMode: .fit)
            .clipShape(shape)
            .overlay(shape.stroke(page.hit ? Color.jkBlue : Color.jkLine, lineWidth: page.hit ? 3 : 1))
            Text("Seite \(page.number)").font(JKFont.light(13)).foregroundStyle(page.hit ? Color.jkBlue : Color.jkMuted)
        }
        .contentShape(Rectangle())
        .task(id: page) {
            image = FileThumbnails.shared.cached(page.file, in: promapAreaId)
            if image == nil { image = await FileThumbnails.shared.image(for: page.file, in: promapAreaId, api: api) }
        }
    }
}

/// Seiten bildschirmfüllend: wischen oder Pfeile zum Blättern, mit zwei Fingern zoomen
struct ProMapPagesViewer: View {
    @Environment(\.dismiss) private var dismiss
    let pages: [ProMapPage]
    @State private var current: ProMapPage.ID

    init(pages: [ProMapPage], start: ProMapPage.ID) {
        self.pages = pages
        _current = State(initialValue: start)
    }

    private var index: Int { pages.firstIndex { $0.id == current } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Schließen")
                    .keyboardShortcut(.cancelAction)
                Spacer()
                arrow("chevron.left", "Vorherige Seite", -1).keyboardShortcut(.leftArrow, modifiers: [])
                Text("\(index + 1) von \(pages.count)").font(JKFont.medium(15)).foregroundStyle(Color.jkText).monospacedDigit()
                arrow("chevron.right", "Nächste Seite", 1).keyboardShortcut(.rightArrow, modifiers: [])
            }
            .padding(.horizontal, 12)
            .foregroundStyle(Color.jkBlue)
            TabView(selection: $current) {
                ForEach(pages) { ProMapFullPage(page: $0).tag($0.id) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(Color.jkBackground.ignoresSafeArea())
    }

    private func arrow(_ icon: String, _ label: String, _ step: Int) -> some View {
        Button { withAnimation { current = pages[index + step].id } } label: {
            Image(systemName: icon).frame(width: 44, height: 44)
        }
        .disabled(!pages.indices.contains(index + step))
        .accessibilityLabel(label)
    }
}

private struct ProMapFullPage: View {
    @Environment(APIClient.self) private var api
    let page: ProMapPage
    @State private var image: UIImage?
    @State private var error: String?
    @State private var zoomed = false

    var body: some View {
        Group {
            if let image {
                ZoomContainer(isZoomed: $zoomed, resetToken: 0, maxScale: 5) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Seite \(page.number)")
                }
            } else if let error {
                ContentUnavailableView("Seite nicht geladen", systemImage: "doc", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .task {
            guard image == nil else { return }
            do {
                guard let loaded = UIImage(data: try await api.fileData(in: promapAreaId, path: page.path)) else {
                    error = "Das Bild dieser Seite lässt sich nicht anzeigen."
                    return
                }
                image = loaded
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch { self.error = error.localizedDescription }
        }
    }
}
