import SwiftUI

/// Lieferschein in fünf Schritten, bildschirmfüllend
struct DeliveryNoteEditor: View {
    @State var model: DeliveryNoteModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// iPhone quer: Kopf und Fuß niedriger
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var preview: Data?
    @State private var pickCustomer = false
    /// Tastatur im Querformat oder auf dem iPhone offen: nur zeigen, was zum Eintippen nötig ist, sonst rutscht die Kopfzeile aus dem Bild
    @State private var cramped = false

    private var flat: Bool { NoteLayout.isPhone && verticalSizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch model.step {
                case .customer: customer
                case .time: page { DeliveryNoteTimeStep(model: model) }
                case .works: page { DeliveryNoteWorksStep(model: model, cramped: cramped) }
                case .products: page { DeliveryNoteProductsStep(model: model, cramped: cramped) }
                case .check: DeliveryNoteCheckStep(model: model, cramped: cramped) { dismiss() }
                    .padding(.vertical, verticalPadding)
                }
            }
            .padding(.horizontal, NoteLayout.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if model.step != .check {
                if !cramped { footer } else if NoteLayout.isPhone { keyboardBar }
            } else if model.isLocked && cramped && NoteLayout.isPhone && !flat {
                // Quer bliebe damit kein Platz für das E-Mail-Feld, dort schließt die Eingabetaste
                keyboardBar
            }
        }
        .background(Color.jkBackground.ignoresSafeArea())
        // Balken, Tabellen und Knöpfe brauchen feste Breiten
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            guard let frame = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let visible = NoteLayout.isPhone ? frame.minY < UIScreen.main.bounds.height - 100 : frame.minY < 600
            cramped = frame.height > (NoteLayout.isPhone ? 150 : 200) && visible
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in cramped = false }
        .onChange(of: model.note) { model.changed() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { model.close() } }
        .onAppear { DeliveryNoteStore.shared.openId = model.note.id }
        .onDisappear {
            if DeliveryNoteStore.shared.openId == model.note.id { DeliveryNoteStore.shared.openId = nil }
            model.close()
        }
        .sheet(item: Binding(get: { preview.map(PreviewData.init) }, set: { preview = $0?.data })) { p in PreviewSheet(data: p.data) }
        .sheet(isPresented: $pickCustomer) {
            HiwCustomerPicker { c in model.note.customer = NoteCustomer(c) }
        }
    }

    private var verticalPadding: CGFloat { cramped || flat ? 10 : NoteLayout.isPhone ? 16 : 20 }

    /// Auf dem iPhone scrollt der ganze Schritt, auf dem iPad nur die Liste darin
    @ViewBuilder
    private func page(@ViewBuilder _ step: () -> some View) -> some View {
        if NoteLayout.isPhone {
            ScrollView { step().padding(.vertical, verticalPadding) }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
        } else {
            step().padding(.vertical, verticalPadding)
        }
    }

    private var header: some View {
        Group {
            if NoteLayout.isPhone && !flat {
                VStack(spacing: 6) {
                    HStack(spacing: 16) { customerName; closeButton }
                    steps(short: true)
                }
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 20) {
                    customerName
                    // Hochkant reicht der Platz nur für den Namen des aktuellen Schritts
                    ViewThatFits(in: .horizontal) {
                        steps(short: false)
                        steps(short: true)
                    }
                    closeButton
                }
                .frame(height: flat ? 52 : 72)
            }
        }
        .padding(.horizontal, NoteLayout.margin)
        .background(Color.jkBackground2.ignoresSafeArea())
        .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    private var customerName: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.note.customer.isEmpty ? "Neuer Lieferschein" : model.note.customer.name).font(JKFont.semibold(17)).foregroundStyle(Color.jkText)
            if !model.note.customer.address.isEmpty {
                Text(model.note.customer.address).font(JKFont.regular(13)).foregroundStyle(Color.jkMuted)
            }
        }
        .lineLimit(1)
        .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
    }

    private var closeButton: some View {
        Button("Schließen") { dismiss() }.font(JKFont.medium(15)).foregroundStyle(Color.jkBlue).fixedSize()
            .frame(minHeight: 44)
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
        let noPreview = model.info == nil || model.note.customer.isEmpty
        return HStack(spacing: NoteLayout.isPhone ? 10 : 14) {
            if let previous = model.step.previous {
                if NoteLayout.isPhone {
                    NoteIconButton(icon: "chevron.left", label: "Zurück") { go(previous) }
                } else {
                    Button("Zurück") { go(previous) }.buttonStyle(.noteSecondary)
                }
            }
            if NoteLayout.isPhone {
                NoteIconButton(icon: "doc.text.magnifyingglass", label: "Vorschau", action: showPreview).disabled(noPreview)
            } else {
                Spacer()
                Button(action: showPreview) { Label("Vorschau", systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(.noteSecondary)
                    .disabled(noPreview)
            }
            if let next = model.step.next {
                Button("Weiter zu: \(next.title)") { go(next) }
                    .buttonStyle(NoteButtonStyle(primary: true, wide: NoteLayout.isPhone))
                    .disabled(model.note.customer.isEmpty)
            }
        }
        .padding(.horizontal, NoteLayout.margin)
        .frame(height: flat ? 60 : NoteLayout.isPhone ? 68 : 80)
        .background(Color.jkBackground2.ignoresSafeArea())
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    /// Die Tastatur des iPhones hat keine Taste zum Schließen
    private var keyboardBar: some View {
        Button { UIApplication.shared.hideKeyboard() } label: {
            // Größe innen, damit die ganze Leiste auf Tippen reagiert und nicht nur das Wort
            Text("Fertig")
                .font(JKFont.semibold(16)).foregroundStyle(Color.jkBlue)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                .padding(.horizontal, NoteLayout.margin)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.jkBackground2)
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
        .accessibilityIdentifier("Tastatur schließen")
    }

    private func showPreview() {
        UIApplication.shared.hideKeyboard()
        preview = model.pdf()
    }

    private func go(_ step: NoteStep) {
        UIApplication.shared.hideKeyboard()
        model.step = step
    }

    private var customer: some View {
        let layout = NoteLayout.isPhone ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout())
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                layout {
                    NoteTitle(title: "Stimmt der Kunde?", subtitle: model.note.customer.hiwNr.map { "Kundennummer \($0) aus HIW" } ?? "Frei eingetragen")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { pickCustomer = true } label: { Label("Aus HIW suchen", systemImage: "magnifyingglass") }.buttonStyle(.noteSecondary)
                }
                CustomerFields(customer: $model.note.customer)
            }
            .padding(.vertical, verticalPadding)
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
    @FocusState private var focused: String?

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: NoteLayout.isPhone ? 1 : 2), spacing: 16) {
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
                // Ausdrücklich, sonst bleibt die Tastatur nach der Eingabetaste manchmal stehen
                .submitLabel(.done).focused($focused, equals: title).onSubmit { focused = nil }
                .jkInputField()
        }
    }
}
