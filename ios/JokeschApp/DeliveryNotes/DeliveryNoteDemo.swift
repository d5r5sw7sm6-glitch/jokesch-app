import Foundation

/// Lieferscheine im Demo-Modus: bleiben im Speicher, es geht keine E-Mail raus
extension DemoStore {
    static let deliveryNoteInfo = DeliveryNoteInfo(
        company: .init(name: "Jokesch GmbH", street: "Hansaallee 14-16", city: "40547 Düsseldorf", phone: "0211 55022622", email: "info@jokesch.de",
                       website: "jokesch.de", manager: "Sebastian Boss", vatId: "DE119269666", register: "Amtsgericht Düsseldorf, HRB 14566",
                       termsUrl: "https://jokesch.de/@/file/dJ69iIg8sx5obmDJ"),
        officeEmail: "buero@example.com", mailReady: true)

    static let noteSuggestions = NoteSuggestions(
        products: [.init(name: "Netzwerkdose Cat 6A", unit: .piece), .init(name: "Koaxialkabel Vollkupfer", unit: .meter),
                   .init(name: "Sonos Port schwarz", unit: .piece), .init(name: "Patchkabel 1 m weiß", unit: .piece)],
        works: ["Netzwerkdose gesetzt", "Gerät montiert"])

    func orderDeliveries(_ orders: [Int]) -> [OrderDelivery] {
        demoNotes.values.flatMap { n in
            n.products.compactMap { p in
                p.order.flatMap { o in
                    orders.contains(o.auftragsnr)
                        ? OrderDelivery(auftragsnr: o.auftragsnr, pos: o.pos, menge: p.amount, noteId: n.id, number: demoNoteRows[n.id]?.number) : nil
                }
            }
        }
    }

    var deliveryNoteRows: [DeliveryNoteRow] { demoNoteRows.values.sorted { $0.updated > $1.updated } }

    func deliveryNote(_ id: String) throws -> DeliveryNoteDetail {
        guard let row = demoNoteRows[id], let note = demoNotes[id] else { throw APIError.http(404, "Lieferschein nicht gefunden") }
        return DeliveryNoteDetail(status: row.status, data: note)
    }

    func saveDeliveryNote(_ note: DeliveryNote) -> String {
        if let done = demoNoteRows[note.id], !done.isDraft { return done.updatedAt }
        let now = ISODate.string(Date())
        demoNotes[note.id] = note
        let old = demoNoteRows[note.id]
        demoNoteRows[note.id] = DeliveryNoteRow(id: note.id, number: old?.number, customerName: note.customer.name, status: "entwurf",
                                                createdByName: me.displayName, updatedAt: now)
        return now
    }

    func deleteDeliveryNote(_ id: String) {
        demoNotes[id] = nil
        demoNoteRows[id] = nil
    }

    func deliveryNoteNumber(_ id: String) -> String {
        if let number = demoNoteRows[id]?.number { return number }
        let year = Calendar.current.component(.year, from: Date())
        let number = "LS-\(year)-" + String(format: "%04d", demoNoteRows.values.filter { $0.number != nil }.count + 1)
        demoNoteRows[id]?.number = number
        return number
    }

    func finishDeliveryNote(_ id: String, pdf: Data, signedBy: String?, projectId: String?) throws -> DeliveryNoteRow {
        guard var row = demoNoteRows[id] else { throw APIError.http(404, "Lieferschein nicht gefunden") }
        row.status = "fertig"
        row.signedBy = signedBy
        row.projectId = projectId
        row.finishedAt = ISODate.string(Date())
        demoNoteRows[id] = row
        deliveryNotePDFs[id] = pdf
        _ = saveFile(projectId ?? datenAreaId, "Lieferscheine/\(row.number ?? "") \(row.customerName).pdf", pdf)
        return row
    }
}
