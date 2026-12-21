import Foundation

/// Liest aus einem gesprochenen Satz Datum, Dauer, Kunde und Tätigkeit heraus, z. B.
/// „Heute zweieinhalb Stunden bei Familie Beispiel, Lautsprecher eingebaut“ oder „Morgen vier Stunden Freizeit“.
/// Das Ergebnis füllt nur das Formular vor; der Mitarbeiter prüft es vor dem Sichern.
struct SpokenOvertime: Equatable {
    var isTimeOff = false
    /// nil = nicht verstanden
    var minutes: Int?
    var date: Date
    var customer: String?
    var note = ""

    private static let numbers: [String: Int] = [
        "ein": 1, "eine": 1, "einer": 1, "einen": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7,
        "acht": 8, "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12, "fünfzehn": 15, "zwanzig": 20, "dreißig": 30,
        "vierzig": 40, "fünfundvierzig": 45, "fünfzig": 50,
    ]
    private static let weekdays = ["sonntag", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag"]
    private static let months = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september",
                                 "oktober", "november", "dezember"]
    private static let titles = "(?:Familie|Firma|Herrn?|Frau|Haus|Villa|Praxis)"

    private static func value(_ s: String) -> Double? {
        numbers[s.lowercased()].map(Double.init) ?? Double(s.replacingOccurrences(of: ",", with: "."))
    }

    /// Name ohne Anrede für die Suche in HIW: „Familie Beispiel“ → „Beispiel“
    static func searchTerm(for customer: String) -> String {
        customer.replacingOccurrences(of: "^\(titles)\\s+", with: "", options: .regularExpression)
    }

    static func parse(_ text: String, today: Date = Date(), calendar cal: Calendar = .current) -> SpokenOvertime {
        var rest = " " + spokenPunctuation(text) + " "
        var result = SpokenOvertime(date: cal.startOfDay(for: today))
        let start = result.date

        /// Entfernt den ersten Treffer aus dem Text, wenn `use` ihn annimmt.
        func cut(_ pattern: String, ignoreCase: Bool = true, _ use: ([String?]) -> Bool) -> Bool {
            guard let re = try? NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : []),
                  let m = re.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let whole = Range(m.range, in: rest) else { return false }
            let groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: rest).map { String(rest[$0]) } }
            guard use(groups) else { return false }
            rest.replaceSubrange(whole, with: " ")
            return true
        }
        func word(_ s: String) -> String { "(?<![\\p{L}\\d])" + s + "(?![\\p{L}\\d])" }
        func offset(_ days: Int) -> Date { cal.date(byAdding: .day, value: days, to: start) ?? start }

        // Dauer
        let hour = "(?:stunden?|std\\.?|h)"
        let number = "(\\d+(?:[.,]\\d+)?|" + numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
        var minutes: Double?
        _ = cut(word("(\\d{1,2}):(\\d{2})(?:\\s*\(hour))?")) { g in
            minutes = Double(g[1] ?? "").flatMap { h in Double(g[2] ?? "").map { h * 60 + $0 } }
            return minutes != nil
        } || cut(word("(anderthalb|eineinhalb|einundhalb|(zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn)(?:und)?einhalb)\\s+\(hour)")) { g in
            minutes = (g[2].flatMap { value($0) } ?? 1) * 60 + 30
            return true
        } || cut(word("(?:eine?r?n?\\s+)?(halbe|dreiviertel|viertel)n?\\s*\(hour)")) { g in
            minutes = ["halbe": 30, "dreiviertel": 45, "viertel": 15][(g[1] ?? "").lowercased()]
            return minutes != nil
        } || cut(word("\(number)\\s*\(hour)(?:\\s*(?:und\\s+)?\(number)\\s*(?:minuten?|min\\.?))?")) { g in
            minutes = g[1].flatMap { value($0) }.map { $0 * 60 + (g[2].flatMap { value($0) } ?? 0) }
            return minutes != nil
        } || cut(word("\(number)\\s*(?:minuten?|min\\.?)")) { g in
            minutes = g[1].flatMap { value($0) }
            return minutes != nil
        }
        if let m = minutes?.rounded(), m >= 1, m <= 1440 { result.minutes = Int(m) }

        result.isTimeOff = cut(word("(freizeit|überstundenabbau|frei)")) { _ in true }
        let timeOff = result.isTimeOff

        // Datum: Überstunden liegen zurück, Freizeit liegt voraus
        _ = cut(word("(vorgestern|gestern|heute|übermorgen|morgen)(?:\\s+(?:abend|nachmittag|morgen|früh))?")) { g in
            result.date = offset(["vorgestern": -2, "gestern": -1, "heute": 0, "morgen": 1, "übermorgen": 2][(g[1] ?? "").lowercased()] ?? 0)
            return true
        } || cut(word("(?:am\\s+)?(?:letzten\\s+|nächsten\\s+)?(\(weekdays.joined(separator: "|")))")) { g in
            let wanted = weekdays.firstIndex(of: (g[1] ?? "").lowercased()) ?? 0
            let now = cal.component(.weekday, from: start) - 1
            result.date = timeOff ? offset((wanted - now + 7) % 7) : offset(-((now - wanted + 7) % 7))
            return true
        } || cut(word("(?:am\\s+)?(\\d{1,2})\\.\\s*(?:(\\d{1,2})\\.|(\(months.joined(separator: "|"))))\\s*(\\d{4})?")) { g in
            guard let day = Int(g[1] ?? ""),
                  let month = g[2].flatMap({ Int($0) }) ?? g[3].flatMap({ months.firstIndex(of: $0.lowercased()) }).map({ $0 + 1 })
            else { return false }
            let thisYear = cal.component(.year, from: start)
            func date(_ year: Int) -> Date? {
                let c = DateComponents(year: year, month: month, day: day)
                guard let d = cal.date(from: c), cal.component(.day, from: d) == day, cal.component(.month, from: d) == month else { return nil }
                return d
            }
            let spokenYear = g[4].flatMap { Int($0) }
            guard var d = date(spokenYear ?? thisYear) else { return false }
            if spokenYear == nil {
                if !timeOff, d > start { d = date(thisYear - 1) ?? d }
                if timeOff, d < start { d = date(thisYear + 1) ?? d }
            }
            result.date = d
            return true
        }

        // Kunde: „bei“ oder „für“ und ein großgeschriebener Name
        if !timeOff {
            _ = cut("(?<!\\p{L})(?:[Bb]ei|[Ff]ür|[Bb]eim)\\s+(?:(?:der|dem|den)\\s+)?(?:Kunden?\\s+|Kundin\\s+)?"
                    + "((?:\(titles)\\s+)?\\p{Lu}[\\p{L}-]+(?:\\s+GmbH)?)", ignoreCase: false) { g in
                result.customer = g[1]
                return true
            }
        }

        result.note = cleanNote(rest)
        return result
    }

    /// Diktiert werden Satzzeichen manchmal ausgeschrieben: „zwei Komma fünf Stunden“, „eingebaut Punkt“
    private static func spokenPunctuation(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = "(\\p{L}+|\\d+)"
        while let re = try? NSRegularExpression(pattern: "\(word)\\s+Komma\\s+\(word)", options: .caseInsensitive),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let whole = Range(m.range, in: s), let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s) {
            let (x, y) = (String(s[a]), String(s[b]))
            func digits(_ t: String) -> Int? { numbers[t.lowercased()] ?? Int(t) }
            if let p = digits(x), let q = digits(y) {
                s.replaceSubrange(whole, with: "\(p),\(q)")
            } else {
                s.replaceSubrange(whole, with: "\(x), \(y)")
            }
        }
        return s.replacingOccurrences(of: "\\s+Punkt(?=[\\s.,]|$)[.,]?", with: ".", options: [.regularExpression, .caseInsensitive])
    }

    /// Was übrig bleibt, ist die Tätigkeit: Füllwörter und lose Satzzeichen entfernen
    private static func cleanNote(_ rest: String) -> String {
        func replace(_ s: String, _ pattern: String, _ with: String) -> String {
            s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        var n = replace(rest, "(?<!\\p{L})(ich möchte|möchte ich|ich will|ich hätte gerne?|ich brauche|ich nehme|nehmen|ich habe|habe ich|ich hab|überstunden?|gemacht|gearbeitet|länger)(?!\\p{L})", " ")
        n = replace(n, "\\s+([,.])", "$1")
        n = replace(n, "\\s+", " ").trimmingCharacters(in: .whitespaces)
        var before = ""
        while before != n {
            before = n
            n = replace(n, "^(?:[,.;\\s]+|(?:und|habe|hab|da|dort|am|von|ich)(?=\\s|$))", "")
            n = replace(n, "(?:[,.;\\s]+|\\s(?:und|habe|am|von|mit))$", "")
            n = n.trimmingCharacters(in: .whitespaces)
        }
        return n.prefix(1).uppercased() + n.dropFirst()
    }
}
