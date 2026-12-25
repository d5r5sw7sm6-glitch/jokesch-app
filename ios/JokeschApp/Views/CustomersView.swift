import SwiftUI

/// Reiter „Kunden“: Kunden aus HIW suchen und ansehen (Kontakt und Kartei). Die App liest nur, geändert wird in HIW.
struct CustomersView: View {
    @Environment(APIClient.self) private var api
    @State private var query = ""
    @State private var results: [HiwCustomer] = []
    @State private var searching = false
    @State private var error: String?
    @State private var recent: [HiwCustomer] = []
    /// Mac: rechts gezeigter Kunde
    @State private var selected: HiwCustomer?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        if JKPlatform.isMac { macBody } else { phoneBody }
    }

    private var phoneBody: some View {
        NavigationStack {
            List {
                Section { searchField }
                    .listRowBackground(Color.jkSurface)
                if trimmed.count < 2 {
                    if !recent.isEmpty {
                        Section {
                            ForEach(recent) { c in
                                NavigationLink(value: c) { CustomerRow(customer: c) }
                            }
                        } header: {
                            Text("Zuletzt angesehen").font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                    Section {
                        Text("Name, Firma, Straße, Ort, PLZ, Telefon oder Kundennummer eingeben. Mehrere Wörter grenzen ein, z. B. „Müller Linden“.")
                            .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                    } footer: {
                        Text("Aus HIW, nur lesen. Geändert wird weiter in HIW.").font(JKFont.light(13))
                    }
                    .listRowBackground(Color.clear)
                } else {
                    if let error {
                        Text(error).font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                    } else if results.isEmpty && !searching {
                        Text("Kein Kunde gefunden. Name, Straße, Ort oder Telefon versuchen.")
                            .font(JKFont.light(14)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear)
                    }
                    if !results.isEmpty {
                        Section {
                            ForEach(results.prefix(300)) { c in
                                NavigationLink(value: c) { CustomerRow(customer: c) }
                            }
                        } header: {
                            Text(results.count > 300 ? "Über 300 Treffer" : "\(results.count) Treffer")
                                .font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
                        } footer: {
                            if results.count > 300 {
                                Text("Es gibt noch mehr Treffer. Bitte genauer suchen, z. B. mit Vorname, Straße oder Ort.")
                                    .font(JKFont.light(13))
                            }
                        }
                        .listRowBackground(Color.jkSurface)
                    }
                }
            }
            .overlay { if searching && results.isEmpty { ProgressView() } }
            .font(JKFont.regular(16))
            .jkReadableWidth()
            .jkScreen()
            .navigationTitle("Kunden")
            .navigationBarTitleDisplayMode(.large)
            .scrollDismissesKeyboard(.immediately)
            .navigationDestination(for: HiwCustomer.self) { c in
                CustomerDetailView(customer: c) { recent = RecentCustomers.load() }
            }
            .jkLogoToolbar()
            .task(id: query) { await search() }
            .onAppear { recent = RecentCustomers.load() }
            .task { await refreshTiers() }
        }
    }

    private var macBody: some View {
        let list = trimmed.count < 2 ? recent : Array(results.prefix(300))
        return HStack(spacing: 0) {
            MacListColumn(title: "Kunden", prompt: "Name, Straße, Ort oder Telefon", search: $query) {
                if searching { ProgressView().controlSize(.small) }
            } extra: {
                EmptyView()
            } rows: {
                Text(macHint).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted)
                    .padding(.horizontal, JKMac.pt(10)).padding(.bottom, JKMac.pt(4))
                ForEach(list) { c in
                    MacListRow(title: c.name, subtitle: c.firma ?? c.address ?? "Kunden-Nr. \(String(c.kundnr))",
                               selected: c.kundnr == selected?.kundnr) { selected = c } leading: {
                        CustomerAvatar(name: c.name, tier: c.stufe, size: JKMac.pt(34))
                    }
                }
            }
            Group {
                if let selected {
                    NavigationStack { CustomerDetailView(customer: selected) { keepRecentOrder() } }
                        .id(selected.kundnr)
                } else {
                    ContentUnavailableView("Kein Kunde ausgewählt", systemImage: AppTab.kunden.icon,
                                           description: Text("Suche links nach einem Kunden."))
                        .jkScreen()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Color.jkBlue)
        .task(id: query) { await search() }
        .onAppear { recent = RecentCustomers.load() }
        .task { await refreshTiers() }
    }

    private var macHint: String {
        if trimmed.count < 2 { return recent.isEmpty ? "Oben nach einem Kunden aus HIW suchen. Mehrere Wörter grenzen ein." : "Zuletzt angesehen" }
        if let error { return error }
        if results.isEmpty { return searching ? "Wird gesucht …" : "Kein Kunde gefunden. Name, Straße, Ort oder Telefon versuchen." }
        return results.count > 300 ? "Über 300 Treffer, bitte genauer suchen" : "\(results.count) Treffer"
    }

    /// Mac: Die Liste steht daneben und soll beim Anklicken nicht umspringen
    private func keepRecentOrder() {
        let fresh = RecentCustomers.load()
        if Set(fresh.map(\.kundnr)) != Set(recent.map(\.kundnr)) { recent = fresh; return }
        recent = recent.map { old in fresh.first { $0.kundnr == old.kundnr } ?? old }
    }

    /// Eigenes Suchfeld in der Liste: Mit `.searchable` war beim ersten Öffnen entweder das Feld verborgen oder der Titel klein
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.jkMuted)
            TextField("Name, Straße, Ort oder Telefon", text: $query)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.jkMuted) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Suche löschen")
            }
        }
    }

    /// Stufen der gemerkten Kunden auffrischen (ohne Verbindung bleiben die gespeicherten)
    private func refreshTiers() async {
        let list = RecentCustomers.load()
        guard let tiers = try? await api.hiwTiers(list.map(\.kundnr)) else { return }
        RecentCustomers.update(tiers)
        recent = RecentCustomers.load()
    }

    private func search() async {
        let q = trimmed
        guard q.count >= 2 else { results = []; error = nil; return }
        // kurz warten, bis das Tippen pausiert
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await api.hiwCustomers(matching: q)
            guard !Task.isCancelled else { return }
            results = found
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            results = []
            self.error = error.localizedDescription
        }
    }
}

/// Zeile in der Kundensuche: Kürzel, Name, Firma, Anschrift, Kundennummer
struct CustomerRow: View {
    let customer: HiwCustomer

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CustomerAvatar(name: customer.name, tier: customer.stufe)
            VStack(alignment: .leading, spacing: 2) {
                Text(customer.name).font(JKFont.medium(16)).foregroundStyle(Color.jkText)
                if let firma = customer.firma { Text(firma).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
                if let address = customer.address { Text(address).font(JKFont.light(14)).foregroundStyle(Color.jkMuted) }
            }
            Spacer(minLength: 4)
            Text(verbatim: String(customer.kundnr)).font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
        }
        .padding(.vertical, 2)
    }
}

/// Rundes Kürzel vor dem Kunden: golden, silbern oder bronzen je nach Stufe, sonst mit blauem Ring
struct CustomerAvatar: View {
    let name: String
    let tier: HiwTier?
    var size: CGFloat = 42

    var body: some View {
        Text(initials)
            // feste Größe, damit das Kürzel auch bei großer Schrift in den Kreis passt
            .font(.custom("Poppins-SemiBold", fixedSize: size * 0.35))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(fill, in: Circle())
            .overlay(Circle().strokeBorder(ring, lineWidth: 2))
            .accessibilityLabel(tier?.title ?? "")
            .accessibilityHidden(tier == nil)
    }

    // Die Metallfarben sind hell und dunkel gleich, die Schrift darauf ist immer dunkel
    private var ink: Color {
        switch tier {
        case .gold: Color(hex: 0x3D2A00)
        case .silber: Color(hex: 0x20262C)
        case .bronze: Color(hex: 0x2B1300)
        case nil: .jkBlue
        }
    }
    private var ring: Color {
        switch tier {
        case .gold: Color(hex: 0xA87708)
        case .silber: Color(hex: 0x7C858F)
        case .bronze: Color(hex: 0x8A4D1E)
        case nil: .jkBlue
        }
    }
    private var fill: LinearGradient {
        let colors: [Color] = switch tier {
        case .gold: [0xFBE79A, 0xE2B530, 0xC8941A, 0xF0CF62].map { Color(hex: $0) }
        case .silber: [0xFAFBFC, 0xC6CCD3, 0xA9B1BA, 0xE3E7EB].map { Color(hex: $0) }
        case .bronze: [0xF2C59C, 0xCF8D56, 0xBB7740, 0xE3AA79].map { Color(hex: $0) }
        case nil: Array(repeating: Color.jkBlue.opacity(0.14), count: 4)
        }
        return LinearGradient(stops: zip(colors, [0, 0.45, 0.7, 1]).map { Gradient.Stop(color: $0, location: $1) },
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var initials: String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true && $0 != "Familie" }
        let letters = words.count >= 2 ? [words.first!, words.last!].compactMap(\.first) : words.first.map { Array($0.prefix(2)) } ?? []
        return String(letters).uppercased()
    }
}

/// Zuletzt angesehene Kunden, nur auf diesem iPhone und nur bis zum Abmelden
enum RecentCustomers {
    private static let key = "kunden.zuletzt"

    static func load() -> [HiwCustomer] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([HiwCustomer].self, from: data)) ?? []
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    static func add(_ c: HiwCustomer) {
        save([c] + load().filter { $0.kundnr != c.kundnr })
    }

    /// Stufen übernehmen, Reihenfolge bleibt
    static func update(_ tiers: [HiwCustomerTier]) {
        save(load().map { c in
            guard let t = tiers.first(where: { $0.kundnr == c.kundnr }) else { return c }
            var c = c
            c.stufe = t.stufe
            return c
        })
    }

    private static func save(_ list: [HiwCustomer]) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(8))) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// Kundenseite: Knöpfe zum Anrufen, Schreiben, Navigieren; Kontaktdaten; Kartei nach Jahren.
struct CustomerDetailView: View {
    let customer: HiwCustomer
    var onSeen: () -> Void = {}
    @Environment(APIClient.self) private var api
    @State private var detail: HiwCustomerDetail?
    @State private var detailError: String?
    @State private var items: [HiwKarteiItem] = []
    @State private var more = false
    @State private var karteiError: String?
    /// Offene Aufträge; nil = noch nicht geladen
    @State private var orders: [HiwOrder]?
    @State private var ordersError: String?
    @State private var allOrders = false
    @State private var loading = true
    @State private var loadingMore = false
    @State private var filter = ""
    @State private var newEvent = false
    @State private var eventSaved = false
    @Environment(\.openURL) private var openURL
    @FocusState private var filterFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Großer Knopf unten nur hochkant und ohne Tastatur; sonst oben in der Leiste
    private var bigButton: Bool { verticalSizeClass != .compact && !filterFocused }

    /// Ohne Antwort vom Server: was die Suche schon geliefert hat
    private var contact: HiwCustomerDetail {
        detail ?? HiwCustomerDetail(kundnr: customer.kundnr, name: customer.name, firma: customer.firma, strasse: customer.strasse,
                                    plz: customer.plz, ort: customer.ort, telefon1: customer.telefon, mobil: customer.mobil,
                                    email: customer.email, stufe: customer.stufe)
    }

    private var filtered: [HiwKarteiItem] {
        let words = filter.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { i in
            let text = "\(i.fabrikat ?? "") \(i.bezeichnung)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private var countText: String {
        let total = more ? "\(items.count)+" : "\(items.count)"
        if !filter.trimmingCharacters(in: .whitespaces).isEmpty { return "\(filtered.count) von \(total)" }
        return items.count == 1 && !more ? "1 Position" : "\(total) Positionen"
    }

    private var orderItems: [HiwKarteiItem] { (orders ?? []).flatMap(\.karteiItems) }

    /// Zuerst nur die ersten Positionen der aktuellen Aufträge, damit die Kartei nicht weit nach unten rutscht
    private var visibleOrderItems: [HiwKarteiItem] {
        allOrders ? orderItems : Array((orders ?? []).filter(\.isRecent).flatMap(\.karteiItems).prefix(6))
    }

    private var ordersCountText: String? {
        guard let orders, !orders.isEmpty else { return nil }
        return orders.count == 1 ? "1 Auftrag" : "\(orders.count) Aufträge"
    }

    /// Hinweis statt Zeilen: lädt, Fehler oder nichts offen
    private var ordersNote: String? {
        if let ordersError, orders == nil { return ordersError }
        guard let orders else { return "Wird geladen …" }
        if orders.isEmpty { return "Kein Auftrag offen." }
        return visibleOrderItems.isEmpty ? "Seit \(HiwOrder.recentYear) ist kein Auftrag offen, nur ältere." : nil
    }

    private var showAllOrdersTitle: String? {
        visibleOrderItems.count < orderItems.count ? "Alle offenen Positionen anzeigen (\(orderItems.count))" : nil
    }

    /// Nach Jahr gruppiert, neueste zuerst (der Server liefert schon sortiert)
    private var years: [(year: String, items: [HiwKarteiItem])] {
        var out: [(year: String, items: [HiwKarteiItem])] = []
        for i in filtered {
            if out.last?.year == i.year { out[out.count - 1].items.append(i) } else { out.append((i.year, [i])) }
        }
        return out
    }

    var body: some View {
        Group {
            if JKPlatform.isMac {
                macPage
            } else {
                phonePage
            }
        }
        .sheet(isPresented: $newEvent) {
            EventFormView(event: nil, customer: contact.asCustomer) { input in
                _ = try await api.addEvent(input)
                eventSaved = true
            }
        }
        .task {
            RecentCustomers.add(customer)
            onSeen()
            await load()
        }
    }

    private var phonePage: some View {
        phoneList
        .font(JKFont.regular(16))
        .jkReadableWidth()
        .jkScreen()
        .navigationTitle(contact.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if bigButton { eventButton }
        }
        .toolbar {
            if !bigButton {
                Button { newEvent = true } label: { Image(systemName: eventSaved ? "checkmark" : "calendar.badge.plus") }
                    .accessibilityLabel("Termin für diesen Kunden")
            }
        }
        .refreshable { await load() }
    }

    private var phoneList: some View {
        List {
            Section {
                VStack(spacing: 4) {
                    CustomerAvatar(name: contact.displayName, tier: contact.stufe, size: 88)
                        .accessibilityHidden(true)
                        .padding(.bottom, 6)
                    Text(contact.displayName).font(JKFont.heavy(26)).foregroundStyle(Color.jkText)
                    if let firma = contact.firmaZusatz { Text(firma).font(JKFont.medium(16)).foregroundStyle(Color.jkText) }
                    Text("Kunden-Nr. \(String(contact.kundnr)) · aus HIW").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                    if let tier = contact.stufe {
                        Text(tier.title).font(JKFont.semibold(14)).foregroundStyle(Color.jkText)
                            .padding(.horizontal, 14).padding(.vertical, 4)
                            .background(Color.jkSurface2, in: Capsule())
                            .padding(.top, 4)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                actions
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                field("Name", contact.name)
                if contact.vorname != nil { field("Vorname", contact.vorname) }
                if contact.firmaZusatz != nil && contact.name != nil { field("Firma", contact.firma) }
                link("Straße", contact.streetLine, url: contact.address.flatMap { MapLinks.url(for: $0) })
                field("PLZ, Ort", contact.cityLine)
                link("Telefon 1", contact.telefon1, url: contact.telefon1.flatMap { PhoneLinks.url(for: $0) })
                link("Telefon 2", contact.telefon2, url: contact.telefon2.flatMap { PhoneLinks.url(for: $0) })
                link("Mobil", contact.mobil, url: contact.mobil.flatMap { PhoneLinks.url(for: $0) })
                link("E-Mail", contact.email, url: contact.email.flatMap { MailLinks.url(for: $0) })
            } header: {
                Text("Kontakt").font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
            } footer: {
                if let detailError { Text(detailError).font(JKFont.light(13)) }
            }
            .listRowBackground(Color.jkSurface)

            Section {
                if let ordersNote {
                    Text(ordersNote).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
                ForEach(Array(visibleOrderItems.enumerated()), id: \.offset) { _, item in KarteiRow(item: item) }
                if let showAllOrdersTitle {
                    Button(showAllOrdersTitle) { allOrders = true }.font(JKFont.medium(15))
                }
            } header: {
                HStack {
                    Text("Offene Aufträge").font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
                    Spacer()
                    if let ordersCountText { Text(ordersCountText).font(JKFont.light(13)).foregroundStyle(Color.jkMuted) }
                }
            }
            .listRowBackground(Color.jkSurface)

            Section {
                if loading && items.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if let karteiError {
                    Text(karteiError).font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                } else if items.isEmpty {
                    Text("In der Kartei steht noch nichts.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                } else if items.count > 5 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.jkMuted)
                        TextField("Gerät oder Fabrikat", text: $filter)
                            .focused($filterFocused)
                            .submitLabel(.done)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !filter.isEmpty {
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.jkMuted) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Filter löschen")
                        }
                    }
                }
                if !items.isEmpty && filtered.isEmpty {
                    Text("Nichts passt zum Filter.").font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                }
            } header: {
                HStack {
                    Text("Kartei").font(JKFont.semibold(14)).foregroundStyle(Color.jkMuted)
                    Spacer()
                    if !items.isEmpty {
                        Text(countText)
                            .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                    }
                }
            }
            .listRowBackground(Color.jkSurface)

            ForEach(years, id: \.year) { group in
                Section {
                    ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in KarteiRow(item: item) }
                } header: {
                    Text(group.year).font(JKFont.semibold(13)).foregroundStyle(Color.jkMuted)
                }
                .listRowBackground(Color.jkSurface)
            }

            if more {
                Section {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        HStack {
                            Text("Ältere Positionen laden")
                            if loadingMore { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(loadingMore)
                } footer: {
                    if !filter.isEmpty { Text("Der Filter durchsucht nur die geladenen Positionen.").font(JKFont.light(13)) }
                }
                .listRowBackground(Color.jkSurface)
            }
        }
    }

    // MARK: Mac

    private var macPage: some View {
        MacPage { width in
            if width >= JKMac.pt(640) {
                HStack(spacing: JKMac.pt(16)) { macTitle; Spacer(minLength: 0); macButtons }
            } else {
                VStack(alignment: .leading, spacing: JKMac.pt(14)) { macTitle; macButtons }
            }
            if width >= JKMac.pt(740) {
                HStack(alignment: .top, spacing: JKMac.pt(24)) {
                    macContact.frame(width: JKMac.pt(260))
                    VStack(alignment: .leading, spacing: JKMac.pt(24)) {
                        macOrders
                        macKartei
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                macContact
                macOrders
                macKartei
            }
        }
        .jkMacHideBar()
    }

    private var macTitle: some View {
        HStack(spacing: JKMac.pt(16)) {
            CustomerAvatar(name: contact.displayName, tier: contact.stufe, size: JKMac.pt(56)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(contact.displayName).font(JKMac.heavy(24)).foregroundStyle(Color.jkText).accessibilityAddTraits(.isHeader)
                if let firma = contact.firmaZusatz { Text(firma).font(JKMac.medium(13)).foregroundStyle(Color.jkText) }
                Text("Kunden-Nr. \(String(contact.kundnr)) aus HIW" + (contact.stufe.map { ", \($0.title)" } ?? ""))
                    .font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
            }
        }
    }

    private var macButtons: some View {
        let phone = contact.mobil ?? contact.telefon1 ?? contact.telefon2
        return HStack(spacing: JKMac.pt(8)) {
            macLink("Anrufen", phone.flatMap { PhoneLinks.url(for: $0) })
            macLink("E-Mail", contact.email.flatMap { MailLinks.url(for: $0) })
            macLink("Karte", contact.address.flatMap { MapLinks.url(for: $0) })
            Button(eventSaved ? "Termin eingetragen" : "Neuer Termin") { newEvent = true }
                .buttonStyle(MacButtonStyle(prominent: true))
        }
    }

    private func macLink(_ title: String, _ url: URL?) -> some View {
        Button(title) { if let url { openURL(url) } }
            .buttonStyle(MacButtonStyle())
            .disabled(url == nil)
    }

    private var macContact: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(10)) {
            MacSectionTitle("Kontakt")
            VStack(alignment: .leading, spacing: JKMac.pt(12)) {
                if let address = contact.address {
                    macField("Adresse", [contact.streetLine, contact.cityLine].compactMap { $0 }.joined(separator: "\n"), MapLinks.url(for: address))
                }
                if let t = contact.telefon1 { macField("Telefon", t, PhoneLinks.url(for: t)) }
                if let t = contact.telefon2 { macField("Telefon 2", t, PhoneLinks.url(for: t)) }
                if let t = contact.mobil { macField("Mobil", t, PhoneLinks.url(for: t)) }
                if let m = contact.email { macField("E-Mail", m, MailLinks.url(for: m)) }
                if contact.address == nil && contact.telefon1 == nil && contact.mobil == nil && contact.email == nil {
                    Text("Keine Kontaktdaten in HIW").font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
                }
                if let detailError { Text(detailError).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
            }
            .padding(.horizontal, JKMac.pt(16))
            .padding(.vertical, JKMac.pt(14))
            .macCard()
        }
    }

    private func macField(_ label: String, _ value: String, _ url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted)
            if let url {
                Link(destination: url) { Text(value).multilineTextAlignment(.leading) }
                    .font(JKMac.medium(13)).foregroundStyle(Color.jkBlue)
                    .contextMenu { Button { UIPasteboard.general.string = value } label: { Label("Kopieren", systemImage: "doc.on.doc") } }
            } else {
                Text(value).font(JKMac.medium(13)).foregroundStyle(Color.jkText).textSelection(.enabled)
            }
        }
    }

    private var macOrders: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(10)) {
            HStack(spacing: JKMac.pt(12)) {
                MacSectionTitle("Offene Aufträge")
                if let ordersCountText { Text(ordersCountText).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
            }
            LazyVStack(spacing: 0) {
                if !visibleOrderItems.isEmpty { macRow("Datum", "Bezeichnung", "Fabrikat", "Offen", head: true) }
                ForEach(Array(visibleOrderItems.enumerated()), id: \.offset) { _, i in
                    Rectangle().fill(Color.jkLine).frame(height: 1)
                    macRow(i.date?.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(JKDate.de)) ?? "–",
                           (i.bezeichnung.isEmpty ? "Ohne Bezeichnung" : i.bezeichnung) + (i.auftragsnr.map { " (Auftrag \($0))" } ?? ""),
                           i.fabrikat ?? "", i.offenText ?? "", negative: (i.menge ?? 0) < 0)
                }
                if let ordersNote {
                    Text(ordersNote).font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(JKMac.pt(16))
                }
            }
            .macCard()
            if let showAllOrdersTitle {
                Button(showAllOrdersTitle) { allOrders = true }.buttonStyle(MacButtonStyle())
            }
        }
    }

    private var macKartei: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(10)) {
            HStack(spacing: JKMac.pt(12)) {
                MacSectionTitle("Kartei")
                if !items.isEmpty { Text(countText).font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
                Spacer()
                MacSearchField(prompt: "Gerät oder Fabrikat", text: $filter, width: 220)
            }
            LazyVStack(spacing: 0) {
                macRow("Datum", "Bezeichnung", "Fabrikat", "Menge", head: true)
                ForEach(Array(filtered.enumerated()), id: \.offset) { _, i in
                    Rectangle().fill(Color.jkLine).frame(height: 1)
                    macRow(i.date?.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(JKDate.de)) ?? "–",
                           i.bezeichnung + (i.art == "L" ? " (Lieferschein)" : ""), i.fabrikat ?? "", i.mengeText ?? "",
                           negative: (i.menge ?? 0) < 0)
                }
                if let note = karteiNote {
                    Text(note).font(JKMac.regular(13)).foregroundStyle(Color.jkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(JKMac.pt(16))
                }
            }
            .macCard()
            if more {
                HStack(spacing: JKMac.pt(10)) {
                    Button("Ältere Positionen laden") { Task { await loadMore() } }
                        .buttonStyle(MacButtonStyle())
                        .disabled(loadingMore)
                    if loadingMore { ProgressView().controlSize(.small) }
                    if !filter.isEmpty { Text("Der Filter durchsucht nur die geladenen Positionen.").font(JKMac.regular(12)).foregroundStyle(Color.jkMuted) }
                }
            }
        }
    }

    private var karteiNote: String? {
        if loading && items.isEmpty { return "Wird geladen …" }
        if let karteiError { return karteiError }
        if items.isEmpty { return "In der Kartei steht noch nichts." }
        return filtered.isEmpty ? "Nichts passt zum Filter." : nil
    }

    private func macRow(_ date: String, _ name: String, _ brand: String, _ count: String, head: Bool = false, negative: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: JKMac.pt(16)) {
            Text(date).foregroundStyle(Color.jkMuted).frame(width: JKMac.pt(84), alignment: .leading)
            Text(name).font(head ? JKMac.medium(12) : JKMac.medium(13)).frame(maxWidth: .infinity, alignment: .leading)
            Text(brand).frame(width: JKMac.pt(120), alignment: .leading)
            Text(count).foregroundStyle(negative ? Color.orange : head ? Color.jkMuted : Color.jkText).frame(width: JKMac.pt(56), alignment: .trailing)
        }
        .font(head ? JKMac.medium(12) : JKMac.regular(13))
        .foregroundStyle(head ? Color.jkMuted : Color.jkText)
        .padding(.horizontal, JKMac.pt(16))
        .padding(.vertical, JKMac.pt(9))
        .accessibilityElement(children: .combine)
    }

    // MARK: Teile

    private var eventButton: some View {
            Button { newEvent = true } label: {
                Label(eventSaved ? "Termin eingetragen" : "Termin für diesen Kunden",
                      systemImage: eventSaved ? "checkmark" : "calendar.badge.plus")
                    .font(JKFont.semibold(16))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(.white)
                    .background(Color.jkBlue, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .jkReadableWidth()
    }

    private var actions: some View {
        let phone = contact.mobil ?? contact.telefon1 ?? contact.telefon2
        return HStack(spacing: 8) {
            ActionButton(title: "Anrufen", icon: "phone.fill", url: phone.flatMap { PhoneLinks.url(for: $0) })
            ActionButton(title: "Nachricht", icon: "message.fill", url: contact.mobil.flatMap { PhoneLinks.url(for: $0, scheme: "sms") })
            ActionButton(title: "E-Mail", icon: "envelope.fill", url: contact.email.flatMap { MailLinks.url(for: $0) })
            ActionButton(title: "Karte", icon: "map.fill", url: contact.address.flatMap { MapLinks.url(for: $0) })
        }
    }

    private func field(_ label: String, _ value: String?) -> some View {
        LabeledContent {
            Text(value ?? "–").font(JKFont.medium(15)).foregroundStyle(Color.jkText).multilineTextAlignment(.trailing)
        } label: {
            Text(label).font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
        }
    }

    @ViewBuilder
    private func link(_ label: String, _ value: String?, url: URL?) -> some View {
        if let value, let url {
            LabeledContent {
                Link(destination: url) {
                    Text(value).font(JKFont.medium(15)).foregroundStyle(Color.jkBlue).multilineTextAlignment(.trailing)
                }
                .buttonStyle(.borderless)
            } label: {
                Text(label).font(JKFont.light(15)).foregroundStyle(Color.jkMuted)
            }
        } else {
            field(label, value)
        }
    }

    // MARK: Laden

    private func load() async {
        loading = true
        defer { loading = false }
        async let d = api.hiwCustomer(customer.kundnr)
        async let k = api.hiwKartei(customer.kundnr)
        async let o = api.hiwOrders(of: customer.kundnr)
        do {
            let fresh = try await d
            detail = fresh
            detailError = nil
            RecentCustomers.update([HiwCustomerTier(kundnr: fresh.kundnr, stufe: fresh.stufe)])
            onSeen()
        } catch {
            if detail == nil { detailError = "Nur die Daten aus der Suche: \(error.localizedDescription)" }
        }
        do {
            let page = try await k
            items = page.items
            more = page.more
            karteiError = nil
        } catch {
            if items.isEmpty { karteiError = error.localizedDescription }
        }
        do {
            orders = try await o.orders
            ordersError = nil
        } catch {
            ordersError = error.localizedDescription
        }
    }

    private func loadMore() async {
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await api.hiwKartei(customer.kundnr, offset: items.count)
            items += page.items
            more = page.more
        } catch {
            karteiError = error.localizedDescription
        }
    }
}

/// Runder Knopf oben auf der Kundenseite; ausgegraut, wenn die Angabe fehlt
private struct ActionButton: View {
    let title: String
    let icon: String
    let url: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url { openURL(url) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18))
                Text(title).font(JKFont.medium(12)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(url == nil ? Color.jkMuted : Color.jkBlue)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.jkLine))
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .opacity(url == nil ? 0.5 : 1)
    }
}

/// Eine Position aus Kartei oder offenem Auftrag: Bezeichnung und Datum, darunter Fabrikat und Menge
struct KarteiRow: View {
    let item: HiwKarteiItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(item.bezeichnung.isEmpty ? "Ohne Bezeichnung" : item.bezeichnung)
                    .font(JKFont.medium(15)).foregroundStyle(Color.jkText)
                Spacer(minLength: 4)
                if let date = item.date {
                    Text(date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year()))
                        .font(JKFont.light(13)).foregroundStyle(Color.jkMuted)
                }
            }
            HStack(spacing: 6) {
                if let fabrikat = item.fabrikat {
                    Text(fabrikat).font(JKFont.medium(12)).foregroundStyle(Color.jkText)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.jkSurface2, in: RoundedRectangle(cornerRadius: 8))
                }
                if item.art == "L" {
                    Text("Lieferschein").font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
                if let nr = item.auftragsnr {
                    Text(verbatim: "Auftrag \(nr)").font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                }
                Spacer(minLength: 4)
                if let menge = item.offenText {
                    Text(item.auftragsnr == nil ? "Menge \(menge)" : "Offen \(menge)").font(JKFont.medium(13))
                        .foregroundStyle((item.menge ?? 0) < 0 ? Color.orange : Color.jkText)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
