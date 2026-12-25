import SwiftUI

extension HiwOrder {
    var title: String { "Auftrag \(auftragsnr)" + (dateText.map { " vom \($0)" } ?? "") }
}

/// Positionen aus offenen HIW-Aufträgen anhaken, Menge anpassen, übernehmen. In HIW ändert sich dadurch nichts.
struct OrderItemsSheet: View {
    @Bindable var model: DeliveryNoteModel
    @Environment(\.dismiss) private var dismiss
    @State private var amounts: [NoteOrderRef: Double] = [:]
    @State private var searching = false
    @State private var showOld = false

    private var current: [HiwOrder] { model.orders.filter { $0.isRecent || $0.auftragsnr == model.note.orderNr } }
    private var old: [HiwOrder] { model.orders.filter { !$0.isRecent && $0.auftragsnr != model.note.orderNr } }
    private var count: Int { amounts.values.filter { $0 > 0 }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !model.deliveriesKnown {
                        hint("Was schon auf anderen Lieferscheinen steht, ließ sich gerade nicht prüfen.")
                    }
                    if let error = model.ordersError {
                        hint(error)
                    } else if model.orders.isEmpty {
                        hint(model.ordersLoading ? "Wird geladen …" : "Kein offener Auftrag. Über „Anderer Auftrag“ kannst du alle durchsuchen.")
                    }
                    ForEach(current) { section($0) }
                    if !old.isEmpty {
                        if showOld || current.isEmpty {
                            ForEach(old) { section($0) }
                        } else {
                            Button(old.count == 1 ? "1 älteren Auftrag anzeigen" : "\(old.count) ältere Aufträge anzeigen") { showOld = true }
                                .buttonStyle(.noteSecondary)
                        }
                    }
                    if NoteLayout.isPhone { Button("Anderer Auftrag") { searching = true }.buttonStyle(.noteSecondary) }
                }
                .padding(NoteLayout.isPhone ? 16 : 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.jkBackground.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(count == 0 ? "Positionen antippen" : count == 1 ? "1 Position übernehmen" : "\(count) Positionen übernehmen") {
                    model.take(amounts)
                    dismiss()
                }
                .buttonStyle(.notePrimaryWide).disabled(count == 0)
                .padding(16)
                .background(Color.jkBackground2.ignoresSafeArea())
            }
            .navigationTitle(NoteLayout.isPhone ? "Aus HIW-Auftrag" : "Aus HIW-Auftrag übernehmen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                if !NoteLayout.isPhone {
                    ToolbarItem(placement: .primaryAction) { Button("Anderer Auftrag") { searching = true } }
                }
            }
            .sheet(isPresented: $searching) {
                // Der Schritt Produkte lädt daraufhin neu
                HiwOrderPicker(customer: nil) { model.note.orderNr = $0.auftragsnr }
            }
        }
    }

    private func hint(_ s: String) -> some View { Text(s).font(JKFont.regular(15)).foregroundStyle(Color.jkMuted) }

    private func section(_ o: HiwOrder) -> some View {
        // Rabatte und Gutschriften haben negative Mengen
        let items = o.positionen.filter { ($0.menge ?? 0) > 0 }
        let rest = model.rest(of: o)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: o.title).font(JKFont.semibold(18)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
                    if o.kunde.kundnr != model.note.customer.hiwNr { hint(o.kunde.name) }
                }
                Spacer()
                if !rest.isEmpty { Button("Alles anhaken") { amounts.merge(rest) { chosen, _ in chosen } }.buttonStyle(.noteSecondary).fixedSize() }
            }
            .padding(.bottom, 8)
            ForEach(items.filter { !$0.isService }, id: \.pos) { row(o, $0) }
            let services = items.filter(\.isService)
            if !services.isEmpty {
                hint("Kommt zu den Arbeiten. Die Stunden stehen im Schritt Zeit.").padding(.top, 14)
                ForEach(services, id: \.pos) { row(o, $0) }
            }
        }
        .jkCard()
    }

    private func row(_ o: HiwOrder, _ i: HiwOrder.Item) -> some View {
        let ref = NoteOrderRef(auftragsnr: o.auftragsnr, pos: i.pos)
        let chosen = amounts[ref] != nil
        let open = model.openAmount(o, i)
        let layout = NoteLayout.isPhone ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button { amounts[ref] = chosen ? nil : (open > 0 ? open : i.menge ?? 1) } label: {
                HStack(spacing: 14) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.system(size: 26))
                        .foregroundStyle(chosen ? Color.jkBlue : Color.jkMuted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.name).font(JKFont.medium(16)).foregroundStyle(open > 0 ? Color.jkText : Color.jkMuted)
                        Text(status(ref, i)).font(JKFont.regular(14)).foregroundStyle(Color.jkMuted)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(i.name)
            .accessibilityValue(status(ref, i))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            if chosen && !i.isService { HStack(spacing: 10) { amountField(ref, i) }.padding(.bottom, NoteLayout.isPhone ? 10 : 0) }
        }
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    @ViewBuilder
    private func amountField(_ ref: NoteOrderRef, _ i: HiwOrder.Item) -> some View {
        let amount = Binding(get: { amounts[ref] ?? 0 }, set: { amounts[ref] = max(0, $0) })
        NoteIconButton(icon: "minus", label: "\(i.name) weniger") { if amount.wrappedValue > 1 { amount.wrappedValue -= 1 } }
        AmountField(amount: amount, label: "Menge \(i.name)")
        NoteIconButton(icon: "plus", label: "\(i.name) mehr") { amount.wrappedValue += 1 }
    }

    /// „2 von 6 offen, schon auf LS-2026-0003: 1“
    private func status(_ ref: NoteOrderRef, _ i: HiwOrder.Item) -> String {
        var open = HiwKarteiItem.format(i.menge ?? 0)
        if let ordered = i.bestellt, ordered != i.menge { open += " von \(HiwKarteiItem.format(ordered))" }
        if i.einheit == "m" { open += " m" }
        var parts = ["\(open) offen"]
        for d in model.deliveries(of: ref) { parts.append("schon auf \(d.number ?? "einem Entwurf"): \(HiwKarteiItem.format(d.menge))") }
        let here = model.amountHere(ref)
        if model.isInWorks(ref) { parts.append("steht bei den Arbeiten") }
        if here > 0 { parts.append("auf diesem Lieferschein: \(HiwKarteiItem.format(here))") }
        return parts.joined(separator: ", ")
    }
}
