import Foundation

/// Beispieldaten für den Demo-Modus. Alles bleibt im Speicher und verschwindet beim Beenden der App.
@MainActor
final class DemoStore {
    static let shared = DemoStore()

    var me: AppUser { Self.demoUser }
    private static let demoUser = AppUser(id: "u-me", username: "demo", displayName: "Du (Demo)",
                     email: "demo@jokesch.de", role: .admin, active: true)

    var users: [AppUser]
    var customers: [Customer]
    var projects: [Project]
    var chats: [ChatThread]
    var messages: [ChatMessage]
    var events: [CalendarEvent]
    var photos: [String: [ProjectPhoto]] = [:]
    /// Zeitpunkt, bis zu dem ein Chat gelesen wurde
    var lastRead: [String: Date] = [:]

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
                    createdBy: "u-me", memberIds: members)
        }
        projects = [
            project("p1", "c-k", "Smart Home und Multiroom", "Basalte-Taster in allen Räumen, Multiroom-Audio in 6 Zonen.", ["u-me", "u-max", "u-lena"]),
            project("p2", "c-b", "Heimkino Untergeschoss", "Dolby-Atmos-Kino 7.2.4 mit Leinwand und Akustikpaneelen.", ["u-me", "u-max", "u-tim"]),
            project("p3", "c-praxis", "Digital Signage Wartezimmer", "Zwei Screens im Wartezimmer, Inhalte zentral gepflegt.", ["u-me", "u-sara"]),
            project("p4", "c-s", "Einbaulautsprecher Wohnbereich", "Unsichtbare Lautsprecher in der Decke, WLAN im ganzen Haus.", [], all: true),
            project("p5", "c-obk", "TV-Lift und Medienmöbel", "Maßgefertigtes Medienmöbel mit TV-Lift.", ["u-me", "u-lena"]),
        ]
        projects[1].contacts = [
            ProjectContact(role: .architekt, name: "Anna Lomann", company: "lomann interior designs", phone: "0211 555 10 20"),
            ProjectContact(role: .elektriker, name: "Jens Schmitz", company: "Elektro Schmitz", phone: "0211 555 30 40"),
        ]
        projects[0].contacts = [ProjectContact(role: .bauleitung, name: "Peter Hoff", company: "RIVV Immobilien")]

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
            let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))!
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        events = [
            CalendarEvent(id: "e1", title: "[Lena Wagner] Szenen programmieren", start: at(1, 9), end: at(1, 12), location: "Haus K",
                          projectName: "Smart Home und Multiroom", attendees: ["Du (Demo)", "Lena Wagner"]),
            CalendarEvent(id: "e2", title: "[Max Keller] Beamer kalibrieren", start: at(2, 10), end: at(2, 13), location: "Villa B",
                          description: "Kunde: Familie Beispiel, Musterallee 12, 40212 Düsseldorf, Tel. 0211/5550123",
                          projectName: "Heimkino Untergeschoss", attendees: ["Max Keller"]),
            CalendarEvent(id: "e3", title: "Beratung Showroom", start: at(0, 15), end: at(0, 16), location: "Showroom Oberkassel",
                          projectName: nil, attendees: ["Du (Demo)"]),
            CalendarEvent(id: "e4", title: "[Tim Becker] Screens montieren", start: at(3, 8), end: at(3, 11), location: "Praxis am Rhein",
                          projectName: "Digital Signage Wartezimmer", attendees: ["Sara Yilmaz", "Tim Becker"]),
            CalendarEvent(id: "e5", title: "Weihnachtsfeier", start: at(2, 18), end: at(2, 23), location: "Büro",
                          projectName: nil, attendees: ["Alle"]),
            CalendarEvent(id: "e6", title: "[Max Keller] Kabel einziehen", start: at(0, 8), end: at(0, 12), location: "Villa B",
                          projectName: "Heimkino Untergeschoss", attendees: ["Max Keller"]),
            CalendarEvent(id: "e7", title: "[Sara Yilmaz] Urlaub", start: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!,
                          end: cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: now))!, allDay: true),
        ]
        // Beispiele für Termine, die aus HIW kommen
        for id in ["e2", "e4", "e6"] { if let i = events.firstIndex(where: { $0.id == id }) { events[i].origin = "hiw" } }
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
            demoFiles[key(projectId, "")] = ["Fotos", "Dokumente", "Pläne", "Kunde"].map {
                ProjectFile(name: $0, path: $0, isFolder: true, size: 0, modifiedAt: now())
            }
        }
        return demoFiles[key(projectId, path), default: []]
            .sorted { ($0.isFolder ? 0 : 1, $0.name) < ($1.isFolder ? 0 : 1, $1.name) }
    }

    func saveFile(_ projectId: String, _ path: String, _ data: Data) -> ProjectFile {
        let dir = (path as NSString).deletingLastPathComponent
        let f = ProjectFile(name: (path as NSString).lastPathComponent, path: path, isFolder: false, size: data.count, modifiedAt: now())
        demoFiles[key(projectId, dir), default: []].removeAll { $0.path == path }
        demoFiles[key(projectId, dir), default: []].append(f)
        fileData[key(projectId, path)] = data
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
        return user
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
                              memberIds: Array(Set(p.memberIds + [me.id])), contacts: p.contacts)
        projects.insert(project, at: 0)
        lastRead["chat-\(project.id)"] = Date()
        chats.append(ChatThread(id: "chat-\(project.id)", title: "\(project.customerName) – \(project.name)", projectId: project.id))
        return project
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
        if let r = u.role { users[i].role = r }
        if let a = u.active { users[i].active = a }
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

    private func event(_ id: String, _ e: EventInput) -> CalendarEvent {
        let start = ISODate.parse(e.start) ?? ISODate.parseDay(e.start) ?? Date()
        let end = ISODate.parse(e.end) ?? ISODate.parseDay(e.end) ?? start
        return CalendarEvent(id: id, title: e.title, start: start, end: end, allDay: e.allDay, location: e.location,
                             description: e.description, attendees: [me.displayName], createdBy: me.displayName)
    }

    func addEvent(_ e: EventInput) -> CalendarEvent {
        let new = event(UUID().uuidString, e)
        events.append(new)
        return new
    }

    func updateEvent(_ id: String, _ e: EventInput) -> CalendarEvent {
        var updated = event(id, e)
        if let i = events.firstIndex(where: { $0.id == id }) {
            updated.projectName = events[i].projectName
            updated.attendees = events[i].attendees
            events[i] = updated
        }
        return updated
    }

    // MARK: HIW-Kunden (erfunden)

    let demoHiwCustomers = [
        HiwCustomer(kundnr: 10234, name: "Familie Beispiel", strasse: "Musterallee 12", plz: "40212", ort: "Düsseldorf",
                    telefon: "0211 5550123"),
        HiwCustomer(kundnr: 10871, name: "Erika Mustermann", strasse: "Am Beispielweg 3", plz: "40489", ort: "Düsseldorf",
                    mobil: "0170 5550199", email: "erika@example.com"),
        HiwCustomer(kundnr: 11502, name: "Max Muster", firma: "Musterbau GmbH", strasse: "Industriestraße 40", plz: "41460",
                    ort: "Neuss", telefon: "02131 555010"),
    ]

    func hiwCustomers(matching query: String) -> [HiwCustomer] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return demoHiwCustomers.filter { c in
            let text = [String(c.kundnr), c.name, c.firma ?? "", c.ort ?? "", c.plz ?? ""].joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}
