import Foundation

/// Adressen kommen aus Config.xcconfig (über Info.plist).
enum AppConfig {
    static let openCloudURL = url(for: "OpenCloudURL")
    static let serverURL = url(for: "AppServerURL")

    /// OIDC-Client in OpenCloud. Standard ist der eingebaute iOS-Client von OpenCloud,
    /// dafür muss an der OpenCloud-Konfiguration nichts geändert werden (siehe docs/opencloud.md).
    static let oidcClientID = string(for: "OIDCClientID")
    static let redirectURI = string(for: "OIDCRedirectURI")
    static let redirectScheme = URL(string: redirectURI)?.scheme ?? ""

    private static func string(for key: String) -> String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String, !raw.isEmpty
        else { fatalError("\(key) fehlt in Config.xcconfig") }
        return raw
    }

    private static func url(for key: String) -> URL {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), url.scheme != nil
        else { fatalError("\(key) fehlt in Config.xcconfig") }
        return url
    }
}
