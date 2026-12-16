import Foundation

/// Adressen kommen aus Config.xcconfig (über Info.plist).
enum AppConfig {
    static let openCloudURL = url(for: "OpenCloudURL")
    static let serverURL = url(for: "AppServerURL")

    /// OIDC-Client, der in der OpenCloud-Konfiguration (idp.clients) eingetragen ist.
    static let oidcClientID = "JokeschApp"
    static let redirectScheme = "de.jokesch.app"
    static let redirectURI = "de.jokesch.app://oauth/callback"

    private static func url(for key: String) -> URL {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), url.scheme != nil
        else { fatalError("\(key) fehlt in Config.xcconfig") }
        return url
    }
}
