import SwiftUI

struct LoginView: View {
    @Environment(AuthStore.self) private var auth
    @State private var busy = false
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var focus: Field?
    private enum Field { case username, password, code }

    private var canSubmit: Bool { !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty && !busy
        && (auth.codeRequired == nil || !code.trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        ZStack {
            Color.jkBackground.ignoresSafeArea()
                .onTapGesture { focus = nil }
            ScrollView {
                VStack(spacing: 0) {
                    Image("Logo")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 240)
                        .foregroundStyle(Color.jkText)
                        .accessibilityLabel("media@home Jokesch")
                        .padding(.top, 48)
                    Text("DIE\nTECHNIK\nEINRICHTER.")
                        .font(JKFont.heavy(38))
                        .foregroundStyle(Color.jkText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 40)
                    Text("Projekte, Fotos, Chats und Termine für das Jokesch-Team.")
                        .font(JKFont.light(16))
                        .foregroundStyle(Color.jkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)

                    VStack(spacing: 12) {
                        TextField("Benutzername", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .username)
                            .onSubmit { focus = .password }
                            .jkInputField()
                        SecureField("Passwort", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .focused($focus, equals: .password)
                            .onSubmit(submit)
                            .jkInputField()
                        if let source = auth.codeRequired { codeField(source) }
                    }
                    .padding(.top, 36)

                    if let notice = auth.notice {
                        Text(notice)
                            .font(JKFont.regular(14))
                            .foregroundStyle(Color.jkText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12)
                    }
                    if let error = auth.errorMessage {
                        Text(error)
                            .font(JKFont.light(14))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12)
                    }
                    Button(action: submit) {
                        if busy { ProgressView().tint(Color.jkText) } else { Text("Anmelden") }
                    }
                    .buttonStyle(JKPrimaryButtonStyle())
                    .disabled(!canSubmit)
                    .opacity(canSubmit || busy ? 1 : 0.5)
                    .padding(.top, 20)
                    Button("Demo ansehen") { auth.startDemo() }
                        .font(JKFont.medium(15))
                        .foregroundStyle(Color.jkText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .overlay(Capsule().stroke(Color.jkLine))
                        .padding(.top, 10)
                    Text("Zugangsdaten bekommst du vom Admin.")
                        .font(JKFont.light(13))
                        .foregroundStyle(Color.jkMuted)
                        .padding(.top, 16)
                }
                .padding(24)
                // auf dem iPad mittig und nicht bildschirmbreit
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        // anderer Benutzer: wieder von vorn, ohne Code
        .onChange(of: username) { auth.codeRequired = nil }
    }

    /// Zweiter Schritt der Anmeldung. Admins können statt des Codes auch einen Notfall-Code eingeben.
    private func codeField(_ source: LoginCodeSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(source == .own
                 ? "Gib den 6-stelligen Code aus deiner Authenticator-App ein, Eintrag mit deinem Namen. Handy nicht da? Dann geht auch einer deiner Notfall-Codes."
                 : "Dieses Gerät ist neu. Frag einen Admin nach dem aktuellen 6-stelligen Code für Mitarbeiter und gib ihn gleich ein, er gilt nur kurz.")
                .font(JKFont.light(14))
                .foregroundStyle(Color.jkMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(source == .own ? .asciiCapable : .numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .code)
                .onSubmit(submit)
                .jkInputField()
        }
        .onAppear { focus = .code }
    }

    private func submit() {
        guard canSubmit else { return }
        busy = true
        focus = nil
        Task {
            await auth.signIn(username: username.trimmingCharacters(in: .whitespaces), password: password,
                              code: auth.codeRequired == nil ? "" : code.trimmingCharacters(in: .whitespaces))
            code = ""
            if auth.state != .signedIn && auth.codeRequired == nil { password = "" }
            busy = false
        }
    }
}
