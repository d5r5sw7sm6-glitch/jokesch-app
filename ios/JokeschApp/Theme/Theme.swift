import UIKit
import SwiftUI

// Farben und Schrift nach jokesch.de/2026 (CSS-Variablen der Website).
extension Color {
    static let jkBackground = Color(hex: 0x0A0A0B)
    static let jkBackground2 = Color(hex: 0x111114)
    static let jkSurface = Color.white.opacity(0.04)
    static let jkSurface2 = Color.white.opacity(0.07)
    static let jkLine = Color.white.opacity(0.09)
    static let jkText = Color(hex: 0xF4F5F7)
    static let jkMuted = Color(hex: 0x8A8F98)
    static let jkBlue = Color(hex: 0x429CDA)

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum JKFont {
    static func light(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Light", size: size, relativeTo: style)
    }
    static func regular(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Regular", size: size, relativeTo: style)
    }
    static func medium(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Medium", size: size, relativeTo: style)
    }
    static func semibold(_ size: CGFloat, relativeTo style: Font.TextStyle = .headline) -> Font {
        .custom("Poppins-SemiBold", size: size, relativeTo: style)
    }
    static func heavy(_ size: CGFloat, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .custom("Poppins-ExtraBold", size: size, relativeTo: style)
    }
}

/// Karte im Stil der Website: leicht aufgehellte Fläche, feine Linie, Radius 20.
struct JKCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
    }
}

/// Eingabefeld im Jokesch-Look (dunkle Fläche, Radius wie die Website).
struct JKInputField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(JKFont.regular(16))
            .foregroundStyle(Color.jkText)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.jkLine))
    }
}

extension View {
    func jkInputField() -> some View { modifier(JKInputField()) }
}

struct JKPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(JKFont.medium(15))
            .foregroundStyle(Color.jkText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.jkBlue.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

extension View {
    func jkCard() -> some View { modifier(JKCard()) }

    /// Dunkler Seitenhintergrund für Listen und Formulare.
    /// Begrenzte, mittige Lesebreite auf dem iPad (auf dem iPhone ohne Wirkung)
    func jkReadableWidth() -> some View {
        frame(maxWidth: 760).frame(maxWidth: .infinity)
    }

    func jkScreen() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.jkBackground.ignoresSafeArea())
    }
}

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

// Kleines Jokesch-Logo oben links in der Navigationsleiste der Hauptseiten
struct JKLogoToolbar: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// In der schmalen Seitenleiste des iPads fehlt der Platz für Logo, Titel und Knöpfe
    var inSidebar = false

    func body(content: Content) -> some View {
        // Auf dem iPad (breite Seitenleiste) bleibt der Platz für Titel und Knöpfe
        // Die Seitenspalte selbst meldet .compact, daher zusätzlich aufs iPad prüfen
        if inSidebar && (sizeClass == .regular || UIDevice.current.userInterfaceIdiom == .pad) {
            content
        } else {
            withLogo(content)
        }
    }

    private func withLogo(_ content: Content) -> some View {
        content.toolbar {
            if #available(iOS 26.0, *) {
                // ohne Glas-Kreis, sonst wird das Logo in einen runden Knopf gequetscht
                ToolbarItem(placement: .topBarLeading) { logo }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { logo }
            }
        }
    }

    private var logo: some View {
        Image("Logo")
            .resizable()
            .scaledToFit()
            .frame(width: 140, height: 22, alignment: .leading)
            .accessibilityLabel("Jokesch")
    }
}

extension View {
    func jkLogoToolbar(inSidebar: Bool = false) -> some View { modifier(JKLogoToolbar(inSidebar: inSidebar)) }
}
