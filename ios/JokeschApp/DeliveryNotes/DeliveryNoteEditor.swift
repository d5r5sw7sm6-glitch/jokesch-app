import SwiftUI

/// Lieferschein in fünf Schritten, bildschirmfüllend
struct DeliveryNoteEditor: View {
    @State var model: DeliveryNoteModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var preview: Data?
    @State private var pickCustomer = false
    /// Tastatur im Querformat offen: nur zeigen, was zum Eintippen nötig ist, sonst rutscht die Kopfzeile aus dem Bild
    @State private var cramped = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch model.step {
                case .customer: customer
                case .time: DeliveryNoteTimeStep(model: model)
                case .works: DeliveryNoteWorksStep(model: model, cramped: cramped)
                case .products: DeliveryNoteProductsStep(model: model, cramped: cramped)
                case .check: DeliveryNoteCheckStep(model: model) { dismiss() }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, cramped ? 10 : 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if model.step != .check && !cramped { footer }
        }
        .background(Color.jkBackground.ignoresSafeArea())
        // Balken, Tabellen und Knöpfe brauchen feste Breiten
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            guard let frame = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            cramped = frame.height > 200 && frame.minY < 600
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in cramped = false }
        .onChange(of: model.note) { model.changed() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { model.close() } }
        .onDisappear { model.close() }
        .sheet(item: Binding(get: { preview.map(PreviewData.init) }, set: { preview = $0?.data })) { p in PreviewSheet(data: p.data) }
        .sheet(isPresented: $pickCustomer) {
            HiwCustomerPicker { c in model.note.customer = NoteCustomer(c) }
        }
    }

    private var header: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.note.customer.isEmpty ? "Neuer Lieferschein" : model.note.customer.name).font(JKFont.semibold(17)).foregroundStyle(Color.jkText)
                Text(model.note.customer.address).font(JKFont.regular(13)).foregroundStyle(Color.jkMuted)
            }
            .lineLimit(1)
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            // Hochkant reicht der Platz nur für den Namen des aktuellen Schritts
            ViewThatFits(in: .horizontal) {
                steps(short: false)
                steps(short: true)
            }
            Button("Schließen") { dismiss() }.font(JKFont.medium(15)).foregroundStyle(Color.jkBlue).fixedSize()
        }
        .padding(.horizontal, 28)
        .frame(height: 72)
        .background(Color.jkBackground2.ignoresSafeArea())
        .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    private func steps(short: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(NoteStep.allCases) { s in
                Button { model.step = s } label: {
                    Text(short && s != model.step ? "\(s.rawValue + 1)" : "\(s.rawValue + 1). \(s.title)")
                        .font(JKFont.medium(14)).lineLimit(1).fixedSize()
                        .foregroundStyle(s == model.step ? .white : Color.jkText)
                        .padding(.horizontal, 14).frame(height: 44)
                        .background(s == model.step ? Color.jkBlue : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isLocked || (s != .customer && model.note.customer.isEmpty))
                .opacity(model.isLocked && s != .check ? 0.4 : 1)
                .accessibilityLabel("\(s.rawValue + 1). \(s.title)")
                .accessibilityAddTraits(s == model.step ? .isSelected : [])
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let previous = model.step.previous {
                Button("Zurück") { go(previous) }.buttonStyle(.noteSecondary)
            }
            Spacer()
            Button { UIApplication.shared.hideKeyboard(); preview = model.pdf() } label: { Label("Vorschau", systemImage: "doc.text.magnifyingglass") }
                .buttonStyle(.noteSecondary)
                .disabled(model.info == nil || model.note.customer.isEmpty)
            if let next = model.step.next {
                Button("Weiter zu: \(next.title)") { go(next) }.buttonStyle(.notePrimary).disabled(model.note.customer.isEmpty)
            }
        }
        .padding(.horizontal, 28)
        .frame(height: 80)
        .background(Color.jkBackground2.ignoresSafeArea())
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    private func go(_ step: NoteStep) {
        UIApplication.shared.hideKeyboard()
        model.step = step
    }

    private var customer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    NoteTitle(title: "Stimmt der Kunde?", subtitle: model.note.customer.hiwNr.map { "Kundennummer \($0) aus HIW" } ?? "Frei eingetragen")
                    Spacer()
                    Button { pickCustomer = true } label: { Label("Aus HIW suchen", systemImage: "magnifyingglass") }.buttonStyle(.noteSecondary)
                }
                CustomerFields(customer: $model.note.customer)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private struct PreviewData: Identifiable {
        let data: Data
        var id: Int { data.hashValue }
    }
}

private struct PreviewSheet: View {
    let data: Data
    @State private var pageText = "Vorschau"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PDFPreview(data: data, pageText: $pageText)
                .background(Color.jkBackground.ignoresSafeArea())
                .navigationTitle(pageText)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }
}

/// Felder eines Kunden, zum freien Eintragen und zum Ergänzen
struct CustomerFields: View {
    @Binding var customer: NoteCustomer

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 16) {
            field("Name oder Firma", $customer.name, .name)
            field("Ansprechpartner", $customer.contact, .name)
            field("Straße und Hausnummer", $customer.street, .fullStreetAddress)
            field("PLZ und Ort", $customer.city, .addressCityAndState)
            field("Telefon", $customer.phone, .telephoneNumber, .phonePad)
            field("E-Mail für das PDF", $customer.email, .emailAddress, .emailAddress)
        }
    }

    private func field(_ title: String, _ text: Binding<String>, _ type: UITextContentType, _ keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(JKFont.medium(14)).foregroundStyle(Color.jkMuted)
            TextField(title, text: text)
                .textContentType(type).keyboardType(keyboard)
                .textInputAutocapitalization(keyboard == .emailAddress ? .never : .words)
                .autocorrectionDisabled()
                .jkInputField()
        }
    }
}
