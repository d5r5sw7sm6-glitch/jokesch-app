import SwiftUI

/// Lieferscheine (iPad: Reiter „LS“, iPhone: unter „Mehr“): neuen beginnen, angefangene fortsetzen, fertige ansehen
struct DeliveryNotesView: View {
    @Environment(APIClient.self) private var api
    private var store: DeliveryNoteStore { .shared }

    private enum Source: String, CaseIterable, Identifiable {
        case today = "Heute im Kalender", hiw = "Aus HIW suchen", order = "Offener Auftrag", free = "Frei eintragen"
        var id: String { rawValue }
        /// Auf dem iPhone ist die Leiste schmal
        @MainActor var label: String {
            guard NoteLayout.isPhone else { return rawValue }
            return switch self {
            case .today: "Heute"
            case .hiw: "HIW"
            case .order: "Auftrag"
            case .free: "Frei"
            }
        }
    }

    @State private var source = Source.today
    @State private var events: [CalendarEvent] = []
    @State private var query = ""
    @State private var results: [HiwCustomer] = []
    @State private var searchError: String?
    @State private var customer = NoteCustomer()
    @State private var rows: [DeliveryNoteRow] = []
    @State private var error: String?
    @State private var editing: DeliveryNoteModel?
    @State private var showing: DeliveryNoteRow?
    @State private var deleting: DeliveryNote?
    @State private var searchOrder = false
    @State private var pickedOrder: HiwOrder?

    /// Entwürfe von einem anderen Gerät, die hier noch nicht liegen
    private var remoteDrafts: [DeliveryNoteRow] { rows.filter { $0.isDraft && store.entries[$0.id] == nil } }
    private var finished: [DeliveryNoteRow] { rows.filter { !$0.isDraft } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NoteTitle(title: "Für wen ist der Lieferschein?")
                Picker("Kunde", selection: $source) { ForEach(Source.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                if let error { Text(error).font(JKFont.regular(15)).foregroundStyle(.red) }
                switch source {
                case .today: today
                case .hiw: search
                case .order: order
                case .free: free
                }
                drafts
                done
            }
            .padding(NoteLayout.isPhone ? 16 : 24)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.jkBackground.ignoresSafeArea())
        .navigationTitle("Lieferscheine")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .task(id: query) { await find() }
        .fullScreenCover(item: Binding(get: { editing.map(Editing.init) }, set: { editing = $0?.model }), onDismiss: { Task { await load() } }) {
            DeliveryNoteEditor(model: $0.model)
        }
        // Erst öffnen, wenn die Auswahl zu ist: Zwei Fenster gleichzeitig zeigt iPadOS nicht
        .sheet(isPresented: $searchOrder, onDismiss: startFromOrder) { HiwOrderPicker(customer: nil) { pickedOrder = $0 } }
        .sheet(item: $showing) { FinishedNoteSheet(row: $0) }
        .confirmationDialog("Angefangenen Lieferschein löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { n in
            Button("Löschen", role: .destructive) { Task { await delete(n) } }
        } message: { n in Text(n.customer.name) }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private struct Editing: Identifiable {
        let model: DeliveryNoteModel
        var id: ObjectIdentifier { ObjectIdentifier(model) }
    }

    // MARK: Kunde wählen

    @ViewBuilder
    private var today: some View {
        if events.isEmpty {
            Text("Heute steht kein Termin im Kalender. Du kannst den Kunden suchen oder frei eintragen.")
                .font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: NoteLayout.isPhone ? 300 : 340), spacing: 16, alignment: .top)], spacing: 16) {
            ForEach(events) { e in
                let c = NoteCustomer(e)
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(e.start.formatted(date: .omitted, time: .shortened)) bis \(e.end.formatted(date: .omitted, time: .shortened)) Uhr")
                        .font(JKFont.medium(14)).foregroundStyle(Color.jkBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name).font(JKFont.semibold(18)).foregroundStyle(Color.jkText)
                        Text(HiwCategory.stripPrefix(e.title)).font(JKFont.regular(14)).foregroundStyle(Color.jkMuted)
                        if !c.address.isEmpty { Text(c.address).font(JKFont.regular(14)).foregroundStyle(Color.jkMuted) }
                    }
                    .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Lieferschein starten") { Task { await start(e) } }.buttonStyle(.notePrimaryWide)
                        .accessibilityLabel("Lieferschein starten für \(c.name)")
                }
                .frame(maxHeight: .infinity)
                .jkCard()
            }
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name, Straße, Ort oder Kundennummer", text: $query).autocorrectionDisabled().jkInputField()
            if let searchError { Text(searchError).font(JKFont.regular(15)).foregroundStyle(.red) }
            else if query.count >= 2 && results.isEmpty {
                Text("Kein Treffer in HIW. Du kannst den Kunden frei eintragen.").font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
            }
            LazyVStack(spacing: 0) {
                ForEach(results.prefix(50)) { c in
                    noteRow(c.name, [c.firma, c.address].compactMap { $0 }.joined(separator: ", "), String(c.kundnr)) { open(DeliveryNote(customer: NoteCustomer(c))) }
                }
            }
        }
    }

    private var order: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Der Kunde kommt aus dem Auftrag, die offenen Positionen kannst du im Schritt Produkte übernehmen.")
                .font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
            Button { searchOrder = true } label: { Label("Offenen Auftrag suchen", systemImage: "doc.text.magnifyingglass") }.buttonStyle(.notePrimary)
        }
    }

    private func startFromOrder() {
        guard let o = pickedOrder else { return }
        pickedOrder = nil
        var note = DeliveryNote(customer: NoteCustomer(o.kunde))
        note.orderNr = o.auftragsnr
        open(note)
    }

    private var free: some View {
        VStack(alignment: .trailing, spacing: 16) {
            CustomerFields(customer: $customer)
            Button("Diesen Kunden nehmen") {
                open(DeliveryNote(customer: customer))
                customer = NoteCustomer()
            }
            .buttonStyle(.notePrimary).disabled(customer.isEmpty)
        }
    }

    // MARK: Vorhandene

    @ViewBuilder
    private var drafts: some View {
        if !store.notes.isEmpty || !remoteDrafts.isEmpty {
            headline("Angefangen")
            LazyVStack(spacing: 0) {
                ForEach(store.notes) { n in
                    HStack(spacing: 4) {
                        noteRow(n.customer.name, summary(n), n.closing == nil ? "Weiter ausfüllen" : "Noch speichern") { open(n) }
                        NoteIconButton(icon: "trash", label: "\(n.customer.name) löschen", tint: .jkMuted, fill: .clear) { deleting = n }
                    }
                }
                ForEach(remoteDrafts) { r in
                    noteRow(r.customerName, "Von einem anderen Gerät, \(r.updated.formatted(date: .abbreviated, time: .shortened))", "Weiter ausfüllen") {
                        Task { await openRemote(r.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var done: some View {
        if !finished.isEmpty {
            headline("Abgeschlossen")
            LazyVStack(spacing: 0) {
                ForEach(finished) { r in
                    let date = r.finished?.formatted(date: .abbreviated, time: .omitted) ?? ""
                    let state = r.signedBy == nil ? "ohne Unterschrift" : "unterschrieben"
                    noteRow(r.customerName, [r.number ?? "", date, state, r.createdByName ?? ""].filter { !$0.isEmpty }.joined(separator: ", "), "Ansehen") { showing = r }
                }
            }
        }
    }

    private func headline(_ s: String) -> some View {
        Text(s).font(JKFont.semibold(18)).foregroundStyle(Color.jkText).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    private func summary(_ n: DeliveryNote) -> String {
        var parts = [n.number, n.totalMinutes > 0 ? "\(Hours.text(n.totalMinutes)) Std." : nil].compactMap { $0 }
        if !n.filledWorks.isEmpty { parts.append(n.filledWorks.count == 1 ? "1 Arbeit" : "\(n.filledWorks.count) Arbeiten") }
        if !n.filledProducts.isEmpty { parts.append(n.filledProducts.count == 1 ? "1 Produkt" : "\(n.filledProducts.count) Produkte") }
        parts.append(n.updatedAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: ", ")
    }

    private func noteRow(_ title: String, _ subtitle: String, _ trailing: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(JKFont.semibold(16)).foregroundStyle(Color.jkText)
                    if !subtitle.isEmpty { Text(subtitle).font(JKFont.regular(14)).foregroundStyle(Color.jkMuted) }
                    if NoteLayout.isPhone { Text(trailing).font(JKFont.medium(15)).foregroundStyle(Color.jkBlue) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !NoteLayout.isPhone { Text(trailing).font(JKFont.medium(15)).foregroundStyle(Color.jkBlue) }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 60)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Laden und Öffnen

    private func load() async {
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        if let all = try? await api.events(from: start, to: end) {
            events = all.filter { !$0.allDay && $0.start < end && $0.end > start }
        }
        // Firmenangaben schon jetzt laden, damit das Blatt beim Kunden auch ohne Netz da ist
        _ = try? await api.deliveryNoteInfo()
        for e in store.entries.values where !e.synced && editing?.note.id != e.note.id {
            do {
                store.markSynced(e.note, version: try await api.saveDeliveryNote(e.note))
            } catch APIError.http(409, _) {
                // Schon abgeschlossen, nur die Antwort kam damals nicht an
                store.remove(e.note.id)
            } catch {}
        }
        do {
            rows = try await api.deliveryNotes()
            error = nil
            for r in rows where !r.isDraft { store.remove(r.id) }
            await updateDrafts()
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch { self.error = error.localizedDescription }
    }

    /// Entwürfe, an denen inzwischen auf einem anderen Gerät gearbeitet wurde, neu holen
    private func updateDrafts() async {
        for r in rows where r.isDraft {
            guard let old = store.entries[r.id], old.synced, old.version != r.updatedAt, let new = try? await api.deliveryNote(r.id).data,
                  // Hier inzwischen geöffnet oder geändert: nicht überschreiben
                  editing?.note.id != r.id, let now = store.entries[r.id], now.synced, now.version == old.version else { continue }
            store.save(new, synced: true, version: r.updatedAt)
        }
    }

    private func find() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; searchError = nil; return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        do {
            let found = try await api.hiwCustomers(matching: q)
            guard !Task.isCancelled else { return }
            results = found
            searchError = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            searchError = error.localizedDescription
        }
    }

    private func open(_ note: DeliveryNote) { editing = DeliveryNoteModel(note, api: api) }

    private func openRemote(_ id: String) async {
        do {
            let detail = try await api.deliveryNote(id)
            store.save(detail.data, synced: true, version: rows.first { $0.id == id }?.updatedAt)
            open(detail.data)
        } catch { self.error = error.localizedDescription }
    }

    private func start(_ e: CalendarEvent) async {
        var note = DeliveryNote(customer: NoteCustomer(e))
        // Mit Kundennummer: Anschrift, Telefon und E-Mail frisch aus HIW
        if let nr = note.customer.hiwNr, let detail = try? await api.hiwCustomer(nr) { note.customer = NoteCustomer(detail) }
        note.appointment = ClockSpan.suggestion(start: e.start, end: e.end)
        note.suggestedNames = e.attendees + [e.title]
        // So schreibt die App einen Auftrag in den Termin (`HiwOrder.noteBlock`)
        if let m = (e.description ?? "").firstMatch(of: #/(?:^|\n)Auftrag\s+(\d{1,9})\b/#) { note.orderNr = Int(m.1) }
        open(note)
    }

    private func delete(_ n: DeliveryNote) async {
        do {
            try await api.deleteDeliveryNote(n.id)
        } catch APIError.http(404, _) {
            // war noch nie auf dem Server
        } catch {
            self.error = error.localizedDescription
            return
        }
        store.remove(n.id)
        rows.removeAll { $0.id == n.id }
    }
}

/// Fertiger Lieferschein: ansehen und noch einmal verschicken
private struct FinishedNoteSheet: View {
    let row: DeliveryNoteRow
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var pdf: Data?
    @State private var info: DeliveryNoteInfo?
    @State private var email: String?
    @State private var pageText = ""
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        NavigationStack {
            Group {
                if let pdf { PDFPreview(data: pdf, pageText: $pageText) }
                else if let error { ContentUnavailableView("PDF nicht geladen", systemImage: "doc.text", description: Text(error)) }
                else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.jkBackground.ignoresSafeArea())
            .navigationTitle(NoteLayout.isPhone ? row.number ?? "Lieferschein" : "\(row.number ?? "Lieferschein"), \(pageText)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Verschicken", systemImage: "paperplane") { sending = true }.disabled(email == nil || pdf == nil)
                }
            }
            .sheet(isPresented: $sending) {
                SendPanel(customerEmail: email ?? "", status: row.signedBy == nil ? "Ohne Unterschrift, Kunde nicht da" : "Unterschrieben und gesperrt",
                          info: info, projects: [], projectId: .constant(row.projectId), alreadySaved: true,
                          deliver: { send in
                              guard let send else { return nil }
                              return try await api.sendDeliveryNote(row.id, send)
                          }, onDone: { sending = false })
                    .padding(NoteLayout.isPhone ? 20 : 28)
                    .background(Color.jkBackground.ignoresSafeArea())
            }
        }
        .task {
            do {
                pdf = try await api.deliveryNotePDF(row.id)
                info = try await api.deliveryNoteInfo()
                email = try await api.deliveryNote(row.id).data.customer.email
            } catch { self.error = error.localizedDescription }
        }
    }
}
