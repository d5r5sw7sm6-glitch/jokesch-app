import SwiftUI

struct ChatListView: View {
    @Environment(APIClient.self) private var api
    @State private var chats: [ChatThread] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    ContentUnavailableView("Chat", systemImage: "bubble.left.and.bubble.right", description: Text(error))
                        .listRowBackground(Color.clear)
                }
                ForEach(chats) { chat in
                    NavigationLink(value: chat) { ChatRow(chat: chat) }
                        .listRowBackground(Color.jkSurface)
                }
            }
            .jkScreen()
            .navigationTitle("Chat")
            .navigationDestination(for: ChatThread.self) { ChatView(chat: $0) }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        do { chats = try await api.chats(); error = nil } catch { self.error = error.localizedDescription }
    }
}

struct ChatRow: View {
    let chat: ChatThread

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: chat.projectId == nil ? "person.3.fill" : "folder.fill")
                .foregroundStyle(Color.jkBlue)
                .frame(width: 40, height: 40)
                .background(Color.jkBlue.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(chat.title).font(JKFont.medium(15)).lineLimit(1)
                    Spacer()
                    if let d = chat.lastDate {
                        Text(d, format: .relative(presentation: .named)).font(JKFont.light(12)).foregroundStyle(Color.jkMuted)
                    }
                }
                Text(chat.lastMessage ?? "Noch keine Nachrichten")
                    .font(JKFont.light(13)).foregroundStyle(Color.jkMuted).lineLimit(2)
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
    @State private var error: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(messages) { m in
                        MessageBubble(message: m, isMine: m.userId == auth.user?.id).id(m.id)
                    }
                }
                .padding(16)
            }
            .background(Color.jkBackground.ignoresSafeArea())
            .onChange(of: messages.count) {
                if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onAppear {
                if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                if let error { Text(error).font(JKFont.light(12)).foregroundStyle(.red) }
                HStack(spacing: 10) {
                    TextField("Nachricht", text: $draft, axis: .vertical)
                        .font(JKFont.regular(15))
                        .lineLimit(1...4)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.jkSurface2, in: RoundedRectangle(cornerRadius: 20))
                    Button { Task { await send() } } label: {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.jkText)
                            .frame(width: 40, height: 40)
                            .background(Color.jkBlue, in: Circle())
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Senden")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.jkBackground2)
        }
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { messages = try await api.messages(in: chat.id) } catch { self.error = error.localizedDescription }
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            messages.append(try await api.sendMessage(text, to: chat.id))
            draft = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    let isMine: Bool

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 48) }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                if !isMine {
                    Text(message.userName).font(JKFont.medium(12)).foregroundStyle(Color.jkBlue)
                }
                Text(message.body).font(JKFont.regular(15)).foregroundStyle(Color.jkText)
                Text(message.createdAt, format: .dateTime.hour().minute())
                    .font(JKFont.light(11)).foregroundStyle(isMine ? Color.jkText.opacity(0.7) : Color.jkMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isMine ? Color.jkBlue : Color.jkSurface2, in: RoundedRectangle(cornerRadius: 20))
            if !isMine { Spacer(minLength: 48) }
        }
    }
}
