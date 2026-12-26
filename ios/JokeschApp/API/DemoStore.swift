import UIKit

/// Beispieldaten für den Demo-Modus. Alles bleibt im Speicher und verschwindet beim Beenden der App.
@MainActor
final class DemoStore {
    static let shared = DemoStore()

    var me: AppUser { users.first { $0.id == Self.demoUser.id } ?? Self.demoUser }
    private static let demoUser = AppUser(id: "u-me", username: "demo", displayName: "Du (Demo)",
                     email: "demo@jokesch.de", role: .admin, active: true, canEditProMap: true,
                     hiwKategorie: 3, hiwKategorieName: "Service", hiwKategorieFarbe: "#FF8040")

    var users: [AppUser]
    var customers: [Customer]
    var projects: [Project]
    var chats: [ChatThread]
    var messages: [ChatMessage]
    var events: [CalendarEvent]
    var photos: [String: [ProjectPhoto]] = [:]
    /// Zeitpunkt, bis zu dem ein Chat gelesen wurde
    var lastRead: [String: Date] = [:]

    /// Urlaub, siehe LeaveDemo.swift
    lazy var leave = LeaveDemo(self)

    /// Lieferscheine, siehe DeliveryNoteDemo.swift
    var demoNotes: [String: DeliveryNote] = [:]
    var demoNoteRows: [String: DeliveryNoteRow] = [:]
    var deliveryNotePDFs: [String: Data] = [:]

    private init() {
        let team = [
            ("u-max", "Max Keller", Role.projektleiter),
            ("u-lena", "Lena Wagner", Role.mitarbeiter),
            ("u-tim", "Tim Becker", Role.mitarbeiter),
            ("u-sara", "Sara Yilmaz", Role.mitarbeiter),
        ]
        users = [Self.demoUser] + team.map {
            AppUser(id: $0.0, username: $0.0, displayName: $0.1, email: nil, role: $0.2, active: true)
        }

        let c = [
            ("c-k", "Haus K", "Kaiser-Wilhelm-Ring 12", "40545"), ("c-b", "Villa B", "Luegallee 80", "40545"),
            ("c-praxis", "Praxis am Rhein", "Rheinallee 3", "40549"),
            ("c-s", "Penthouse S", "Belsenplatz 4", "40545"), ("c-obk", "Wohnung OBK", "Dominikanerstraße 9", "40545"),
        ]
        customers = c.map {
            Customer(id: $0.0, name: $0.1, phone: "0211 123 45 67", address: $0.2, zip: $0.3, city: "Düsseldorf")
        }

        func project(_ id: String, _ cid: String, _ name: String, _ desc: String, _ members: [String], all: Bool = false) -> Project {
            Project(id: id, customerId: cid, customerName: c.first { $0.0 == cid }!.1, name: name, description: desc,
                    status: "aktiv", allMembers: all, folder: "Demo/\(id)",
                    createdBy: "u-me", memberIds: members, canArchive: true)
        }
        projects = [
            project("p1", "c-k", "Smart Home und Multiroom", "Basalte-Taster in allen Räumen, Multiroom-Audio in 6 Zonen.", ["u-me", "u-max", "u-lena"]),
            project("p2", "c-b", "Heimkino Untergeschoss", "Dolby-Atmos-Kino 7.2.4 mit Leinwand und Akustikpaneelen.", ["u-me", "u-max", "u-tim"]),
            project("p3", "c-praxis", "Digital Signage Wartezimmer", "Zwei Screens im Wartezimmer, Inhalte zentral gepflegt.", ["u-me", "u-sara"]),
            project("p4", "c-s", "Einbaulautsprecher Wohnbereich", "Unsichtbare Lautsprecher in der Decke, WLAN im ganzen Haus.", [], all: true),
            project("p5", "c-obk", "TV-Lift und Medienmöbel", "Maßgefertigtes Medienmöbel mit TV-Lift.", ["u-me", "u-lena"]),
            project("p6", "c-b", "Gartenbeschallung", "Erdspieße und Subwoofer auf der Terrasse, abgeschlossen.", ["u-me", "u-tim"]),
        ]
        projects[5].archived = true
        projects[1].contacts = [
            ProjectContact(role: .architekt, name: "Clara Muster", company: "Muster Interior", phone: "0211 555 10 20"),
            ProjectContact(role: .elektriker, name: "Jens Schmitz", company: "Elektro Schmitz", phone: "0211 555 30 40"),
        ]
        projects[0].contacts = [ProjectContact(role: .bauleitung, name: "Peter Hoff", company: "Beispiel Immobilien")]

        chats = [ChatThread(id: "chat-global", title: "Firmen-Chat", projectId: nil)]
            + projects.map { ChatThread(id: "chat-\($0.id)", title: "\($0.customerName) – \($0.name)", projectId: $0.id) }

        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func msg(_ chat: String, _ user: String, _ body: String, _ minutesAgo: Double) -> ChatMessage {
            let name = team.first { $0.0 == user }?.1 ?? "Du (Demo)"
            return ChatMessage(id: UUID().uuidString, chatId: chat, userId: user, userName: name, body: body, createdAt: ago(minutesAgo))
        }
        messages = [
            msg("chat-global", "u-max", "Moin zusammen! Der Transporter ist ab 8 Uhr beladen.", 300),
            msg("chat-global", "u-lena", "Danke! Ich nehme die Kabeltrommeln mit.", 290),
            msg("chat-global", "u-me", "Denkt an die Weihnachtsfeier übermorgen, 18 Uhr. 🎄", 60),
            msg("chat-global", "u-tim", "Bin dabei! Soll ich Getränke mitbringen?", 15),
            msg("chat-p1", "u-max", "Die Basalte-Taster sind geliefert, Farbe Champagner.", 180),
            msg("chat-p1", "u-lena", "Ich habe Fotos vom Verteilerkasten in den Ordner Fotos gelegt.", 120),
            msg("chat-p1", "u-me", "Super, dann programmieren wir morgen die Szenen.", 30),
            msg("chat-p2", "u-tim", "Leinwand hängt. Beamer muss noch kalibriert werden.", 240),
            msg("chat-p2", "u-max", "Kalibrierung mache ich übermorgen.", 200),
            msg("chat-p3", "u-sara", "Die Praxis möchte die Öffnungszeiten auf Screen 2.", 500),
        ]
        // Ausgangslage der Demo: Firmen-Chat und Heimkino-Chat haben ungelesene Nachrichten
        for chat in chats { lastRead[chat.id] = now }
        lastRead["chat-global"] = ago(70)
        lastRead["chat-p2"] = ago(220)
        if let i = messages.firstIndex(where: { $0.body.contains("Weihnachtsfeier") }) {
            messages[i].reactions = ["👍": ["Max Keller", "Lena Wagner"], "🎉": ["Tim Becker"]]
        }

        let cal = Calendar.current
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            var day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))!
            // Die Wochenansicht zeigt keine Sonntage, freitags und samstags fehlten dort sonst Termine
            if dayOffset > 0 && cal.component(.weekday, from: day) == 1 { day = cal.date(byAdding: .day, value: 1, to: day)! }
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        events = [
            CalendarEvent(id: "e1", title: "[Lena Wagner] Szenen programmieren", start: at(1, 9), end: at(1, 12), location: "Haus K",
                          projectName: "Smart Home und Multiroom", attendees: ["Du (Demo)", "Lena Wagner"]),
            CalendarEvent(id: "e2", title: "[Max Keller] Beamer kalibrieren", start: at(2, 10), end: at(2, 13), location: "Villa B",
                          description: "Kunde: Familie Beispiel, Musterallee 12, 40212 Düsseldorf, Tel. 0211/5550123",
                          projectName: "Heimkino Untergeschoss", attendees: ["Max Keller"]),
            CalendarEvent(id: "e3", title: "[Service] Beratung Showroom", start: at(0, 15), end: at(0, 16), location: "Showroom Oberkassel",
                          projectName: nil, attendees: ["Du (Demo)"]),
            CalendarEvent(id: "e4", title: "[Tim Becker] Screens montieren", start: at(3, 8), end: at(3, 11), location: "Praxis am Rhein",
                          projectName: "Digital Signage Wartezimmer", attendees: ["Sara Yilmaz", "Tim Becker"]),
            CalendarEvent(id: "e5", title: "Weihnachtsfeier", start: at(2, 18), end: at(2, 23), location: "Büro",
                          projectName: nil, attendees: ["Alle"]),
            CalendarEvent(id: "e6", title: "[Max Keller] Kabel einziehen", start: at(0, 8), end: at(0, 12), location: "Villa B",
                          projectName: "Heimkino Untergeschoss", attendees: ["Max Keller"]),
            CalendarEvent(id: "e9", title: "[Max Keller] Aufmaß Heimkino", start: at(-40, 10), end: at(-40, 11), location: "Villa B",
                          description: "Kunde: Familie Beispiel, Musterallee 12, 40212 Düsseldorf"),
            CalendarEvent(id: "e8", title: "[Service] Verstärker tauschen", start: at(1, 13), end: at(1, 15), location: "Haus K"),
            // vor 8 Uhr: steht in der Wochenansicht am oberen Rand
            CalendarEvent(id: "e10", title: "[Tim Becker] Material laden", start: at(1, 6, 30), end: at(1, 7, 15), location: "Lager"),
            CalendarEvent(id: "e7", title: "[Sara Yilmaz] Urlaub", start: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!,
                          end: cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: now))!, allDay: true),
        ]
        // Beispiele für Termine, die aus HIW kommen
        for id in ["e2", "e4", "e6"] { if let i = events.firstIndex(where: { $0.id == id }) { events[i].origin = "hiw" } }
        // Beispielfarben wie aus HIW
        for (id, color) in [("e2", "#C0C000"), ("e3", "#FF8040"), ("e8", "#FF8040"), ("e4", "#0080FF"), ("e6", "#FF00FF"), ("e7", "#00C060")] {
            if let i = events.firstIndex(where: { $0.id == id }) { events[i].color = color }
        }
        refreshChatPreviews()
    }

    func visibleChats() -> [ChatThread] {
        chats.sorted { ($0.lastDate ?? .distantPast) > ($1.lastDate ?? .distantPast) }
    }

    func markRead(_ chatId: String) {
        lastRead[chatId] = Date()
        refreshChatPreviews()
    }

    var unreadTotal: Int { chats.reduce(0) { $0 + $1.unreadCount } }

    /// Gelesene Neuigkeiten der Demo
    var readNews: Set<String> = []

    /// Wie der Server: ungelesene Chats, wartende Anträge und dazu erfundene Neuigkeiten zu Terminen
    var news: NewsList {
        var items = chats.filter { $0.unreadCount > 0 }.map { c in
            NewsItem(id: c.id, kind: .chat, ref: c.id,
                     personal: projects.contains { $0.id == c.projectId && $0.memberIds.contains(me.id) },
                     title: c.title, body: c.lastMessage ?? "", date: c.lastDate, count: c.unreadCount)
        }
        let samples: [(String, String, Bool, Double)] = [
            ("e8", "Neuer Termin", true, 40), ("e2", "Termin geändert", false, 90), ("e5", "Neuer Termin", false, 200),
        ]
        for (id, title, personal, minutes) in samples where !readNews.contains("news-\(id)") {
            guard let e = events.first(where: { $0.id == id }) else { continue }
            let day = e.start.formatted(.dateTime.weekday(.abbreviated).day(.twoDigits).month(.twoDigits).hour().minute().locale(Locale(identifier: "de_DE")))
            items.append(NewsItem(id: "news-\(id)", kind: .termin, ref: id, personal: personal, title: title,
                                  body: "\(e.title), \(day)", date: Date().addingTimeInterval(-minutes * 60)))
        }
        items.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let open = overtimeEntries.filter { $0.status == .offen }
        if !open.isEmpty {
            items.insert(NewsItem(id: "antraege", kind: .antraege, ref: "antraege", personal: true, title: "Anträge warten auf dich",
                                  body: Set(open.map(\.userName)).sorted().joined(separator: ", "), date: nil, count: open.count), at: 0)
        }
        if leave.pending.count > 0 {
            items.insert(NewsItem(id: "urlaubsantraege", kind: .antraege, ref: "urlaub", personal: true, title: "Urlaubsanträge warten auf dich",
                                  body: leave.openNames.joined(separator: ", "), date: nil, count: leave.pending.count), at: 0)
        }
        return NewsList(items: items)
    }

    func send(_ body: String, attachments: [ChatAttachment], location: ChatLocation? = nil, to chatId: String) -> ChatMessage {
        let m = ChatMessage(id: UUID().uuidString, chatId: chatId, userId: me.id, userName: me.displayName, body: body,
                            createdAt: Date(), attachments: attachments, location: location)
        messages.append(m)
        refreshChatPreviews()
        return m
    }

    // MARK: Dateien und Kunden-Links (Demo, nur im Speicher)

    var demoFiles: [String: [ProjectFile]] = [:]
    var fileData: [String: Data] = [:]
    var shares: [String: [ProjectShare]] = [:]

    private func key(_ projectId: String, _ path: String) -> String { projectId + "|" + path }
    private func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    func files(_ projectId: String, _ path: String) -> [ProjectFile] {
        if path.isEmpty && demoFiles[key(projectId, "")] == nil {
            demoFiles[key(projectId, "")] = (projectId == datenAreaId ? ["Preislisten", "Schulungen", "Vorlagen"] : ["Fotos", "Dokumente", "Pläne", "Kunde"]).map {
                ProjectFile(name: $0, path: $0, isFolder: true, size: 0, modifiedAt: now())
            }
            addSampleFiles(projectId)
        }
        return demoFiles[key(projectId, path), default: []]
            .sorted { ($0.isFolder ? 0 : 1, $0.name) < ($1.isFolder ? 0 : 1, $1.name) }
    }

    /// Die Beispielfotos aus dem Ordner „Fotos“
    func projectPhotos(_ projectId: String) -> [ProjectPhoto] {
        if photos[projectId] == nil {
            _ = files(projectId, "")
            photos[projectId] = files(projectId, "Fotos").map {
                ProjectPhoto(id: $0.path, data: fileData[key(projectId, $0.path)] ?? Data(), uploadedBy: "", createdAt: $0.modified ?? Date())
            }
        }
        return photos[projectId, default: []]
    }

    // MARK: Projektmappen (Demo)

    /// Erfundene Mappen mit gezeichneten Seiten; der Text gehört zur Seite und wird von der Suche gefunden
    private static let promapSamples: [(id: String, title: String, customer: String, address: String, nr: Int?, project: String?, pages: [String])] = [
        ("m1", "Skizzen Heimkino", "Familie B", "Luegallee 80, 40545 Düsseldorf", 11502, nil,
         ["Leinwand mittig", "Lautsprecher in der Decke", "Kabelweg zum Technikraum"]),
        ("m2", "Aufmaß Wohnzimmer", "Penthouse S", "Belsenplatz 4, 40545 Düsseldorf", nil, "p4", ["Nische für den Fernseher", "Steckdosen"]),
    ]

    private(set) lazy var promapJournals: [ProMapJournal] = Self.promapSamples.map { s in
        let pages = s.pages.enumerated().map { i, text -> ProMapPage in
            let path = "\(s.id)/seiten/\(i + 1)/vorschau.png"
            let size = CGSize(width: 1190, height: 1684)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                (text as NSString).draw(at: CGPoint(x: 90, y: 90),
                                        withAttributes: [.font: UIFont.italicSystemFont(ofSize: 64), .foregroundColor: UIColor.darkGray])
                UIColor.systemBlue.setStroke()
                let sketch = UIBezierPath(rect: CGRect(x: 150, y: 420, width: 890, height: 520))
                sketch.append(UIBezierPath(ovalIn: CGRect(x: 420 + CGFloat(i) * 60, y: 1080, width: 340, height: 340)))
                sketch.lineWidth = 10
                sketch.stroke()
            }
            fileData[key(promapAreaId, path)] = data
            return ProMapPage(number: i + 1, path: path, size: data.count, modifiedAt: "2026-12-24T09:00:00Z", hit: false)
        }
        return ProMapJournal(id: s.id, title: s.title, customerName: s.customer, address: s.address, hiwCustomerNo: s.nr,
                             projectId: s.project, pages: pages)
    }

    func searchPromap(_ query: String) -> ProMapSearchResult {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: JKDate.de) }
        let words = fold(query).split(separator: " ").map(String.init)
        let hits = promapJournals.compactMap { j -> ProMapJournal? in
            let meta = fold([j.title, j.customerName, j.address, j.hiwCustomerNo.map(String.init) ?? ""].joined(separator: "\n"))
            let texts = (Self.promapSamples.first { $0.id == j.id }?.pages ?? []).map(fold)
            guard words.allSatisfy({ w in meta.contains(w) || texts.contains { $0.contains(w) } }) else { return nil }
            let onPage = words.filter { !meta.contains($0) }
            let pages = zip(j.pages, texts).map { p, text in
                ProMapPage(number: p.number, path: p.path, size: p.size, modifiedAt: p.modifiedAt, hit: onPage.contains { text.contains($0) })
            }
            return ProMapJournal(id: j.id, title: j.title, customerName: j.customerName, address: j.address,
                                 hiwCustomerNo: j.hiwCustomerNo, projectId: j.projectId, pages: pages)
        }
        return ProMapSearchResult(journals: hits, complete: true)
    }

    func hidePromap(_ id: String) { promapJournals.removeAll { $0.id == id } }

    func assignPromap(_ id: String, to projectId: String?) {
        if let i = promapJournals.firstIndex(where: { $0.id == id }) { promapJournals[i].projectId = projectId }
    }

    func searchFiles(_ projectId: String, _ query: String) -> FileSearchResult {
        _ = files(projectId, "") // legt beim ersten Mal die Beispieldateien an
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: JKDate.de) }
        let words = fold(query).split(separator: " ")
        let hits = demoFiles.filter { $0.key.hasPrefix(projectId + "|") }.flatMap(\.value)
            .filter { f in words.allSatisfy { fold(f.name).contains($0) } }
            .sorted { ($0.isFolder ? 0 : 1, $0.path) < ($1.isFolder ? 0 : 1, $1.path) }
        return FileSearchResult(files: hits, complete: true)
    }

    // MARK: Sicherheit (Demo)

    var twoFactorStatus = TwoFactorStatus(own: false, staff: false, required: false, recoveryCodesLeft: 0,
                                          admins: [TwoFactorStatus.Admin(id: "u-me", displayName: "Du (Demo)", enabled: false)])
    /// Adresse aus dem Bereich für Beispiele (RFC 5737)
    var blockedAddresses: [BlockedAddress] = {
        let f = ISO8601DateFormatter()
        return [BlockedAddress(address: "203.0.113.7", reason: "10 falsche Anmeldungen, zuletzt „admin“",
                               blockedAt: f.string(from: Date().addingTimeInterval(-3600)),
                               until: f.string(from: Date().addingTimeInterval(23 * 3600)))]
    }()

    static func twoFactorSetup(_ entry: TwoFactorEntry) -> TwoFactorSetup {
        let label = entry == .own ? "demo" : "Mitarbeiter"
        return TwoFactorSetup(secret: "JBSWY3DPEHPK3PXP", url: "otpauth://totp/Jokesch%20Demo:\(label)?secret=JBSWY3DPEHPK3PXP&issuer=Jokesch%20Demo")
    }

    func confirmTwoFactor(_ entry: TwoFactorEntry, _ code: String) throws -> [String] {
        guard code.filter(\.isNumber).count == 6 else { throw APIError.http(400, "Der Code stimmt nicht. Bitte den aktuellen Code aus der Authenticator-App eingeben.") }
        if entry == .staff { twoFactorStatus.staff = true; return [] }
        twoFactorStatus.own = true
        twoFactorStatus.admins[0].enabled = true
        twoFactorStatus.recoveryCodesLeft = 8
        return (1...8).map { "demo\($0)-beispiel" }
    }

    func setCodeRequired(_ required: Bool) throws -> TwoFactorStatus {
        if required && !twoFactorStatus.ready { throw APIError.http(409, "Erst müssen alle Admins ihren Eintrag einrichten.") }
        twoFactorStatus.required = required
        return twoFactorStatus
    }

    func resetTwoFactor(_ userId: String) -> TwoFactorStatus {
        if let i = twoFactorStatus.admins.firstIndex(where: { $0.id == userId }) { twoFactorStatus.admins[i].enabled = false }
        return twoFactorStatus
    }

    /// Erfundene Fotos und PDFs, damit die Vorschaubilder in den Ordnern zu sehen sind
    private func addSampleFiles(_ projectId: String) {
        let daten = projectId == datenAreaId
        if daten { createFolder(projectId, "Vorlagen/Briefe") }
        for (i, s) in [("sofa.fill", UIColor.systemTeal), ("tv.fill", .systemIndigo), ("hifispeaker.fill", .systemOrange)].enumerated() {
            let size = CGSize(width: 1200, height: 900)
            let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.8) { ctx in
                s.1.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIImage(systemName: s.0)?.withTintColor(.white).draw(in: CGRect(x: 350, y: 250, width: 500, height: 400))
            }
            _ = saveFile(projectId, "\(daten ? "Schulungen" : "Fotos")/Foto 2026-12-1\(i) 09.3\(i).12.jpg", data)
        }
        for (path, title) in daten
            ? [("Vorlagen/Angebot Vorlage.pdf", "Angebot"), ("Vorlagen/Briefe/Anschreiben Vorlage.pdf", "Anschreiben"), ("Preislisten/Preisliste Beispiel.pdf", "Preisliste")]
            : [("Dokumente/Angebot Beispiel.pdf", "Angebot"), ("Pläne/Grundriss Beispiel.pdf", "Grundriss EG")] {
            let page = CGRect(x: 0, y: 0, width: 595, height: 842)
            let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
                ctx.beginPage()
                (title as NSString).draw(at: CGPoint(x: 50, y: 50), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 60)])
                UIColor.darkGray.setStroke()
                for y in stride(from: 160.0, to: 700.0, by: 60.0) { UIBezierPath(rect: CGRect(x: 50, y: y, width: 480, height: 36)).stroke() }
            }
            _ = saveFile(projectId, path, data)
        }
    }

    func saveFile(_ projectId: String, _ path: String, _ data: Data) -> ProjectFile {
        let dir = (path as NSString).deletingLastPathComponent
        let f = ProjectFile(name: (path as NSString).lastPathComponent, path: path, isFolder: false, size: data.count, modifiedAt: now())
        demoFiles[key(projectId, dir), default: []].removeAll { $0.path == path }
        demoFiles[key(projectId, dir), default: []].append(f)
        fileData[key(projectId, path)] = data
        // bearbeitetes Demo-Foto: in der Fotoreihe ersetzen
        if let i = photos[projectId]?.firstIndex(where: { $0.id == path }), let old = photos[projectId]?[i] {
            photos[projectId]?[i] = ProjectPhoto(id: old.id, data: data, uploadedBy: old.uploadedBy, createdAt: old.createdAt)
        }
        return f
    }

    func createFolder(_ projectId: String, _ path: String) {
        let dir = (path as NSString).deletingLastPathComponent
        demoFiles[key(projectId, dir), default: []].append(
            ProjectFile(name: (path as NSString).lastPathComponent, path: path, isFolder: true, size: 0, modifiedAt: now()))
    }

    func deleteFile(_ projectId: String, _ path: String) {
        let dir = (path as NSString).deletingLastPathComponent
        demoFiles[key(projectId, dir)]?.removeAll { $0.path == path }
        fileData[key(projectId, path)] = nil
    }

    func createShare(_ s: NewShare, _ projectId: String) -> ProjectShare {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        let expires = s.expiresInDays.map { ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double($0) * 86400)) }
        let share = ProjectShare(id: UUID().uuidString, token: token, folder: s.folder, expiresAt: expires, createdAt: now(),
                                 hasPassword: !(s.password ?? "").isEmpty, url: "https://app.jokesch.net/s/\(token)")
        shares[projectId, default: []].insert(share, at: 0)
        return share
    }

    func createUser(_ u: NewUser) -> AppUser {
        let user = AppUser(id: UUID().uuidString, username: u.username, displayName: u.displayName, email: u.email,
                           role: u.role, active: true)
        users.append(user)
        return applyRole(users.count - 1, from: .mitarbeiter)
    }

    /// Demo: ein Kollege antwortet, damit man die Markierung für neue Nachrichten sieht.
    func simulateReply(in chatId: String) {
        let colleagues = users.filter { $0.id != me.id }
        guard let who = colleagues.randomElement() else { return }
        let texts = ["Alles klar, danke! 👍", "Passt, ich kümmere mich drum.", "Gut zu wissen, sehe ich mir gleich an.",
                     "Super, danke für die Info!", "Okay, ich melde mich später dazu."]
        messages.append(ChatMessage(id: UUID().uuidString, chatId: chatId, userId: who.id, userName: who.displayName,
                                    body: texts.randomElement()!, createdAt: Date()))
        refreshChatPreviews()
    }

    func toggleReaction(_ emoji: String, on messageId: String) -> ChatMessage? {
        guard let i = messages.firstIndex(where: { $0.id == messageId }) else { return nil }
        var names = messages[i].reactions[emoji, default: []]
        if let j = names.firstIndex(of: me.displayName) { names.remove(at: j) } else { names.append(me.displayName) }
        messages[i].reactions[emoji] = names.isEmpty ? nil : names
        return messages[i]
    }

    func createCustomer(_ n: NewCustomer) -> Customer {
        let c = Customer(id: UUID().uuidString, name: n.name, phone: n.phone, address: n.address, zip: n.zip, city: n.city)
        customers.append(c)
        return c
    }

    func createProject(_ p: NewProject) -> Project {
        let customer = customers.first { $0.id == p.customerId }
        let project = Project(id: UUID().uuidString, customerId: p.customerId, customerName: customer?.name ?? "", name: p.name,
                              description: p.description, status: "aktiv", allMembers: p.allMembers,
                              folder: "Demo/\(p.name)", createdBy: me.id,
                              memberIds: Array(Set(p.memberIds + [me.id])), contacts: p.contacts, canArchive: true)
        projects.insert(project, at: 0)
        lastRead["chat-\(project.id)"] = Date()
        chats.append(ChatThread(id: "chat-\(project.id)", title: "\(project.customerName) – \(project.name)", projectId: project.id))
        return project
    }

    func setArchived(_ archived: Bool, project id: String) -> Project {
        let i = projects.firstIndex { $0.id == id }!
        projects[i].archived = archived
        if archived { promapJournals.removeAll { $0.projectId == id } }
        return projects[i]
    }

    func searchEvents(_ query: String) -> [CalendarEvent] {
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: JKDate.de).replacingOccurrences(of: "ß", with: "ss")
        }
        let words = fold(query).split(separator: " ")
        let hits = events.filter { e in
            let text = fold([e.title, e.location, e.description, e.projectName, e.createdBy].compactMap { $0 }.joined(separator: "\n"))
            return words.allSatisfy { text.contains($0) }
        }.sorted { $0.start < $1.start }
        let now = Date()
        return hits.filter { $0.end > now } + hits.filter { $0.end <= now }.reversed()
    }

    func updateMembers(_ id: String, _ m: MemberUpdate) -> Project {
        let i = projects.firstIndex { $0.id == id }!
        projects[i].allMembers = m.allMembers
        projects[i].memberIds = Array(Set(m.memberIds + [me.id]))
        return projects[i]
    }

    func updateContacts(_ id: String, _ contacts: [ProjectContact]) -> Project {
        let i = projects.firstIndex { $0.id == id }!
        projects[i].contacts = contacts
        return projects[i]
    }

    func updateUser(_ id: String, _ u: UserUpdate) -> AppUser {
        let i = users.firstIndex { $0.id == id }!
        if let r = u.role, r != users[i].role {
            let old = users[i].role
            users[i].role = r
            _ = applyRole(i, from: old)
        }
        if let a = u.active { users[i].active = a }
        if let e = u.email { users[i].email = e.isEmpty ? nil : e }
        if let v = u.canSeeAllProjects { users[i].canSeeAllProjects = v }
        if let v = u.canManageProjects { users[i].canManageProjects = v }
        if let v = u.canEditCalendar { users[i].canEditCalendar = v }
        if let v = u.canManageUsers { users[i].canManageUsers = v }
        if let v = u.canViewOvertime { users[i].canViewOvertime = v }
        if let v = u.canApproveOvertime { users[i].canApproveOvertime = v }
        if let v = u.canBookTimeOff { users[i].canBookTimeOff = v }
        if let v = u.canApproveLeave { users[i].canApproveLeave = v }
        if let v = u.canManageLeave { users[i].canManageLeave = v }
        if let v = u.notifyOvertime { users[i].notifyOvertime = v }
        return users[i]
    }

    /// Wie auf dem Server: Mit Werkstattleiter und Buchhaltung gehen die Rechte der Rolle an, beim Verlassen alle aus.
    private func applyRole(_ i: Int, from old: Role) -> AppUser {
        if old == .werkstattleiter || old == .buchhaltung {
            for right: WritableKeyPath<AppUser, Bool?> in [
                \.canSeeAllProjects, \.canManageProjects, \.canEditCalendar, \.canManageUsers, \.canViewOvertime,
                \.canApproveOvertime, \.canBookTimeOff, \.canApproveLeave, \.canManageLeave, \.notifyOvertime,
            ] { users[i][keyPath: right] = false }
        }
        let rights: [WritableKeyPath<AppUser, Bool?>] = switch users[i].role {
        case .werkstattleiter: [\.canSeeAllProjects, \.canManageProjects, \.canEditCalendar, \.canManageUsers,
                                \.canViewOvertime, \.canApproveOvertime, \.canBookTimeOff]
        case .buchhaltung: [\.canViewOvertime, \.canBookTimeOff, \.canManageLeave]
        default: []
        }
        for right in rights { users[i][keyPath: right] = true }
        return users[i]
    }

    private func refreshChatPreviews() {
        for i in chats.indices {
            let last = messages.filter { $0.chatId == chats[i].id }.max { $0.createdAt < $1.createdAt }
            chats[i].lastMessage = last.map { m in
                let text = !m.body.isEmpty ? m.body
                    : m.location != nil ? "📍 Standort"
                    : m.attachments.first?.kind == .image ? "📷 Foto" : "📎 Datei"
                return "\(m.userName.components(separatedBy: " ").first ?? ""): \(text)"
            }
            chats[i].lastDate = last?.createdAt
            let readUntil = lastRead[chats[i].id] ?? .distantPast
            chats[i].unreadCount = messages.filter {
                $0.chatId == chats[i].id && $0.userId != me.id && $0.createdAt > readUntil
            }.count
        }
    }

    // MARK: Kalender (Demo)

    /// Erfundene HIW-Farben für die Demo
    let hiwCategories = [
        HiwCategory(nr: 1, name: "Montage", color: "#0080FF"), HiwCategory(nr: 2, name: "Werkstatt", color: "#FF00FF"),
        HiwCategory(nr: 3, name: "Service", color: "#FF8040"), HiwCategory(nr: 4, name: "Büro", color: "#00C060"),
    ]

    func setHiwColor(of userId: String, to nr: Int?) -> AppUser {
        let i = users.firstIndex { $0.id == userId }!
        let cat = hiwCategories.first { $0.nr == nr }
        users[i].hiwKategorie = cat?.nr
        users[i].hiwKategorieName = cat?.name
        users[i].hiwKategorieFarbe = cat?.color
        return users[i]
    }

    /// Wie der Server: Farbe wählen, „[Name] “ vor den Titel
    private func event(_ id: String, _ e: EventInput, keepCategory: Int? = nil) -> CalendarEvent {
        let start = ISODate.parse(e.start) ?? ISODate.parseDay(e.start) ?? Date()
        let end = ISODate.parse(e.end) ?? ISODate.parseDay(e.end) ?? start
        let nr: Int? = e.hiwKategorie ?? keepCategory
        let cat = hiwCategories.first { $0.nr == nr }
        let title = e.hiwKategorie == nil ? e.title : HiwCategory.title(e.title, with: cat)
        var ev = CalendarEvent(id: id, title: title, start: start, end: end, allDay: e.allDay, location: e.location,
                               description: e.description, attendees: [me.displayName], createdBy: me.displayName)
        ev.hiwKategorie = cat?.nr
        ev.color = cat?.color
        return ev
    }

    func addEvent(_ e: EventInput) -> CalendarEvent {
        var input = e
        if input.hiwKategorie == nil { input.hiwKategorie = .some(me.hiwKategorie) }
        let new = event(UUID().uuidString, input)
        events.append(new)
        return new
    }

    func updateEvent(_ id: String, _ e: EventInput) -> CalendarEvent {
        var updated = event(id, e, keepCategory: events.first { $0.id == id }?.hiwKategorie)
        if let i = events.firstIndex(where: { $0.id == id }) {
            updated.projectName = events[i].projectName
            updated.attendees = events[i].attendees
            events[i] = updated
        }
        return updated
    }

    // MARK: Überstunden (erfunden, gleiche Regeln wie auf dem Server)

    lazy var overtimeEntries: [OvertimeEntry] = {
        @MainActor func entry(_ user: String, _ kind: OvertimeKind, _ dayOffset: Int, _ minutes: Int, _ status: OvertimeStatus,
                   customer: String? = nil, nr: Int? = nil, note: String? = nil, by: String? = nil, reason: String? = nil) -> OvertimeEntry {
            let day = Calendar.current.date(byAdding: .day, value: dayOffset, to: Date()) ?? Date()
            return OvertimeEntry(id: UUID().uuidString, userId: user, userName: userName(user), kind: kind, date: ISODate.day(day),
                                 minutes: minutes, customerName: customer, hiwKundnr: nr, note: note, status: status,
                                 createdById: by ?? user, createdByName: userName(by ?? user),
                                 decidedByName: status == .offen ? nil : userName("u-max"), rejectReason: reason, version: 1)
        }
        return [
            entry("u-me", .anfangsstand, -30, 720, .freigegeben, by: "u-max"),
            entry("u-me", .freizeit, -6, 240, .freigegeben, by: "u-max"),
            entry("u-me", .ueberstunden, -5, 240, .abgelehnt, reason: "Bitte Kunde ergänzen"),
            entry("u-me", .ueberstunden, -3, 90, .freigegeben, customer: "Musterbau GmbH", nr: 11502, note: "Netzwerkschrank verkabelt"),
            entry("u-me", .ueberstunden, -1, 150, .offen, customer: "Familie Beispiel", nr: 10234, note: "TV-Lift montiert"),
            entry("u-tim", .anfangsstand, -30, 990, .freigegeben, by: "u-max"),
            entry("u-tim", .ueberstunden, -1, 60, .offen),
            entry("u-lena", .anfangsstand, -30, 480, .freigegeben, by: "u-max"),
            entry("u-lena", .ueberstunden, -2, 120, .offen, note: "Lager aufgeräumt"),
            entry("u-sara", .anfangsstand, -30, 300, .freigegeben, by: "u-max"),
            entry("u-sara", .ueberstunden, -4, 45, .freigegeben, customer: "Erika Mustermann", nr: 10871, note: "Fernbedienung erklärt"),
        ]
    }()

    private func userName(_ id: String) -> String { users.first { $0.id == id }?.displayName ?? "" }

    var overtimePending: OvertimePending {
        OvertimePending(canView: true, canApprove: true, canBook: true, count: overtimeEntries.filter { $0.status == .offen }.count)
    }

    var overtimeRequests: OvertimeRequests {
        OvertimeRequests(open: overtimeEntries.filter { $0.status == .offen }.sorted { $0.date < $1.date },
                         decided: overtimeEntries.filter { $0.status != .offen && !$0.isBooking }.sorted { $0.date > $1.date })
    }

    private func account(_ userId: String) -> OvertimeAccount {
        let mine = overtimeEntries.filter { $0.userId == userId }
        func open(_ kind: OvertimeKind) -> Int { mine.filter { $0.status == .offen && $0.kind == kind }.reduce(0) { $0 + $1.minutes } }
        return OvertimeAccount(userId: userId, userName: userName(userId),
                               balance: mine.filter { $0.status == .freigegeben }.reduce(0) { $0 + $1.signedMinutes },
                               openOvertime: open(.ueberstunden), openTimeOff: open(.freizeit))
    }

    var overtimeAccounts: [OvertimeAccount] { users.map { account($0.id) }.sorted { $0.balance > $1.balance } }

    func overtime(of userId: String) -> OvertimeOverview {
        OvertimeOverview(account: account(userId), entries: overtimeEntries.filter { $0.userId == userId }.sorted { $0.date > $1.date })
    }

    private func requireBalance(_ userId: String, _ minutes: Int) throws {
        let balance = account(userId).balance
        if minutes > balance {
            throw APIError.http(409, "So viel ist nicht auf dem Stundenkonto. Aktueller Stand: \(OvertimeText.duration(balance))")
        }
    }

    func saveOvertime(_ input: OvertimeInput, id: String?) throws {
        if input.kind == .freizeit { try requireBalance(me.id, input.minutes) }
        let old = id.flatMap { id in overtimeEntries.first { $0.id == id } }
        overtimeEntries.removeAll { $0.id == old?.id }
        overtimeEntries.append(OvertimeEntry(id: old?.id ?? UUID().uuidString, userId: me.id, userName: me.displayName, kind: input.kind,
                                             date: input.date, minutes: input.minutes, customerName: input.customerName,
                                             hiwKundnr: input.hiwKundnr, note: input.note, status: .offen, createdById: me.id,
                                             createdByName: me.displayName, version: (old?.version ?? 0) + 1))
    }

    func decideOvertime(_ id: String, _ d: OvertimeDecision) throws {
        guard let i = overtimeEntries.firstIndex(where: { $0.id == id }) else { return }
        let e = overtimeEntries[i]
        if d.status == .freigegeben, e.kind == .freizeit { try requireBalance(e.userId, e.minutes) }
        overtimeEntries[i].status = d.status
        overtimeEntries[i].rejectReason = d.reason
        overtimeEntries[i].decidedByName = me.displayName
        overtimeEntries[i].version += 1
    }

    func bookTimeOff(_ b: TimeOffBooking) throws {
        try requireBalance(b.userId, b.minutes)
        book(b.userId, .freizeit, b.date, b.minutes, note: b.note)
    }

    func setOvertimeStart(_ minutes: Int, for userId: String) {
        overtimeEntries.removeAll { $0.userId == userId && $0.kind == .anfangsstand }
        book(userId, .anfangsstand, ISODate.day(Date()), minutes, note: nil)
    }

    /// Genehmigter Überstundenabbau aus „Urlaub“
    func bookLeave(_ requestId: String, _ userId: String, _ date: String, _ minutes: Int) {
        book(userId, .freizeit, date, minutes, note: "Antrag unter „Urlaub“")
        overtimeEntries[overtimeEntries.count - 1].leaveRequestId = requestId
    }

    private func book(_ userId: String, _ kind: OvertimeKind, _ date: String, _ minutes: Int, note: String?) {
        // „demo-buero“: auch auf dem eigenen Konto als Buchung des Büros erkennbar
        overtimeEntries.append(OvertimeEntry(id: UUID().uuidString, userId: userId, userName: userName(userId), kind: kind, date: date,
                                             minutes: minutes, note: note, status: .freigegeben, createdById: "demo-buero",
                                             createdByName: me.displayName, decidedByName: me.displayName, version: 1))
    }

    // MARK: HIW-Kunden (erfunden)

    let demoHiwCustomers = [
        HiwCustomer(kundnr: 10234, name: "Familie Beispiel", strasse: "Musterallee 12", plz: "40212", ort: "Düsseldorf",
                    telefon: "0211 5550123", stufe: .silber),
        HiwCustomer(kundnr: 10871, name: "Erika Mustermann", strasse: "Am Beispielweg 3", plz: "40489", ort: "Düsseldorf",
                    mobil: "0170 5550199", email: "erika@example.com", stufe: .bronze),
        HiwCustomer(kundnr: 11502, name: "Max Muster", firma: "Musterbau GmbH", strasse: "Industriestraße 40", plz: "41460",
                    ort: "Neuss", telefon: "02131 555010", stufe: .gold),
        HiwCustomer(kundnr: 12019, name: "Jonas Muster", strasse: "Kirchplatz 7", plz: "40593", ort: "Düsseldorf",
                    mobil: "0170 5550144"),
    ]

    /// Kundenseite im Demo: Straße und Hausnummer aus der Adresse getrennt
    func hiwCustomer(_ kundnr: Int) throws -> HiwCustomerDetail {
        guard let c = demoHiwCustomers.first(where: { $0.kundnr == kundnr }) else { throw APIError.http(404, "Diesen Kunden gibt es in HIW nicht.") }
        var street = c.strasse
        var number: String?
        if let s = c.strasse, let r = s.range(of: #"\s\d+\s?[a-zA-Z]?$"#, options: .regularExpression) {
            street = String(s[..<r.lowerBound])
            number = s[r].trimmingCharacters(in: .whitespaces)
        }
        let parts = c.name.split(separator: " ", maxSplits: 1).map(String.init)
        let person = parts.count == 2 && parts[0] != "Familie"
        return HiwCustomerDetail(kundnr: c.kundnr, name: person ? parts[1] : c.name, vorname: person ? parts[0] : nil, firma: c.firma,
                                 strasse: street, hausnummer: number, plz: c.plz, ort: c.ort,
                                 telefon1: c.telefon, telefon2: c.kundnr == 11502 ? "02131 555011" : nil, mobil: c.mobil, email: c.email, stufe: c.stufe)
    }

    /// Erfundene Kartei: Fernseher, Soundbar, Montage …
    func hiwKartei(_ kundnr: Int) -> HiwKarteiPage {
        let all: [Int: [(String?, String, String, Double)]] = [
            10234: [("LG", "OLED-Fernseher 65 Zoll", "2026-11-28", 1), ("Vogel's", "TV-Wandhalterung schwenkbar", "2026-11-28", 1),
                    (nil, "Montage und Einrichtung (Std.)", "2026-11-28", 2.5), ("Sonos", "Soundbar Arc", "2026-11-28", 1),
                    ("Sonos", "Subwoofer Sub Mini", "2026-12-03", 1), ("Hama", "HDMI-Kabel 3 m", "2025-06-14", 2),
                    ("Hama", "HDMI-Kabel 3 m (Rückgabe)", "2025-06-20", -1), ("Denon", "AV-Receiver 7.2", "2024-03-09", 1),
                    (nil, "Lautsprecherkabel je Meter", "2024-03-09", 18), ("Canton", "Standlautsprecher Paar", "2024-03-09", 1)],
            10871: [("Samsung", "QLED-Fernseher 55 Zoll", "2026-09-02", 1), ("One For All", "Universalfernbedienung", "2026-09-02", 1),
                    (nil, "Senderliste eingerichtet", "2026-09-05", 1), ("Philips", "Hue Lightstrip 2 m", "2023-12-18", 2)],
            11502: [("Ubiquiti", "WLAN-Access-Point", "2026-10-21", 4), ("Ubiquiti", "Switch 24 Port", "2026-10-21", 1),
                    (nil, "Netzwerkschrank verkabelt (Std.)", "2026-10-22", 6), ("Samsung", "Display 75 Zoll Besprechung", "2025-02-11", 2)],
        ]
        let items = (all[kundnr] ?? [])
            .map { HiwKarteiItem(datum: $0.2, fabrikat: $0.0, bezeichnung: $0.1, menge: $0.3, art: "R") }
            .sorted { ($0.datum ?? "") > ($1.datum ?? "") }
        return HiwKarteiPage(items: items, more: false)
    }

    /// Erfundene offene Aufträge, neueste zuerst; einer teilgeliefert, einer sehr alt
    var hiwOrders: [HiwOrder] {
        let all: [(Int, Int, String, [HiwOrder.Item])] = [
            (71240, 10234, "2026-12-15", [.init(pos: 1, fabrikat: "Epson", bezeichnung: "Laser-Beamer 4K", menge: 1, bestellt: 1),
                                          .init(pos: 2, fabrikat: "Screenline", bezeichnung: "Deckenleinwand 240 cm", menge: 1, bestellt: 1),
                                          .init(pos: 3, bezeichnung: "Montage Heimkino (Std.)", menge: 6.5, bestellt: 8)]),
            (71198, 11502, "2026-12-02", [.init(pos: 4, fabrikat: "Ubiquiti", bezeichnung: "WLAN-Access-Point", menge: 2, bestellt: 6),
                                          .init(pos: 5, fabrikat: "Samsung", bezeichnung: "Display 85 Zoll Besprechung", menge: 1, bestellt: 1)]),
            (70855, 10234, "2026-10-07", [.init(pos: 6, fabrikat: "Sonos", bezeichnung: "Era 300 weiß", menge: 2, bestellt: 2),
                                          .init(pos: 7, fabrikat: "Sonos", bezeichnung: "Wandhalterung Era 300", menge: 2, bestellt: 2),
                                          .init(pos: 8, bezeichnung: "Einrichtung Sonos (Std.)", menge: 1, bestellt: 1)]),
            (61377, 10871, "2021-05-18", [.init(pos: 9, fabrikat: "Philips", bezeichnung: "Hue Bridge", menge: 1, bestellt: 1)]),
        ]
        return all.compactMap { nr, kundnr, datum, items in
            demoHiwCustomers.first { $0.kundnr == kundnr }
                .map { HiwOrder(auftragsnr: nr, datum: datum, kunde: $0, positionen: items) }
        }
    }

    func hiwOrders(matching query: String) -> [HiwOrder] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" }).map(String.init)
        return hiwOrders.filter { o in
            let text = ([String(o.auftragsnr), String(o.kunde.kundnr), o.kunde.name, o.kunde.firma ?? "", o.kunde.address ?? ""]
                        + o.positionen.flatMap { [$0.fabrikat ?? "", $0.bezeichnung] }).joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func hiwCustomers(matching query: String) -> [HiwCustomer] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" }).map(String.init)
        return demoHiwCustomers.filter { c in
            let text = [String(c.kundnr), c.name, c.firma ?? "", c.strasse ?? "", c.ort ?? "", c.plz ?? "",
                        c.telefon ?? "", c.mobil ?? ""].joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}
