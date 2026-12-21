import SwiftUI

struct LoginView: View {
    @Environment(AuthStore.self) private var auth
    @State private var busy = false
    @State private var username = ""
    @State private var password = ""
    @FocusState private var focus: Field?
    private enum Field { case username, password }

    private var canSubmit: Bool { !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty && !busy }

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
                    }
                    .padding(.top, 36)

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
    }

    private func submit() {
        guard canSubmit else { return }
        busy = true
        focus = nil
        Task {
            await auth.signIn(username: username.trimmingCharacters(in: .whitespaces), password: password)
            if auth.state != .signedIn { password = "" }
            busy = false
        }
    }
}
