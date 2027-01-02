import Network
import XCTest

/// Bedient die App im Demo-Modus (erfundene Daten, kein Server) und legt Bildschirmfotos ab.
/// Läuft auf GitHub (`.github/workflows/ios.yml`) oder in Xcode über Produkt › Test.
final class DemoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Hilfen

    private func launch(_ arguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"] + arguments
        app.launch()
        let demo = app.buttons["Demo ansehen"]
        XCTAssertTrue(demo.waitForExistence(timeout: 30), "Anmeldeseite fehlt")
        demo.tap()
    }

    private func openTab(_ title: String) {
        let tab = app.tabBars.buttons[title].exists ? app.tabBars.buttons[title] : app.buttons[title].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Reiter \(title) fehlt")
        tab.tap()
    }

    /// Element, dessen Beschriftung den Text enthält (Listenzeilen fassen ihre Texte oft zusammen)
    private func element(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func expect(_ text: String, _ note: String = "", line: UInt = #line) {
        XCTAssertTrue(element(text).waitForExistence(timeout: 10), "„\(text)“ fehlt \(note)", line: line)
    }

    private func expectGone(_ text: String, _ note: String = "", line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(text))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "„\(text)“ ist noch zu sehen \(note)", line: line)
    }

    /// Wie `expectGone`, zählt aber nur, was wirklich zu sehen ist: Die Seite hinter einem Fenster
    /// (Sheet) meldet ihre Texte je nach iOS-Version weiter
    private func expectHidden(_ text: String, _ note: String = "", line: UInt = #line) {
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        let end = Date().addingTimeInterval(10)
        var visible = true
        repeat {
            visible = all.allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        } while visible && Date() < end
        XCTAssertFalse(visible, "„\(text)“ ist noch zu sehen \(note)", line: line)
    }

    /// Wie `expect`, scrollt aber bei Bedarf hin und wieder zurück: Samstags liegen die Termine der Demo tiefer in der Liste
    private func expectInList(_ text: String, _ note: String = "", line: UInt = #line) {
        var swipes = 0
        while swipes < 3, !element(text).waitForExistence(timeout: 3) {
            app.swipeUp()
            swipes += 1
        }
        expect(text, note, line: line)
        for _ in 0..<swipes { app.swipeDown() }
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private var customerSearch: XCUIElement { app.textFields["Name, Straße, Ort oder Telefon"] }

    private func searchCustomers(_ text: String) {
        openTab("Kunden")
        XCTAssertTrue(customerSearch.waitForExistence(timeout: 10), "Suchfeld im Reiter Kunden ist nicht sofort sichtbar")
        customerSearch.tap()
        customerSearch.typeText(text)
        expect("Max Muster")
    }

    // MARK: Kunden

    func testKundenstufen() {
        launch()
        openTab("Kunden")
        XCTAssertTrue(customerSearch.waitForExistence(timeout: 10))
        shot("kunden-01-erstes-oeffnen")
        searchCustomers("Muster")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "Tastatur schließt sich beim Tippen")
        for name in ["Familie Beispiel", "Erika Mustermann", "Max Muster", "Jonas Muster"] { expect(name) }
        for tier in ["Goldkunde", "Silberkunde", "Bronzekunde"] { expect(tier, "in der Trefferliste") }
        shot("kunden-02-treffer")

        element("Musterbau GmbH").tap()
        expect("Kontakt")
        expect("Goldkunde", "auf der Kundenseite")
        shot("kunden-03-goldkunde")
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(customerSearch.waitForExistence(timeout: 10))
        element("Jonas Muster").tap()
        expect("Kunden-Nr. 12019")
        XCTAssertFalse(element("Goldkunde").exists || element("Silberkunde").exists || element("Bronzekunde").exists,
                       "Kunde ohne Stufe zeigt eine Stufe")
        shot("kunden-04-ohne-stufe")
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["Suche löschen"].tap()
        expect("Zuletzt angesehen")
        expect("Max Muster", "unter „Zuletzt angesehen“")
        expect("Goldkunde", "unter „Zuletzt angesehen“")
        shot("kunden-05-zuletzt")
    }

    /// Offene Aufträge auf der Kundenseite und Auftragssuche im Termin
    func testOffeneAuftraege() {
        launch()
        searchCustomers("Muster")
        element("Musterbau GmbH").tap()
        expect("Kontakt")
        app.swipeUp()
        expect("Offene Aufträge")
        expect("Auftrag 71198")
        expect("Offen 2 von 6", "teilgelieferte Position")
        shot("auftraege-01-kundenseite")

        // neuer Termin für diesen Kunden: seine Aufträge stehen gleich da
        app.buttons["Termin für diesen Kunden"].firstMatch.tap()
        let search = app.buttons["Offenen Auftrag suchen"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Auftragssuche fehlt im Termin")
        search.tap()
        expect("Offen für Max Muster")
        XCTAssertFalse(element("Auftrag 71240").exists, "Auftrag eines anderen Kunden ohne Suche")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("beamer")
        expect("Auftrag 71240", "Suche nach dem Gerät")
        expectHidden("Auftrag 71198")
        shot("auftraege-02-suche")
        element("Auftrag 71240").tap()

        // Kunde, Adresse und Positionen des Auftrags ersetzen den vorherigen Kunden
        XCTAssertTrue(app.buttons["Auftrag ändern"].waitForExistence(timeout: 10), "Auftrag nicht übernommen")
        expect("Familie Beispiel")
        expectHidden("Musterbau GmbH", "alter Kunde")
        XCTAssertEqual(app.textFields["Ort"].value as? String, "Musterallee 12, 40212 Düsseldorf")
        shot("auftraege-03-termin")

        // Notiz: Kunde und offene Positionen des Auftrags, nichts vom vorherigen Kunden
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'HIW-Kunde'")).firstMatch
        for _ in 0..<4 where !(note.exists && note.isHittable) { app.swipeUp() }
        XCTAssertTrue(note.waitForExistence(timeout: 10), "Notiz fehlt")
        let text = note.value as? String ?? ""
        for part in ["HIW-Kunde 10234", "71240", "Laser-Beamer 4K", "Deckenleinwand 240 cm", "Montage Heimkino"] {
            XCTAssertTrue(text.contains(part), "„\(part)“ fehlt in der Notiz: \(text)")
        }
        XCTAssertFalse(text.contains("11502") || text.contains("71198"), "Notiz nennt noch den vorherigen Kunden: \(text)")
        shot("auftraege-04-notiz")
        for _ in 0..<4 where !app.buttons["Auftrag ändern"].isHittable { app.swipeDown() }

        app.buttons["Auftrag ändern"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("hue")
        expect("Älter, vor")
        expect("Auftrag 61377", "alter Auftrag")
    }

    func testKundenDunkelQuerGrosseSchrift() {
        launch(["-darstellung", "dunkel"])
        searchCustomers("Muster")
        shot("kunden-06-dunkel")
        XCUIDevice.shared.orientation = .landscapeLeft
        shot("kunden-07-dunkel-quer")
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"])
        searchCustomers("Muster")
        shot("kunden-08-grosse-schrift")
        element("Musterbau GmbH").tap()
        expect("Goldkunde")
        shot("kunden-09-grosse-schrift-seite")
        // nur so weit, bis die letzte offene Position über dem Terminknopf steht
        let last = element("Display 85 Zoll")
        for _ in 0..<8 where !last.exists || last.frame.maxY > app.frame.height * 0.75 {
            app.swipeUp(velocity: .slow)
        }
        expect("Offene Aufträge")
        shot("auftraege-05-grosse-schrift")
        app.navigationBars.buttons.firstMatch.tap()
        app.terminate()
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"])
        openTab("Kalender")
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        shot("kalender-08-grosse-schrift")
    }

    // MARK: Kalender

    private var mine: XCUIElement { app.buttons["Nur meine Termine"].firstMatch }

    func testNurMeine() {
        launch()
        openTab("Kalender")
        app.segmentedControls.buttons["Liste"].tap()
        XCTAssertTrue(mine.waitForExistence(timeout: 10), "Schalter „Nur meine“ fehlt")
        if mine.isSelected { mine.tap() }
        expect("Beratung Showroom")
        expectInList("Szenen programmieren", "ohne Filter")
        shot("kalender-01-liste-alle")

        mine.tap()
        expectGone("Szenen programmieren", "mit „Nur meine“")
        expect("Verstärker tauschen", "mit „Nur meine“")
        XCTAssertFalse(element("Weihnachtsfeier").exists)
        XCTAssertTrue(mine.isSelected)
        shot("kalender-02-liste-meine")
        for (i, view) in ["Woche", "Monat", "Übersicht"].enumerated() {
            app.segmentedControls.buttons[view].tap()
            XCTAssertTrue(mine.isSelected, "Filter gilt nicht in \(view)")
            XCTAssertFalse(element("Szenen programmieren").exists, "fremder Termin in \(view)")
            shot("kalender-0\(3 + i)-\(view)-meine")
        }
        app.segmentedControls.buttons["Woche"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(mine.waitForExistence(timeout: 10) && mine.isHittable, "Schalter quer nicht erreichbar")
        shot("kalender-06-quer")
        XCUIDevice.shared.orientation = .portrait

        // bleibt nach einem Neustart gemerkt
        app.terminate()
        launch()
        openTab("Kalender")
        app.segmentedControls.buttons["Liste"].tap()
        expect("Verstärker tauschen")
        XCTAssertTrue(mine.isSelected, "nach Neustart vergessen")
        XCTAssertFalse(element("Szenen programmieren").exists)

        // eigener neuer Termin erscheint
        app.navigationBars.buttons["Neuer Termin"].tap()
        let title = app.textFields["Titel, z. B. Montage TV-Lift"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Testtermin eigen")
        app.navigationBars.buttons["Sichern"].tap()
        let anyway = app.buttons["Trotzdem eintragen"]
        if anyway.waitForExistence(timeout: 3) { anyway.tap() }
        expect("Testtermin eigen", "bei „Nur meine“")

        mine.tap()
        for _ in 0..<3 where !element("Szenen programmieren").exists { app.swipeUp() }
        expect("Szenen programmieren", "nach dem Ausschalten")
        XCTAssertFalse(mine.isSelected)
    }

    /// Aus dem gemeinsamen Kalender blockt nur, was angetippt ist, und im Firmenkalender steht kein Inhalt
    func testPrivaterKalender() {
        launch()
        openTab("Mehr")
        tapScrolling("Privater Kalender")
        expect("Family")
        func choose(_ calendar: String, _ mode: String) {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", calendar)).firstMatch.tap()
            let option = app.buttons[mode].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 10), "Auswahl \(mode) fehlt")
            option.tap()
        }
        choose("Family", "Einzelne Termine")
        expect("Termine auswählen")
        shot("privat-01-kalender")
        element("Termine auswählen").tap()
        expect("Elternabend")
        expect("ganze Serie")
        element("Elternabend").tap()
        shot("privat-02-termine")
        app.navigationBars.buttons.firstMatch.tap()
        expect("Geblockte Zeiten")
        choose("Privat,", "Alle Termine")
        expect("Ganztägige Termine auch blocken")
        shot("privat-03-status")

        openTab("Kalender")
        app.segmentedControls.buttons["Liste"].tap()
        app.buttons["Aktualisieren"].firstMatch.tap()
        // die ganze Liste durchsehen, die Zeilen weiter unten gibt es erst beim Scrollen
        var found = false
        for page in 0..<4 {
            if !found, element("Termin privat").waitForExistence(timeout: 3) {
                found = true
                shot("privat-04-firmenkalender")
            }
            for text in ["Elternabend", "Zahnarzt", "Reitstunde"] { XCTAssertFalse(element(text).exists, "\(text) steht im Firmenkalender") }
            if page < 3 { app.swipeUp() }
        }
        XCTAssertTrue(found, "„Termin privat“ fehlt im Firmenkalender")
    }

    /// Die Rolle Buchhaltung bringt ihre drei Rechte gleich mit
    func testRolleBuchhaltung() {
        launch()
        openTab("Mehr")
        element("Mitarbeiter und Rollen").tap()
        let menu = app.buttons["Weitere Aktionen für Lena Wagner"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        // Rollenwahl in der Zeile von Lena: die erste unterhalb ihres Menüknopfs
        let pickers = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Mitarbeiter' AND NOT label CONTAINS 'Rollen'"))
        let role = pickers.allElementsBoundByIndex.first { $0.frame.minY > menu.frame.midY }
        XCTAssertNotNil(role, "Rollenwahl fehlt")
        role?.tap()
        let choice = app.buttons["Buchhaltung"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10), "Rolle Buchhaltung fehlt")
        shot("rolle-01-auswahl")
        choice.tap()
        expect("Buchhaltung", "nach der Auswahl")
        menu.tap()
        app.buttons["Rechte für Überstunden und Urlaub"].tap()
        for (name, on) in [("Übersicht sehen", "1"), ("Anträge freigeben", "0"), ("Freizeit buchen", "1"),
                           ("Urlaub genehmigen", "0"), ("Urlaubskonten pflegen", "1")] {
            let toggle = app.switches[name].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), "\(name) fehlt")
            XCTAssertEqual(toggle.value as? String, on, name)
        }
        shot("rolle-02-rechte")
    }

    func testNurMeineOhneFarbe() {
        launch()
        openTab("Mehr")
        element("Mitarbeiter und Rollen").tap()
        let menu = app.buttons["Weitere Aktionen für Du (Demo)"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["Farbe im HIW-Kalender"].tap()
        let none = app.buttons["Keine Farbe"].firstMatch
        XCTAssertTrue(none.waitForExistence(timeout: 10))
        none.tap()
        openTab("Kalender")
        app.segmentedControls.buttons["Liste"].tap()
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        expectInList("Szenen programmieren", "ohne eigene Farbe bleibt alles sichtbar")
        mine.tap()
        XCTAssertTrue(app.alerts["Noch keine Farbe hinterlegt"].waitForExistence(timeout: 10), "Hinweis fehlt")
        shot("kalender-07-ohne-farbe")
        app.alerts.buttons["OK"].tap()
        XCTAssertFalse(mine.isSelected)
    }

    /// Volltextsuche nach Kunde, Stichwort und Überschrift, auch in vergangenen Terminen
    func testTerminSuche() {
        launch()
        openTab("Kalender")
        app.buttons["Termine suchen"].firstMatch.tap()
        let field = app.textFields["Kunde, Stichwort oder Titel"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Suchfeld fehlt")
        field.tap()
        field.typeText("beispiel")
        expect("Beamer kalibrieren", "Suche nach dem Kunden")
        expect("Vergangene Termine")
        expect("Aufmaß Heimkino")
        expectHidden("Weihnachtsfeier")
        shot("suche-01-kunde")
        app.buttons["Suche löschen"].tap()
        field.typeText("verstarker")
        expect("Verstärker tauschen", "ohne Umlaut gesucht")
        app.buttons["Suche löschen"].tap()
        field.typeText("gibtesnicht")
        expect("Kein Termin gefunden.")
        app.buttons["Suche löschen"].tap()
        field.typeText("Weihnacht")
        element("Weihnachtsfeier").tap()
        expect("Herkunft: Online")
        shot("suche-02-termin")
        app.buttons["Bearbeiten"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Titel, z. B. Montage TV-Lift"].waitForExistence(timeout: 10), "Bearbeiten aus der Suche öffnet nichts")
    }

    /// Woche nur von 8 bis 20 Uhr, Termine davor und danach am Rand mit ihrer echten Uhrzeit
    func testWocheAchtBisZwanzig() {
        launch()
        openTab("Kalender")
        app.segmentedControls.buttons["Woche"].tap()
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        if mine.isSelected { mine.tap() }
        let first = app.staticTexts["08:00"].firstMatch, last = app.staticTexts["20:00"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10) && first.isHittable, "8 Uhr fehlt")
        XCTAssertTrue(last.exists && last.isHittable, "20 Uhr ist nicht ohne Schieben zu sehen")
        for hour in ["00:00", "07:00", "21:00", "23:00"] { XCTAssertFalse(app.staticTexts[hour].exists, "\(hour) steht im Raster") }
        let early = element("06:30–07:15")
        XCTAssertTrue(early.waitForExistence(timeout: 10), "Termin vor 8 Uhr fehlt")
        XCTAssertEqual(early.frame.minY, first.frame.midY, accuracy: 6, "Termin vor 8 Uhr steht nicht am oberen Rand")
        let party = element("Weihnachtsfeier")
        XCTAssertTrue(party.exists)
        XCTAssertTrue(party.label.contains("18:00–23:00"), party.label)
        XCTAssertLessThanOrEqual(party.frame.maxY, last.frame.midY + 6, "Termin ragt über 20 Uhr hinaus")
        shot("woche-01-hochkant")
        let y = first.frame.minY
        app.swipeUp()
        XCTAssertEqual(first.frame.minY, y, accuracy: 1, "Woche lässt sich noch schieben")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(last.waitForExistence(timeout: 10) && last.isHittable, "quer fehlt 20 Uhr")
        shot("woche-02-quer")
    }

    // MARK: Chat

    /// Die eigene Nachricht muss gleich zu sehen sein, nicht erst mit der Antwort (Demo: nach 6 Sekunden)
    private func expectVisible(_ message: XCUIElement, above field: XCUIElement, line: UInt = #line) {
        let visible = NSPredicate { _, _ in message.isHittable && message.frame.maxY <= field.frame.minY + 1 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: nil)], timeout: 4), .completed,
                       "gesendete Nachricht ist verdeckt", line: line)
    }

    func testChatSenden() {
        launch()
        openTab("Chat")
        element("Heimkino Untergeschoss").tap()
        expect("Kalibrierung mache ich übermorgen.")
        let field = app.textViews["Nachricht"].exists ? app.textViews["Nachricht"] : app.textFields["Nachricht"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for i in 1...4 {
            let text = "Nachricht \(i): Die Leinwand ist ausgerichtet, die Lautsprecher sind verkabelt, morgen folgt die Einmessung."
            field.tap()
            field.typeText(text)
            app.buttons["Senden"].tap()
            let bubble = app.staticTexts[text]
            XCTAssertTrue(bubble.waitForExistence(timeout: 10), "nicht gesendet")
            expectVisible(bubble, above: field)
        }
        shot("chat-gesendet")
        // Nach oben geschoben bleibt der Chat oben, erneut geöffnet steht er am Ende
        let last = app.staticTexts["Nachricht 4: Die Leinwand ist ausgerichtet, die Lautsprecher sind verkabelt, morgen folgt die Einmessung."]
        Thread.sleep(forTimeInterval: 7) // Antwort der Demo abwarten
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertFalse(last.exists && last.isHittable, "lässt sich nicht nach oben schieben")
        shot("chat-oben")
        app.navigationBars.buttons.firstMatch.tap()
        element("Heimkino Untergeschoss").tap()
        expectVisible(last, above: field)
        shot("chat-neu-geoeffnet")
    }

    /// Alle Reaktionen stehen im Menü einer Nachricht in einer Reihe
    func testChatReaktionen() {
        launch()
        openTab("Chat")
        element("Heimkino Untergeschoss").tap()
        let message = app.staticTexts["Kalibrierung mache ich übermorgen."]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.press(forDuration: 1.2)
        let first = app.buttons["👍"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "Menü fehlt")
        shot("chat-reaktionen")
        var right = first.frame.minX - 1
        for emoji in ["👍", "❤️", "😂", "🎉", "🙏"] {
            let button = app.buttons[emoji]
            XCTAssertTrue(button.exists && button.isHittable, "\(emoji) ist nicht zu sehen")
            XCTAssertEqual(button.frame.midY, first.frame.midY, accuracy: 2, "\(emoji) steht nicht in der Reihe")
            XCTAssertGreaterThan(button.frame.minX, right, "\(emoji) steht nicht neben dem vorigen")
            right = button.frame.minX
        }
        app.buttons["🙏"].tap()
        expect("🙏 von")
        XCTAssertTrue(app.buttons["Text kopieren"].waitForNonExistence(timeout: 5), "Menü bleibt nach dem Antippen offen")
        shot("chat-reaktion-gesetzt")
    }

    // MARK: Sicherheit

    func testSicherheit() {
        launch()
        openTab("Mehr")
        tapScrolling("Sicherheit")
        expect("Noch nicht eingerichtet")
        XCTAssertFalse(app.switches["Code beim Anmelden verlangen"].firstMatch.isEnabled, "lässt sich zu früh einschalten")
        shot("sicherheit-01-leer")
        for (row, name) in [("Meine Anmeldung", "eigen"), ("Mitarbeiter, Noch nicht", "mitarbeiter")] {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", row)).firstMatch.tap()
            let password = app.secureTextFields["Dein Passwort"]
            XCTAssertTrue(password.waitForExistence(timeout: 10))
            password.tap()
            password.typeText("demo")
            app.buttons["Weiter"].tap()
            XCTAssertTrue(app.buttons["Schlüssel kopieren"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.images["QR-Code für die Authenticator-App"].exists)
            shot("sicherheit-02-\(name)")
            let code = app.textFields["6-stelliger Code"]
            for _ in 0..<3 where !(code.exists && code.isHittable) { app.swipeUp() }
            code.tap()
            code.typeText("123456")
            app.buttons["Bestätigen"].tap()
            expect("ist eingerichtet")
            if name == "eigen" { expect("Notfall-Codes") }
            shot("sicherheit-03-\(name)-fertig")
            app.buttons["Fertig"].tap()
        }
        let toggle = app.switches["Code beim Anmelden verlangen"].firstMatch
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertTrue(app.alerts["Code beim Anmelden verlangen?"].waitForExistence(timeout: 10))
        app.alerts.secureTextFields.firstMatch.tap()
        app.alerts.secureTextFields.firstMatch.typeText("demo")
        app.alerts.buttons["Verlangen"].tap()
        expect("Jede neue Anmeldung braucht einen Code")
        shot("sicherheit-04-an")
        let release = app.buttons["Sperre für 203.0.113.7 aufheben"]
        for _ in 0..<4 where !(release.exists && release.isHittable) { app.swipeUp() }
        release.tap()
        expect("Zurzeit ist keine Adresse gesperrt")
        shot("sicherheit-05-aufgehoben")
    }

    /// Anmeldung in zwei Schritten gegen einen nachgebauten Server im Test
    func testAnmeldungMitCode() throws {
        let server = try LoginServer()
        defer { server.stop() }
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-test-server", "http://127.0.0.1:\(server.port)"]
        app.launch()
        let user = app.textFields["Benutzername"], password = app.secureTextFields["Passwort"], code = app.textFields["Code"]
        XCTAssertTrue(user.waitForExistence(timeout: 30))
        XCTAssertFalse(code.exists)
        func fill(_ name: String) {
            user.tap()
            user.typeText(name)
            password.tap()
            password.typeText("geheim")
            app.buttons["Anmelden"].tap()
        }
        fill("eva")
        XCTAssertTrue(code.waitForExistence(timeout: 10), "Feld für den Code fehlt")
        expect("Frag einen Admin")
        XCTAssertFalse(element("Bitte zuerst die App aktualisieren").exists)
        shot("anmeldung-01-code")
        code.tap()
        code.typeText("000000")
        app.buttons["Anmelden"].tap()
        expect("Der Code stimmt nicht")
        shot("anmeldung-02-falsch")
        code.tap()
        code.typeText("123456")
        app.buttons["Anmelden"].tap()
        XCTAssertTrue(app.buttons["Mehr"].firstMatch.waitForExistence(timeout: 20) || app.tabBars.buttons["Mehr"].exists, "nicht angemeldet")
        let later = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if later.waitForExistence(timeout: 5) { later.tap() }
        openTab("Mehr")
        tapScrolling("Abmelden")
        XCTAssertTrue(user.waitForExistence(timeout: 10))
    }

    /// App-Sperre und gespeicherte Daten: gesperrt nach Hintergrund und Neustart, nach einer Woche ohne Server leer
    func testSperreUndOfflineStand() throws {
        let server = try LoginServer()
        defer { server.stop() }
        let base = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-test-sperre", "1",
                    "-test-server", "http://127.0.0.1:\(server.port)"]
        app = XCUIApplication()
        app.launchArguments = base
        app.launch()
        let user = app.textFields["Benutzername"], password = app.secureTextFields["Passwort"], code = app.textFields["Code"]
        XCTAssertTrue(user.waitForExistence(timeout: 30))
        user.tap()
        user.typeText("eva")
        password.tap()
        password.typeText("geheim")
        app.buttons["Anmelden"].tap()
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("123456")
        app.buttons["Anmelden"].tap()
        XCTAssertTrue(app.buttons["Mehr"].firstMatch.waitForExistence(timeout: 20) || app.tabBars.buttons["Mehr"].exists, "nicht angemeldet")
        let later = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if later.waitForExistence(timeout: 5) { later.tap() }

        openTab("Mehr")
        let row = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "App mit")).firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertEqual(row.value as? String, "0", "Sperre ist nicht von Anfang an aus")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed, "Sperre lässt sich nicht einschalten")
        shot("sperre-01-schalter")

        let unlock = app.buttons["Entsperren"]
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "nach dem Hintergrund nicht gesperrt")
        shot("sperre-02-gesperrt")
        unlock.tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 10))
        XCTAssertTrue(row.isHittable, "nach dem Entsperren geht es nicht an derselben Stelle weiter")

        // Neustart ohne Server: gesperrt, danach der gespeicherte Stand
        server.stop()
        app.terminate()
        app.launch()
        XCTAssertTrue(unlock.waitForExistence(timeout: 40), "nach dem Neustart nicht gesperrt")
        unlock.tap()
        openTab("Mehr")
        expect("Eva Beispiel", "ohne Server fehlt der gespeicherte Stand")

        // Zu lange kein Kontakt: Gespeichertes ist weg, die Anmeldung bleibt
        app.terminate()
        app.launchArguments = base + ["-test-tage-offline", "8"]
        app.launch()
        XCTAssertTrue(user.waitForExistence(timeout: 40), "Offline-Stand ist nach einer Woche noch lesbar")
        expect("Deine Anmeldung bleibt bestehen")
        shot("sperre-03-zu-lange-offline")
        app.terminate()
        app.launchArguments = base
        app.launch()
        XCTAssertTrue(user.waitForExistence(timeout: 40), "gelöschter Stand ist wieder da")

        // Aufräumen für die übrigen Tests: Demo beenden löscht die Anmeldung, die Sperre wieder ausschalten
        app.buttons["Demo ansehen"].tap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "Sperre fehlt, obwohl noch eine Anmeldung gespeichert ist")
        unlock.tap()
        openTab("Mehr")
        // Halb unter der Leiste gilt die Zeile schon als antippbar, der Schalter aber nicht
        for _ in 0..<4 where !row.isHittable || row.frame.maxY > app.frame.maxY - 130 { app.swipeUp() }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: 5), .completed)
        tapScrolling("Demo beenden")
        XCTAssertTrue(user.waitForExistence(timeout: 10))
    }

    /// Ohne Übertragung bleibt ein Lieferschein nach dem Abmelden auf dem Gerät. Der nachgebaute Server kennt keine Lieferscheine.
    func testLieferscheinNachAbmelden() throws {
        let server = try LoginServer()
        defer { server.stop() }
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-test-server", "http://127.0.0.1:\(server.port)"]
        app.launch()
        let user = app.textFields["Benutzername"], password = app.secureTextFields["Passwort"], code = app.textFields["Code"]
        func signIn() {
            XCTAssertTrue(user.waitForExistence(timeout: 30))
            user.tap()
            user.typeText("eva")
            password.tap()
            password.typeText("geheim")
            app.buttons["Anmelden"].tap()
            XCTAssertTrue(code.waitForExistence(timeout: 10))
            code.tap()
            code.typeText("123456")
            app.buttons["Anmelden"].tap()
            XCTAssertTrue(app.buttons["Mehr"].firstMatch.waitForExistence(timeout: 20) || app.tabBars.buttons["Mehr"].exists, "nicht angemeldet")
            let later = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
            if later.waitForExistence(timeout: 5) { later.tap() }
        }
        signIn()
        openNotes()
        app.segmentedControls.buttons.element(boundBy: 3).tap()
        let name = app.textFields["Name oder Firma"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        // Auf dieser Seite schließt die Eingabetaste die Tastatur, „Fertig“ gibt es erst im Lieferschein
        name.typeText("Testkunde Nord\n")
        if isPhone { XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10), "Tastatur bleibt nach der Eingabetaste stehen") }
        let take = app.buttons["Diesen Kunden nehmen"]
        for _ in 0..<3 where !take.isHittable { app.swipeUp() }
        take.tap()
        expect("Wer war wann da?")
        app.buttons["Weiter zu: Arbeiten"].tap()
        let work = app.descendants(matching: .any)["Neue Arbeit"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        work.tap()
        work.typeText("Kabel verlegt")
        app.buttons["Eintragen"].tap()
        hideKeyboard()
        app.buttons["Schließen"].tap()
        expect("noch nicht auf dem Server")
        shot("abmelden-01-nicht-uebertragen")

        if isPhone { app.navigationBars.buttons.firstMatch.tap() } else { openTab("Mehr") }
        tapScrolling("Abmelden")
        let ask = app.alerts["Trotzdem abmelden?"]
        XCTAssertTrue(ask.waitForExistence(timeout: 20), "keine Warnung vor dem Abmelden")
        shot("abmelden-02-warnung")
        ask.buttons["Abmelden"].tap()
        XCTAssertTrue(user.waitForExistence(timeout: 10))
        expect("1 Lieferschein ist noch nicht auf dem Server")
        shot("abmelden-03-anmeldeseite")

        // In der Demo ist er nicht zu sehen
        app.buttons["Demo ansehen"].tap()
        openNotes()
        XCTAssertTrue(app.segmentedControls.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(element("Testkunde Nord").exists, "Lieferschein ist für andere sichtbar")
        if isPhone { app.navigationBars.buttons.firstMatch.tap() } else { openTab("Mehr") }
        tapScrolling("Demo beenden")

        signIn()
        openNotes()
        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Testkunde Nord' AND label CONTAINS 'Weiter ausfüllen'")).firstMatch
        for _ in 0..<3 where !draft.exists { app.swipeUp() }
        XCTAssertTrue(draft.waitForExistence(timeout: 10), "Lieferschein ist nach dem Abmelden weg")
        shot("abmelden-04-wieder-da")

        // Aufräumen für die übrigen Tests
        app.buttons["Testkunde Nord löschen"].tap()
        app.buttons["Löschen"].firstMatch.tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 10))
        if isPhone { app.navigationBars.buttons.firstMatch.tap() } else { openTab("Mehr") }
        tapScrolling("Abmelden")
        XCTAssertTrue(user.waitForExistence(timeout: 10))
    }

    /// Angefangene Eingaben gehen weder durch „Abbrechen“ noch durch Wischen still verloren
    func testEingabenVerwerfen() {
        launch()
        openTab("Kalender")
        app.buttons["Neuer Termin"].firstMatch.tap()
        let title = app.textFields["Titel, z. B. Montage TV-Lift"], cancel = app.buttons["Abbrechen"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        // Nichts eingetragen: schließt ohne Rückfrage
        Thread.sleep(forTimeInterval: 2)
        cancel.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), "leeres Formular schließt nicht sofort")

        app.buttons["Neuer Termin"].firstMatch.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Probe")
        app.navigationBars["Neuer Termin"].swipeDown(velocity: .fast)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Formular lässt sich trotz Eingaben wegwischen")
        cancel.tap()
        let ask = app.alerts["Eingaben verwerfen?"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "keine Rückfrage")
        shot("verwerfen-01-termin")
        ask.buttons["Weiter bearbeiten"].tap()
        XCTAssertEqual(title.value as? String, "Probe")
        cancel.tap()
        ask.buttons["Verwerfen"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10))

        // Unterblatt darf ungesicherte Werte im Urlaubskonto nicht überschreiben
        openTab("Mehr")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Urlaub'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Konten"].waitForExistence(timeout: 10))
        app.buttons["Konten"].tap()
        element("Lena Wagner").tap()
        expect("Stammdaten")
        let reason = app.textFields["Grund"]
        for _ in 0..<4 where !(reason.exists && reason.isHittable) { app.swipeUp(velocity: .slow) }
        reason.tap()
        reason.typeText("Nachtrag")
        let done = app.buttons["Fertig"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        let addDays = app.buttons["Freie Tage für Lena Wagner eintragen"]
        for _ in 0..<4 where !(addDays.exists && addDays.isHittable) { app.swipeUp(velocity: .slow) }
        addDays.tap()
        let save = app.navigationBars["Eintragen"].buttons["Sichern"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)], timeout: 10), .completed)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        for _ in 0..<4 where !(reason.exists && reason.isHittable) { app.swipeDown(velocity: .slow) }
        XCTAssertEqual(reason.value as? String, "Nachtrag", "Neuladen hat Ungesichertes überschrieben")
        shot("verwerfen-02-urlaubskonto")
        app.buttons["Schließen"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "keine Rückfrage im Urlaubskonto")
        ask.buttons["Verwerfen"].tap()
        XCTAssertTrue(reason.waitForNonExistence(timeout: 10))
        element("Lena Wagner").tap()
        expect("Stammdaten")
        app.buttons["Schließen"].tap()
        XCTAssertFalse(ask.waitForExistence(timeout: 2), "Rückfrage ohne Änderung")
        XCTAssertTrue(app.buttons["Schließen"].waitForNonExistence(timeout: 10))
    }

    /// Zuletzt angesehene Kunden verschwinden mit dem Abmelden
    func testZuletztAngesehenNachAbmelden() {
        launch()
        searchCustomers("Muster")
        element("Max Muster").tap()
        expect("Kontakt") // die Kartei liegt auf dem iPhone unterhalb des Bildes
        app.terminate()
        launch()
        openTab("Kunden")
        XCTAssertTrue(customerSearch.waitForExistence(timeout: 10))
        XCTAssertFalse(element("Zuletzt angesehen").exists, "Kunden der vorigen Sitzung in der Demo")
        searchCustomers("Muster")
        element("Max Muster").tap()
        expect("Kontakt") // die Kartei liegt auf dem iPhone unterhalb des Bildes
        openTab("Mehr")
        tapScrolling("Demo beenden")
        app.buttons["Demo ansehen"].tap()
        openTab("Kunden")
        XCTAssertTrue(customerSearch.waitForExistence(timeout: 10))
        XCTAssertFalse(element("Zuletzt angesehen").exists, "Kunden sind nach dem Abmelden noch da")
        shot("kunden-08-nach-abmelden")
    }

    // MARK: Mac-Ansicht (auf dem iPad quer nachgestellt)

    func testMacAnsicht() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Die Mac-Ansicht braucht die Breite eines iPads")
        XCUIDevice.shared.orientation = .landscapeLeft
        for look in ["hell", "dunkel"] {
            launch(["-mac-ansicht", "-darstellung", look])
            // Projekte
            expect("Beteiligte")
            expect("Dokumente und Pläne")
            expect("Angebot Beispiel.pdf")
            expect("Dateien aus dem Finder einfach hierher ziehen")
            shot("mac-01-projekt-\(look)")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Heimkino Untergeschoss'")).firstMatch.tap()
            expect("Jens Schmitz")
            app.buttons["Alle Ordner"].tap()
            expect("Pläne")
            app.navigationBars.buttons.firstMatch.tap()

            // Projektmappen aus ProMap: im Projekt und als eigener Eintrag
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Einbaulautsprecher Wohnbereich'")).firstMatch.tap()
            expect("Aufmaß Wohnzimmer", "Mappe im Projekt")
            shot("mac-08-mappe-im-projekt-\(look)")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Skizzen Heimkino'")).firstMatch.tap()
            XCTAssertTrue(app.buttons["Seite 3"].waitForExistence(timeout: 10), "Seiten der Mappe fehlen")
            shot("mac-09-mappe-\(look)")
            app.segmentedControls.buttons["Daten"].tap()
            let folders = app.textFields["Ordner oder Datei"]
            XCTAssertTrue(folders.waitForExistence(timeout: 10))
            folders.tap()
            folders.typeText("briefe")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Briefe'")).firstMatch.tap()
            expect("Anschreiben Vorlage.pdf")
            shot("mac-02-daten-\(look)")
            app.segmentedControls.buttons["Projekte"].tap()

            // Chat: Eingabefeld immer da, Eingabetaste sendet
            openTab("Chat")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Heimkino Untergeschoss'")).firstMatch.tap()
            expect("Kalibrierung mache ich übermorgen.")
            let field = app.textViews["Nachricht"].exists ? app.textViews["Nachricht"] : app.textFields["Nachricht"]
            XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isHittable, "Eingabefeld fehlt")
            field.tap()
            field.typeText("Test vom Mac")
            Thread.sleep(forTimeInterval: 1)
            app.typeText("\n") // getrennt, sonst kommt bei hoher Last alles in einem Stück an
            XCTAssertTrue(app.staticTexts["Test vom Mac"].waitForExistence(timeout: 10), "Eingabetaste sendet nicht")
            expectVisible(app.staticTexts["Test vom Mac"], above: field)
            shot("mac-03-chat-\(look)")
            app.buttons["Projekt öffnen"].tap()
            expect("Jens Schmitz", "nach „Projekt öffnen“")

            // Kalender
            openTab("Kalender")
            app.segmentedControls.buttons["Woche"].tap()
            XCTAssertTrue(app.staticTexts["08:00"].waitForExistence(timeout: 10) && app.staticTexts["20:00"].isHittable)
            shot("mac-04-kalender-\(look)")
            for view in ["Monat", "Übersicht", "Liste"] {
                app.segmentedControls.buttons[view].tap()
                shot("mac-05-\(view)-\(look)")
            }

            // Kunden
            openTab("Kunden")
            customerSearch.tap()
            customerSearch.typeText("Muster")
            element("Musterbau GmbH").tap()
            expect("Kunden-Nr. 11502")
            expect("WLAN-Access-Point")
            shot("mac-06-kunde-\(look)")
            openTab("Mehr")
            // Die Liste ist länger als der Bildschirm und lädt Zeilen erst beim Scrollen
            for _ in 0..<3 where !element("Darstellung").exists { app.collectionViews.firstMatch.swipeUp() }
            expect("Darstellung")
            shot("mac-07-mehr-\(look)")
            app.terminate()
        }
    }

    // MARK: Lieferscheine (iPad und iPhone)

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// iPad: eigener Reiter, iPhone: unter „Mehr“
    private func openNotes() {
        guard isPhone else { return openTab("LS") }
        openTab("Mehr")
        app.buttons["Lieferscheine"].firstMatch.tap()
    }

    /// Kunde aus dem Kalender, Zeiten, Arbeiten, Produkte, Unterschrift und Versand
    func testLieferschein() {
        if !isPhone { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(["-darstellung", "hell"])
        openNotes()
        let start = app.buttons["Lieferschein starten für Villa B"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Termin von heute fehlt")
        shot("lieferschein-01-kunde")
        start.tap()

        // Zeit: 08:00 bis 12:00 aus dem Termin, Lena nur die letzte Stunde als Helferin
        expect("Wer war wann da?")
        for name in ["Max Keller", "Tim Becker", "Lena Wagner"] { app.buttons[name].firstMatch.tap() }
        expect("4 Teamstunden (Max + Tim + Lena)")
        for _ in 0..<12 { app.buttons["Lena Beginn 15 Minuten später"].tap() }
        expect("4 Teamstunden (Max + Tim), 1 Einzelstunde (Lena)")
        let helper = app.switches["Helfer"].firstMatch
        if !helper.isHittable { isPhone ? app.swipeUp() : app.staticTexts["Bis"].swipeLeft() }
        helper.switches.firstMatch.exists ? helper.switches.firstMatch.tap() : helper.tap()
        expect("1 Helferstunde (Lena)")
        expect("Zusammen 9 Mitarbeiterstunden")
        // rechtes Ende ziehen
        let bar = app.buttons["Zeit von Tim Becker"]
        let end = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5))
        end.press(forDuration: 0.1, thenDragTo: end.withOffset(CGVector(dx: 120, dy: 0)))
        XCTAssertFalse((bar.value as? String ?? "").contains("bis 12:00"), "Balken lässt sich nicht ziehen")
        shot("lieferschein-02-zeit")
        if isPhone {
            // Senkrecht über einen Balken wischen scrollt die Seite und lässt die Zeit in Ruhe
            let time = bar.value as? String, y = bar.frame.minY
            let middle = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 20, dy: -150)))
            XCTAssertEqual(bar.value as? String, time, "Scrollen hat die Zeit verschoben")
            XCTAssertLessThan(bar.frame.minY, y - 40, "Seite scrollt auf dem Balken nicht")
            app.swipeDown()
        }
        app.buttons["Tag dazu"].tap()
        expect("an 2 Tagen")
        // Ein Tag ohne Zeiten verschwindet sofort, einer mit Zeiten erst nach der Rückfrage
        app.buttons["Diesen Tag löschen"].tap()
        if app.alerts.firstMatch.waitForExistence(timeout: 3) {
            shot("lieferschein-02c-tag-loeschen")
            app.alerts.buttons["Tag löschen"].tap()
        }
        expectGone("an 2 Tagen")

        // Arbeiten, viele auf einmal für eine zweite Seite
        app.buttons["Weiter zu: Arbeiten"].tap()
        let work = app.descendants(matching: .any)["Neue Arbeit"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        work.tap()
        work.typeText("TV-Wandhalter montiert neue Zeile Kabel im Technikraum verlegt und beschriftet")
        app.buttons["Eintragen"].tap()
        shot("lieferschein-03-arbeiten-tastatur")
        XCTAssertTrue(app.buttons["Schließen"].isHittable, "Kopfzeile ist mit Tastatur aus dem Bild gerutscht")
        hideKeyboard()
        for _ in 0..<32 { app.buttons["Kunde eingewiesen"].tap() }
        app.buttons["Skizze zeichnen"].tap()
        let paper = app.descendants(matching: .any)["Zeichenfläche"].firstMatch
        XCTAssertTrue(paper.waitForExistence(timeout: 10))
        draw(on: paper)
        app.buttons["Übernehmen"].tap()
        XCTAssertTrue(app.buttons["Skizze 1"].waitForExistence(timeout: 10))
        shot("lieferschein-03-arbeiten")

        app.buttons["Weiter zu: Produkte"].tap()
        let product = app.descendants(matching: .any)["Neues Produkt"].firstMatch
        XCTAssertTrue(product.waitForExistence(timeout: 10))
        product.tap()
        product.typeText("6 HDMI-Kabel, 25 m Koaxkabel, 77 Zoll Fernseher")
        app.buttons["Eintragen"].tap()
        shot("lieferschein-04-produkte-tastatur")
        hideKeyboard()
        reveal(app.textFields["Menge 77 Zoll Fernseher"])
        XCTAssertEqual(app.textFields["Menge HDMI-Kabel"].value as? String, "6")
        XCTAssertEqual(app.textFields["Menge Koaxkabel"].value as? String, "25")
        XCTAssertEqual(app.textFields["Menge 77 Zoll Fernseher"].value as? String, "1")
        app.buttons["HDMI-Kabel mehr"].tap()
        XCTAssertEqual(app.textFields["Menge HDMI-Kabel"].value as? String, "7")
        shot("lieferschein-04-produkte")

        app.buttons["Weiter zu: Abgleich"].tap()
        expect("Stimmt alles?")
        if !isPhone { expect("3 Positionen") }
        expect("Seite 1 von 3", "zwei Seiten Text und die Skizze")
        shot("lieferschein-05-abgleich")
        let sign = app.buttons["Passt, Kunde unterschreibt"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: sign)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, "Nummer oder Blatt fehlt")
        sign.tap()
        let confirm = app.buttons["Bestätigen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10) && !confirm.isEnabled, "Bestätigen ohne Unterschrift möglich")
        draw(on: app.descendants(matching: .any)["Unterschriftenfeld"].firstMatch)
        shot("lieferschein-06-unterschrift")
        if isPhone {
            XCUIDevice.shared.orientation = .landscapeLeft
            shot("lieferschein-06-unterschrift-quer")
            XCTAssertTrue(confirm.isHittable, "Quer ist „Bestätigen“ nicht erreichbar")
            XCUIDevice.shared.orientation = .portrait
        }
        confirm.tap()

        expect("Unterschrieben und gesperrt")
        XCTAssertFalse(app.buttons["2. Zeit"].isEnabled, "Nach der Unterschrift noch änderbar")
        let mail = app.textFields["E-Mail-Adresse des Kunden"]
        XCTAssertTrue(mail.waitForExistence(timeout: 10))
        mail.tap()
        mail.typeText("kunde@example.com")
        XCTAssertTrue(app.switches["AGB mitschicken"].exists)
        if isPhone {
            // Die Eingabetaste schließt die Tastatur auch, quer ist sie der einzige Weg
            mail.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Eingabetaste schließt die Tastatur nicht")
            mail.tap()
        }
        hideKeyboard()
        shot("lieferschein-07-versand")
        app.buttons["Senden und speichern"].tap()
        expect("Alles erledigt")
        shot("lieferschein-08-fertig")
        app.buttons["Fertig"].firstMatch.tap()

        let finished = app.buttons.matching(NSPredicate(format: "label CONTAINS 'LS-' AND label CONTAINS 'unterschrieben'")).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 10), "Abgeschlossener Lieferschein fehlt")
        finished.tap()
        XCTAssertTrue(app.buttons["Verschicken"].waitForExistence(timeout: 10))
        shot("lieferschein-09-ansehen")
    }

    /// Angefangener Lieferschein bleibt beim Schließen erhalten und lässt sich löschen
    func testLieferscheinEntwurf() {
        launch(["-darstellung", "dunkel"])
        if !isPhone { XCTAssertFalse(app.buttons["Nächste Seite"].exists, "Hochkant passen nicht alle Reiter in die Leiste") }
        openNotes()
        app.segmentedControls.buttons[isPhone ? "HIW" : "Aus HIW suchen"].tap()
        let search = app.textFields["Name, Straße, Ort oder Kundennummer"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Musterbau")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '11502'")).firstMatch.tap()
        expect("Wer war wann da?")
        app.buttons["Max Keller"].firstMatch.tap()
        expect("8 Einzelstunden (Max)")
        shot("lieferschein-10-hochkant-dunkel")
        // Noch einmal auf den Namen tippen lässt die Zeiten stehen, erst „entfernen“ nimmt sie heraus
        app.buttons["Max Keller"].firstMatch.tap()
        expect("8 Einzelstunden (Max)", "nach dem zweiten Tippen auf den Namen")
        app.buttons["Max Keller"].firstMatch.tap()
        let remove = app.buttons["Max entfernen"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        if isPhone { for _ in 0..<4 where !remove.isHittable { app.swipeUp() } }
        XCTAssertTrue(remove.isHittable, "„entfernen“ ist nicht zu sehen")
        shot("lieferschein-10b-entfernen")
        remove.tap()
        expectGone("8 Einzelstunden (Max)")
        if isPhone { app.swipeDown() }
        app.buttons["Max Keller"].firstMatch.tap()
        expect("8 Einzelstunden (Max)")
        app.buttons["Schließen"].tap()
        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Musterbau GmbH' AND label CONTAINS 'Weiter ausfüllen'")).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10), "Entwurf fehlt")
        shot("lieferschein-11-angefangen")
        draft.tap()
        expect("Was wurde gemacht?")
        app.buttons["5. Abgleich"].tap()
        isPhone ? expect("Stimmt alles?") : expect("8 Einzelstunden")
        shot("lieferschein-12-abgleich-hochkant")
        app.buttons["Schließen"].tap()
        app.buttons["Musterbau GmbH löschen"].tap()
        app.buttons["Löschen"].firstMatch.tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 10), "Entwurf ist noch da")
    }

    /// Start aus einem HIW-Auftrag: Positionen teilweise und ganz übernehmen, dazu Vorschläge antippen
    func testLieferscheinAuftrag() {
        if !isPhone { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(["-darstellung", "hell"])
        openNotes()
        app.segmentedControls.buttons[isPhone ? "Auftrag" : "Offener Auftrag"].tap()
        app.buttons["Offenen Auftrag suchen"].tap()
        let order = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Auftrag 71198'")).firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 10), "Auftrag fehlt in der Suche")
        order.tap()
        expect("Wer war wann da?")

        app.buttons["4. Produkte"].tap()
        expect("Auftrag 71198 vom 02.12.2026")
        app.buttons["Auswählen"].tap()
        let points = app.buttons["Ubiquiti WLAN-Access-Point"]
        XCTAssertTrue(points.waitForExistence(timeout: 10), "Position fehlt")
        expect("2 von 6 offen")
        points.tap()
        app.buttons["Ubiquiti WLAN-Access-Point weniger"].tap()
        shot("lieferschein-13-auftrag")
        app.buttons["1 Position übernehmen"].tap()
        let amount = app.textFields["Menge Ubiquiti WLAN-Access-Point"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10))
        XCTAssertEqual(amount.value as? String, "1")
        app.buttons["Alles übernehmen"].tap()
        XCTAssertEqual(amount.value as? String, "2", "Rest nicht dazugezählt")
        reveal(app.textFields["Menge Samsung Display 85 Zoll Besprechung"])
        XCTAssertEqual(app.textFields["Menge Samsung Display 85 Zoll Besprechung"].value as? String, "1")
        XCTAssertFalse(app.buttons["Alles übernehmen"].exists, "Auftrag ließe sich doppelt übernehmen")

        // Anderer Auftrag: getippte Menge gilt sofort, Arbeitszeit kommt zu den Arbeiten
        app.buttons["Auswählen"].tap()
        app.buttons["Anderer Auftrag"].tap()
        let other = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Auftrag 71240'")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.tap()
        let beamer = app.buttons["Epson Laser-Beamer 4K"]
        XCTAssertTrue(beamer.waitForExistence(timeout: 10), "Positionen des anderen Auftrags fehlen")
        app.buttons["Montage Heimkino (Std.)"].tap()
        beamer.tap()
        let typed = app.textFields["Menge Epson Laser-Beamer 4K"]
        XCTAssertTrue(typed.waitForExistence(timeout: 10))
        typed.tap()
        typed.typeText("5")
        app.buttons["2 Positionen übernehmen"].tap()
        XCTAssertTrue(beamer.waitForNonExistence(timeout: 10), "Auswahl schließt nicht beim ersten Tipp")
        reveal(typed)
        XCTAssertTrue(typed.waitForExistence(timeout: 10))
        XCTAssertEqual(typed.value as? String, "5", "Getippte Menge ersetzt die alte nicht")

        // Vorschläge: Leiste und ganze Liste
        app.buttons["Koaxialkabel Vollkupfer"].tap()
        reveal(app.textFields["Menge Koaxialkabel Vollkupfer"])
        XCTAssertTrue(app.textFields["Menge Koaxialkabel Vollkupfer"].waitForExistence(timeout: 10))
        app.buttons["Alle Vorschläge"].tap()
        app.collectionViews.buttons["Sonos Port schwarz"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Sonos Port schwarz, 1"].waitForExistence(timeout: 10), "Liste zeigt nicht, was eingetragen ist")
        shot("lieferschein-14-vorschlaege")
        app.buttons["Fertig"].firstMatch.tap()
        shot("lieferschein-15-produkte-auftrag")
        app.buttons["3. Arbeiten"].tap()
        app.buttons["Netzwerkdose gesetzt"].tap()
        reveal(app.buttons["Netzwerkdose gesetzt löschen"])
        XCTAssertTrue(app.buttons["Netzwerkdose gesetzt löschen"].waitForExistence(timeout: 10), "Vorgeschlagene Arbeit fehlt")
        XCTAssertTrue(app.buttons["Montage Heimkino (Std.) löschen"].exists, "Leistung aus dem Auftrag fehlt")
        app.buttons["Vorschau"].tap()
        expect("Seite 1 von 1")
        shot("lieferschein-16-pdf-auftrag")
        app.buttons["Fertig"].firstMatch.tap()
    }

    private func hideKeyboard() {
        // iPhone: eigener Knopf über der Tastatur
        if isPhone {
            let done = app.buttons["Tastatur schließen"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5), "Knopf zum Schließen der Tastatur fehlt")
            done.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Tastatur lässt sich nicht schließen")
            return
        }
        let key = app.keyboards.buttons["Tastatur ausblenden"].firstMatch
        if key.waitForExistence(timeout: 3) { key.tap() }
    }

    /// Auf dem iPhone ist die Seite länger als der Bildschirm
    private func reveal(_ element: XCUIElement) {
        guard isPhone, !element.waitForExistence(timeout: 2) else { return }
        for _ in 0..<6 where !element.exists { app.swipeUp(velocity: .slow) }
    }

    private func draw(on area: XCUIElement) {
        let points = [(0.2, 0.6), (0.35, 0.3), (0.45, 0.7), (0.6, 0.35), (0.75, 0.6)]
        for (a, b) in zip(points, points.dropFirst()) {
            area.coordinate(withNormalizedOffset: CGVector(dx: a.0, dy: a.1))
                .press(forDuration: 0.05, thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: b.0, dy: b.1)))
        }
    }

    // MARK: Archiv

    private var projectSearch: XCUIElement { app.searchFields["Kunde oder Projekt"] }

    private func searchProjects(_ text: String) {
        if !projectSearch.exists { app.collectionViews.firstMatch.swipeDown() } // auf dem iPad in der linken Spalte
        XCTAssertTrue(projectSearch.waitForExistence(timeout: 10), "Projektsuche fehlt")
        projectSearch.tap()
        projectSearch.typeText(text)
    }

    private func tapScrolling(_ title: String) {
        let button = app.buttons[title].firstMatch
        for _ in 0..<6 where !(button.exists && button.isHittable) { app.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: 10), "\(title) fehlt")
        button.tap()
    }

    // MARK: Urlaub

    /// Anträge entscheiden, Konto, Kalender, Regeln, eigener Antrag und Überstunden als Freizeit
    func testUrlaub() {
        launch()
        openTab("Mehr")
        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Urlaub'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10), "„Urlaub“ fehlt unter „Mehr“")
        shot("urlaub-01-mehr")
        entry.tap()

        // Tim ist an dem Tag eingeplant und möchte Überstunden abbauen
        expect("Tim Becker")
        expect("Sara Yilmaz")
        shot("urlaub-02-antraege")
        element("Tim Becker").tap()
        expect("Eingeplant: [Tim Becker] Screens montieren")
        expect("Überstunden, 16 Std. 30 Min.")
        shot("urlaub-03-antrag-tim")
        app.buttons["Genehmigen"].tap()
        expectHidden("Eingeplant")

        // Ablehnen geht nur mit Grund
        element("Sara Yilmaz").tap()
        XCTAssertTrue(app.buttons["Ablehnen"].waitForExistence(timeout: 10))
        app.buttons["Ablehnen"].tap()
        XCTAssertFalse(app.buttons["Ablehnung senden"].isEnabled, "Ablehnen ohne Grund möglich")
        let reason = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Grund, den der Mitarbeiter sieht'")).firstMatch
        reason.tap()
        reason.typeText("Messe in dieser Woche")
        shot("urlaub-04-ablehnen")
        // Mit Bildschirmtastatur liegt „Ablehnung senden“ darunter
        let done = app.buttons["Fertig"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        app.buttons["Ablehnung senden"].tap()
        expect("Alles erledigt")
        expect("Grund: Messe in dieser Woche")
        shot("urlaub-05-entschieden")

        app.buttons["Konten"].tap()
        expect("Lena Wagner")
        shot("urlaub-06-konten")
        element("Lena Wagner").tap()
        expect("Stammdaten")
        shot("urlaub-07-konto")
        app.swipeUp()
        shot("urlaub-08-stammdaten")
        app.buttons["Schließen"].tap()

        app.segmentedControls.buttons["Kalender"].tap()
        expect("Nicht da")
        app.buttons["Nächster Monat"].tap()
        expect("Lena Wagner")
        shot("urlaub-09-kalender")

        app.buttons["Regeln"].tap()
        expect("Betriebsferien und Sperrzeiten")
        expect("Weihnachten")
        shot("urlaub-10-regeln")
        app.buttons["Weihnachten entfernen"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "Betriebsferien verschwinden ohne Rückfrage")
        shot("urlaub-10b-rueckfrage")
        app.alerts.buttons["Abbrechen"].tap()
        expect("Weihnachten")
        app.buttons["Fertig"].tap()

        app.segmentedControls.buttons["Mein"].tap()
        expect("Resturlaub")
        shot("urlaub-11-mein")
        app.buttons["Urlaub beantragen"].tap()
        expect("Arbeitstage")
        shot("urlaub-12-antrag")
        let send = app.buttons["Senden"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)], timeout: 10),
                       .completed, "Der vorgeschlagene Tag lässt sich nicht beantragen")
        send.tap()
        expect("beantragt, noch nicht abgezogen")

        // Der Chef genehmigt seinen eigenen Antrag
        app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Anträge'")).firstMatch.tap()
        expect("Erholungsurlaub, 1 Tag")
        element("Erholungsurlaub, 1 Tag").tap()
        XCTAssertTrue(app.buttons["Genehmigen"].waitForExistence(timeout: 10))
        shot("urlaub-12b-eigener-antrag")
        app.buttons["Genehmigen"].tap()
        expect("Alles erledigt")

        // Vom Stundenkonto in denselben Antrag
        app.navigationBars.buttons.firstMatch.tap()
        element("Meine Überstunden").tap()
        XCTAssertTrue(app.buttons["Als Freizeit nehmen"].waitForExistence(timeout: 10))
        shot("urlaub-13-ueberstunden")
        app.buttons["Als Freizeit nehmen"].tap()
        expect("Konto danach")
        expect("Dein Urlaub bleibt unberührt")
        shot("urlaub-14-freizeit")
    }

    /// Große Schrift und heller Modus: nichts abgeschnitten
    func testUrlaubGrosseSchrift() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL", "-darstellung", "hell"])
        openTab("Mehr")
        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Urlaub'")).firstMatch
        XCTAssertTrue(app.buttons["Lieferscheine"].firstMatch.waitForExistence(timeout: 10) || !isPhone)
        // Steht bei großer Schrift unter den Lieferscheinen und damit nicht mehr im Bild
        for _ in 0..<4 where !(entry.exists && entry.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        expect("Tim Becker")
        shot("urlaub-gross-01-antraege")
        element("Tim Becker").tap()
        expect("Eingeplant")
        shot("urlaub-gross-02-antrag")
        app.buttons["Schließen"].tap()
        app.segmentedControls.buttons["Mein"].tap()
        expect("Resturlaub")
        shot("urlaub-gross-03-mein")
    }

    func testArchiv() {
        launch()
        openTab("Projekte")
        expect("Heimkino Untergeschoss")
        XCTAssertFalse(element("Gartenbeschallung").exists, "archiviertes Projekt steht in der Übersicht")
        element("Heimkino Untergeschoss").tap()
        expect("Projekt-Chat")
        tapScrolling("Projekt archivieren")
        XCTAssertTrue(app.alerts["Projekt archivieren?"].waitForExistence(timeout: 10))
        shot("archiv-01-frage")
        app.alerts.buttons["Archivieren"].tap()
        expect("Digital Signage Wartezimmer", "nach dem Archivieren in der Übersicht")
        expectGone("Heimkino Untergeschoss", "nach dem Archivieren")
        shot("archiv-02-uebersicht")

        searchProjects("Heimkino")
        expect("Archiviert", "in der Trefferliste")
        shot("archiv-03-suche")
        element("Heimkino Untergeschoss").tap()
        expect("Archiviert, nur zum Ansehen")
        XCTAssertFalse(app.buttons["Fotos hinzufügen"].exists)
        XCTAssertFalse(app.buttons["Dokument hinzufügen"].exists)
        shot("archiv-04-projekt")
        tapScrolling("Projekt wiederherstellen")
        expectGone("Projekt wiederherstellen", "nach dem Wiederherstellen")
        // Mit den Knöpfen zum Hinzufügen wird die Seite länger, der Knopf rutscht nach unten aus dem Bild
        for _ in 0..<4 where !app.buttons["Projekt archivieren"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Projekt archivieren"].waitForExistence(timeout: 10), "nicht wiederhergestellt")
        expectGone("Archiviert, nur zum Ansehen")
        shot("archiv-05-wiederhergestellt")
    }

    // MARK: Projektmappen aus ProMap

    func testProjektmappen() {
        launch()
        openTab("Projekte")
        expect("Skizzen Heimkino", "Mappe ohne Projekt als eigener Eintrag")
        XCTAssertFalse(element("Aufmaß Wohnzimmer").exists, "zugeordnete Mappe steht in der Projektliste")
        shot("promap-01-liste")

        // Text auf einer Seite; die Mappe steht in einem Projekt
        searchProjects("Nische")
        expect("Aufmaß Wohnzimmer")
        expect("Gefunden auf Seite 1")
        expect("Einbaulautsprecher Wohnbereich")
        shot("promap-02-suche")
        element("Aufmaß Wohnzimmer").tap()
        XCTAssertTrue(app.buttons["Seite 1, Suchtext gefunden"].waitForExistence(timeout: 10))
        shot("promap-03-treffer")
        app.terminate()

        // Einem Projekt mit anderem Namen zuordnen
        launch()
        openTab("Projekte")
        element("Skizzen Heimkino").tap()
        expect("nur zum Ansehen")
        app.buttons["Seite 2"].tap()
        expect("2 von 3")
        shot("promap-04-seite")
        app.buttons["Nächste Seite"].tap()
        expect("3 von 3")
        XCTAssertFalse(app.buttons["Nächste Seite"].isEnabled)
        app.buttons["Schließen"].tap()
        app.buttons["Projekt zuordnen"].tap()
        expect("Kein Projekt")
        shot("promap-05-zuordnen")
        element("Heimkino Untergeschoss").tap()
        XCTAssertTrue(app.buttons["Projekt Heimkino Untergeschoss, Zuordnung ändern"].waitForExistence(timeout: 10))
        shot("promap-06-zugeordnet")
        app.navigationBars.buttons.firstMatch.tap()
        expect("Digital Signage Wartezimmer")
        expectGone("Skizzen Heimkino", "nach dem Zuordnen in der Projektliste")

        // Im Projekt ansehen und abschließen
        element("Heimkino Untergeschoss").tap()
        expect("Projekt-Chat")
        expect("Skizzen Heimkino", "im Projekt")
        shot("promap-07-projekt")
        element("Skizzen Heimkino").tap()
        tapScrolling("Projektmappe abschließen")
        XCTAssertTrue(app.alerts["Projektmappe abschließen?"].waitForExistence(timeout: 10))
        app.alerts.buttons["Abschließen"].tap()
        expect("Projekt-Chat", "nach dem Abschließen wieder im Projekt")
        expectGone("Skizzen Heimkino", "nach dem Abschließen")
        shot("promap-08-abgeschlossen")
    }

    // MARK: Untere Leiste

    /// Ab iOS 26 steht „Mehr“ rechts in einer eigenen Blase, abgesetzt von den übrigen Reitern
    func testUntereLeiste() throws {
        launch()
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPad hat die Leiste oben")
        for tab in ["Projekte", "Chat", "Kalender", "Kunden", "Mehr"] {
            openTab(tab)
            shot("leiste-\(tab)")
        }
        XCTAssertFalse(app.tabBars.buttons["Content"].exists)
        let kunden = app.buttons["Kunden"].firstMatch.frame, mehr = app.buttons["Mehr"].firstMatch.frame
        if #available(iOS 26.0, *) {
            XCTAssertGreaterThan(mehr.minX, kunden.maxX, "„Mehr“ ist nicht abgesetzt")
            XCTAssertEqual(mehr.width, mehr.height, accuracy: 12, "„Mehr“ ist nicht rund")
        }
        // Die Liste ist länger als der Bildschirm und lädt Zeilen erst beim Scrollen
        for _ in 0..<4 where !element("Darstellung").exists { app.swipeUp() }
        expect("Darstellung")
        XCUIDevice.shared.orientation = .landscapeLeft
        shot("leiste-quer")
    }

    /// Unter „Mehr“ steht ganz unten nur die Versionsnummer, ohne Build-Nummer
    func testVersionsnummer() {
        for look in ["hell", "dunkel"] {
            launch(["-darstellung", look])
            openTab("Mehr")
            let version = app.staticTexts.matching(NSPredicate(format: "label MATCHES 'Version: [0-9]+\\\\.[0-9]+\\\\.[0-9]+'")).firstMatch
            for _ in 0..<4 where !(version.exists && version.isHittable) { app.swipeUp() }
            XCTAssertTrue(version.waitForExistence(timeout: 10), "Versionsnummer fehlt")
            // iOS meldet als Rahmen die ganze Listenzeile, „rechts“ zeigt deshalb nur das Bild
            XCTAssertGreaterThan(version.frame.minY, app.buttons["Demo beenden"].frame.midY, "Versionsnummer steht nicht ganz unten")
            shot("version-\(look)")
            app.terminate()
        }
    }

    // MARK: Neuigkeiten

    private var bell: XCUIElement { app.buttons["Neuigkeiten"].firstMatch }

    /// Läuft auf iPhone und iPad
    func testNeuigkeiten() {
        launch()
        XCTAssertTrue(bell.waitForExistence(timeout: 10), "Glocke fehlt")
        let before = bell.label
        XCTAssertTrue(before.contains("nur für dich") && before.hasSuffix("3 für alle"), before)
        for tab in ["Projekte", "Chat", "Kalender", "Kunden", "Mehr"] {
            openTab(tab)
            XCTAssertTrue(bell.waitForExistence(timeout: 10) && bell.isHittable, "Glocke fehlt in \(tab)")
            shot("neu-01-\(tab)")
        }
        bell.tap()
        expect("Nur für dich")
        expect("Verstärker tauschen")
        expect("Anträge warten auf dich")
        expect("Neues für alle")
        shot("neu-02-liste")

        // Zeile antippen öffnet den Chat; Termine gelten danach als gelesen
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Heimkino Untergeschoss'")).firstMatch.tap()
        expect("Kalibrierung mache ich übermorgen.", "nach dem Antippen der Neuigkeit")
        shot("neu-03-chat")
        openTab("Mehr")
        let after = NSPredicate(format: "label ENDSWITH '1 für alle'")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: after, object: bell)], timeout: 10), .completed, bell.label)
        bell.tap()
        expect("Firmen-Chat")
        expectGone("Verstärker tauschen", "nach dem Lesen")
        shot("neu-04-gelesen")
    }

    // MARK: Dateien

    /// Läuft auf iPhone und iPad (dort Ordnerliste links, Inhalt rechts)
    func testDaten() {
        launch()
        openTab("Projekte")
        expect("Heimkino Untergeschoss")
        shot("daten-01-projekte")
        app.segmentedControls.buttons["Daten"].tap()
        expect("Vorlagen")
        expect("Preislisten")
        expectGone("Heimkino Untergeschoss", "im Bereich Daten")
        shot("daten-02-uebersicht")
        element("Vorlagen").tap()
        expect("Angebot Vorlage.pdf")
        Thread.sleep(forTimeInterval: 2)
        shot("daten-03-ordner")
        element("Briefe").tap()
        expect("Anschreiben Vorlage.pdf")
        shot("daten-04-unterordner")
        element("Anschreiben Vorlage.pdf").tap()
        Thread.sleep(forTimeInterval: 3)
        shot("daten-05-pdf")
        app.navigationBars.buttons.firstMatch.tap()
        expect("Anschreiben Vorlage.pdf")

        if !app.segmentedControls.buttons["Projekte"].exists {
            for _ in 0..<2 {
                app.navigationBars.buttons.firstMatch.tap()
                Thread.sleep(forTimeInterval: 1)
            }
        }
        // neuer Ordner auf der obersten Ebene
        app.navigationBars.buttons["Hinzufügen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Neuer Ordner"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1) // Menü klappt noch auf
        app.buttons["Neuer Ordner"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Montagevideos")
        app.alerts.buttons["Anlegen"].tap()
        expect("Montagevideos")
        shot("daten-06-neuer-ordner")

        app.segmentedControls.buttons["Projekte"].tap()
        expect("Skizzen Heimkino", "nach dem Zurückschalten")
        // liegt mit eingeblendetem Suchfeld unter dem sichtbaren Rand
        for _ in 0..<4 where !element("Heimkino Untergeschoss").exists { app.swipeUp() }
        expect("Heimkino Untergeschoss", "nach dem Zurückschalten")
        element("Heimkino Untergeschoss").tap()
        expect("Projekt-Chat")
        shot("daten-07-projekt")
    }

    /// Suche unter „Daten“: gleiches Feld an gleicher Stelle wie bei „Projekte“, findet auch in Unterordnern
    func testDatenSuche() {
        launch()
        openTab("Projekte")
        expect("Heimkino Untergeschoss")
        if !projectSearch.exists { app.collectionViews.firstMatch.swipeDown() } // auf dem iPad in der linken Spalte
        XCTAssertTrue(projectSearch.waitForExistence(timeout: 10), "Projektsuche fehlt")
        // Ganz nach oben und zur Ruhe kommen lassen: Nach dem Einblenden ist die große Überschrift evtl. noch eingeklappt
        app.collectionViews.firstMatch.swipeDown()
        Thread.sleep(forTimeInterval: 2)
        let before = projectSearch.frame
        app.segmentedControls.buttons["Daten"].tap()
        expect("Vorlagen")
        let search = app.searchFields["Ordner oder Datei"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Suchfeld unter „Daten“ fehlt oder ist verborgen")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(search.frame.minY, before.minY, accuracy: 1, "Suchfeld springt beim Umschalten")
        XCTAssertEqual(search.frame.width, before.width, accuracy: 1)
        shot("suche-daten-01-feld")
        search.tap()
        search.typeText("vorlage")
        expect("Anschreiben Vorlage.pdf", "aus dem Unterordner Briefe")
        expect("Vorlagen › Briefe")
        expectGone("Preislisten", "in den Treffern")
        shot("suche-daten-02-treffer")
        element("Anschreiben Vorlage.pdf").tap()
        Thread.sleep(forTimeInterval: 3)
        shot("suche-daten-03-pdf")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        // Zeichen für Zeichen: Löschen und Tippen in einem Rutsch verschluckt auf dem iPad Buchstaben
        func replace(_ count: Int, with text: String) {
            for _ in 0..<count { search.typeText(XCUIKeyboardKey.delete.rawValue) }
            Thread.sleep(forTimeInterval: 1)
            for c in text { search.typeText(String(c)) }
        }
        replace(10, with: "gibtesnicht")
        expect("Nichts gefunden")
        replace(11, with: "briefe")
        element("Briefe").tap()
        expect("Anschreiben Vorlage.pdf", "im geöffneten Ordner")
        shot("suche-daten-04-ordner")
    }

    /// Teilen-Menü: PDF aus der Vorschau an „Jokesch“ schicken und in einem Projektordner speichern
    func testTeilen() {
        launch()
        openTab("Projekte")
        app.segmentedControls.buttons["Daten"].tap()
        element("Vorlagen").tap()
        // nicht der Reiter „Jokesch“ der App selbst, sondern die Zelle in der App-Reihe des Teilen-Menüs
        let target = app.cells.matching(NSPredicate(format: "label == 'Jokesch'")).firstMatch
        // Die PDF-Vorschau bleibt im Simulator manchmal weiß und öffnet dann kein Teilen-Menü: Datei neu öffnen
        for attempt in 1...3 {
            element("Angebot Vorlage.pdf").tap()
            // Der Teilen-Knopf wandert beim Laden der PDF von oben nach unten; erst danach tippen
            _ = app.buttons["Suchen"].waitForExistence(timeout: 20)
            Thread.sleep(forTimeInterval: 1)
            let share = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'share' OR label IN {'Teilen', 'Share'}")).firstMatch
            XCTAssertTrue(share.waitForExistence(timeout: 20), "Teilen-Knopf der Vorschau fehlt")
            share.tap()
            if target.waitForExistence(timeout: 20) || attempt == 3 { break }
            shot("teilen-00-versuch-\(attempt)-ohne-menue")
            app.navigationBars.buttons.firstMatch.tap()
            expect("Angebot Vorlage.pdf")
        }
        XCTAssertTrue(target.exists, "„Jokesch“ fehlt im Teilen-Menü")
        shot("teilen-01-menue")
        target.tap()
        // Der erste Start der Erweiterung dauert auf einem frischen Simulator länger als 10 Sekunden
        _ = app.staticTexts["Wohin speichern?"].waitForExistence(timeout: 40)
        expect("Wohin speichern?")
        expect("Angebot Vorlage")
        expect("Heimkino Untergeschoss")
        shot("teilen-02-ziel")
        app.staticTexts["Lichtsteuerung"].firstMatch.tap()
        let documents = app.staticTexts["Dokumente"].firstMatch
        XCTAssertTrue(documents.waitForExistence(timeout: 10))
        shot("teilen-03-projekt")
        documents.tap()
        let save = app.buttons["In „Dokumente“ speichern"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        expect("Gespeichert")
        shot("teilen-04-gespeichert")
        expectGone("Wohin speichern?")
    }

    func testVorschaubilderUndLoeschen() {
        launch()
        openTab("Projekte")
        element("Heimkino Untergeschoss").tap()
        let files = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dateien'")).firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()
        expect("Pläne")
        element("Pläne").tap()
        expect("Grundriss Beispiel.pdf")
        Thread.sleep(forTimeInterval: 2)
        shot("dateien-01-plaene")
        app.navigationBars.buttons.firstMatch.tap()
        element("Fotos").tap()
        expect("Foto 2026-12-10")
        Thread.sleep(forTimeInterval: 2)
        shot("dateien-02-fotos")
        app.cells.containing(NSPredicate(format: "label CONTAINS 'Foto 2026-12-10'")).firstMatch.swipeLeft()
        let delete = app.buttons["Löschen"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        shot("dateien-03-wischen")
        delete.tap()
        expect("Die Datei wird gelöscht.")
        app.buttons.matching(identifier: "Löschen").allElementsBoundByIndex.last { $0.isHittable }?.tap()
        expectGone("Foto 2026-12-10")
        expect("Foto 2026-12-11")
        expect("Foto 2026-12-12")
        shot("dateien-04-geloescht")
    }
}

/// Nachgebaute Anmeldung: Passwort stimmt immer, danach wird der Code 123456 verlangt
private final class LoginServer {
    private let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() throws {
        listener = try NWListener(using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            Self.read(c, Data())
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 10) == .success else { throw URLError(.cannotConnectToHost) }
    }

    func stop() { listener.cancel() }

    private static func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, finished, error in
            let all = sofar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            guard let head = text.range(of: "\r\n\r\n") else {
                if finished || error != nil { c.cancel() } else { read(c, all) }
                return
            }
            let length = text[..<head.lowerBound].lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            if text[head.upperBound...].utf8.count < length, !finished, error == nil { return read(c, all) }
            let (status, body) = answer(String(text.prefix { $0 != "\r" }), String(text[head.upperBound...]))
            let reply = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }

    private static func answer(_ line: String, _ body: String) -> (Int, String) {
        let user = #"{"id":"11111111-1111-4111-8111-111111111111","username":"eva","displayName":"Eva Beispiel","role":"mitarbeiter","active":true}"#
        if line.contains("/auth/login") {
            if body.contains("123456") { return (200, #"{"token":"test","user":\#(user)}"#) }
            if body.contains("\"code\"") { return (401, #"{"error":"Der Code stimmt nicht oder wurde schon benutzt.","codeRequired":"admin"}"#) }
            return (401, #"{"error":"Bitte zuerst die App aktualisieren.","codeRequired":"admin"}"#)
        }
        if line.contains("/api/me ") { return (200, user) }
        return (404, #"{"error":"Gibt es im Test nicht"}"#)
    }
}
