import LocalAuthentication
import SwiftUI

/// Wahlweise Sperre der App mit Face ID, Touch ID oder dem Gerätecode. Gilt nur für dieses Gerät und ist anfangs aus.
/// Gesperrt wird beim Start und nach einer Minute im Hintergrund.
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()
    private static let key = "app-sperre"

    private(set) var enabled = UserDefaults.standard.bool(forKey: AppLock.key)
    private(set) var locked: Bool
    /// Seit dem Start schon einmal offen gewesen; vorher baut die App dahinter nichts auf
    private(set) var opened = false
    private(set) var error: String?
    @ObservationIgnored var signOut: () -> Void = {}

    @ObservationIgnored private var signedIn = false
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var askWhenActive = false
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var window: UIWindow?

    private init() { locked = UserDefaults.standard.bool(forKey: AppLock.key) }

    /// Name der Sperre auf diesem Gerät
    var method: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return JKPlatform.isMac ? "dem Mac-Passwort" : "dem Gerätecode"
        }
    }

    /// Schalter unter „Mehr“: ein- und ausschalten nur nach einer Prüfung
    func setEnabled(_ on: Bool) async {
        guard on != enabled, await check(on ? "App-Sperre einschalten" : "App-Sperre ausschalten") else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.key)
    }

    /// Angemeldet (auch beim Start aus der gespeicherten Anmeldung) oder abgemeldet.
    /// `waiting`: die gespeicherte Anmeldung ließ sich nur gerade nicht prüfen, die Sperre bleibt also bestehen.
    func sessionChanged(signedIn: Bool, waiting: Bool = false) {
        self.signedIn = signedIn
        if signedIn {
            if locked { ask() } else { opened = true }
        } else if !waiting {
            // Wer sich gerade mit Passwort anmeldet, muss nicht zusätzlich entsperren
            locked = false
            leftAt = nil
            error = nil
        }
        updateCover()
    }

    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if leftAt == nil { leftAt = Date() }
        case .active:
            let away = leftAt.map { Date().timeIntervalSince($0) }
            leftAt = nil
            if enabled, signedIn, let away, away >= Self.lockAfter { locked = true }
            if locked, signedIn, away != nil || askWhenActive { ask() }
        default: break
        }
        updateCover(covered: phase != .active)
    }

    /// Nachfragen und bei Erfolg öffnen
    func unlock() async {
        guard locked, await check("Jokesch entsperren") else { return }
        locked = false
        opened = true
        updateCover()
    }

    private func ask() {
        guard UIApplication.shared.applicationState == .active else { askWhenActive = true; return }
        askWhenActive = false
        #if DEBUG
        // Im Test soll der Sperrbildschirm stehen bleiben, bis „Entsperren“ getippt wird
        if Self.isTest { return }
        #endif
        Task { await unlock() }
    }

    private func check(_ reason: String) async -> Bool {
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        error = nil
        #if DEBUG
        if Self.isTest { return true }
        #endif
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            error = "Auf diesem Gerät ist kein Code eingerichtet. Richte ihn zuerst in den Einstellungen des Geräts ein."
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }

    // MARK: Abdeckung

    /// Eigenes Fenster über allem, damit auch Blätter und Vorschauen verdeckt sind (ebenso in der App-Übersicht)
    private func updateCover(covered: Bool = false) {
        // Während der Abfrage selbst ist die App kurz nicht aktiv; dann nichts verdecken, was offen ist
        guard signedIn, locked || (enabled && covered && !asking) else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.windows.forEach { $0.endEditing(true) }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: LockView().tint(.jkBlue))
        w.accessibilityViewIsModal = true
        let look = UserDefaults.standard.string(forKey: Appearance.storageKey).flatMap(Appearance.init(rawValue:)) ?? .system
        w.overrideUserInterfaceStyle = look.uiStyle
        w.isHidden = false
        window = w
    }

    #if DEBUG
    /// `-test-sperre 1`: ohne echte Abfrage, und schon der kürzeste Wechsel in den Hintergrund sperrt
    private static let isTest = UserDefaults.standard.bool(forKey: "test-sperre")
    private static let lockAfter: TimeInterval = isTest ? 0 : 60
    #else
    private static let lockAfter: TimeInterval = 60
    #endif
}

/// Sperrbildschirm; solange die App nur verdeckt ist, bloß das Logo
struct LockView: View {
    private var lock: AppLock { .shared }

    var body: some View {
        ZStack {
            Color.jkBackground.ignoresSafeArea()
            VStack(spacing: 24) {
                Image("Logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200)
                    .foregroundStyle(Color.jkText)
                    .accessibilityLabel("media@home Jokesch")
                if lock.locked {
                    if let error = lock.error {
                        Text(error).font(JKFont.regular(15)).foregroundStyle(Color.jkMuted).multilineTextAlignment(.center)
                    }
                    Button("Entsperren") { Task { await lock.unlock() } }
                        .buttonStyle(JKPrimaryButtonStyle())
                        .frame(maxWidth: 320)
                    Button("Abmelden", role: .destructive) { lock.signOut() }
                        .font(JKFont.regular(15))
                }
            }
            .padding(32)
        }
    }
}
