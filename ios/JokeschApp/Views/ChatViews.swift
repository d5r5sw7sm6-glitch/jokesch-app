import PhotosUI
import QuickLook
import GameController
import SwiftUI
import UniformTypeIdentifiers

struct ChatListView: View {
    @Environment(APIClient.self) private var api
    @State private var chats: [ChatThread] = []
    @State private var error: String?
    @State private var selectedId: ChatThread.ID?
    @State private var search = ""

    var body: some View {
        if JKPlatform.isMac { macBody } else { splitView }
    }

    private var splitView: some View {
        // iPad: Chatliste links, Chat rechts. iPhone: normale Navigation.
        NavigationSplitView {
            List(selection: $selectedId) {
                if let error {
                    ContentUnavailableView("Chat", systemImage: "bubble.left.and.bubble.right", description: Text(error))
                        .listRowBackground(Color.clear)
                }
                ForEach(chats) { chat in
                    NavigationLink(value: chat.id) { ChatRow(chat: chat) }
                        // ausgewählt (iPad) kräftiger, ungelesen leicht blau
                        .listRowBackground(chat.id == selectedId ? Color.jkBlue.opacity(0.30)
                                           : chat.unreadCount > 0 ? Color.jkBlue.opacity(0.10) : Color.jkSurface)
                }
            }
            .jkScreen()
            .navigationTitle("Chat")
            .jkLogoToolbar(inSidebar: true)
            .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
            // bei jeder Rückkehr in die Übersicht neu laden, damit Markierungen stimmen
            .onAppear {
                openRequested()
                Task { await load() }
            }
            .onChange(of: AppRouter.shared.chatId) { openRequested() }
            // auch neu laden, wenn ein Chat als gelesen markiert wurde (z. B. Rückkehr über den Tab)
            .onChange(of: api.unreadTotal) { Task { await load() } }
            .refreshable { await load() }
        } detail: {
            if let chat = chats.first(where: { $0.id == selectedId }) {
                NavigationStack { ChatView(chat: chat) }
                    .id(chat.id)
            } else {
                ContentUnavailableView("Kein Chat ausgewählt", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Wähle links einen Chat aus."))
                    .jkScreen()
            }
        }
        .tint(Color.jkBlue)
    }

    private var macBody: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? chats : chats.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return HStack(spacing: 0) {
            MacListColumn(title: "Chat", prompt: "Chat suchen", search: $search) {
                EmptyView()
            } extra: {
                EmptyView()
            } rows: {
                if let error { Text(error).font(JKMac.regular(12)).foregroundStyle(.red).padding(JKMac.pt(10)) }
                ForEach(shown) { chat in
                    MacListRow(title: chat.title, subtitle: chat.lastMessage ?? "Noch keine Nachrichten", time: Self.time(chat.lastDate),
                               count: chat.unreadCount, selected: chat.id == selectedId) { selectedId = chat.id } leading: {
                        if chat.projectId == nil {
                            Image(systemName: "person.3.fill").font(.system(size: 12 * JKMac.scale)).foregroundStyle(Color.jkBlue)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.jkBlue.opacity(0.15), in: Circle())
                        } else {
                            MacInitials(name: chat.title.components(separatedBy: " – ").first ?? chat.title)
                        }
                    }
                }
            }
            Group {
                if let chat = chats.first(where: { $0.id == selectedId }) {
                    NavigationStack { ChatView(chat: chat).jkMacHideBar() }
                        .id(chat.id)
                } else {
                    ContentUnavailableView("Kein Chat ausgewählt", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Wähle links einen Chat aus."))
                        .jkScreen()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Color.jkBlue)
        .onAppear {
            openRequested()
            Task { await load() }
        }
        .onChange(of: AppRouter.shared.chatId) { openRequested() }
        .onChange(of: api.unreadTotal) { Task { await load() } }
    }

    /// „15:20“, „gestern“ oder „18.12.“
    private static func time(_ date: Date?) -> String {
        guard let date else { return "" }
        if Calendar.jk.isDateInToday(date) { return JKDate.time(date) }
        if Calendar.jk.isDateInYesterday(date) { return "gestern" }
        return date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(JKDate.de))
    }

    /// Chat aus einer angetippten Mitteilung oder Neuigkeit öffnen
    private func openRequested() {
        guard let id = AppRouter.shared.chatId else { return }
        AppRouter.shared.chatId = nil
        selectedId = id
        // ganz neuer Chat: Liste nachladen, sonst fehlt er noch
        if !chats.contains(where: { $0.id == id }) { Task { await load() } }
    }

    private func load() async {
        do { chats = Self.sorted(try await api.chats()); error = nil } catch { self.error = error.localizedDescription }
    }

    /// Firmen-Chat immer oben, darunter die Chats mit der neuesten Nachricht zuerst.
    static func sorted(_ list: [ChatThread]) -> [ChatThread] {
        list.sorted { a, b in
            if (a.projectId == nil) != (b.projectId == nil) { return a.projectId == nil }
            return (a.lastDate ?? .distantPast) > (b.lastDate ?? .distantPast)
        }
    }
}

struct ChatRow: View {
    let chat: ChatThread
    private var unread: Bool { chat.unreadCount > 0 }

    var body: some View {
        HStack(spacing: 12) {
            // Blauer Streifen links: ungelesen
            RoundedRectangle(cornerRadius: 2)
                .fill(unread ? Color.jkBlue : .clear)
                .frame(width: 4, height: 40)
            Image(systemName: chat.projectId == nil ? "person.3.fill" : "folder.fill")
                .foregroundStyle(unread ? Color.white : Color.jkBlue)
                .frame(width: 40, height: 40)
                .background(unread ? Color.jkBlue : Color.jkBlue.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(chat.title)
                        .font(unread ? JKFont.semibold(15) : JKFont.medium(15))
                        .foregroundStyle(Color.jkText)
                        .lineLimit(2)
                    Spacer()
                    if let d = chat.lastDate {
                        Text(d, format: .relative(presentation: .named))
                            .font(unread ? JKFont.medium(12) : JKFont.light(12))
                            .foregroundStyle(unread ? Color.jkBlue : Color.jkMuted)
                    }
                }
                HStack(alignment: .top) {
                    Text(chat.lastMessage ?? "Noch keine Nachrichten")
                        .font(unread ? JKFont.regular(13) : JKFont.light(13))
                        .foregroundStyle(unread ? Color.jkText : Color.jkMuted)
                        .lineLimit(2)
                    Spacer()
                    if unread {
                        Text("\(chat.unreadCount)")
                            .font(JKFont.semibold(12))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(Color.jkBlue, in: Capsule())
                            .accessibilityLabel("\(chat.unreadCount) ungelesen")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct ChatView: View {
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    let chat: ChatThread
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var pending: [ChatAttachment] = []
    /// Senden oder Anhängen gescheitert; bleibt stehen, auch wenn neue Nachrichten kommen
    @State private var error: String?
    @State private var loadError: String?
    /// Nachricht, die beim Senden gescheitert ist: Der nächste Versuch behält die Kennung, damit sie nicht doppelt ankommt
    @State private var unsent: (content: [String], id: String)?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showEmojis = false
    @State private var showLocation = false
    @State private var preview: URL?
    @State private var sending = false
    @FocusState private var inputFocused: Bool
    /// Mac: Umschalt+Eingabe wurde gedrückt, der nächste Umbruch bleibt stehen
    @State private var keepLineBreak = false

    static let quickEmojis = ["👍", "❤️", "😂", "🎉", "👏", "🙏", "✅", "🔧", "📸", "🏠", "⚡️", "🎄"]

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty
    }

    var body: some View {
        Group {
            if JKPlatform.isMac {
                // Eingabefeld fest unter den Nachrichten: als Einsatz am unteren Rand war es am Mac nicht zu sehen
                VStack(spacing: 0) {
                    macHeader
                    messageList
                    macComposer
                }
                .background(Color.jkBackground.ignoresSafeArea())
                .jkFileDrop { files in
                    for f in files { if let data = f.data { attach(f.name, data) } }
                    reportUnreadable(files.filter { $0.data == nil }.map { "„\($0.name)“" })
                }
            } else {
                messageList.safeAreaInset(edge: .bottom) { composer }
            }
        }
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            addFiles(result)
        }
        .onChange(of: photoItems) {
            let items = photoItems
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await addPhotos(items) }
        }
        .quickLookPreview($preview)
        .sheet(isPresented: $showLocation) {
            LocationShareSheet { location in
                let place = ["\(location.latitude)", "\(location.longitude)", location.address ?? ""]
                show(try await api.sendMessage("", location: location, to: chat.id, id: messageId(for: place)))
                unsent = nil
            }
        }
        .onAppear { AppRouter.shared.visibleChatId = chat.id }
        .onDisappear { if AppRouter.shared.visibleChatId == chat.id { AppRouter.shared.visibleChatId = nil } }
        // neue Nachrichten (z. B. Antwort in der Demo) nachladen, solange der Chat offen ist
        .onChange(of: api.unreadTotal) {
            Task {
                if let fresh = try? await api.messages(in: chat.id), fresh.count != messages.count {
                    messages = merged(fresh)
                    await api.markRead(chat.id)
                }
            }
        }
        .task {
            do { messages = try await api.messages(in: chat.id) } catch { loadError = error.localizedDescription }
            await api.markRead(chat.id)
            // Echter Server: solange der Chat offen ist, alle paar Sekunden neue Nachrichten und Reaktionen holen
            guard !api.isDemo else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let fresh = try? await api.messages(in: chat.id) else { continue }
                loadError = nil
                let updated = merged(fresh)
                guard updated != messages else { continue }
                let known = Set(messages.map(\.id))
                let newFromOthers = updated.contains { !known.contains($0.id) && $0.userId != auth.user?.id }
                messages = updated
                if newFromOthers { await api.markRead(chat.id) }
            }
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(messages) { m in
                        MessageBubble(
                            message: m,
                            isMine: m.userId == auth.user?.id,
                            myName: auth.user?.displayName ?? "",
                            onReact: { emoji in Task { await react(emoji, m) } },
                            onOpen: open
                        )
                        .id(m.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: JKPlatform.isMac ? JKMac.pt(792) : .infinity)
                .frame(maxWidth: .infinity)
            }
            .modifier(StayAtBottom(count: messages.count) {
                if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            })
            .scrollDismissesKeyboard(.immediately)
            .background(Color.jkBackground.ignoresSafeArea())
            .onChange(of: messages.count) {
                if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onAppear {
                if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    // MARK: Mac

    private var macHeader: some View {
        HStack {
            Text(chat.title).font(JKMac.semibold(15)).foregroundStyle(Color.jkText).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer()
            if let id = chat.projectId {
                Button("Projekt öffnen") {
                    AppRouter.shared.projectId = id
                    AppRouter.shared.tab = .projekte
                }
                .buttonStyle(MacButtonStyle(height: 32))
            }
        }
        .padding(.horizontal, JKMac.pt(28))
        .frame(height: JKMac.pt(56))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.macBorder).frame(height: 1) }
    }

    private var macComposer: some View {
        VStack(alignment: .leading, spacing: JKMac.pt(6)) {
            if let error = error ?? loadError { Text(error).font(JKMac.regular(12)).foregroundStyle(.red) }
            pendingAttachments
            HStack(alignment: .bottom, spacing: JKMac.pt(8)) {
                Menu { attachMenu } label: {
                    Image(systemName: "plus").foregroundStyle(Color.jkBlue)
                }
                .menuStyle(.button)
                .buttonStyle(MacButtonStyle(height: 40))
                .accessibilityLabel("Foto, Datei oder Standort anhängen")
                TextField("Nachricht", text: $draft, axis: .vertical)
                    .font(JKMac.regular(14))
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    // Eingabetaste sendet, mit Umschalttaste neue Zeile
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        if press.modifiers.contains(.shift) { keepLineBreak = true; return .ignored }
                        Task { await send() }
                        return .handled
                    }
                    // Kommt die Eingabetaste nur als Umbruch im Text an, trotzdem senden
                    .onChange(of: draft) { old, new in
                        guard new.count == old.count + 1,
                              new.filter(\.isNewline).count == old.filter(\.isNewline).count + 1 else { return }
                        if keepLineBreak || Self.shiftPressed { keepLineBreak = false; return }
                        draft = old
                        Task { await send() }
                    }
                    .padding(.horizontal, JKMac.pt(14))
                    .padding(.vertical, JKMac.pt(9))
                    .frame(minHeight: JKMac.pt(40))
                    .background(Color.jkBackground2, in: RoundedRectangle(cornerRadius: JKMac.pt(12)))
                    .overlay(RoundedRectangle(cornerRadius: JKMac.pt(12)).stroke(inputFocused ? Color.jkBlue : Color.macBorder))
                Button("Senden") { Task { await send() } }
                    .buttonStyle(MacButtonStyle(prominent: true, height: 40))
                    .disabled(!canSend)
            }
        }
        .frame(maxWidth: JKMac.pt(760))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, JKMac.pt(28))
        .padding(.top, JKMac.pt(12))
        .padding(.bottom, JKMac.pt(18))
        .onAppear { inputFocused = true }
    }

    private static var shiftPressed: Bool {
        let keys = GCKeyboard.coalesced?.keyboardInput
        return keys?.button(forKeyCode: .leftShift)?.isPressed == true || keys?.button(forKeyCode: .rightShift)?.isPressed == true
    }

    // MARK: Eingabe

    @ViewBuilder
    private var attachMenu: some View {
        Button { showPhotoPicker = true } label: { Label("Foto aus Mediathek", systemImage: "photo.on.rectangle") }
        Button { showFileImporter = true } label: { Label("Datei", systemImage: "doc") }
        Button { showLocation = true } label: { Label("Standort teilen", systemImage: "location.fill") }
    }

    @ViewBuilder
    private var pendingAttachments: some View {
        if !pending.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pending) { a in
                        AttachmentChip(attachment: a) { pending.removeAll { $0.id == a.id } }
                    }
                }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = error ?? loadError { Text(error).font(JKFont.light(12)).foregroundStyle(.red) }
            pendingAttachments
            if showEmojis {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Self.quickEmojis, id: \.self) { e in
                            Button(e) { draft += e }
                                .font(.system(size: 26))
                                .frame(width: 40, height: 40)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu { attachMenu } label: {
                    Image(systemName: "plus").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.jkText)
                        .frame(width: 40, height: 40)
                        .background(Color.jkSurface2, in: Circle())
                }
                .accessibilityLabel("Foto, Datei oder Standort anhängen")
                HStack(alignment: .bottom, spacing: 4) {
                    TextField("Nachricht", text: $draft, axis: .vertical)
                        .font(JKFont.regular(15))
                        .lineLimit(1...5)
                        .focused($inputFocused)
                        .padding(.vertical, 10)
                    Button { withAnimation { showEmojis.toggle() } } label: {
                        Image(systemName: showEmojis ? "face.smiling.inverse" : "face.smiling")
                            .font(.system(size: 20))
                            .foregroundStyle(showEmojis ? Color.jkBlue : Color.jkMuted)
                            .frame(width: 32, height: 40)
                    }
                    .accessibilityLabel("Emojis")
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .background(Color.jkSurface2, in: RoundedRectangle(cornerRadius: 20))
                Button { Task { await send() } } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : Color.jkMuted)
                        .frame(width: 40, height: 40)
                        .background(canSend ? Color.jkBlue : Color.jkSurface2, in: Circle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Senden")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.jkBackground2)
    }

    /// Übernimmt bereits geladene Anhang-Inhalte, damit unveränderte Nachrichten gleich bleiben.
    private func merged(_ fresh: [ChatMessage]) -> [ChatMessage] {
        let old = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return fresh.map { m in
            guard let prev = old[m.id] else { return m }
            var m = m
            for i in m.attachments.indices {
                m.attachments[i].data = prev.attachments.first { $0.id == m.attachments[i].id }?.data
            }
            return m
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        var unreadable = 0
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { unreadable += 1; continue }
            let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.8) ?? data
            pending.append(ChatAttachment(id: UUID().uuidString, kind: .image,
                                          fileName: "Foto-\(pending.count + 1).jpg", data: jpeg))
        }
        reportUnreadable(unreadable == 0 ? [] : [unreadable == 1 ? "1 Foto" : "\(unreadable) Fotos"])
    }

    /// Nennt, was sich nicht lesen ließ und deshalb nicht angehängt ist
    private func reportUnreadable(_ names: [String]) {
        guard !names.isEmpty else { return }
        error = "Nicht lesbar und nicht angehängt: \(names.joined(separator: ", "))"
    }

    private func addFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e):
            error = e.localizedDescription
        case .success(let urls):
            var unreadable: [String] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { unreadable.append("„\(url.lastPathComponent)“"); continue }
                attach(url.lastPathComponent, data)
            }
            reportUnreadable(unreadable)
        }
    }

    private func attach(_ name: String, _ data: Data) {
        let isImage = UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
        pending.append(ChatAttachment(id: UUID().uuidString, kind: isImage ? .image : .file, fileName: name, data: data))
    }

    /// Öffnet einen Anhang in der Vorschau (Bilder, PDFs, Office-Dateien).
    private func open(_ a: ChatAttachment) {
        Task {
            // Eigener Ordner pro Anhang, damit die Vorschau den echten Dateinamen zeigt
            let dir = FileManager.default.temporaryDirectory.appending(path: a.id)
            let url = dir.appending(path: a.fileName)
            do {
                let data = try await api.attachmentData(a, in: chat.id)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                preview = url
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func react(_ emoji: String, _ m: ChatMessage) async {
        do {
            let updated = try await api.toggleReaction(emoji, on: m)
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i] = updated }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Kennung der Nachricht; derselbe Inhalt behält sie, bis er angekommen ist
    private func messageId(for content: [String]) -> String {
        if let unsent, unsent.content == content { return unsent.id }
        let id = UUID().uuidString
        unsent = (content, id)
        return id
    }

    /// Nach einem Verbindungsabbruch kann die Nachricht schon über die Abfrage gekommen sein
    private func show(_ m: ChatMessage) {
        if !messages.contains(where: { $0.id == m.id }) { messages.append(m) }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !sending else { return }
        // zweimal schnell gedrückt darf nicht zweimal senden
        sending = true
        defer { sending = false }
        // Feld gleich leeren: Was während des Sendens getippt wird, gehört zur nächsten Nachricht
        let typed = draft, attachments = pending
        draft = ""
        do {
            show(try await api.sendMessage(text, attachments: attachments, to: chat.id, id: messageId(for: [text] + attachments.map(\.id))))
            unsent = nil
            // Während des Sendens Angehängtes gehört zur nächsten Nachricht
            pending.removeAll { a in attachments.contains { $0.id == a.id } }
            showEmojis = false
            error = nil
        } catch {
            draft = draft.isEmpty ? typed : typed + "\n" + draft
            self.error = error.localizedDescription
        }
    }
}

/// Hält den Chat bei neuen Nachrichten und eingeblendeter Tastatur am Ende
private struct StayAtBottom: ViewModifier {
    /// Anzahl der Nachrichten
    let count: Int
    let scrollToEnd: () -> Void
    /// Der Chat soll am Ende stehen. Nur wer selbst nach oben schiebt, ändert das. Aus der Lage allein lässt es sich nicht
    /// ablesen: Kommt die Tastatur, während die Liste noch zu einer neuen Nachricht rollt, steht sie gerade nicht am Ende.
    @State private var pinned = true
    @State private var userScrolls = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            // wenige Nachrichten stehen weiter oben statt über dem Eingabefeld
            content.defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
                // Passte vorher alles ins Bild, rückt die Liste beim Einblenden der Tastatur nicht von selbst nach
                .onScrollGeometryChange(for: CGRect.self) { g in
                    CGRect(x: 0, y: g.contentOffset.y, width: g.contentSize.height, height: g.containerSize.height - g.contentInsets.bottom)
                } action: { old, new in
                    if userScrolls {
                        pinned = new.minY + new.height >= new.width - 40
                    } else if new.height < old.height, pinned {
                        scrollToEnd()
                    }
                }
                .onScrollPhaseChange { _, phase in
                    userScrolls = phase == .tracking || phase == .interacting || phase == .decelerating
                }
                .onChange(of: count) { pinned = true }
                // Rollt die Liste noch zum alten Ziel, während die Tastatur kommt, danach einmal nachziehen
                .task(id: count) {
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled, pinned { scrollToEnd() }
                }
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// Vorschau eines noch nicht gesendeten Anhangs mit Entfernen-Knopf.
struct AttachmentChip: View {
    let attachment: ChatAttachment
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if attachment.kind == .image, let data = attachment.data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "doc.fill").font(.system(size: 22)).foregroundStyle(Color.jkBlue)
                        Text(attachment.fileName).font(JKFont.light(10)).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .padding(6)
                }
            }
            .frame(width: 64, height: 64)
            .background(Color.jkSurface2)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 18))
                    .foregroundStyle(Color.jkText, Color.black.opacity(0.6))
            }
            .offset(x: 6, y: -6)
            .accessibilityLabel("Anhang entfernen")
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    let isMine: Bool
    let myName: String
    let onReact: (String) -> Void
    let onOpen: (ChatAttachment) -> Void

    /// Reaktionen im Menü einer Nachricht. Als Bild, weil eine Palette keine reinen Texte zeigt
    private static let reactions: [(emoji: String, image: UIImage)] = ["👍", "❤️", "😂", "🎉", "🙏"].map { emoji in
        let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 26)])
        let image = UIGraphicsImageRenderer(size: text.size()).image { _ in text.draw(at: .zero) }
        return (emoji, image.withRenderingMode(.alwaysOriginal))
    }

    /// Am Mac höchstens 70 % der Spalte, wie im Entwurf
    private var gap: CGFloat { JKPlatform.isMac ? JKMac.pt(228) : 48 }

    private var images: [ChatAttachment] { message.attachments.filter { $0.kind == .image } }
    private var files: [ChatAttachment] { message.attachments.filter { $0.kind == .file } }

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: gap) }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                VStack(alignment: isMine ? .trailing : .leading, spacing: 6) {
                    if !isMine {
                        Text(message.userName).font(JKFont.medium(12)).foregroundStyle(Color.jkBlue)
                    }
                    ForEach(images) { a in
                        Button { onOpen(a) } label: {
                            ChatImage(attachment: a, chatId: message.chatId)
                        }
                        .accessibilityLabel("Foto öffnen")
                    }
                    ForEach(files) { a in
                        Button { onOpen(a) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.fill").font(.system(size: 22))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(a.fileName).font(JKFont.medium(14)).lineLimit(1)
                                    Text(a.sizeText).font(JKFont.light(11)).opacity(0.7)
                                }
                            }
                            .foregroundStyle(isMine ? Color.white : Color.jkText)
                            .padding(10)
                            .background(Color.black.opacity(isMine ? 0.2 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    if let location = message.location {
                        LocationBubbleContent(location: location)
                    }
                    if !message.body.isEmpty {
                        // Eigene Nachrichten: weiße Schrift auf Blau (hell und dunkel gut lesbar)
                        Text(message.body).font(JKFont.regular(15)).foregroundStyle(isMine ? Color.white : Color.jkText)
                    }
                    Text(message.createdAt, format: .dateTime.hour().minute())
                        .font(JKFont.light(11)).foregroundStyle(isMine ? Color.white.opacity(0.8) : Color.jkMuted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(isMine ? (JKPlatform.isMac ? Color.macFill : Color.jkBlue) : Color.jkSurface2, in: RoundedRectangle(cornerRadius: 20))
                .contextMenu {
                    // .palette, weil eine normale ControlGroup im Menü nur drei Einträge nebeneinander zeigt
                    ControlGroup {
                        ForEach(Self.reactions, id: \.emoji) { r in
                            Button { onReact(r.emoji) } label: {
                                Label { Text(r.emoji) } icon: { Image(uiImage: r.image) }
                            }
                        }
                    }
                    .controlGroupStyle(.palette)
                    // eine Palette bleibt sonst nach dem Antippen offen
                    .menuActionDismissBehavior(.enabled)
                    if !message.body.isEmpty {
                        Button { UIPasteboard.general.string = message.body } label: { Label("Text kopieren", systemImage: "doc.on.doc") }
                    }
                }
                if !message.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(message.reactions.keys.sorted(), id: \.self) { e in
                            let names = message.reactions[e] ?? []
                            Button { onReact(e) } label: {
                                Text("\(e) \(names.count)").font(JKFont.regular(12))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(names.contains(myName) ? Color.jkBlue.opacity(0.35) : Color.jkSurface2, in: Capsule())
                                    .foregroundStyle(Color.jkText)
                            }
                            .accessibilityLabel("\(e) von \(names.joined(separator: ", "))")
                        }
                    }
                }
            }
            if !isMine { Spacer(minLength: gap) }
        }
    }
}

/// Foto in einer Nachricht; vom Server wird es erst beim Anzeigen geladen.
struct ChatImage: View {
    @Environment(APIClient.self) private var api
    let attachment: ChatAttachment
    let chatId: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(maxWidth: 220, maxHeight: 220)
            } else {
                ZStack {
                    Color.black.opacity(0.2)
                    if failed {
                        Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(Color.jkMuted)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 220, height: 160)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .task(id: attachment.id) {
            if image != nil { return }
            if let data = try? await api.attachmentData(attachment, in: chatId), let img = UIImage(data: data) {
                image = img
            } else {
                failed = true
            }
        }
    }
}

/// Projekt-Chat aus der Projektansicht: holt erst den Chat des Projekts, dann wie gewohnt.
struct ProjectChatView: View {
    @Environment(APIClient.self) private var api
    let project: Project
    @State private var chat: ChatThread?
    @State private var error: String?

    var body: some View {
        Group {
            if let chat {
                ChatView(chat: chat)
            } else if let error {
                ContentUnavailableView("Projekt-Chat", systemImage: "bubble.left.and.bubble.right", description: Text(error))
                    .jkScreen()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).jkScreen()
            }
        }
        .task {
            do { chat = try await api.chat(for: project) } catch { self.error = error.localizedDescription }
        }
    }
}
