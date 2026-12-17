import Foundation

/// Adresse des App-Servers kommt aus Config.xcconfig (über Info.plist).
enum AppConfig {
    static let serverURL = url(for: "AppServerURL")

    private static func url(for key: String) -> URL {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), url.scheme != nil
        else { fatalError("\(key) fehlt in Config.xcconfig") }
        return url
    }
}
