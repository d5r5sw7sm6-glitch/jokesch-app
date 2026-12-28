import SwiftUI
import UniformTypeIdentifiers

// Bausteine der Mac-Ansicht nach dem Entwurf vom 23.12.2026: Seitenleiste, Listenspalte, Karten, Knöpfe.

extension Color {
    static let macSidebar = Color(dark: 0x141418, light: 0xE7EAEE)
    static let macSelected = Color(dark: 0x1F3B50, light: 0xD3E3F0)
    static let macHover = Color(dark: 0x1D1D22, light: 0xE3E7EC)
    /// Fläche hinter weißer Schrift: auch im Dunkeln das kräftige Blau, auf dem hellen wäre Weiß schlecht lesbar
    static let macFill = Color(hex: 0x1C74B3)
    static let macBorder = Color(dark: 0x2E2E34, light: 0xD5D9DF)
}

struct MacButtonStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, prominent: prominent, height: height) }

    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: JKMac.pt(9))
            configuration.label
                .font(JKMac.medium(13))
                .lineLimit(1)
                .foregroundStyle(prominent ? Color.white : Color.jkText)
                .padding(.horizontal, JKMac.pt(12))
                .frame(minWidth: JKMac.pt(height), minHeight: JKMac.pt(height))
                .background(prominent ? Color.macFill : Color.jkBackground2, in: shape)
                .overlay(shape.stroke(prominent ? Color.clear : Color.macBorder))
                .contentShape(shape)
                .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// Weiße Karte mit feinem Rand
struct MacCard: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: JKMac.pt(14))
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.jkSurface)
            .clipShape(shape)
            .overlay(shape.stroke(Color.jkLine))
    }
}

/// Auf dem Mac steht die Überschrift in der Seite selbst, die Leiste oben entfällt auf der ersten Ebene
private struct MacHideBar: ViewModifier {
    func body(content: Content) -> some View {
        if JKPlatform.isMac { content.toolbar(.hidden, for: .navigationBar) } else { content }
    }
}

extension View {
    func macCard() -> some View { modifier(MacCard()) }
    func jkMacHideBar() -> some View { modifier(MacHideBar()) }

    /// Dateien, die aus dem Finder (oder auf dem iPad aus „Dateien“) auf die Fläche gezogen werden
    func jkFileDrop(enabled: Bool = true, targeted: Binding<Bool>? = nil,
                    perform: @escaping @MainActor ([DroppedFile]) -> Void) -> some View {
        onDrop(of: enabled ? [UTType.data] : [], isTargeted: targeted) { providers in
            guard enabled, !providers.isEmpty else { return false }
            DroppedFile.load(providers, done: perform)
            return true
        }
    }
}

struct DroppedFile: Sendable {
    let name: String
    /// nil: nicht lesbar, z. B. ein Ordner
    let data: Data?

    /// Das System gibt die Dateien nur kurz frei: alle sofort anfordern, melden, wenn alle da sind
    static func load(_ providers: [NSItemProvider], done: @escaping @MainActor ([DroppedFile]) -> Void) {
        final class Results: @unchecked Sendable {
            private let lock = NSLock()
            private var files: [Int: DroppedFile] = [:]
            func set(_ i: Int, _ f: DroppedFile) { lock.lock(); files[i] = f; lock.unlock() }
            var sorted: [DroppedFile] { lock.lock(); defer { lock.unlock() }; return files.sorted { $0.key < $1.key }.map(\.value) }
        }
        let results = Results()
        let group = DispatchGroup()
        for (i, provider) in providers.enumerated() {
            let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
            group.enter()
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                defer { group.leave() }
                // Ordner lassen sich nicht hochladen, sie kommen hier ohne lesbaren Inhalt an
                results.set(i, DroppedFile(name: url?.lastPathComponent ?? provider.suggestedName ?? "Datei", data: url.flatMap { try? Data(contentsOf: $0) }))
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { done(results.sorted) } }
    }
}

/// Suchfeld der Listenspalte
struct MacSearchField: View {
    let prompt: String
    @Binding var text: String
    var width: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: JKMac.pt(9))
        HStack(spacing: JKMac.pt(6)) {
            TextField(prompt, text: $text)
                .font(JKMac.regular(13))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.jkMuted) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Suche löschen")
            }
        }
        .padding(.horizontal, JKMac.pt(12))
        .frame(height: JKMac.pt(34))
        .frame(width: width.map { JKMac.pt($0) })
        .background(Color.jkBackground2, in: shape)
        .overlay(shape.stroke(Color.macBorder))
    }
}

/// Spalte mit Überschrift, Suche und Liste, links neben dem Inhalt
struct MacListColumn<Trailing: View, Extra: View, Rows: View>: View {
    let title: String
    let prompt: String
    @Binding var search: String
    @ViewBuilder var trailing: Trailing
    /// Zwischen Suche und Liste, z. B. der Umschalter „Projekte | Daten“
    @ViewBuilder var extra: Extra
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(12)) {
            HStack {
                Text(title).font(JKMac.semibold(17)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
                Spacer()
                trailing
            }
            .padding(.horizontal, JKMac.pt(6))
            .frame(height: JKMac.pt(30))
            MacSearchField(prompt: prompt, text: $search)
            extra
            ScrollView {
                LazyVStack(alignment: .leading, spacing: JKMac.pt(2)) { rows }
                    .padding(.bottom, JKMac.pt(16))
            }
            .scrollIndicators(.automatic)
        }
        .padding(.horizontal, JKMac.pt(12))
        .padding(.top, JKMac.pt(16))
        .frame(width: JKMac.pt(296))
        .background(Color.jkBackground.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Color.macBorder).frame(width: 1).ignoresSafeArea() }
    }
}

/// Zeile der Listenspalte
struct MacListRow<Leading: View>: View {
    let title: String
    let subtitle: String
    var time: String = ""
    var count = 0
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var leading: Leading
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: JKMac.pt(11)) {
                leading.frame(width: JKMac.pt(34), height: JKMac.pt(34))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(count > 0 ? JKMac.semibold(13) : JKMac.medium(13)).foregroundStyle(Color.jkText).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(JKMac.regular(12)).foregroundStyle(count > 0 ? Color.jkText : Color.jkMuted).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    if !time.isEmpty { Text(time).font(JKMac.regular(11.5)).foregroundStyle(Color.jkMuted).lineLimit(1) }
                    if count > 0 { MacBadge(count: count).accessibilityLabel("\(count) ungelesen") }
                }
            }
            .padding(.horizontal, JKMac.pt(10))
            .padding(.vertical, JKMac.pt(8))
            .background(selected ? Color.macSelected : hovering ? Color.macHover : Color.clear, in: RoundedRectangle(cornerRadius: JKMac.pt(10)))
            .contentShape(RoundedRectangle(cornerRadius: JKMac.pt(10)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct MacBadge: View {
    let count: Int
    var inverted = false

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(JKMac.semibold(11))
            .foregroundStyle(inverted ? Color.macFill : Color.white)
            .padding(.horizontal, JKMac.pt(5))
            .frame(minWidth: JKMac.pt(18), minHeight: JKMac.pt(18))
            .background(inverted ? Color.white : Color.macFill, in: Capsule())
    }
}

/// Kürzel im Kreis (Kunde eines Projekts, Chat)
struct MacInitials: View {
    let name: String

    var body: some View {
        Text(Self.short(name))
            .font(JKMac.semibold(12))
            .foregroundStyle(Color.jkBlue)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.jkBlue.opacity(0.15), in: Circle())
            .accessibilityHidden(true)
    }

    static func short(_ name: String) -> String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true }
        let letters = words.count >= 2 ? [words.first!, words.last!].compactMap(\.first) : words.first.map { Array($0.prefix(2)) } ?? []
        return String(letters).uppercased()
    }
}

/// Seite rechts neben der Liste: höchstens 1240 breit, mittig. Der Inhalt bekommt die nutzbare Breite,
/// damit er sich in schmalen Fenstern untereinander stellen kann.
struct MacPage<Content: View>: View {
    @ViewBuilder var content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: JKMac.pt(22)) {
                    content(min(geo.size.width, JKMac.pt(1240)) - 2 * JKMac.pt(28))
                }
                .padding(.horizontal, JKMac.pt(28))
                .padding(.top, JKMac.pt(20))
                .padding(.bottom, JKMac.pt(32))
                .frame(maxWidth: JKMac.pt(1240), alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color.jkBackground.ignoresSafeArea())
    }
}

struct MacSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(JKMac.semibold(14)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
    }
}

/// Seitenleiste links mit den Bereichen, der Glocke und dem angemeldeten Benutzer
struct MacSidebar: View {
    @Environment(AuthStore.self) private var auth
    @Binding var selection: AppTab
    let badges: [AppTab: Int]

    var body: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(4)) {
            HStack {
                Text("Jokesch").font(JKMac.heavy(19)).foregroundStyle(Color.jkText)
                Spacer()
                NewsBell().foregroundStyle(Color.jkBlue)
            }
            .padding(.leading, JKMac.pt(8))
            .padding(.bottom, JKMac.pt(12))
            ForEach(Array(AppTab.shown.enumerated()), id: \.element) { i, t in
                row(t).keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            Spacer(minLength: 0)
            if let user = auth.user {
                Rectangle().fill(Color.macBorder).frame(height: 1)
                HStack(spacing: JKMac.pt(10)) {
                    Text(MacInitials.short(user.displayName))
                        .font(JKMac.semibold(12)).foregroundStyle(.white)
                        .frame(width: JKMac.pt(30), height: JKMac.pt(30))
                        .background(Color.macFill, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(user.displayName).font(JKMac.medium(13)).foregroundStyle(Color.jkText).lineLimit(1)
                        Text(user.role.title).font(JKMac.regular(11.5)).foregroundStyle(Color.jkMuted).lineLimit(1)
                    }
                }
                .padding(.horizontal, JKMac.pt(8))
                .padding(.top, JKMac.pt(6))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, JKMac.pt(12))
        .padding(.top, JKMac.pt(16))
        .padding(.bottom, JKMac.pt(14))
        .frame(width: JKMac.pt(208))
        .background(Color.macSidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Color.macBorder).frame(width: 1).ignoresSafeArea() }
    }

    private func row(_ t: AppTab) -> some View {
        let on = selection == t
        return Button { selection = t } label: {
            HStack(spacing: JKMac.pt(11)) {
                Image(systemName: t.icon).font(.system(size: 15 * JKMac.scale)).frame(width: JKMac.pt(20))
                Text(t.title).font(JKMac.medium(13))
                Spacer(minLength: 0)
                if let count = badges[t], count > 0 { MacBadge(count: count, inverted: on) }
            }
            .foregroundStyle(on ? Color.white : Color.jkText)
            .padding(.horizontal, JKMac.pt(10))
            .frame(height: JKMac.pt(36))
            .background(on ? Color.macFill : Color.clear, in: RoundedRectangle(cornerRadius: JKMac.pt(9)))
            .contentShape(RoundedRectangle(cornerRadius: JKMac.pt(9)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Kleinste Fenstergröße auf dem Mac: darunter passen Seitenleiste, Liste und Inhalt nicht nebeneinander
@MainActor
enum MacWindow {
    static func limitSize() {
        guard JKPlatform.isMac else { return }
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.sizeRestrictions?.minimumSize = CGSize(width: JKMac.pt(1000), height: JKMac.pt(600))
        }
    }
}
