import SwiftUI

// Schutz vor versehentlichem Verlust von Eingaben, gemeinsam für alle Formulare

private struct DiscardGuard: ViewModifier {
    let values: [AnyHashable]
    let dirty: Bool
    let button: String
    /// Stand beim Öffnen des Formulars
    @State private var initial: [AnyHashable]
    @State private var asking = false
    @Environment(\.dismiss) private var dismiss

    init(values: [AnyHashable], dirty: Bool, button: String) {
        self.values = values
        self.dirty = dirty
        self.button = button
        _initial = State(initialValue: values)
    }

    private var changed: Bool { dirty || values != initial }

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(changed)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(button) {
                        UIApplication.shared.hideKeyboard()
                        if changed { asking = true } else { dismiss() }
                    }
                }
            }
            .alert("Eingaben verwerfen?", isPresented: $asking) {
                Button("Verwerfen", role: .destructive) { dismiss() }
                Button("Weiter bearbeiten", role: .cancel) {}
            } message: {
                Text("Was du eingetragen hast, ist noch nicht gesichert.")
            }
    }
}

/// Rückfrage vor einem Schritt, der sich nicht zurücknehmen lässt
struct JKQuestion {
    let title: String
    let message: String
    /// Beschriftung des Knopfs, der es ausführt
    let button: String
    let action: () -> Void
}

extension View {
    /// „Abbrechen“ für ein Formular im eigenen Fenster: Sind Eingaben geändert, sperrt es das Wegwischen und fragt vor dem Verwerfen.
    /// `values`: alle Eingaben. `dirty`: schon beim Öffnen steht etwas Ungesichertes darin, z. B. aus der Spracheingabe.
    /// Gehört an den Inhalt des `NavigationStack`, ein eigener Knopf „Abbrechen“ entfällt.
    func jkDiscardGuard(_ values: [AnyHashable] = [], dirty: Bool = false, button: String = "Abbrechen") -> some View {
        modifier(DiscardGuard(values: values, dirty: dirty, button: button))
    }

    func jkQuestion(_ question: Binding<JKQuestion?>) -> some View {
        alert(question.wrappedValue?.title ?? "", isPresented: Binding(get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } }),
              presenting: question.wrappedValue) { q in
            Button(q.button, role: .destructive, action: q.action)
            Button("Abbrechen", role: .cancel) {}
        } message: { q in Text(q.message) }
    }
}
