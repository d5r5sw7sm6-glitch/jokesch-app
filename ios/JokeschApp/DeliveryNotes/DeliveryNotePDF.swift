import CoreText
import PDFKit
import SwiftUI

/// Erzeugt den Lieferschein als PDF (A4). Lange Listen laufen auf beliebig viele Seiten weiter.
@MainActor
struct DeliveryNotePDF {
    let note: DeliveryNote
    let company: DeliveryNoteInfo.Company

    private static let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    private static let left: CGFloat = 45, right: CGFloat = 550
    private static let bottom: CGFloat = 770
    private var width: CGFloat { Self.right - Self.left }

    private typealias Draw = (UIGraphicsPDFRendererContext) -> Void

    private static let blue = UIColor(hex: 0x1C74B3), gray = UIColor(hex: 0x575D66), line = UIColor(hex: 0xDDE0E5), black = UIColor(hex: 0x0A0A0B)

    private static func font(_ size: CGFloat, _ weight: String = "Regular") -> UIFont {
        UIFont(name: "Poppins-\(weight)", size: size) ?? .systemFont(ofSize: size)
    }

    private static func text(_ s: String, _ size: CGFloat = 10.5, _ weight: String = "Regular", _ color: UIColor = black,
                             _ alignment: NSTextAlignment = .left) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.lineSpacing = 1
        return NSAttributedString(string: s, attributes: [.font: font(size, weight), .foregroundColor: color, .paragraphStyle: p])
    }

    private static func height(_ s: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    private static func draw(_ s: NSAttributedString, _ rect: CGRect) {
        s.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private var customerName: String { note.customer.name.trimmingCharacters(in: .whitespaces) }
    private var title: String { "Lieferschein" + (note.number.map { " \($0)" } ?? " (Entwurf)") }
    private var date: String { Self.day(note.closing?.date ?? Date()) }
    private static func day(_ d: Date) -> String {
        d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(Locale(identifier: "de_DE")))
    }

    // MARK: Seiten aufbauen

    /// Sammelt, was auf welche Seite kommt; erst danach steht „Seite x von y“ fest.
    @MainActor
    private final class Layout {
        var pages: [[Draw]] = [[]]
        var y: CGFloat = 40
        /// Kopf ab Seite 2, liefert die Höhe, ab der es weitergeht
        let continuation: (Layout) -> Void
        init(continuation: @escaping (Layout) -> Void) { self.continuation = continuation }

        func add(_ height: CGFloat, _ draw: @escaping (CGFloat) -> Draw) {
            pages[pages.count - 1].append(draw(y))
            y += height
        }
        func newPage() {
            pages.append([])
            y = 40
            continuation(self)
        }
        var rest: CGFloat { DeliveryNotePDF.bottom - y }
    }

    func data() -> Data {
        let layout = Layout { l in
            let (left, right) = (DeliveryNotePDF.left, DeliveryNotePDF.right)
            l.add(30) { y in { c in
                Self.draw(Self.text(title, 9, "Regular", Self.gray), CGRect(x: left, y: y, width: 200, height: 14))
                Self.draw(Self.text(customerName, 9, "Regular", Self.gray, .right), CGRect(x: left + 200, y: y, width: right - left - 200, height: 14))
                Self.rule(c, y + 19)
            } }
        }
        head(layout)
        times(layout)
        works(layout)
        products(layout)
        sketches(layout)
        closing(layout)

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "\(title), \(customerName)", kCGPDFContextAuthor as String: company.name]
        return UIGraphicsPDFRenderer(bounds: Self.page, format: format).pdfData { c in
            for (i, draws) in layout.pages.enumerated() {
                c.beginPage()
                for d in draws { d(c) }
                foot(c, i + 1, layout.pages.count)
            }
        }
    }

    private static func rule(_ c: UIGraphicsPDFRendererContext, _ y: CGFloat, _ from: CGFloat = left, _ to: CGFloat = right, _ color: UIColor = line) {
        c.cgContext.setStrokeColor(color.cgColor)
        c.cgContext.setLineWidth(0.75)
        c.cgContext.strokeLineSegments(between: [CGPoint(x: from, y: y), CGPoint(x: to, y: y)])
    }

    private static let logoSize = CGSize(width: 200, height: 200 * 67.6 / 415)
    /// Direkt im PDF gefärbt würde das Logo ein schwarzer Balken. Achtfach aufgelöst bleibt es auch im Druck scharf.
    private static let logo: UIImage? = {
        guard let image = UIImage(named: "Logo")?.withTintColor(black, renderingMode: .alwaysOriginal) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 8
        format.opaque = false
        return UIGraphicsImageRenderer(size: logoSize, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: logoSize)) }
    }()

    private func head(_ l: Layout) {
        let sender = Self.text([company.street, company.city, "Telefon \(company.phone)", company.email].joined(separator: "\n"), 9, "Regular", Self.gray, .right)
        l.add(72) { y in { _ in
            // Die Vorlage hat links Leerraum, das Logo soll mit dem Text abschließen
            Self.logo?.draw(in: CGRect(origin: CGPoint(x: Self.left - 11, y: y), size: Self.logoSize))
            Self.draw(sender, CGRect(x: Self.left + 250, y: y, width: width - 250, height: 64))
        } }
        let c = note.customer
        let address = NSMutableAttributedString(attributedString: Self.text(customerName, 10.5, "SemiBold"))
        for part in [c.contact, c.street, c.city] where !part.isEmpty { address.append(Self.text("\n" + part)) }
        var details = ["Datum \(date)"]
        if let nr = c.hiwNr { details.append("Kundennummer \(nr)") }
        if !note.orderNumbers.isEmpty { details.append("Auftrag " + note.orderNumbers.map(String.init).joined(separator: ", ")) }
        let meta = Self.text(details.joined(separator: "\n"), 10.5, "Regular", Self.black, .right)
        let h = max(Self.height(address, 320), Self.height(meta, 170))
        l.add(h + 18) { y in { _ in
            Self.draw(address, CGRect(x: Self.left, y: y, width: 320, height: h))
            Self.draw(meta, CGRect(x: Self.right - 170, y: y, width: 170, height: h))
        } }
        l.add(36) { y in { _ in Self.draw(Self.text(title, 19, "ExtraBold"), CGRect(x: Self.left, y: y, width: width, height: 30)) } }
    }

    private func heading(_ l: Layout, _ s: String, keep: CGFloat) {
        if l.rest < 20 + keep { l.newPage() }
        l.add(20) { y in { _ in Self.draw(Self.text(s, 11, "SemiBold", Self.blue), CGRect(x: Self.left, y: y, width: width, height: 18)) } }
    }

    private func times(_ l: Layout) {
        let groups = note.allGroups
        guard !groups.isEmpty else { return }
        heading(l, "Arbeitszeit", keep: 34)
        for g in groups {
            let names = NSMutableAttributedString(attributedString: Self.text(g.names))
            let day = WorkDay(date: g.date).shortText
            names.append(Self.text("\n\(day), \(g.span.text)", 9.5, "Regular", Self.gray))
            let title = Self.text(g.title, 10.5, "SemiBold")
            let h = max(Self.height(names, width - 160), Self.height(title, 150))
            if l.rest < h + 6 { l.newPage() }
            l.add(h + 6) { y in { _ in
                Self.draw(title, CGRect(x: Self.left, y: y, width: 150, height: h))
                Self.draw(names, CGRect(x: Self.left + 160, y: y, width: width - 160, height: h))
            } }
        }
        if let total = note.totalText {
            if l.rest < 20 { l.newPage() }
            l.add(30) { y in { c in
                Self.rule(c, y)
                Self.draw(Self.text(total, 10.5, "Medium"), CGRect(x: Self.left, y: y + 5, width: width, height: 18))
            } }
        }
    }

    private func works(_ l: Layout) {
        let list = note.filledWorks
        guard !list.isEmpty else { return }
        heading(l, "Ausgeführte Arbeiten", keep: 18)
        for w in list { paragraph(l, Self.text(w.text), x: Self.left, width: width, gap: 5) }
        l.y += 9
    }

    /// Text, der notfalls über mehrere Seiten läuft
    private func paragraph(_ l: Layout, _ s: NSAttributedString, x: CGFloat, width: CGFloat, gap: CGFloat, before: ((CGFloat) -> Draw)? = nil,
                           after: ((CGFloat) -> Draw)? = nil) {
        var rest = s
        var before = before
        while true {
            let h = Self.height(rest, width)
            let fits = h + gap <= l.rest
            if !fits, h + gap <= Self.bottom - 80 {
                l.newPage()
                continue
            }
            // Passt nicht einmal auf eine leere Seite: so viel wie möglich hier, Rest auf die nächste
            var part = rest
            if !fits {
                var range = CFRange()
                let setter = CTFramesetterCreateWithAttributedString(rest)
                CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: l.rest - 24), &range)
                part = rest.attributedSubstring(from: NSRange(location: 0, length: max(1, range.length)))
            }
            let partHeight = Self.height(part, width)
            if let first = before { l.pages[l.pages.count - 1].append(first(l.y)); before = nil }
            l.add(partHeight + gap) { y in { _ in Self.draw(part, CGRect(x: x, y: y, width: width, height: partHeight + 2)) } }
            if fits {
                if let after { l.pages[l.pages.count - 1].append(after(l.y)) }
                return
            }
            rest = rest.attributedSubstring(from: NSRange(location: part.length, length: rest.length - part.length))
            if rest.length == 0 { return }
            l.newPage()
        }
    }

    private func products(_ l: Layout) {
        let list = note.filledProducts
        guard !list.isEmpty else { return }
        let header: (Layout) -> Void = { l in
            l.add(24) { y in { c in
                UIColor(hex: 0xEEF1F4).setFill()
                c.fill(CGRect(x: Self.left, y: y, width: width, height: 20))
                Self.draw(Self.text("Menge", 10.5, "SemiBold"), CGRect(x: Self.left + 8, y: y + 2, width: 60, height: 16))
                Self.draw(Self.text("Geliefert und verbaut", 10.5, "SemiBold"), CGRect(x: Self.left + 78, y: y + 2, width: 300, height: 16))
            } }
        }
        if l.rest < 50 { l.newPage() }
        header(l)
        for p in list {
            let name = Self.text(p.name)
            // Neue Seite: Tabellenkopf wiederholen
            if l.rest < min(Self.height(name, width - 86) + 9, 200) {
                l.newPage()
                header(l)
            }
            paragraph(l, name, x: Self.left + 78, width: width - 86, gap: 9,
                      before: { y in { _ in Self.draw(Self.text(p.amountText), CGRect(x: Self.left + 8, y: y, width: 66, height: 18)) } },
                      after: { y in { c in Self.rule(c, y - 5) } })
        }
        l.y += 9
    }

    private func sketches(_ l: Layout) {
        for s in note.sketches {
            guard let image = Ink.image(s.drawing) else { continue }
            l.newPage()
            heading(l, "Skizze", keep: 0)
            // Platz für die Unterschrift bleibt darunter frei
            let box = CGRect(x: Self.left, y: l.y, width: width, height: Self.bottom - l.y - 130)
            let scale = min(box.width / image.size.width, box.height / image.size.height, 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            l.add(size.height + 12) { y in { _ in image.draw(in: CGRect(x: box.midX - size.width / 2, y: y, width: size.width, height: size.height)) } }
        }
    }

    private func closing(_ l: Layout) {
        let h: CGFloat = 105
        if l.rest < h { l.newPage() }
        l.y = Self.bottom - h
        let done = note.closing
        let absent = done != nil && done?.signedBy == nil
        let sentence = absent ? "Der Kunde war bei Abschluss der Arbeiten nicht vor Ort."
            : "Hiermit bestätige ich die ausgeführten Arbeiten und den Erhalt der aufgeführten Ware auf allen Seiten."
        let under = done.map { $0.signedBy.map { "\($0), \(date)" } ?? "Ohne Unterschrift, \(date)" } ?? "Unterschrift Kunde"
        let image = Ink.image(done?.signature)
        l.add(h) { y in { c in
            Self.draw(Self.text(sentence, 9.5, "Regular", Self.gray), CGRect(x: Self.left, y: y + 48, width: 230, height: 46))
            if let image {
                let box = CGRect(x: 310, y: y, width: 230, height: 74)
                let s = min(box.width / image.size.width, box.height / image.size.height, 0.6)
                let size = CGSize(width: image.size.width * s, height: image.size.height * s)
                image.draw(in: CGRect(x: box.minX, y: box.maxY - size.height + 4, width: size.width, height: size.height))
            }
            Self.rule(c, y + 78, 305, Self.right, Self.black)
            Self.draw(Self.text(under, 10), CGRect(x: 305, y: y + 81, width: Self.right - 305, height: 18))
        } }
    }

    /// Pflichtangaben, AGB zum Antippen und Seitenzahl
    private func foot(_ c: UIGraphicsPDFRendererContext, _ number: Int, _ count: Int) {
        Self.rule(c, 784)
        let one = "\(company.name) · \(company.street) · \(company.city) · Telefon \(company.phone) · \(company.email)"
        let two = ["Geschäftsführer: \(company.manager)", company.register, "USt-IdNr. \(company.vatId)"].compactMap { $0 }.joined(separator: " · ") + " · "
        Self.draw(Self.text(one, 7.5, "Regular", Self.gray), CGRect(x: Self.left, y: 789, width: 420, height: 12))
        let legal = Self.text(two, 7.5, "Regular", Self.gray)
        Self.draw(legal, CGRect(x: Self.left, y: 801, width: 420, height: 12))
        let link = NSMutableAttributedString(attributedString: Self.text("Unsere AGB", 7.5, "Medium", Self.blue))
        link.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: link.length))
        let rect = CGRect(x: Self.left + legal.size().width, y: 801, width: link.size().width + 2, height: 12)
        Self.draw(link, rect)
        if let url = URL(string: company.termsUrl) {
            // Links stehen im PDF von unten gemessen, großzügig für den Finger
            c.setURL(url, for: rect.insetBy(dx: -6, dy: -8).applying(c.cgContext.userSpaceToDeviceSpaceTransform))
        }
        Self.draw(Self.text("Seite \(number) von \(count)", 8.5, "Regular", Self.gray, .right), CGRect(x: Self.right - 90, y: 795, width: 90, height: 14))
    }
}

/// PDF zum Blättern; Links darin lassen sich antippen
struct PDFPreview: UIViewRepresentable {
    let data: Data
    @Binding var pageText: String
    /// Beim Öffnen gleich zur letzten Seite (Unterschrift)
    var showLast = false

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.displayMode = .singlePageContinuous
        v.autoScales = true
        v.backgroundColor = .clear
        v.pageShadowsEnabled = true
        v.accessibilityIdentifier = "PDF-Vorschau"
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)), name: .PDFViewPageChanged, object: v)
        return v
    }

    func updateUIView(_ v: PDFView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.shown != data {
            context.coordinator.shown = data
            v.document = PDFDocument(data: data)
            context.coordinator.report(v)
        }
        if context.coordinator.last != showLast {
            context.coordinator.last = showLast
            // erst nach dem Aufbau kennt die Ansicht ihre Größe
            DispatchQueue.main.async { if showLast { v.goToLastPage(nil) } else { v.goToFirstPage(nil) } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: PDFPreview
        var shown: Data?
        var last = false
        init(_ parent: PDFPreview) { self.parent = parent }

        @objc func pageChanged(_ n: Notification) {
            if let v = n.object as? PDFView { report(v) }
        }
        func report(_ v: PDFView) {
            guard let doc = v.document else { return }
            let index = v.currentPage.map { doc.index(for: $0) } ?? 0
            let text = "Seite \(index + 1) von \(doc.pageCount)"
            DispatchQueue.main.async { if self.parent.pageText != text { self.parent.pageText = text } }
        }
    }
}
