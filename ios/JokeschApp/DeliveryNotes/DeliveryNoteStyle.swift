import SwiftUI

/// Auf dem iPhone steht alles untereinander und die Seite scrollt als Ganzes
@MainActor
enum NoteLayout {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    /// Rand links und rechts
    static let margin: CGFloat = isPhone ? 16 : 28
}

struct NoteButtonStyle: ButtonStyle {
    var primary = false
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(JKFont.medium(16))
            .lineLimit(1)
            .foregroundStyle(primary ? .white : Color.jkText)
            .padding(.horizontal, NoteLayout.isPhone ? 18 : 24)
            .frame(minHeight: 52)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(primary ? AnyShapeStyle(Color.jkBlue) : AnyShapeStyle(Color.jkSurface2), in: Capsule())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == NoteButtonStyle {
    static var notePrimary: NoteButtonStyle { NoteButtonStyle(primary: true) }
    static var notePrimaryWide: NoteButtonStyle { NoteButtonStyle(primary: true, wide: true) }
    static var noteSecondary: NoteButtonStyle { NoteButtonStyle() }
}

/// Runder Knopf nur mit Symbol
struct NoteIconButton: View {
    let icon: String
    let label: String
    var tint = Color.jkText
    var fill = Color.jkSurface2
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .background(fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct NoteTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(JKFont.heavy(NoteLayout.isPhone ? 22 : 26)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(JKFont.regular(15)).foregroundStyle(Color.jkMuted) }
        }
    }
}

/// Diktieren in ein Textfeld: Das Gesprochene hängt sich an den vorhandenen Text an.
struct DictationButton: View {
    @Binding var text: String
    var separator = "\n"
    @Binding var error: String?
    @State private var speech = SpeechInput()
    @State private var before = ""

    var body: some View {
        Button {
            if !speech.isListening { before = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            speech.toggle()
        } label: {
            Image(systemName: speech.isListening ? "stop.fill" : "mic.fill")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 72, height: NoteLayout.isPhone ? 52 : 72)
                .background(speech.isListening ? Color.red : Color.jkBlue, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(speech.isListening ? "Aufnahme beenden" : "Diktieren")
        .onChange(of: speech.text) { _, heard in
            guard !heard.isEmpty else { return }
            text = before.isEmpty ? heard : before + separator + heard
        }
        .onChange(of: speech.errorMessage) { _, message in error = message }
        .onDisappear { speech.cancel() }
    }
}

/// Diktieren, Textfeld und „Eintragen“ für Arbeiten und Produkte
struct NoteEntry: View {
    let prompt: String
    /// Name des Feldes für die UI-Tests
    let identifier: String
    var separator = "\n"
    @Binding var text: String
    @Binding var speechError: String?
    let isEmpty: Bool
    let add: () -> Void

    var body: some View {
        if NoteLayout.isPhone {
            VStack(spacing: 10) {
                field
                HStack(spacing: 10) {
                    DictationButton(text: $text, separator: separator, error: $speechError)
                    Button("Eintragen", action: add).buttonStyle(.notePrimaryWide).disabled(isEmpty)
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 12) {
                DictationButton(text: $text, separator: separator, error: $speechError)
                field
                Button("Eintragen", action: add).buttonStyle(.notePrimary).disabled(isEmpty)
            }
        }
    }

    private var field: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .lineLimit(2...6)
            .jkInputField()
            .accessibilityIdentifier(identifier)
    }
}
