import PencilKit
import SwiftUI

/// Schritt 5: Blatt mit dem Kunden durchgehen, unterschreiben, verschicken
struct DeliveryNoteCheckStep: View {
    @Bindable var model: DeliveryNoteModel
    let onDone: () -> Void
    @State private var signing = false
    @State private var pdf: Data?
    @State private var pageText = ""

    var body: some View {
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
        .task(id: PreviewKey(number: model.note.number, closing: model.note.closing, hasInfo: model.info != nil)) { pdf = model.pdf() }
        .task { await model.ensureNumber() }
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
                      cancel: { signing = false }, done: { model.sign($0) })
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
            NoteTitle(title: "Stimmt alles?", subtitle: "Geht das Blatt zusammen durch, danach unterschreibt der Kunde.")
            ScrollView {
                VStack(spacing: 0) {
                    row("Kunde", n.customer.name, .customer)
                    row("Zeit", n.allGroups.isEmpty ? "keine" : n.allGroups.map(\.title).joined(separator: ", "), .time)
                    row("Arbeiten", count(n.filledWorks.count, "Eintrag", "Einträge") + (n.sketches.isEmpty ? "" : ", " + count(n.sketches.count, "Skizze", "Skizzen")), .works)
                    row("Produkte", count(n.filledProducts.count, "Position", "Positionen"), .products)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            if let message = model.message {
                Text(message).font(JKFont.regular(14)).foregroundStyle(.red)
                Button("Noch einmal versuchen") { Task { await model.ensureNumber() } }.buttonStyle(.noteSecondary)
            }
            Button("Passt, Kunde unterschreibt") { signing = true }
                .buttonStyle(.notePrimaryWide)
                .disabled(!n.hasContent || n.number == nil || pdf == nil)
        }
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
    let cancel: () -> Void
    let done: (NoteClosing) -> Void
    @State private var drawing = PKDrawing()
    @State private var askAbsent = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NoteTitle(title: "Bitte unterschreiben", subtitle: "Ich bestätige die ausgeführten Arbeiten und den Erhalt der Ware auf allen Seiten.")
            InkCanvas(drawing: $drawing, width: 4, label: "Unterschriftenfeld")
                .background {
                    RoundedRectangle(cornerRadius: 20).fill(.white)
                    Rectangle().fill(Color(hex: 0xA9AEB6)).frame(height: 2).padding(.horizontal, 32).padding(.bottom, 44)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine, lineWidth: 1.5))
                .frame(minHeight: 120)
            HStack(spacing: 12) {
                Text("Name").font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                TextField("Name des Kunden", text: $name).jkInputField()
            }
            HStack(spacing: 10) {
                Button("Zurück", action: cancel).buttonStyle(.noteSecondary)
                Button("Leeren") { drawing = PKDrawing() }.buttonStyle(.noteSecondary).disabled(drawing.strokes.isEmpty)
                Spacer(minLength: 0)
                Button("Kunde nicht da") { askAbsent = true }.buttonStyle(.noteSecondary)
            }
            Button("Bestätigen") { done(NoteClosing(signedBy: trimmed, signature: drawing.dataRepresentation())) }
                .buttonStyle(.notePrimaryWide)
                .disabled(drawing.strokes.isEmpty || trimmed.isEmpty)
        }
        .confirmationDialog("Ohne Unterschrift abschließen?", isPresented: $askAbsent, titleVisibility: .visible) {
            Button("Ohne Unterschrift abschließen") { done(NoteClosing()) }
        } message: { Text("Auf dem Lieferschein steht dann, dass der Kunde nicht vor Ort war.") }
    }
}

/// Wohin mit dem PDF? Auch für schon fertige Lieferscheine.
struct SendPanel: View {
    @State var customerEmail: String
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
            Label(status, systemImage: "checkmark").font(JKFont.medium(15)).foregroundStyle(.green)
            NoteTitle(title: "Wohin mit dem PDF?")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if mailReady { mailOptions } else {
                        Text("E-Mails lassen sich gerade nicht verschicken. Das PDF wird nur gespeichert.")
                            .font(JKFont.regular(15)).foregroundStyle(Color.jkMuted).padding(.vertical, 12)
                    }
                    if !alreadySaved { folder }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            if let error { Text(error).font(JKFont.regular(14)).foregroundStyle(.red) }
            if let reopen, !working {
                Button("Doch noch etwas ändern") { askReopen = true }.font(JKFont.medium(15)).foregroundStyle(Color.jkBlue).buttonStyle(.plain)
                    .confirmationDialog("Unterschrift löschen?", isPresented: $askReopen, titleVisibility: .visible) {
                        Button("Unterschrift löschen und ändern", role: .destructive, action: reopen)
                    } message: { Text("Der Kunde muss danach noch einmal unterschreiben.") }
            }
            Button { Task { await go() } } label: {
                if working { ProgressView().tint(.white) } else {
                    Text(alreadySaved ? "Senden" : sends ? "Senden und speichern" : "Nur speichern")
                }
            }
            .buttonStyle(.notePrimaryWide)
            .disabled(working || (sendsToCustomer && !emailValid) || (alreadySaved && !sends))
        }
    }

    @ViewBuilder
    private var mailOptions: some View {
        option("Per E-Mail an den Kunden", isOn: $toCustomer) {
            if toCustomer {
                TextField("E-Mail-Adresse des Kunden", text: $customerEmail)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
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
