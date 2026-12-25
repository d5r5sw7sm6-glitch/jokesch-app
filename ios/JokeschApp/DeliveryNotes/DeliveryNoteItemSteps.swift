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

    private static let common = ["Gerät montiert", "Kabel verlegt", "Anlage eingemessen", "Kunde eingewiesen"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                NoteTitle(title: "Was wurde gemacht?", subtitle: cramped ? nil : "Eine Zeile je Arbeit. Beim Diktieren trennt „neue Zeile“.")
                Spacer()
                Button { UIApplication.shared.hideKeyboard(); sketch = SketchTarget() } label: { Label("Skizze zeichnen", systemImage: "pencil.tip.crop.circle") }
                    .buttonStyle(.noteSecondary)
            }
            HStack(alignment: .bottom, spacing: 12) {
                DictationButton(text: $text, error: $speechError)
                TextField("Tippen, diktieren oder mit dem Stift schreiben", text: $text, axis: .vertical)
                    .lineLimit(2...6)
                    .jkInputField()
                    .accessibilityIdentifier("Neue Arbeit")
                Button("Eintragen") { add(text); text = "" }
                    .buttonStyle(.notePrimary)
                    .disabled(NoteWork.lines(text).isEmpty)
            }
            if let speechError { Text(speechError).font(JKFont.regular(14)).foregroundStyle(.red) }
            if !cramped {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Self.common, id: \.self) { w in Button(w) { add(w) }.buttonStyle(.noteSecondary) }
                    }
                }
                if !model.note.sketches.isEmpty { sketches }
            }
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

    /// Schon einmal benutzte Produkte, die zum Getippten passen
    private var suggestions: [String] {
        let typed = NoteProduct.parse(text).last?.name.lowercased() ?? ""
        let used = Set(model.note.products.map(\.name))
        return Array(NoteMemory.products.filter { !used.contains($0) && (typed.isEmpty || $0.lowercased().contains(typed)) }.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NoteTitle(title: "Was wurde geliefert?", subtitle: cramped ? nil : "Menge einfach davor schreiben oder sprechen, zum Beispiel „6 HDMI-Kabel“ oder „25 m Koaxkabel“.")
            HStack(alignment: .bottom, spacing: 12) {
                DictationButton(text: $text, separator: ", ", error: $speechError)
                TextField("Menge und Produkt", text: $text, axis: .vertical)
                    .lineLimit(2...6)
                    .jkInputField()
                    .accessibilityIdentifier("Neues Produkt")
                Button("Eintragen") { add(NoteProduct.parse(text)); text = "" }
                    .buttonStyle(.notePrimary)
                    .disabled(NoteProduct.parse(text).isEmpty)
            }
            if let speechError { Text(speechError).font(JKFont.regular(14)).foregroundStyle(.red) }
            if !suggestions.isEmpty && !cramped {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(suggestions, id: \.self) { name in
                            Button(name) {
                                var p = NoteProduct.parse(text).last ?? NoteProduct(name: name)
                                p.name = name
                                add([p])
                                text = ""
                            }
                            .buttonStyle(.noteSecondary)
                        }
                    }
                }
            }
            NoteList(isEmpty: model.note.products.isEmpty, hint: "Noch nichts eingetragen", count: model.note.products.count) {
                ForEach($model.note.products) { $p in
                    ProductRow(product: $p) { model.note.products.removeAll { $0.id == p.id } }
                        .id(p.id)
                }
            }
        }
        .onDisappear { add(NoteProduct.parse(text)) }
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
        HStack(spacing: 10) {
            NoteIconButton(icon: "minus", label: "\(product.name) weniger") { product.amount = max(1, product.amount - 1) }
            TextField("Menge", value: $product.amount, format: .number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_DE")))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .font(JKFont.semibold(17)).monospacedDigit()
                .foregroundStyle(Color.jkText)
                .frame(width: 76, height: 46)
                .background(Color.jkSurface2, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Menge \(product.name)")
            NoteIconButton(icon: "plus", label: "\(product.name) mehr") { product.amount += 1 }
            Picker("Einheit", selection: $product.unit) {
                ForEach(NoteProduct.Unit.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 110)
            TextField("Produkt", text: $product.name, axis: .vertical).font(JKFont.regular(16)).foregroundStyle(Color.jkText).padding(.leading, 8)
            NoteIconButton(icon: "trash", label: "\(product.name) löschen", tint: .jkMuted, fill: .clear, action: delete)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }
}

/// Karte mit wachsender Liste; neue Einträge kommen ins Bild
struct NoteList<Rows: View>: View {
    let isEmpty: Bool
    let hint: String
    let count: Int
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if isEmpty {
                        Text(hint).font(JKFont.regular(16)).foregroundStyle(Color.jkMuted).frame(maxWidth: .infinity, minHeight: 90)
                    }
                    rows()
                    Color.clear.frame(height: 1).id("ende")
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxHeight: .infinity)
            .onChange(of: count) { old, new in
                if new > old { withAnimation { proxy.scrollTo("ende", anchor: .bottom) } }
            }
        }
        .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
    }
}
