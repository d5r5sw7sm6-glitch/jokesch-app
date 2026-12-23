import SwiftUI

/// Logo oben links und Glocke mit den Neuigkeiten oben rechts, in allen Reitern gleich
struct JKLogoToolbar: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// In der schmalen Seitenleiste des iPads fehlt der Platz für Logo, Titel und Knöpfe
    var inSidebar = false

    func body(content: Content) -> some View {
        // Auf dem iPad (breite Seitenleiste) bleibt der Platz für Titel und Knöpfe
        // Die Seitenspalte selbst meldet .compact, daher zusätzlich aufs iPad prüfen
        if JKPlatform.isMac {
            // Logo und Glocke stehen in der Seitenleiste
            content
        } else if inSidebar && (sizeClass == .regular || UIDevice.current.userInterfaceIdiom == .pad) {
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
