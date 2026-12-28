import PencilKit
import SwiftUI

/// Schritt 5: Blatt mit dem Kunden durchgehen, unterschreiben, verschicken
struct DeliveryNoteCheckStep: View {
    @Bindable var model: DeliveryNoteModel
    /// Tastatur offen, auf dem iPhone bleibt dann wenig Platz
    var cramped = false
    let onDone: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var signing = false
    @State private var pdf: Data?
    @State private var pageText = ""

    var body: some View {
        Group {
            if !NoteLayout.isPhone { besideSheet }
            // Zum Unterschreiben und Verschicken braucht das iPhone den ganzen Bildschirm
            else if signing || model.isLocked { panel }
            else { phoneReview }
        }
        .task(id: PreviewKey(number: model.note.number, closing: model.note.closing, hasInfo: model.info != nil)) { pdf = model.pdf() }
        .task { await model.ensureNumber() }
    }

    /// iPad: Blatt und Bedienung nebeneinander, hochkant untereinander
    private var besideSheet: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                preview.frame(maxWidth: wide ? g.size.width * 0.5 : .infinity, maxHeight: wide ? .infinity : g.size.height * 0.45)
                panel
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
            }
        }
    }

    /// iPhone: das Blatt so groß wie möglich, ändern geht über die Schritte oben
    private var phoneReview: some View {
        let flat = verticalSizeClass == .compact
        let layout = flat ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 12) { reviewTitle; signButtons }.frame(width: flat ? 300 : nil)
        }
    }

    private struct PreviewKey: Equatable {
        let number: String?
        let closing: NoteClosing?
        let hasInfo: Bool
    }

    @ViewBuilder
    private var preview: some View {
        if let pdf {
            VStack(spacing: 8) {
                PDFPreview(data: pdf, pageText: $pageText, showLast: signing || model.isLocked)
                Text(pageText).font(JKFont.medium(14)).foregroundStyle(Color.jkMuted)
            }
        } else {
            ContentUnavailableView("Das Blatt braucht kurz Internet", systemImage: "wifi.slash",
                                   description: Text("Die Firmenangaben werden einmal vom Server geladen."))
        }
    }

    @ViewBuilder
    private var panel: some View {
        if model.isLocked {
            SendPanel(customerEmail: model.note.customer.email, status: status, info: model.info,
                      projects: model.projects, projectId: $model.note.projectId, alreadySaved: model.finished != nil,
                      reopen: model.finished == nil ? { model.reopen(); signing = false } : nil,
                      deliver: { try await model.deliver($0) }, onDone: onDone)
        } else if signing {
            SignPanel(name: model.note.customer.contact.isEmpty ? model.note.customer.name : model.note.customer.contact,
                      cramped: cramped, cancel: { signing = false }, done: { model.sign($0) })
        } else {
            review
        }
    }

    private var status: String {
        model.note.closing?.signedBy == nil ? "Ohne Unterschrift, Kunde nicht da" : "Unterschrieben und gesperrt"
    }

    private var review: some View {
        let n = model.note
        return VStack(alignment: .leading, spacing: 16) {
            reviewTitle
            ScrollView {
                VStack(spacing: 0) {
                    row("Kunde", n.customer.name, .customer)
                    row("Zeit", n.allGroups.isEmpty ? "keine" : n.allGroups.map(\.title).joined(separator: ", "), .time)
                    row("Arbeiten", count(n.filledWorks.count, "Eintrag", "Einträge") + (n.sketches.isEmpty ? "" : ", " + count(n.sketches.count, "Skizze", "Skizzen")), .works)
                    row("Produkte", count(n.filledProducts.count, "Position", "Positionen"), .products)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            signButtons
        }
    }

    private var reviewTitle: some View {
        NoteTitle(title: "Stimmt alles?", subtitle: "Geht das Blatt zusammen durch, danach unterschreibt der Kunde.")
    }

    @ViewBuilder
    private var signButtons: some View {
        if let message = model.message {
            Text(message).font(JKFont.regular(14)).foregroundStyle(.red)
            Button("Noch einmal versuchen") { Task { await model.ensureNumber() } }.buttonStyle(.noteSecondary)
        }
        Button("Passt, Kunde unterschreibt") { signing = true }
            .buttonStyle(.notePrimaryWide)
            .disabled(!model.note.hasContent || model.note.number == nil || pdf == nil)
    }

    private func count(_ n: Int, _ one: String, _ many: String) -> String { n == 0 ? "keine" : "\(n) \(n == 1 ? one : many)" }

    private func row(_ title: String, _ value: String, _ step: NoteStep) -> some View {
        Button { model.step = step } label: {
            HStack(spacing: 14) {
                Text(title).font(JKFont.regular(15)).foregroundStyle(Color.jkMuted).frame(width: 92, alignment: .leading)
                Text(value).font(JKFont.medium(16)).foregroundStyle(Color.jkText).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Ändern").font(JKFont.medium(15)).foregroundStyle(Color.jkBlue)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SignPanel: View {
    @State var name: String
    let cramped: Bool
    let cancel: () -> Void
    let done: (NoteClosing) -> Void
    @State private var drawing = PKDrawing()
    @State private var askAbsent = false

    /// iPhone quer: Unterschrift links, Knöpfe rechts
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private static let sentence = "Ich bestätige die ausgeführten Arbeiten und den Erhalt der Ware auf allen Seiten."
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Group {
            if NoteLayout.isPhone { phone } else {
                VStack(alignment: .leading, spacing: 14) {
                    NoteTitle(title: "Bitte unterschreiben", subtitle: Self.sentence)
                    canvas.frame(minHeight: 120)
                    nameField
                    HStack(spacing: 10) {
                        Button("Zurück", action: cancel).buttonStyle(.noteSecondary)
                        clear
                        Spacer(minLength: 0)
                        absent
                    }
                    confirm
                }
            }
        }
        .confirmationDialog("Ohne Unterschrift abschließen?", isPresented: $askAbsent, titleVisibility: .visible) {
            Button("Ohne Unterschrift abschließen") { done(NoteClosing()) }
        } message: { Text("Auf dem Lieferschein steht dann, dass der Kunde nicht vor Ort war.") }
    }

    private var phone: some View {
        let flat = verticalSizeClass == .compact
        let layout = flat ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 8) {
                if flat { Text(Self.sentence).font(JKFont.regular(13)).foregroundStyle(Color.jkMuted) }
                else if !cramped { NoteTitle(title: "Bitte unterschreiben", subtitle: Self.sentence) }
                canvas
            }
            VStack(spacing: 10) {
                nameField
                if !(flat && cramped) {
                    HStack(spacing: 10) {
                        NoteIconButton(icon: "chevron.left", label: "Zurück", action: cancel)
                        clear
                        Spacer(minLength: 0)
                        absent
                    }
                    confirm
                }
            }
            .frame(width: flat ? 340 : nil)
        }
    }

    private var canvas: some View {
        InkCanvas(drawing: $drawing, width: 4, label: "Unterschriftenfeld")
            .background {
                RoundedRectangle(cornerRadius: 20).fill(.white)
                Rectangle().fill(Color(hex: 0xA9AEB6)).frame(height: 2).padding(.horizontal, 32).padding(.bottom, 44)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine, lineWidth: 1.5))
    }

    private var nameField: some View {
        HStack(spacing: 12) {
            Text("Name").font(JKFont.medium(16)).foregroundStyle(Color.jkText)
            TextField("Name des Kunden", text: $name).jkInputField()
        }
    }

    private var clear: some View {
        Button("Leeren") { drawing = PKDrawing() }.buttonStyle(.noteSecondary).disabled(drawing.strokes.isEmpty)
    }

    private var absent: some View { Button("Kunde nicht da") { askAbsent = true }.buttonStyle(.noteSecondary) }

    private var confirm: some View {
        Button("Bestätigen") { done(NoteClosing(signedBy: trimmed, signature: drawing.dataRepresentation())) }
            .buttonStyle(.notePrimaryWide)
            .disabled(drawing.strokes.isEmpty || trimmed.isEmpty)
    }
}

/// Wohin mit dem PDF? Auch für schon fertige Lieferscheine.
struct SendPanel: View {
    @State var customerEmail: String
    @FocusState private var emailFocused: Bool
    let status: String
    let info: DeliveryNoteInfo?
    let projects: [Project]
    @Binding var projectId: String?
    let alreadySaved: Bool
    /// Unterschrift verwerfen und weiter ändern, solange noch nichts auf dem Server liegt
    var reopen: (() -> Void)?
    let deliver: (DeliveryNoteSend?) async throws -> DeliveryNoteSent?
    let onDone: () -> Void

    @State private var toCustomer = true
    @State private var withTerms = true
    @State private var toOffice = true
    @State private var working = false
    @State private var error: String?
    @State private var result: String?
    @State private var askReopen = false

    private var email: String { customerEmail.trimmingCharacters(in: .whitespaces) }
    private var emailValid: Bool { email.wholeMatch(of: #/[^@\s]+@[^@\s]+\.[^@\s]{2,}/#) != nil }
    private var mailReady: Bool { info?.mailReady == true }
    private var sendsToCustomer: Bool { mailReady && toCustomer && !email.isEmpty }
    private var sendsToOffice: Bool { mailReady && toOffice }
    private var sends: Bool { sendsToCustomer || sendsToOffice }

    var body: some View {
        if let result { done(result) } else { form }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !NoteLayout.isPhone { head }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if NoteLayout.isPhone { head }
                    if mailReady { mailOptions } else {
                        Text("E-Mails lassen sich gerade nicht verschicken. Das PDF wird nur gespeichert.")
                            .font(JKFont.regular(15)).foregroundStyle(Color.jkMuted).padding(.vertical, 12)
                    }
                    if !alreadySaved { folder }
                    if NoteLayout.isPhone { reopenButton.padding(.vertical, 12) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            if let error { Text(error).font(JKFont.regular(14)).foregroundStyle(.red) }
            if !NoteLayout.isPhone { reopenButton }
            Button { Task { await go() } } label: {
                if working { ProgressView().tint(.white) } else {
                    Text(alreadySaved ? "Senden" : sends ? "Senden und speichern" : "Nur speichern")
                }
            }
            .buttonStyle(.notePrimaryWide)
            .disabled(working || (sendsToCustomer && !emailValid) || (alreadySaved && !sends))
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(status, systemImage: "checkmark").font(JKFont.medium(15)).foregroundStyle(.green)
            NoteTitle(title: "Wohin mit dem PDF?")
        }
    }

    @ViewBuilder
    private var reopenButton: some View {
        if let reopen, !working {
            Button("Doch noch etwas ändern") { askReopen = true }.font(JKFont.medium(15)).foregroundStyle(Color.jkBlue).buttonStyle(.plain)
                .confirmationDialog("Unterschrift löschen?", isPresented: $askReopen, titleVisibility: .visible) {
                    Button("Unterschrift löschen und ändern", role: .destructive, action: reopen)
                } message: { Text("Der Kunde muss danach noch einmal unterschreiben.") }
        }
    }

    @ViewBuilder
    private var mailOptions: some View {
        option("Per E-Mail an den Kunden", isOn: $toCustomer) {
            if toCustomer {
                TextField("E-Mail-Adresse des Kunden", text: $customerEmail)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).focused($emailFocused).onSubmit { emailFocused = false }
                    .jkInputField()
                if !email.isEmpty && !emailValid {
                    Text("Diese Adresse ist noch nicht vollständig.").font(JKFont.regular(14)).foregroundStyle(.red)
                }
                Toggle("AGB mitschicken", isOn: $withTerms).font(JKFont.medium(15))
                if let url = info.flatMap({ URL(string: $0.company.termsUrl) }) {
                    Link("AGB ansehen", destination: url).font(JKFont.medium(15)).foregroundStyle(Color.jkBlue)
                }
            }
        }
        option("Kopie ans Büro", isOn: $toOffice) {
            Text(info?.officeEmail ?? "").font(JKFont.regular(14)).foregroundStyle(Color.jkMuted)
        }
    }

    private func option(_ title: String, isOn: Binding<Bool>, @ViewBuilder details: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(title, isOn: isOn).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
            details()
        }
        .tint(Color.jkBlue)
        .padding(.vertical, 12).padding(.trailing, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Auf dem Server speichern").font(JKFont.medium(16)).foregroundStyle(Color.jkText)
            Picker("Ablage", selection: $projectId) {
                Text("Daten › Lieferscheine").tag(String?.none)
                ForEach(projects) { p in Text("\(p.customerName) › \(p.name)").tag(String?.some(p.id)) }
            }
            .labelsHidden().pickerStyle(.menu).tint(Color.jkBlue)
        }
        .padding(.vertical, 12)
    }

    private func go() async {
        UIApplication.shared.hideKeyboard()
        working = true
        error = nil
        defer { working = false }
        let send = sends ? DeliveryNoteSend(customerEmail: sendsToCustomer ? email : nil, office: sendsToOffice,
                                            withTerms: sendsToCustomer && withTerms) : nil
        do {
            let sent = try await deliver(send)
            if let failed = sent?.failed, !failed.isEmpty {
                error = "Das PDF ist gespeichert, aber nicht angekommen bei \(failed.map(\.to).joined(separator: " und ")). Bitte die Adresse prüfen."
                // Was schon angekommen ist, nicht noch einmal schicken
                if let sent {
                    if sent.sent.contains(where: { $0.to == email }) { toCustomer = false }
                    if sent.sent.contains(where: { $0.to == info?.officeEmail }) { toOffice = false }
                }
                return
            }
            var parts: [String] = []
            if sendsToCustomer { parts.append("an den Kunden gesendet") }
            if sendsToOffice { parts.append("ans Büro gesendet") }
            parts.append("auf dem Server gespeichert")
            var text = parts.joined(separator: ", ")
            text = text.prefix(1).uppercased() + text.dropFirst() + "."
            if sent?.termsMissing == true { text += " Die AGB ließen sich gerade nicht anhängen, in der E-Mail steht aber der Link dazu." }
            result = text
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func done(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green).accessibilityHidden(true)
            NoteTitle(title: "Alles erledigt", subtitle: text)
            Spacer()
            Button("Fertig", action: onDone).buttonStyle(.notePrimaryWide)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
