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

/// Läuft die iPad-App auf einem Mac? Dort gilt eine eigene Aufteilung (Seitenleiste links, Liste neben dem Inhalt).
/// `-mac-ansicht` beim Start zeigt sie auch im iPad-Simulator, für die Tests.
enum JKPlatform {
    static let isMac = ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.arguments.contains("-mac-ansicht")
}

/// Maße und Schrift der Mac-Ansicht. Alle Werte sind Mac-Punkte wie im Entwurf.
enum JKMac {
    /// macOS zeigt iPad-Apps verkleinert (77 %). `-mac-mass 1.0` beim Start überschreibt den Ausgleich.
    static let scale: CGFloat = {
        let given = UserDefaults.standard.double(forKey: "mac-mass")
        if given > 0 { return given }
        return ProcessInfo.processInfo.isiOSAppOnMac ? 1.3 : 1
    }()
    static func pt(_ value: CGFloat) -> CGFloat { (value * scale).rounded() }

    static func regular(_ size: CGFloat) -> Font { .custom("Poppins-Regular", fixedSize: size * scale) }
    static func medium(_ size: CGFloat) -> Font { .custom("Poppins-Medium", fixedSize: size * scale) }
    static func semibold(_ size: CGFloat) -> Font { .custom("Poppins-SemiBold", fixedSize: size * scale) }
    static func heavy(_ size: CGFloat) -> Font { .custom("Poppins-ExtraBold", fixedSize: size * scale) }
}

/// Darstellung, die jeder Benutzer unter Mehr › Darstellung für sein Gerät wählt.
enum Appearance: String, CaseIterable, Identifiable {
    case system, hell, dunkel
    static let storageKey = "darstellung"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: JKPlatform.isMac ? "Wie Mac" : "Wie iPhone"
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
