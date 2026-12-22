import UIKit
import SwiftUI

// Farben und Schrift nach jokesch.de/2026 (CSS-Variablen der Website), dazu eine helle Fassung.
// Jede Farbe hat einen Wert für Dunkel und einen für Hell; welcher gilt, legt Mehr › Darstellung fest.
extension Color {
    static let jkBackground = Color(dark: 0x0A0A0B, light: 0xF4F5F7)
    static let jkBackground2 = Color(dark: 0x111114, light: 0xFFFFFF)
    /// Fläche von Karten und Listenzeilen: dunkel leicht aufgehellt, hell weiß auf grauem Grund
    static let jkSurface = Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? .white : UIColor(white: 1, alpha: 0.06) })
    static let jkSurface2 = Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(white: 0, alpha: 0.05) : UIColor(white: 1, alpha: 0.09) })
    static let jkLine = Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(white: 0.04, alpha: 0.10) : UIColor(white: 1, alpha: 0.10) })
    static let jkText = Color(dark: 0xF4F5F7, light: 0x0A0A0B)
    /// Nebentexte: heller als früher (#8A8F98), damit sie gut lesbar sind
    static let jkMuted = Color(dark: 0xA9AEB6, light: 0x575D66)
    /// Akzent: im Hellen dunkleres Blau, damit Text auf Weiß lesbar bleibt
    static let jkBlue = Color(dark: 0x4FA8E4, light: 0x1C74B3)

    /// „Nur für dich“ in den Neuigkeiten, mit weißer Schrift lesbar
    static let jkPersonal = Color(dark: 0xD9661F, light: 0xB84E0E)

    init(hex: UInt32) {
        self.init(uiColor: UIColor(hex: hex))
    }

    /// „#RRGGBB“ (z. B. Farben aus HIW); nil bei ungültigem Text
    init?(hexString: String?) {
        guard let s = hexString?.trimmingCharacters(in: .whitespaces), s.count == 7, s.hasPrefix("#"),
              let v = UInt32(s.dropFirst(), radix: 16) else { return nil }
        self.init(hex: v)
    }

    init(dark: UInt32, light: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: light) : UIColor(hex: dark) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Darstellung, die jeder Benutzer unter Mehr › Darstellung für sein Gerät wählt.
enum Appearance: String, CaseIterable, Identifiable {
    case system, hell, dunkel
    static let storageKey = "darstellung"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Wie iPhone"
        case .hell: "Hell"
        case .dunkel: "Dunkel"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .hell: .light
        case .dunkel: .dark
        }
    }
    var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .hell: .light
        case .dunkel: .dark
        }
    }
}

/// Schrift Poppins. Größen sind die gewünschten Grundgrößen; für bessere Lesbarkeit werden kleine Größen
/// angehoben und „Light“ als Regular gesetzt. Alles wächst zusätzlich mit der Textgröße des iPhones mit.
enum JKFont {
    static func light(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Regular", size: readable(size), relativeTo: style)
    }
    static func regular(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Regular", size: readable(size), relativeTo: style)
    }
    static func medium(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Poppins-Medium", size: readable(size), relativeTo: style)
    }
    static func semibold(_ size: CGFloat, relativeTo style: Font.TextStyle = .headline) -> Font {
        .custom("Poppins-SemiBold", size: readable(size), relativeTo: style)
    }
    static func heavy(_ size: CGFloat, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .custom("Poppins-ExtraBold", size: size, relativeTo: style)
    }

    /// 10→11, 11→12, 12→14, 13→15, 14→15, 15→17, 16→17, 17→18, 18→19, ab 20 unverändert
    static func readable(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<10.5: 11
        case ..<11.5: 12
        case ..<12.5: 14
        case ..<14.5: 15
        case ..<16.5: 17
        case ..<19.5: size + 1
        default: size
        }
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
            .foregroundStyle(.white)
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
/// Logo oben links und Glocke mit den Neuigkeiten oben rechts, in allen Reitern gleich
struct JKLogoToolbar: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// In der schmalen Seitenleiste des iPads fehlt der Platz für Logo, Titel und Knöpfe
    var inSidebar = false

    func body(content: Content) -> some View {
        // Auf dem iPad (breite Seitenleiste) bleibt der Platz für Titel und Knöpfe
        // Die Seitenspalte selbst meldet .compact, daher zusätzlich aufs iPad prüfen
        if inSidebar && (sizeClass == .regular || UIDevice.current.userInterfaceIdiom == .pad) {
            content.toolbar { ToolbarItem(placement: .topBarTrailing) { NewsBell() } }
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
            ToolbarItem(placement: .topBarTrailing) { NewsBell() }
        }
    }

    private var logo: some View {
        // Logo ist einfarbig: im Hellen dunkel, im Dunkeln weiß
        Image("Logo")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 140, height: 22, alignment: .leading)
            .foregroundStyle(Color.jkText)
            .accessibilityLabel("Jokesch")
    }
}

extension View {
    func jkLogoToolbar(inSidebar: Bool = false) -> some View { modifier(JKLogoToolbar(inSidebar: inSidebar)) }
}
