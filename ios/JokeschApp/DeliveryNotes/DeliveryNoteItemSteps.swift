import SwiftUI

/// Schritt 3: Was wurde gemacht?
struct DeliveryNoteWorksStep: View {
    @Bindable var model: DeliveryNoteModel
    /// Tastatur im Querformat offen: Platz für Eingabe und Liste
    var cramped = false
    @State private var text = ""
    @State private var speechError: String?
    @State private var sketch: SketchTarget?

    private struct SketchTarget: Identifiable {
        let id = UUID()
        /// nil = neue Skizze
        var existing: NoteSketch?
    }

    /// Solange es noch wenig Historie gibt
    private static let common = ["Gerät montiert", "Kabel verlegt", "Anlage eingemessen", "Kunde eingewiesen"]

    private var all: [String] {
        let known = Set(model.suggestions.works.map { $0.lowercased() })
        return model.suggestions.works + Self.common.filter { !known.contains($0.lowercased()) }
    }
    private var matching: [String] {
        guard let typed = NoteWork.lines(text).last?.text else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(typed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                NoteTitle(title: "Was wurde gemacht?", subtitle: cramped ? nil : "Eine Zeile je Arbeit. Beim Diktieren trennt „neue Zeile“.")
                if !NoteLayout.isPhone {
                    Spacer()
                    sketchButton
                }
            }
            NoteEntry(prompt: NoteLayout.isPhone ? "Tippen oder diktieren" : "Tippen, diktieren oder mit dem Stift schreiben",
                      identifier: "Neue Arbeit", text: $text, speechError: $speechError, isEmpty: NoteWork.lines(text).isEmpty) {
                add(text)
                text = ""
            }
            if let speechError { Text(speechError).font(JKFont.regular(14)).foregroundStyle(.red) }
            if !cramped || (!text.isEmpty && !matching.isEmpty) {
                SuggestionBar(title: "Arbeiten", matching: matching, all: all, taken: { w in
                    model.note.works.contains { $0.text.lowercased() == w.lowercased() } ? "eingetragen" : nil
                }) { w in
                    // Angefangenes Wort ersetzen, frühere Zeilen eintragen
                    if !text.isEmpty { model.note.works += NoteWork.lines(text).dropLast() }
                    text = ""
                    add(w)
                }
            }
            if NoteLayout.isPhone, !cramped { sketchButton }
            if !cramped, !model.note.sketches.isEmpty { sketches }
            NoteList(isEmpty: model.note.works.isEmpty, hint: "Noch keine Arbeit eingetragen", count: model.note.works.count) {
                ForEach(Array($model.note.works.enumerated()), id: \.element.id) { i, $work in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("\(i + 1).").font(JKFont.regular(15)).monospacedDigit().foregroundStyle(Color.jkMuted).frame(width: 34, alignment: .trailing)
                        TextField("Arbeit", text: $work.text, axis: .vertical).font(JKFont.regular(16)).foregroundStyle(Color.jkText)
                        NoteIconButton(icon: "trash", label: "\(work.text) löschen", tint: .jkMuted, fill: .clear) {
                            model.note.works.removeAll { $0.id == work.id }
                        }
                    }
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
                    .id(work.id)
                }
            }
        }
        .fullScreenCover(item: $sketch) { target in
            SketchSheet(drawing: target.existing?.drawing) { data in
                if let old = target.existing, let i = model.note.sketches.firstIndex(where: { $0.id == old.id }) {
                    model.note.sketches[i].drawing = data
                } else {
                    model.note.sketches.append(NoteSketch(drawing: data))
                }
            }
        }
        // Eingetipptes nicht verlieren, wenn jemand ohne „Eintragen“ weitergeht
        .onDisappear { add(text) }
    }

    private func add(_ text: String) { model.note.works += NoteWork.lines(text) }

    private var sketchButton: some View {
        Button { UIApplication.shared.hideKeyboard(); sketch = SketchTarget() } label: { Label("Skizze zeichnen", systemImage: "pencil.tip.crop.circle") }
            .buttonStyle(.noteSecondary)
    }

    private var sketches: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Array(model.note.sketches.enumerated()), id: \.element.id) { i, s in
                    Button { sketch = SketchTarget(existing: s) } label: {
                        Group {
                            if let image = Ink.image(s.drawing, scale: 1) { Image(uiImage: image).resizable().scaledToFit() } else { Color.clear }
                        }
                        .padding(8)
                        .frame(width: 130, height: 90)
                        .background(.white, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.jkLine))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Skizze \(i + 1)")
                    .contextMenu {
                        Button("Skizze löschen", systemImage: "trash", role: .destructive) { model.note.sketches.removeAll { $0.id == s.id } }
                    }
                    .overlay(alignment: .topTrailing) {
                        Button { model.note.sketches.removeAll { $0.id == s.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(Color(hex: 0x575D66)).frame(width: 40, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Skizze \(i + 1) löschen")
                    }
                }
            }
        }
    }
}

/// Schritt 4: Was wurde geliefert?
struct DeliveryNoteProductsStep: View {
    @Bindable var model: DeliveryNoteModel
    var cramped = false
    @State private var text = ""
    @State private var speechError: String?

    @State private var choosing = false

    /// Vorschläge, die zum Getippten passen und noch nicht auf dem Lieferschein stehen
    private var matching: [String] {
        let typed = NoteProduct.parse(text).last?.name ?? ""
        let used = Set(model.note.products.map { $0.name.lowercased() })
        return model.suggestions.products.map(\.name)
            .filter { !used.contains($0.lowercased()) && (typed.isEmpty || $0.localizedCaseInsensitiveContains(typed)) }
    }

    private func pick(_ name: String) {
        var typed = NoteProduct.parse(text)
        var p = typed.popLast() ?? NoteProduct(name: name)
        p.name = name
        if p.unit == .piece, let known = model.suggestions.products.first(where: { $0.name == name }) { p.unit = known.unit }
        add(typed + [p])
        text = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NoteTitle(title: "Was wurde geliefert?", subtitle: cramped ? nil : "Menge einfach davor schreiben oder sprechen, zum Beispiel „6 HDMI-Kabel“ oder „25 m Koaxkabel“.")
            if !cramped { orderRow }
            NoteEntry(prompt: "Menge und Produkt", identifier: "Neues Produkt", separator: ", ", text: $text, speechError: $speechError,
                      isEmpty: NoteProduct.parse(text).isEmpty) {
                add(NoteProduct.parse(text))
                text = ""
            }
            if let speechError { Text(speechError).font(JKFont.regular(14)).foregroundStyle(.red) }
            if !model.suggestions.products.isEmpty, !cramped || (!text.isEmpty && !matching.isEmpty) {
                SuggestionBar(title: "Produkte", matching: matching, all: model.suggestions.products.map(\.name), taken: { name in
                    model.note.products.first { $0.name.lowercased() == name.lowercased() }?.amountText
                }, add: pick)
            }
            NoteList(isEmpty: model.note.products.isEmpty, hint: "Noch nichts eingetragen", count: model.note.products.count) {
                ForEach($model.note.products) { $p in
                    ProductRow(product: $p) { model.note.products.removeAll { $0.id == p.id } }
                        .id(p.id)
                }
            }
        }
        .task(id: OrderKey(kundnr: model.note.customer.hiwNr, order: model.note.orderNr)) { await model.loadOrders() }
        .sheet(isPresented: $choosing) { OrderItemsSheet(model: model) }
        .onDisappear { add(NoteProduct.parse(text)) }
    }

    private struct OrderKey: Hashable {
        let kundnr: Int?
        let order: Int?
    }

    private var orderText: String {
        if model.orders.isEmpty {
            if model.ordersLoading { return "Offene Aufträge werden geladen …" }
            if let error = model.ordersError { return error }
            return model.note.customer.hiwNr == nil ? "Positionen aus einem HIW-Auftrag übernehmen" : "In HIW ist kein Auftrag für den Kunden offen"
        }
        if let o = model.mainOrder { return o.title }
        return model.orders.count == 1 ? model.orders[0].title : "\(model.orders.count) offene Aufträge in HIW"
    }

    private var orderRow: some View {
        let layout = NoteLayout.isPhone ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox").font(.system(size: 20, weight: .medium)).foregroundStyle(Color.jkBlue)
                Text(verbatim: orderText).font(JKFont.medium(16)).foregroundStyle(Color.jkText).frame(maxWidth: .infinity, alignment: .leading)
            }
            if NoteLayout.isPhone {
                // Auf schmalen iPhones passen die beiden Knöpfe nicht nebeneinander
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { orderButtons }
                    VStack(alignment: .leading, spacing: 10) { orderButtons }
                }
            } else {
                orderButtons
            }
        }
        .padding(.leading, NoteLayout.isPhone ? 6 : 20).padding(10)
        .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
    }

    @ViewBuilder
    private var orderButtons: some View {
        if let o = model.mainOrder {
            let rest = model.rest(of: o)
            if !rest.isEmpty { Button("Alles übernehmen") { model.take(rest) }.buttonStyle(.notePrimary).fixedSize() }
        }
        Button(model.orders.isEmpty ? "Auftrag suchen" : "Auswählen") {
            UIApplication.shared.hideKeyboard()
            choosing = true
        }
        .buttonStyle(.noteSecondary).fixedSize()
    }

    /// Gleiches Produkt zählt hoch, statt doppelt in der Liste zu stehen
    private func add(_ new: [NoteProduct]) {
        for p in new {
            if let i = model.note.products.firstIndex(where: { $0.name.lowercased() == p.name.lowercased() && $0.unit == p.unit }) {
                model.note.products[i].amount += p.amount
            } else {
                model.note.products.append(p)
            }
        }
    }
}

private struct ProductRow: View {
    @Binding var product: NoteProduct
    let delete: () -> Void

    var body: some View {
        Group {
            if NoteLayout.isPhone {
                VStack(spacing: 2) {
                    HStack(spacing: 10) { name; trash }
                    HStack(spacing: 8) { amount; Spacer(minLength: 0); unit }
                }
            } else {
                HStack(spacing: 10) { amount; unit; name.padding(.leading, 8); trash }
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    @ViewBuilder
    private var amount: some View {
        NoteIconButton(icon: "minus", label: "\(product.name) weniger") { product.amount = max(1, product.amount - 1) }
        AmountField(amount: $product.amount, label: "Menge \(product.name)")
        NoteIconButton(icon: "plus", label: "\(product.name) mehr") { product.amount += 1 }
    }

    private var unit: some View {
        Picker("Einheit", selection: $product.unit) {
            ForEach(NoteProduct.Unit.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .frame(width: 110)
    }

    private var name: some View {
        TextField("Produkt", text: $product.name, axis: .vertical).font(JKFont.regular(16)).foregroundStyle(Color.jkText)
    }

    private var trash: some View {
        NoteIconButton(icon: "trash", label: "\(product.name) löschen", tint: .jkMuted, fill: .clear, action: delete)
    }
}

/// Mengenfeld: Antippen leert es (die alte Menge bleibt grau stehen), jede Ziffer gilt sofort.
struct AmountField: View {
    @Binding var amount: Double
    let label: String
    @State private var text = ""
    /// Menge vor dem Tippen, gilt wieder, wenn alles gelöscht wird
    @State private var before = 0.0
    @FocusState private var focused: Bool

    private var typed: Double? { Double(text.replacing(",", with: ".")) }

    var body: some View {
        TextField("Menge", text: $text, prompt: Text(Hours.number(amount)))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.center)
            .font(JKFont.semibold(17)).monospacedDigit()
            .foregroundStyle(Color.jkText)
            .frame(width: 76, height: 46)
            .background(Color.jkSurface2, in: RoundedRectangle(cornerRadius: 12))
            .focused($focused)
            .accessibilityLabel(label)
            .onChange(of: text) {
                if focused, text.isEmpty { amount = before } else if let typed, typed >= 0, typed < 100_000, typed != amount { amount = typed }
            }
            .onChange(of: amount, initial: true) {
                if focused, text.isEmpty { before = amount } else if typed != amount { text = Hours.number(amount) }
            }
            .onChange(of: focused) {
                if focused { before = amount }
                text = focused ? "" : Hours.number(amount)
            }
    }
}

/// Karte mit wachsender Liste. Auf dem iPad scrollt sie selbst und holt neue Einträge ins Bild,
/// auf dem iPhone scrollt die ganze Seite und die Anzahl steht darüber.
struct NoteList<Rows: View>: View {
    let isEmpty: Bool
    let hint: String
    let count: Int
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        if NoteLayout.isPhone {
            VStack(alignment: .leading, spacing: 8) {
                if !isEmpty { Text("\(count) eingetragen").font(JKFont.semibold(16)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader) }
                card { content }
            }
        } else {
            card { scrolling }
        }
    }

    private func card(@ViewBuilder _ inner: () -> some View) -> some View {
        inner()
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
    }

    private var content: some View {
        Group {
            // LazyVStack friert die App auf dem iPhone ein: Mitten in der scrollenden Seite rechnet SwiftUI die Zeilen endlos neu
            if NoteLayout.isPhone { VStack(spacing: 0) { lines } } else { LazyVStack(spacing: 0) { lines } }
        }
        .padding(.horizontal, NoteLayout.isPhone ? 14 : 20).padding(.vertical, 8)
    }

    @ViewBuilder
    private var lines: some View {
        if isEmpty {
            Text(hint).font(JKFont.regular(16)).foregroundStyle(Color.jkMuted).frame(maxWidth: .infinity, minHeight: 90)
        }
        rows()
        Color.clear.frame(height: 1).id("ende")
    }

    private var scrolling: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxHeight: .infinity)
            .onChange(of: count) { old, new in
                if new > old { withAnimation { proxy.scrollTo("ende", anchor: .bottom) } }
            }
        }
    }
}
