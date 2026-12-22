import SwiftUI
import UIKit

// Eigene Datei, weil die Teilen-Erweiterung Theme.swift mitbenutzt, dort aber kein UIApplication.shared erlaubt ist

extension UIApplication {
    /// Blendet die Tastatur sicher aus, unabhängig davon, welches Feld gerade aktiv ist.
    @MainActor func hideKeyboard() {
        sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    /// Tastatur zuverlässig ausblendbar: "Fertig"-Leiste über der Tastatur und Ausblenden bei jedem Scrollen.
    func keyboardDismissable() -> some View {
        scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Fertig") { UIApplication.shared.hideKeyboard() }
                        .font(JKFont.medium(16))
                }
            }
    }
}
