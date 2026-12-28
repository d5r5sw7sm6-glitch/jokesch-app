import SwiftUI

/// Schritt 2: Wer war wann da? Namen antippen, Balken ziehen. Gleiche Zeit ergibt automatisch Teamstunden.
struct DeliveryNoteTimeStep: View {
    @Bindable var model: DeliveryNoteModel
    @Environment(AuthStore.self) private var auth
    @State private var day = 0
    @State private var selected: Selection?
    @State private var extra: [String] = []
    @State private var pickPeople = false
    @State private var pickDate = false
    @State private var question: JKQuestion?

    struct Selection: Equatable {
        var person: String
        var index: Int
    }

    /// Je Team eine Farbe, alle mit weißer Schrift lesbar
    private static let colors: [UInt32] = [0x1C74B3, 0x1B7A45, 0x8A4B08, 0x6B4BA8, 0x575D66]

    private var current: WorkDay { model.note.days[min(day, model.note.days.count - 1)] }

    var body: some View {
        let crew = model.crew(extra: extra, me: auth.user?.id)
        let groups = model.note.groups(on: current)
        VStack(alignment: .leading, spacing: 16) {
            header
            VStack(spacing: 0) {
                if NoteLayout.isPhone {
                    ForEach(crew) { phoneRow($0, groups) }
                    morePeople
                } else {
                    HStack(spacing: 14) {
                        Color.clear.frame(width: Self.nameWidth, height: 1)
                        hours
                        Color.clear.frame(width: Self.sumWidth, height: 1)
                    }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(crew) { row($0, groups) }
                            morePeople
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .padding(.horizontal, NoteLayout.isPhone ? 14 : 20)
            .padding(.vertical, 10)
            .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
            if !NoteLayout.isPhone, let s = selected, let person = model.note.person(s.person), current.spans(of: s.person).indices.contains(s.index) {
                fineTuning(person, s)
            }
            summary(groups)
        }
        .jkQuestion($question)
        .sheet(isPresented: $pickPeople) {
            PeopleSheet(people: model.others(than: crew)) { p in
                extra.append(p.id)
                add(p)
            }
        }
    }

    private var morePeople: some View {
        Button { pickPeople = true } label: {
            Label("Weitere Mitarbeiter", systemImage: "plus")
                .font(JKFont.medium(15)).foregroundStyle(Color.jkBlue)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Kopf mit Tagen

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            NoteTitle(title: "Wer war wann da?", subtitle: "Namen antippen, Balken ziehen. Gleiche Zeit zählt als Teamstunden.")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(model.note.days.enumerated()), id: \.element.id) { i, d in
                        Button {
                            if i == day { pickDate = true } else { day = i; selected = nil }
                        } label: {
                            HStack(spacing: 6) {
                                Text(d.shortText)
                                if i == day { Image(systemName: "calendar").font(.system(size: 14)) }
                            }
                            .font(JKFont.medium(15)).foregroundStyle(Color.jkText)
                            .padding(.horizontal, 18).frame(height: 46)
                            .background(Color.jkSurface, in: Capsule())
                            .overlay(Capsule().stroke(i == day ? Color.jkBlue : Color.jkLine, lineWidth: i == day ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(i == day ? "Datum ändern" : "")
                        .popover(isPresented: Binding(get: { pickDate && i == day }, set: { pickDate = $0 })) { datePicker }
                    }
                    Button { day = model.addDay(copying: day); selected = nil } label: {
                        Label("Tag dazu", systemImage: "plus").font(JKFont.medium(15)).foregroundStyle(Color.jkBlue)
                            .padding(.horizontal, 12).frame(height: 46)
                    }
                    .buttonStyle(.plain)
                    if model.note.days.count > 1 {
                        Button("Diesen Tag löschen") {
                            if current.entries.isEmpty { return removeDay(current.id) }
                            let id = current.id
                            question = JKQuestion(title: "\(current.shortText) löschen?", message: "Die eingetragenen Zeiten dieses Tages gehen verloren.",
                                                  button: "Tag löschen") { removeDay(id) }
                        }
                        .font(JKFont.medium(15)).foregroundStyle(.red)
                        .padding(.horizontal, 12).frame(height: 46)
                        .buttonStyle(.plain)
                    }
                }
            }
            // Sonst schneidet die Leiste den Rand um den gewählten Tag an
            .scrollClipDisabled()
        }
    }

    private var datePicker: some View {
        DatePicker("Datum", selection: Binding(get: { current.dateValue }, set: { new in
            let text = ISODate.day(new)
            // Denselben Tag gibt es nur einmal
            if !model.note.days.contains(where: { $0.date == text }) { model.note.days[day].date = text }
            pickDate = false
        }), displayedComponents: .date)
        .datePickerStyle(.graphical)
        .environment(\.locale, Locale(identifier: "de_DE"))
        // Feste Breite, sonst schrumpft das Fenster im Querformat auf eine Spalte
        .frame(width: 340)
        .padding()
        // Auf dem iPhone von unten, neben dem Tag ist kein Platz für den ganzen Monat
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([.height(430), .large])
    }

    // MARK: Zeitstrahl

    private static let nameWidth: CGFloat = 160, sumWidth: CGFloat = 92

    private var hours: some View {
        GeometryReader { g in
            ForEach([6, 8, 10, 12, 14, 16, 18, 20], id: \.self) { h in
                Text("\(h)").font(JKFont.regular(13)).foregroundStyle(Color.jkMuted)
                    .position(x: g.size.width * CGFloat(h - 6) / 14, y: 12)
            }
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }

    private func color(_ person: String, _ span: ClockSpan, _ groups: [TimeGroup]) -> Color {
        // Gleiche Leute bekommen dieselbe Farbe, auch wenn sie zweimal am Tag da waren
        var teams: [[String]] = []
        for g in groups where !teams.contains(g.people.map(\.id)) { teams.append(g.people.map(\.id)) }
        let mine = groups.first { $0.span == span && $0.people.contains { $0.id == person } }?.people.map(\.id)
        let i = mine.flatMap { teams.firstIndex(of: $0) } ?? 0
        return Color(hex: Self.colors[i % Self.colors.count])
    }

    private func row(_ p: NotePerson, _ groups: [TimeGroup]) -> some View {
        HStack(spacing: 14) {
            nameButton(p, groups).frame(width: Self.nameWidth)
            bars(p, groups)
            sum(p).frame(width: Self.sumWidth, alignment: .trailing)
        }
        .frame(height: 60)
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    /// iPhone: Name und Summe, darunter der Balken in voller Breite, darunter die Feineinstellung
    private func phoneRow(_ p: NotePerson, _ groups: [TimeGroup]) -> some View {
        let spans = current.spans(of: p.id)
        return VStack(spacing: 10) {
            HStack(spacing: 14) {
                nameButton(p, groups)
                if !spans.isEmpty { sum(p).fixedSize() }
            }
            if !spans.isEmpty {
                VStack(spacing: 0) {
                    bars(p, groups)
                    hours
                }
            }
            if let s = selected, s.person == p.id, spans.indices.contains(s.index) { phoneTuning(p, s) }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Color.jkLine).frame(height: 1) }
    }

    private func nameButton(_ p: NotePerson, _ groups: [TimeGroup]) -> some View {
        let spans = current.spans(of: p.id)
        return Button { toggle(p) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(p.name).font(JKFont.medium(15)).lineLimit(1).minimumScaleFactor(0.75)
                if p.isHelper { Text("Helfer").font(JKFont.regular(12)).opacity(0.85) }
            }
            .foregroundStyle(spans.isEmpty ? Color.jkText : .white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46, alignment: .leading)
            .background(spans.isEmpty ? Color.jkSurface2 : color(p.id, spans[0], groups), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.name)
        .accessibilityValue(spans.isEmpty ? "nicht dabei" : "\(Hours.text(minutes(p))) Stunden")
        .accessibilityHint(spans.isEmpty ? "Trägt die Zeit ein" : "Zeigt Zeiten und Pause")
    }

    private func bars(_ p: NotePerson, _ groups: [TimeGroup]) -> some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12).fill(Color.jkSurface2)
                ForEach(Array(current.spans(of: p.id).enumerated()), id: \.offset) { i, span in
                    TimeBar(span: span, color: color(p.id, span, groups), width: g.size.width, name: p.name,
                            isSelected: selected == Selection(person: p.id, index: i),
                            select: { selected = Selection(person: p.id, index: i) },
                            move: { from, to in model.note.days[day].move(p.id, i, from: from, to: to) })
                }
            }
        }
        .frame(height: 46)
    }

    private func sum(_ p: NotePerson) -> some View {
        Text(current.spans(of: p.id).isEmpty ? "" : "\(Hours.text(minutes(p))) Std.")
            .font(JKFont.semibold(16)).monospacedDigit().foregroundStyle(Color.jkText)
    }

    private func minutes(_ p: NotePerson) -> Int { current.spans(of: p.id).reduce(0) { $0 + $1.minutes } }

    private func add(_ p: NotePerson) {
        model.addTime(for: p, day: day)
        selected = Selection(person: p.id, index: 0)
    }

    private func toggle(_ p: NotePerson) {
        if current.spans(of: p.id).isEmpty {
            add(p)
        } else {
            // Nur auswählen: Zum Herausnehmen gibt es „entfernen“, sonst wären die Zeiten mit einem Tipp weg
            selected = selected?.person == p.id ? nil : Selection(person: p.id, index: 0)
        }
    }

    private func removeDay(_ id: String) {
        guard model.note.days.count > 1, let i = model.note.days.firstIndex(where: { $0.id == id }) else { return }
        selected = nil
        day = max(0, i - 1)
        model.note.days.remove(at: i)
    }

    private func removeButton(_ p: NotePerson) -> some View {
        Button("\(p.shortName) entfernen") {
            selected = nil
            model.note.days[day].set([], for: p.id)
        }
        .font(JKFont.medium(15)).foregroundStyle(.red).fixedSize()
        .padding(.horizontal, 6).frame(minHeight: 46)
        .buttonStyle(.plain)
    }

    // MARK: Feineinstellung

    private func fineTuning(_ p: NotePerson, _ s: Selection) -> some View {
        let span = current.spans(of: p.id)[s.index]
        // Eine Zeile, wenn alles hineinpasst, sonst (hochkant) mehrere: So ist jeder Knopf ohne Schieben zu sehen
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                fromTo(p, s, span)
                pauseRow(span, s)
                spanButtons(p, s)
                helperToggle(p).fixedSize()
                removeButton(p)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    fromTo(p, s, span)
                    Spacer(minLength: 0)
                    removeButton(p)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        pauseRow(span, s)
                        spanButtons(p, s)
                        Spacer(minLength: 0)
                        helperToggle(p).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            pauseRow(span, s)
                            Spacer(minLength: 0)
                            helperToggle(p).fixedSize()
                        }
                        HStack(spacing: 14) { spanButtons(p, s) }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.jkSurface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.jkLine))
    }

    @ViewBuilder
    private func fromTo(_ p: NotePerson, _ s: Selection, _ span: ClockSpan) -> some View {
        Text(p.shortName).font(JKFont.semibold(16)).foregroundStyle(Color.jkText)
        stepper("Von", span.from, "\(p.shortName) Beginn") { move(s, span.from + $0, span.to) }
        stepper("Bis", span.to, "\(p.shortName) Ende") { move(s, span.from, span.to + $0) }
    }

    @ViewBuilder
    private func pauseRow(_ span: ClockSpan, _ s: Selection) -> some View {
        Text("Pause").font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
        pausePicker(span, s).frame(width: 290)
    }

    private func phoneTuning(_ p: NotePerson, _ s: Selection) -> some View {
        let span = current.spans(of: p.id)[s.index]
        return VStack(alignment: .leading, spacing: 12) {
            stepper("Von", span.from, "\(p.shortName) Beginn") { move(s, span.from + $0, span.to) }
            stepper("Bis", span.to, "\(p.shortName) Ende") { move(s, span.from, span.to + $0) }
            Text("Pause").font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
            pausePicker(span, s)
            helperToggle(p)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { spanButtons(p, s) }
                VStack(alignment: .leading, spacing: 10) { spanButtons(p, s) }
            }
            removeButton(p)
        }
        .padding(.bottom, 6)
    }

    private func pausePicker(_ span: ClockSpan, _ s: Selection) -> some View {
        Picker("Pause", selection: Binding(get: { span.pause }, set: { setPause($0, s) })) {
            Text("Keine").tag(0)
            Text("30 Min.").tag(30)
            Text("45 Min.").tag(45)
            Text("60 Min.").tag(60)
        }
        .pickerStyle(.segmented)
        .disabled(span.to - span.from <= 60)
    }

    @ViewBuilder
    private func spanButtons(_ p: NotePerson, _ s: Selection) -> some View {
        let spans = current.spans(of: p.id)
        if spans.count > 1 {
            Button("Diese Zeit löschen") {
                var left = spans
                left.remove(at: s.index)
                model.note.days[day].set(left, for: p.id)
                selected = Selection(person: p.id, index: 0)
            }
            .buttonStyle(.noteSecondary).fixedSize()
        }
        Button("Zweite Zeit") { addSpan(p) }
            .buttonStyle(.noteSecondary).fixedSize()
            .disabled(current.freeSpan(for: p.id) == nil)
    }

    private func helperToggle(_ p: NotePerson) -> some View {
        Toggle("Helfer", isOn: Binding(get: { p.isHelper }, set: { model.setHelper($0, p.id) })).font(JKFont.medium(15))
    }

    private func stepper(_ title: String, _ minutes: Int, _ label: String, _ change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).font(JKFont.regular(15)).foregroundStyle(Color.jkMuted)
                .frame(maxWidth: NoteLayout.isPhone ? .infinity : nil, alignment: .leading)
            NoteIconButton(icon: "minus", label: "\(label) 15 Minuten früher") { change(-ClockSpan.step) }
            Text(ClockSpan.clock(minutes)).font(JKFont.semibold(17)).monospacedDigit().foregroundStyle(Color.jkText).frame(width: 58)
            NoteIconButton(icon: "plus", label: "\(label) 15 Minuten später") { change(ClockSpan.step) }
        }
    }

    private func move(_ s: Selection, _ from: Int, _ to: Int) { model.note.days[day].move(s.person, s.index, from: from, to: to) }

    private func setPause(_ pause: Int, _ s: Selection) {
        var spans = current.spans(of: s.person)
        spans[s.index].pause = pause
        model.note.days[day].set(spans, for: s.person)
    }

    private func addSpan(_ p: NotePerson) {
        guard let free = current.freeSpan(for: p.id) else { return }
        let spans = (current.spans(of: p.id) + [free]).sorted { $0.from < $1.from }
        model.note.days[day].set(spans, for: p.id)
        selected = Selection(person: p.id, index: spans.firstIndex(of: free) ?? 0)
    }

    // MARK: Ergebnis

    private func summary(_ groups: [TimeGroup]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if groups.isEmpty {
                Text("Noch keine Zeit eingetragen").foregroundStyle(Color.jkMuted)
            } else {
                Text(groups.map { "\($0.title) (\($0.people.map(\.shortName).joined(separator: " + ")))" }.joined(separator: ", "))
                    .font(JKFont.medium(16)).foregroundStyle(Color.jkText)
            }
            if let total = model.note.totalText { Text(total).foregroundStyle(Color.jkMuted) }
        }
        .font(JKFont.regular(15))
        .accessibilityElement(children: .combine)
    }
}

/// Balken einer Zeit: in der Mitte verschieben, an den Enden verlängern oder kürzen
private struct TimeBar: View {
    let span: ClockSpan
    let color: Color
    /// Breite des ganzen Zeitstrahls (6 bis 20 Uhr)
    let width: CGFloat
    let name: String
    let isSelected: Bool
    let select: () -> Void
    let move: (Int, Int) -> Void
    /// Stand beim Beginn des Ziehens
    @State private var start: ClockSpan?
    @State private var part = Part.middle

    private enum Part { case left, middle, right }
    private static let total = CGFloat(ClockSpan.dayEnd - ClockSpan.dayStart)

    var body: some View {
        let barWidth = width * CGFloat(span.to - span.from) / Self.total
        let grip = min(28, barWidth / 3)
        HStack(spacing: 0) {
            handle.frame(width: grip)
            Text(barWidth > 130 ? "\(ClockSpan.clock(span.from)) bis \(ClockSpan.clock(span.to))" : "")
                .font(JKFont.medium(14)).monospacedDigit().lineLimit(1).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            handle.frame(width: grip)
        }
        .frame(width: barWidth, height: 46)
        .background(color, in: RoundedRectangle(cornerRadius: 12))
        .overlay { if isSelected { RoundedRectangle(cornerRadius: 12).stroke(Color.jkText, lineWidth: 2) } }
        .overlay {
            SidewaysDrag(tap: select, began: { x in
                start = span
                part = x < grip ? .left : x > barWidth - grip ? .right : .middle
                select()
            }, moved: drag, ended: { start = nil })
        }
        .offset(x: width * CGFloat(span.from - ClockSpan.dayStart) / Self.total)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Zeit von \(name)")
        .accessibilityValue(span.text)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select() }
    }

    private var handle: some View {
        Capsule().fill(.white.opacity(0.75)).frame(width: 4, height: 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func drag(_ distance: CGFloat) {
        guard let s = start, width > 0 else { return }
        let raw = distance / width * Self.total / CGFloat(ClockSpan.step)
        let delta = Int(raw.rounded()) * ClockSpan.step
        switch part {
        case .left: step(from: s.from + delta, to: s.to)
        case .right: step(from: s.from, to: s.to + delta)
        case .middle:
            let d = min(max(delta, ClockSpan.dayStart - s.from), ClockSpan.dayEnd - s.to)
            move(s.from + d, s.to + d)
        }
    }

    private func step(from: Int, to: Int) {
        let low = max(from, ClockSpan.dayStart), high = min(to, ClockSpan.dayEnd)
        if high - low >= ClockSpan.step { move(low, high) }
    }
}

/// Tippen und waagerechtes Ziehen. Bei senkrechter Bewegung scrollt die Seite, eine `DragGesture` würde sie festhalten.
private struct SidewaysDrag: UIViewRepresentable {
    let tap: () -> Void
    /// Stelle im Balken, an der der Finger aufgesetzt hat
    let began: (CGFloat) -> Void
    /// Weg seit dem Aufsetzen
    let moved: (CGFloat) -> Void
    let ended: () -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SidewaysDrag
        /// Stelle, an der der Finger aufgesetzt hat, im Balken und im Fenster. `translation` lässt den Weg bis zum Erkennen aus.
        private var touchedAt: CGFloat = 0
        private var touchedInWindow: CGFloat = 0
        init(_ parent: SidewaysDrag) { self.parent = parent }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g is UIPanGestureRecognizer {
                touchedAt = touch.location(in: g.view).x
                touchedInWindow = touch.location(in: nil).x
            }
            return true
        }

        @objc func tapped() { parent.tap() }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            // Gemessen am Fenster, weil sich der Balken unter dem Finger mitbewegt
            let distance = g.location(in: nil).x - touchedInWindow
            switch g.state {
            case .began:
                parent.began(touchedAt)
                parent.moved(distance)
            case .changed: parent.moved(distance)
            case .ended, .cancelled, .failed: parent.ended()
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let t = pan.translation(in: pan.view?.window)
            return abs(t.x) > abs(t.y)
        }

        /// Die Seite scrollt erst, wenn klar ist, dass nicht waagerecht gezogen wird
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}

/// Weitere Kollegen oder eine Aushilfe mit Namen
private struct PeopleSheet: View {
    let people: [NotePerson]
    let onPick: (NotePerson) -> Void
    @State private var guest = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Name der Aushilfe oder Firma", text: $guest).onSubmit(addGuest)
                        Button("Eintragen", action: addGuest).disabled(guest.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: { Text("Aushilfe oder Fremdfirma") } footer: { Text("Zählt als Helfer, lässt sich danach umstellen.") }
                .listRowBackground(Color.jkSurface)
                if !people.isEmpty {
                    Section("Mitarbeiter") {
                        ForEach(people) { p in
                            Button(p.name) { onPick(p); dismiss() }.foregroundStyle(Color.jkText)
                        }
                    }
                    .listRowBackground(Color.jkSurface)
                }
            }
            .font(JKFont.regular(16))
            .jkScreen()
            .navigationTitle("Weitere Mitarbeiter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
    }

    private func addGuest() {
        let name = guest.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        onPick(NotePerson(id: "gast-\(UUID().uuidString)", name: name, isHelper: true))
        dismiss()
    }
}
