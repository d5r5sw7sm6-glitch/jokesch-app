import Foundation

/// Adresse des App-Servers kommt aus Config.xcconfig (über Info.plist).
enum AppConfig {
    static let serverURL: URL = {
        #if DEBUG
        // Die Tests melden sich an einem nachgebauten Server an: `-test-server http://127.0.0.1:…`
        if let test = UserDefaults.standard.string(forKey: "test-server"), let url = URL(string: test) { return url }
        #endif
        return url(for: "AppServerURL")
    }()

    /// Für alle Anfragen: iOS soll Antworten nicht zusätzlich selbst auf dem Gerät ablegen
    static let session: URLSession = {
        URLCache.shared.removeAllCachedResponses()
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.httpCookieStorage = nil
        // Ohne diese Angabe meldet der Server die Rolle „Buchhaltung“ als Mitarbeiter, weil Versionen bis 0.1.6 sie nicht kennen
        config.httpAdditionalHeaders = ["X-Rollen": "buchhaltung"]
        return URLSession(configuration: config)
    }()

    private static func url(for key: String) -> URL {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), url.scheme != nil
        else { fatalError("\(key) fehlt in Config.xcconfig") }
        return url
    }
}

extension URL {
    /// Hängt Parameter an. iOS lässt „+“ stehen, der Server liest es aber als Leerzeichen:
    /// „Plan + Skizze.pdf“ wäre sonst nicht zu öffnen.
    func withQuery(_ query: [String: String]) -> URL {
        guard !query.isEmpty, var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url ?? self
    }
}
