import SwiftUI

struct LoginView: View {
    @Environment(AuthStore.self) private var auth
    @State private var busy = false

    var body: some View {
        ZStack {
            Color.jkBackground.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260)
                    .accessibilityLabel("media@home Jokesch")
                Text("DIE\nTECHNIK\nEINRICHTER.")
                    .font(JKFont.heavy(40))
                    .foregroundStyle(Color.jkText)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 48)
                Text("Projekte, Fotos, Chats und Termine für das Jokesch-Team.")
                    .font(JKFont.light(16))
                    .foregroundStyle(Color.jkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
                Spacer()
                if let error = auth.errorMessage {
                    Text(error)
                        .font(JKFont.light(14))
                        .foregroundStyle(.red)
                        .padding(.bottom, 12)
                }
                Button {
                    busy = true
                    Task { await auth.signIn(); busy = false }
                } label: {
                    if busy { ProgressView().tint(Color.jkText) } else { Text("Mit OpenCloud anmelden") }
                }
                .buttonStyle(JKPrimaryButtonStyle())
                .disabled(busy)
                Button("Demo ansehen") { auth.startDemo() }
                    .font(JKFont.medium(15))
                    .foregroundStyle(Color.jkText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .overlay(Capsule().stroke(Color.jkLine))
                    .padding(.top, 10)
            }
            .padding(24)
        }
    }
}
