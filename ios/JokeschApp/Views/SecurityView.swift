import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Mehr › Sicherheit, nur für Admins: Zwei-Faktor-Anmeldung einrichten, Codes verlangen, gesperrte Adressen freigeben.
struct SecurityView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @State private var status: TwoFactorStatus?
    @State private var blocked: [BlockedAddress] = []
    @State private var error: String?
    @State private var setup: Setup?
    /// Wartet auf das Passwort: Code verlangen (oder nicht mehr) bzw. Eintrag eines Admins entfernen
    @State private var pending: Pending?
    @State private var password = ""
    @State private var releasing: String?

    private struct Setup: Identifiable {
        let entry: TwoFactorEntry
        /// Vorhandenen Eintrag nur noch einmal zeigen
        let showOnly: Bool
        var id: String { "\(entry.rawValue)-\(showOnly)" }
    }

    private enum Pending: Equatable {
        case require(Bool)
        case reset(id: String, name: String)

        var title: String {
            switch self {
            case .require(true): "Code beim Anmelden verlangen?"
            case .require(false): "Keinen Code mehr verlangen?"
            case .reset(_, let name): "Eintrag von \(name) entfernen?"
            }
        }
        var text: String {
            switch self {
            case .require(true): "Ab dann braucht jede neue Anmeldung einen Code. Wer schon angemeldet ist, bleibt angemeldet. Bitte mit deinem Passwort bestätigen."
            case .require(false): "Zum Anmelden reicht dann wieder das Passwort. Bitte mit deinem Passwort bestätigen."
            case .reset: "Zum Beispiel nach einem verlorenen Handy. Der Eintrag muss danach neu eingerichtet werden. Bitte mit deinem Passwort bestätigen."
            }
        }
        var action: String {
            switch self {
            case .require(true): "Verlangen"
            case .require(false): "Ausschalten"
            case .reset: "Entfernen"
            }
        }
    }

    var body: some View {
        List {
            if let error {
                Text(error).font(JKFont.light(14)).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            if let status {
                entries(status)
                requirement(status)
                admins(status)
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
            addresses
        }
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle("Sicherheit")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $setup, onDismiss: { Task { await load() } }) { s in
            TwoFactorSetupSheet(entry: s.entry, showOnly: s.showOnly)
        }
        .alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { p in
            SecureField("Dein Passwort", text: $password).textContentType(.password)
            Button("Abbrechen", role: .cancel) { password = "" }
            Button(p.action, role: p == .require(true) ? nil : .destructive) {
                let given = password
                password = ""
                Task { await run(p, password: given) }
            }
        } message: { Text($0.text) }
    }

    // MARK: Abschnitte

    private func entries(_ s: TwoFactorStatus) -> some View {
        Section {
            Button { setup = Setup(entry: .own, showOnly: false) } label: {
                entryRow("Meine Anmeldung", s.own ? "Eingerichtet. Antippen, um den Eintrag zu erneuern." : "Noch nicht eingerichtet", done: s.own)
            }
            if s.staff {
                Button { setup = Setup(entry: .staff, showOnly: true) } label: {
                    entryRow("Mitarbeiter", "Eingerichtet. Antippen, um ihn auf dein Handy zu holen.", done: true)
                }
                Button("Eintrag „Mitarbeiter“ neu erzeugen") { setup = Setup(entry: .staff, showOnly: false) }
                    .font(JKFont.medium(14))
            } else {
                Button { setup = Setup(entry: .staff, showOnly: false) } label: {
                    entryRow("Mitarbeiter", "Noch nicht eingerichtet", done: false)
                }
            }
            if s.own {
                LabeledContent("Notfall-Codes übrig") { Text("\(s.recoveryCodesLeft)").foregroundStyle(s.recoveryCodesLeft < 3 ? Color.orange : Color.jkMuted) }
            }
        } header: {
            header("Zwei-Faktor-Anmeldung")
        } footer: {
            Text("Zwei Einträge in Ente Auth: „Meine Anmeldung“ nur für dich, „Mitarbeiter“ gemeinsam für alle Admins. Meldet sich ein Mitarbeiter auf einem neuen Gerät an, fragt er einen Admin nach dem Code bei „Mitarbeiter“.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private func entryRow(_ title: String, _ text: String, done: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.shield.fill" : "shield")
                .foregroundStyle(done ? Color.green : Color.jkBlue)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                Text(text).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.jkMuted)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func requirement(_ s: TwoFactorStatus) -> some View {
        Section {
            Toggle("Code beim Anmelden verlangen", isOn: Binding(get: { s.required }, set: { pending = .require($0) }))
                .disabled(!s.required && !s.ready)
        } footer: {
            Text(s.required ? "Jede neue Anmeldung braucht einen Code. Angemeldete Geräte bleiben angemeldet."
                 : s.ready ? "Vorher sollten alle diese App-Version haben, ältere kennen das Feld für den Code nicht."
                 : "Lässt sich einschalten, sobald alle Admins ihren eigenen Eintrag und „Mitarbeiter“ eingerichtet haben.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private func admins(_ s: TwoFactorStatus) -> some View {
        Section {
            ForEach(s.admins) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.displayName).font(JKFont.medium(15))
                        Text(a.enabled ? "Eingerichtet" : "Fehlt noch").font(JKFont.light(13)).foregroundStyle(a.enabled ? Color.jkMuted : Color.orange)
                    }
                    Spacer()
                    if a.enabled && a.id != auth.user?.id {
                        Button("Entfernen") { pending = .reset(id: a.id, name: a.displayName) }
                            .font(JKFont.medium(14))
                            .buttonStyle(.borderless)
                    }
                }
            }
        } header: { header("Admins") }
        .listRowBackground(Color.jkSurface)
    }

    private var addresses: some View {
        Section {
            if blocked.isEmpty {
                Text("Zurzeit ist keine Adresse gesperrt.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
            }
            ForEach(blocked) { b in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.address).font(JKFont.medium(15)).textSelection(.enabled)
                        Text(b.reason).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                        if let until = b.untilDate {
                            Text("bis \(until.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute().locale(JKDate.de))) Uhr")
                                .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                        }
                    }
                    Spacer()
                    Button("Aufheben") { Task { await release(b) } }
                        .font(JKFont.medium(14))
                        .buttonStyle(.borderless)
                        .disabled(releasing != nil)
                        .accessibilityLabel("Sperre für \(b.address) aufheben")
                }
            }
        } header: {
            header("Gesperrte Internetadressen")
        } footer: {
            Text("Nach 10 falschen Anmeldungen ist eine Adresse 24 Stunden lang für neue Anmeldungen gesperrt. Alle Geräte im selben WLAN haben meist dieselbe Adresse. Angemeldete Geräte arbeiten weiter.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    private func header(_ text: String) -> some View {
        Text(text).font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
    }

    // MARK: Aktionen

    private func load() async {
        do {
            status = try await api.twoFactorStatus()
            blocked = try await api.blockedAddresses()
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func run(_ p: Pending, password: String) async {
        do {
            switch p {
            case .require(let on): status = try await api.setCodeRequired(on, password: password)
            case .reset(let id, _): status = try await api.resetTwoFactor(of: id, password: password)
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func release(_ b: BlockedAddress) async {
        releasing = b.address
        defer { releasing = nil }
        do {
            try await api.releaseAddress(b.address)
            blocked.removeAll { $0.address == b.address }
            error = nil
        } catch {
            self.error = error.localizedDescription
            blocked = (try? await api.blockedAddresses()) ?? blocked
        }
    }
}

/// Einrichten in drei Schritten: Passwort, Eintrag in Ente anlegen, Code bestätigen. Danach einmalig die Notfall-Codes.
struct TwoFactorSetupSheet: View {
    let entry: TwoFactorEntry
    let showOnly: Bool
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var password = ""
    @State private var secret: TwoFactorSetup?
    @State private var code = ""
    @State private var recoveryCodes: [String] = []
    @State private var done = false
    @State private var busy = false
    @State private var error: String?
    @State private var copied = false

    private var title: String { entry == .own ? "Meine Anmeldung" : "Mitarbeiter" }

    var body: some View {
        NavigationStack {
            Form {
                if done { finished } else if let secret { add(secret) } else { askPassword }
                if let error {
                    Text(error).font(JKFont.light(14)).foregroundStyle(.red).listRowBackground(Color.clear)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // die Notfall-Codes gibt es nur einmal zu sehen
            .interactiveDismissDisabled(!recoveryCodes.isEmpty)
            .toolbar {
                if done || (showOnly && secret != nil) {
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                }
            }
        }
    }

    private var askPassword: some View {
        Section {
            SecureField("Dein Passwort", text: $password)
                .textContentType(.password)
                .submitLabel(.continue)
                .onSubmit { Task { await start() } }
            Button { Task { await start() } } label: {
                HStack { Text("Weiter"); if busy { Spacer(); ProgressView() } }
            }
            .disabled(password.isEmpty || busy)
        } footer: {
            Text(showOnly ? "Damit niemand mit einem fremden, entsperrten Handy an den Eintrag kommt."
                 : entry == .own ? "Du brauchst Ente Auth auf diesem oder einem zweiten Handy. Gibt es den Eintrag schon, ersetzt der neue ihn erst, wenn du den Code bestätigt hast."
                 : "Dieser Eintrag gilt für alle, die keine Admins sind. Jeder Admin holt ihn sich hier auf sein Handy. Beim Neuerzeugen brauchen ihn alle Admins neu.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
    }

    @ViewBuilder
    private func add(_ s: TwoFactorSetup) -> some View {
        Section {
            if let url = URL(string: s.url), UIApplication.shared.canOpenURL(url) {
                Button { openURL(url) } label: { Label("In Ente Auth öffnen", systemImage: "arrow.up.forward.app") }
            }
            Button { copy(s.secret) } label: { Label(copied ? "Kopiert" : "Schlüssel kopieren", systemImage: copied ? "checkmark" : "doc.on.doc") }
            if let image = QRCode.image(s.url) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("QR-Code für die Authenticator-App")
            }
        } header: {
            Text("1. Eintrag in Ente Auth anlegen").font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
        } footer: {
            Text("Den QR-Code brauchst du nur, wenn Ente auf einem anderen Handy ist. Öffnet sich statt Ente eine andere App, kopiere den Schlüssel und lege den Eintrag in Ente über das Plus von Hand an.")
                .font(JKFont.light(13))
        }
        .listRowBackground(Color.jkSurface)
        if !showOnly {
            Section {
                TextField("6-stelliger Code", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                Button { Task { await confirm() } } label: {
                    HStack { Text("Bestätigen"); if busy { Spacer(); ProgressView() } }
                }
                .disabled(code.filter(\.isNumber).count != 6 || busy)
            } header: {
                Text("2. Code aus Ente eingeben").font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
            } footer: {
                Text("Erst damit gilt der Eintrag.").font(JKFont.light(13))
            }
            .listRowBackground(Color.jkSurface)
        }
    }

    @ViewBuilder
    private var finished: some View {
        Section {
            Label("„\(title)“ ist eingerichtet.", systemImage: "checkmark.circle.fill").foregroundStyle(Color.green)
        }
        .listRowBackground(Color.jkSurface)
        if !recoveryCodes.isEmpty {
            Section {
                ForEach(recoveryCodes, id: \.self) { Text($0).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                ShareLink(item: recoveryCodes.joined(separator: "\n")) { Label("Sichern oder drucken", systemImage: "square.and.arrow.up") }
            } header: {
                Text("Notfall-Codes").font(JKFont.semibold(14)).foregroundStyle(Color.jkBlue)
            } footer: {
                Text("Jetzt sichern, sie werden nur dieses eine Mal gezeigt. Jeder gilt einmal statt des Codes, falls dein Handy weg ist. Bitte nicht auf demselben Handy aufbewahren.")
                    .font(JKFont.light(13))
            }
            .listRowBackground(Color.jkSurface)
        }
    }

    private func start() async {
        guard !password.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            secret = try await showOnly ? api.showStaffTwoFactor(password: password) : api.startTwoFactor(entry, password: password)
            password = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func confirm() async {
        busy = true
        defer { busy = false }
        do {
            recoveryCodes = try await api.confirmTwoFactor(entry, code: code.filter(\.isNumber))
            done = true
            error = nil
        } catch {
            code = ""
            self.error = error.localizedDescription
        }
    }

    /// Nur auf diesem Gerät und nur für zwei Minuten in der Zwischenablage
    private func copy(_ secret: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: secret]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        copied = true
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
