import Foundation

/// Urlaub im Demo-Modus: erfundene Daten, gerechnet wie auf dem Server (`server/src/leave-days.ts`), aber vereinfacht:
/// Der Anspruch gilt für jedes Jahr gleich, der Übertrag nur für das laufende.
@MainActor
final class LeaveDemo {
    struct Person {
        var claim = 28.0
        var carry: Double? = 0
        var correction = 0.0
        var days = [1, 2, 3, 4, 5]
        var entry: String?
        var exit: String?
        var log: [LeaveLogEntry] = []
    }

    private unowned let store: DemoStore
    private var people: [String: Person] = [:]
    private var requests: [LeaveRequest] = []
    private var logs: [String: [LeaveLogEntry]] = [:]
    private var blocks: [LeaveBlock] = []
    private var rulesLog: [LeaveLogEntry] = []

    private var me: AppUser { store.me }
    private var today: String { ISODate.day(Date()) }
    private var thisYear: Int { LeaveYearPicker.thisYear }

    init(_ store: DemoStore) {
        self.store = store
        people = ["u-lena": Person(carry: 3), "u-tim": Person(carry: 1), "u-sara": Person(carry: 2), "u-max": Person(claim: 30), "u-me": Person(claim: 30)]
        func offset(_ n: Int) -> String { ISODate.day(Calendar.current.date(byAdding: .day, value: n, to: Date())!) }
        /// Nächster Montag, mindestens so viele Tage entfernt
        func monday(_ after: Int) -> Int { (after...(after + 6)).first { Calendar.current.component(.weekday, from: ISODate.parseDay(offset($0))!) == 2 }! }
        let a = monday(28), b = monday(42), c = monday(70)
        add("u-lena", .urlaub, offset(a), offset(a + 4), .genehmigt)
        add("u-sara", .urlaub, offset(b), offset(b + 4), .offen, note: "Skifahren mit der Familie")
        // An diesem Tag ist Tim im Kalender eingeplant (siehe DemoStore)
        let busy = store.events.first { $0.id == "e4" }.map { ISODate.day($0.start) } ?? offset(3)
        add("u-tim", .ueberstunden, busy, busy, .offen, portion: .vormittag)
        add("u-me", .urlaub, offset(c), offset(c + 3), .genehmigt)
        blocks = [LeaveBlock(id: "b1", kind: .ferien, name: "Weihnachten", from: "\(thisYear + 1)-12-24", to: "\(thisYear + 1)-12-31"),
                  LeaveBlock(id: "b2", kind: .sperre, name: "Inventur", from: offset(c + 14), to: offset(c + 18))]
    }

    private func add(_ user: String, _ kind: LeaveKind, _ from: String, _ to: String, _ status: LeaveStatus, portion: LeavePortion = .ganz, note: String? = nil) {
        let r = LeaveRequest(id: UUID().uuidString, userId: user, userName: name(user), kind: kind, from: from, to: to, portion: portion,
                             firstHalf: false, lastHalf: false, note: note, status: status, cancelRequested: false, version: 1, days: 0)
        requests.append(r)
        logs[r.id] = [LeaveLogEntry(date: ISODate.string(Date().addingTimeInterval(-86_400)), actorName: name(user), text: "\(kind.title) \(r.period) beantragt")]
        if status == .genehmigt { record(r.id, "\(kind.title) \(r.period) genehmigt") }
    }

    private func name(_ id: String) -> String { store.users.first { $0.id == id }?.displayName ?? "" }
    private func entry(_ text: String) -> LeaveLogEntry { LeaveLogEntry(date: ISODate.string(Date()), actorName: me.displayName, text: text) }
    private func record(_ id: String, _ text: String) { logs[id, default: []].insert(entry(text), at: 0) }

    // MARK: Rechnen

    static func holidays(_ year: Int) -> [LeaveHoliday] {
        let a = year % 19, b = year / 100, c = year % 100
        let g = (b - (b + 8) / 25 + 1) / 3
        let h = (19 * a + b - b / 4 - g + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let n = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114
        let easter = ISODate.parseDay(String(format: "%04d-%02d-%02d", year, n / 31, n % 31 + 1))!
        func e(_ offset: Int) -> String { ISODate.day(Calendar.current.date(byAdding: .day, value: offset, to: easter)!) }
        return [("\(year)-01-01", "Neujahr"), (e(-2), "Karfreitag"), (e(1), "Ostermontag"), ("\(year)-05-01", "Tag der Arbeit"),
                (e(39), "Christi Himmelfahrt"), (e(50), "Pfingstmontag"), (e(60), "Fronleichnam"), ("\(year)-10-03", "Tag der Deutschen Einheit"),
                ("\(year)-11-01", "Allerheiligen"), ("\(year)-12-25", "1. Weihnachtstag"), ("\(year)-12-26", "2. Weihnachtstag")]
            .map { LeaveHoliday(date: $0.0, name: $0.1) }.sorted { $0.date < $1.date }
    }

    private func each(_ from: String, _ to: String) -> [String] {
        guard let start = ISODate.parseDay(from) else { return [] }
        var out: [String] = []
        while out.count < 800, let d = Calendar.current.date(byAdding: .day, value: out.count, to: start), ISODate.day(d) <= to { out.append(ISODate.day(d)) }
        return out
    }

    private struct Count {
        var days: [(date: String, value: Double)] = []
        var free = 0, closure = 0
        var holidays: [String] = []
        var total: Double { days.reduce(0) { $0 + $1.value } }
        var minutes: Int { Int((total * 480).rounded()) }
    }

    private func isWorkday(_ user: String, _ iso: String) -> Bool {
        let w = Calendar.current.component(.weekday, from: ISODate.parseDay(iso) ?? Date())
        return (people[user] ?? Person()).days.contains(w == 1 ? 7 : w - 1)
    }

    private func count(_ user: String, _ q: LeaveInput) -> Count {
        var c = Count()
        let years = Set([q.from, q.to].compactMap { Int($0.prefix(4)) })
        let feast = Dictionary(uniqueKeysWithValues: years.flatMap { Self.holidays($0) }.map { ($0.date, $0.name) })
        for d in each(q.from, q.to) {
            if !isWorkday(user, d) { c.free += 1 } else if let f = feast[d] { c.holidays.append(f) }
            else if blocks.contains(where: { $0.kind == .ferien && $0.from <= d && d <= $0.to }) { c.closure += 1 }
            else {
                let half = q.from == q.to ? q.portion == .vormittag || q.portion == .nachmittag : (q.firstHalf && d == q.from) || (q.lastHalf && d == q.to)
                c.days.append((d, q.portion == .stunden ? Double(q.minutes ?? 0) / 480 : half ? 0.5 : 1))
            }
        }
        return c
    }

    private func input(_ r: LeaveRequest) -> LeaveInput {
        LeaveInput(kind: r.kind, from: r.from, to: r.to, portion: r.portion, minutes: r.minutes, firstHalf: r.firstHalf, lastHalf: r.lastHalf)
    }
    private func counted(_ r: LeaveRequest) -> LeaveRequest {
        let c = count(r.userId, input(r))
        var r = r
        r.days = c.total
        r.overtimeMinutes = r.kind == .ueberstunden ? c.minutes : nil
        return r
    }

    private func hours(_ user: String) -> LeaveHours {
        let a = store.overtime(of: user).account
        let open = requests.filter { $0.userId == user && $0.kind == .ueberstunden && $0.status == .offen }.reduce(0) { $0 + count(user, input($1)).minutes }
        return LeaveHours(balance: a.balance, open: a.openTimeOff + open)
    }

    private func account(_ user: String, _ year: Int) -> LeaveAccount {
        let p = people[user] ?? Person()
        var a = LeaveAccount(userId: user, userName: name(user), year: year, claim: p.claim, claimInherited: false, carry: year == thisYear ? p.carry ?? 0 : 0,
                             carryAutomatic: year != thisYear || p.carry == nil, corrections: year == thisYear ? p.correction : 0,
                             taken: 0, planned: 0, closureDays: 0, open: 0, rest: 0, hours: hours(user))
        for r in requests where r.userId == user && r.kind == .urlaub {
            for d in count(user, input(r)).days where Int(d.date.prefix(4)) == year {
                if r.status == .offen { a.open += d.value }
                if r.status == .genehmigt { if d.date < today { a.taken += d.value } else { a.planned += d.value } }
            }
        }
        let feast = Set(Self.holidays(year).map(\.date))
        for d in Set(blocks.filter { $0.kind == .ferien }.flatMap { each($0.from, $0.to) }) where Int(d.prefix(4)) == year && isWorkday(user, d) && !feast.contains(d) {
            a.closureDays += 1
            if d < today { a.taken += 1 } else { a.planned += 1 }
        }
        a.rest = a.total - a.taken - a.planned
        return a
    }

    // MARK: Antworten wie vom Server

    var pending: LeavePending {
        LeavePending(canApprove: true, canApproveTimeOff: true, canManage: true, canEditRules: true, count: open.count)
    }
    private var open: [LeaveRequest] { requests.filter { $0.status == .offen || $0.cancelRequested }.sorted { $0.from < $1.from } }
    var openNames: [String] { Set(open.map(\.userName)).sorted() }

    var requestLists: LeaveRequests {
        LeaveRequests(open: open.map(counted), decided: requests.filter { $0.status != .offen && !$0.cancelRequested }.sorted { $0.from > $1.from }.map(counted))
    }
    func overview(_ year: Int) -> LeaveOverview { LeaveOverview(account: account(me.id, year), requests: list(me.id)) }
    private func list(_ user: String) -> [LeaveRequest] { requests.filter { $0.userId == user }.sorted { $0.from > $1.from }.map(counted) }
    func accounts(_ year: Int) -> [LeaveAccount] { store.users.map { account($0.id, year) }.sorted { $0.userName < $1.userName } }

    func check(_ q: LeaveInput) -> LeaveCheck {
        let user = q.userId ?? me.id
        let c = count(user, q)
        var r = LeaveCheck(days: c.total, overtimeMinutes: q.kind == .ueberstunden ? c.minutes : nil, freeDays: c.free, holidays: c.holidays,
                           closureDays: c.closure, restAfter: [], stops: [], warnings: [])
        for b in blocks where b.kind == .sperre && b.from <= q.to && b.to >= q.from { r.stops.append("Urlaubssperre: \(b.name), \(LeaveText.period(b.from, b.to)).") }
        let own = requests.first {
            $0.userId == user && ($0.status == .offen || $0.status == .genehmigt) && $0.from <= q.to && $0.to >= q.from
                && !(q.from == q.to && Set([$0.portion, q.portion]) == [.vormittag, .nachmittag])
        }
        if let own { r.stops.append("Überschneidet sich mit dem Antrag \(own.period) (\(own.status.rawValue)).") }
        if c.total == 0 { r.stops.append("In diesem Zeitraum liegt kein Arbeitstag.") }
        if q.kind == .urlaub {
            for year in Set(c.days.compactMap { Int($0.date.prefix(4)) }).sorted() {
                let a = account(user, year)
                let rest = a.rest - a.open - c.days.filter { Int($0.date.prefix(4)) == year }.reduce(0) { $0 + $1.value }
                if rest < 0 { r.stops.append("So viel Resturlaub ist \(year) nicht mehr frei. Verfügbar: \(LeaveText.days(a.rest - a.open)).") }
                r.restAfter.append(.init(year: year, rest: rest))
            }
        }
        if q.kind == .ueberstunden {
            let h = hours(user)
            r.hoursAfter = h.balance - h.open - c.minutes
            if r.hoursAfter! < 0 { r.stops.append("So viel ist nicht auf dem Stundenkonto. Verfügbar: \(OvertimeText.duration(h.balance - h.open)).") }
        }
        let others = colleagues(user, q.from, q.to)
        if !others.isEmpty { r.warnings.append("In dieser Zeit auch nicht da: \(others.joined(separator: ", ")).") }
        return r
    }

    private func colleagues(_ user: String, _ from: String, _ to: String) -> [String] {
        Set(requests.filter { $0.userId != user && $0.status == .genehmigt && $0.from <= to && $0.to >= from }.map(\.userName)).sorted()
    }

    func create(_ q: LeaveInput) throws {
        if let stop = check(q).stops.first { throw APIError.http(409, stop) }
        let user = q.userId ?? me.id
        let r = LeaveRequest(id: UUID().uuidString, userId: user, userName: name(user), kind: q.kind, from: q.from, to: q.to, portion: q.portion,
                             minutes: q.minutes, firstHalf: q.firstHalf, lastHalf: q.lastHalf, note: q.note, status: .offen, cancelRequested: false, version: 1, days: 0)
        requests.append(r)
        record(r.id, "\(q.kind.title) \(r.period) \(user == me.id ? "beantragt" : "eingetragen")")
    }

    func detail(_ id: String) throws -> LeaveDetail {
        guard let raw = requests.first(where: { $0.id == id }) else { throw APIError.http(404, "Antrag nicht gefunden") }
        let r = counted(raw)
        let c = count(r.userId, input(r))
        let sign: Double = r.status == .offen ? -1 : r.cancelRequested ? 1 : 0
        var rests: [LeaveDetail.Rest] = []
        if sign != 0, r.kind == .urlaub {
            for year in Set(c.days.compactMap({ Int($0.date.prefix(4)) })).sorted() {
                let rest = account(r.userId, year).rest
                let days = c.days.filter { Int($0.date.prefix(4)) == year }.reduce(0.0) { $0 + $1.value }
                rests.append(LeaveDetail.Rest(year: year, before: rest, after: rest + sign * days))
            }
        }
        let balance = hours(r.userId).balance
        let planned = r.status != .offen ? [] : store.events.filter { e in
            e.title.hasPrefix("[\(r.userName)]") && ISODate.day(e.start) <= r.to && ISODate.day(e.end) >= r.from
        }
        return LeaveDetail(request: r, own: r.userId == me.id, mayDecide: true, mayWithdraw: r.userId == me.id && r.status == .offen, mayRequestCancel: false,
                           freeDays: c.free, holidays: c.holidays, closureDays: c.closure, rests: rests,
                           hours: sign == 0 || r.kind != .ueberstunden ? nil : .init(before: balance, after: balance + Int(sign) * c.minutes),
                           colleagues: colleagues(r.userId, r.from, r.to), log: logs[id] ?? [],
                           events: planned.map { .init(id: $0.id, title: $0.title, start: ISODate.string($0.start), end: ISODate.string($0.end), allDay: false, location: $0.location) },
                           eventsNote: nil)
    }

    func decide(_ id: String, _ d: LeaveDecision) throws {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        let r = counted(requests[i])
        if d.status == .genehmigt {
            if r.kind == .urlaub, r.days > account(r.userId, Int(r.from.prefix(4)) ?? thisYear).rest { throw APIError.http(409, "So viel Resturlaub ist nicht mehr da.") }
            if r.kind == .ueberstunden {
                guard (r.overtimeMinutes ?? 0) <= hours(r.userId).balance else { throw APIError.http(409, "So viel ist nicht auf dem Stundenkonto.") }
                for day in count(r.userId, input(r)).days { store.bookLeave(r.id, r.userId, day.date, Int(day.value * 480)) }
            }
        }
        if d.status == .storniert { store.overtimeEntries.removeAll { $0.leaveRequestId == id } }
        // Abgelehnte Stornierung: Der Urlaub bleibt genehmigt
        requests[i].status = r.cancelRequested && d.status == .abgelehnt ? .genehmigt : d.status
        requests[i].cancelRequested = false
        requests[i].rejectReason = d.reason
        requests[i].version += 1
        record(id, "\(r.kind.title) \(r.period) \(d.status.rawValue)\(d.reason.map { ": \($0)" } ?? "")")
    }

    func withdraw(_ id: String) {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        requests[i].status = .storniert
        record(id, "Antrag zurückgezogen")
    }

    func accountDetail(_ user: String, _ year: Int) -> LeaveAccountDetail {
        let p = people[user] ?? Person()
        return LeaveAccountDetail(account: account(user, year), master: LeaveMaster(claim: p.claim, carry: p.carry, days: p.days, entryDate: p.entry, exitDate: p.exit),
                                  requests: list(user), log: p.log)
    }

    func save(_ user: String, _ b: LeaveAccountInput) throws -> LeaveAccountDetail {
        if b.correction != 0 && b.reason == nil { throw APIError.http(400, "Eine Korrektur braucht einen Grund.") }
        if b.days.isEmpty { throw APIError.http(400, "Mindestens ein Arbeitstag ist nötig") }
        var p = people[user] ?? Person()
        if p.claim != b.claim { p.log.insert(entry("Anspruch \(b.year): \(LeaveText.number(p.claim)) → \(LeaveText.number(b.claim))"), at: 0) }
        if p.days != b.days { p.log.insert(entry("Arbeitstage: \(b.days.map { LeaveText.weekdays[$0 - 1] }.joined(separator: ", "))"), at: 0) }
        if b.correction != 0 { p.log.insert(entry("Korrektur \(b.year): \(LeaveText.days(b.correction)), \(b.reason ?? "")"), at: 0) }
        p.claim = b.claim
        p.carry = b.carry
        p.days = b.days
        p.entry = b.entryDate
        p.exit = b.exitDate
        p.correction += b.correction
        people[user] = p
        return accountDetail(user, b.year)
    }

    func calendar(_ from: String, _ to: String) -> LeaveCalendarData {
        let years = Set([from, to].compactMap { Int($0.prefix(4)) }).sorted()
        return LeaveCalendarData(
            absences: requests.filter { ($0.status == .offen || $0.status == .genehmigt) && $0.from <= to && $0.to >= from }.sorted { $0.from < $1.from }.map {
                LeaveAbsence(id: $0.id, userId: $0.userId, userName: $0.userName, from: $0.from, to: $0.to, portion: $0.portion,
                             firstHalf: $0.firstHalf, lastHalf: $0.lastHalf, status: $0.status, kind: $0.kind)
            },
            blocks: blocks.filter { $0.from <= to && $0.to >= from },
            holidays: years.flatMap { Self.holidays($0) }.filter { $0.date >= from && $0.date <= to })
    }

    var rules: LeaveRules { LeaveRules(blocks: blocks, holidays: Self.holidays(thisYear), log: rulesLog) }

    func addBlock(_ b: LeaveBlockInput) -> LeaveRules {
        blocks.append(LeaveBlock(id: UUID().uuidString, kind: b.kind, name: b.name, from: b.from, to: b.to))
        blocks.sort { $0.from < $1.from }
        rulesLog.insert(entry("\(b.kind == .ferien ? "Betriebsferien" : "Sperrzeit") „\(b.name)“ eingetragen"), at: 0)
        return rules
    }

    func removeBlock(_ id: String) -> LeaveRules {
        if let b = blocks.first(where: { $0.id == id }) { rulesLog.insert(entry("„\(b.name)“ entfernt"), at: 0) }
        blocks.removeAll { $0.id == id }
        return rules
    }
}
