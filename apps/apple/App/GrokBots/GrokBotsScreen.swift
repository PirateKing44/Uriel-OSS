//
//  GrokBotsScreen.swift
//  CommandCenter
//
//  The Grok Bots tab: a mirror of the Grok Bot app's own sidebar, plus a thread
//  you can send into. Grok Bot is a separate Mac app; the host reads its replica
//  and drives its UI, so everything here is a projection, never the source.
//

import CommandCenterCore
import Observation
import SwiftUI
import UIKit

// `GrokBotsStore` and `GrokBotThreadModel` live in CommandCenterCore
// (`GrokBotSync.swift`): with the socket up they follow the host's `grokbot.*`
// pushes, and poll only while it is down or the host does not push.

extension View {
    /// Keep a Grok model's push-or-poll link on the app's realtime state, and
    /// hand it each topic frame.
    func grokBotLink(
        _ app: AppModel?, feeds: [RealtimeTopic], setLive: @escaping (Bool) -> Void, consume: @escaping (RealtimeTopic, RealtimeFeed) -> Void
    ) -> some View {
        modifier(GrokBotLinkModifier(app: app, feeds: feeds, setLive: setLive, consume: consume))
    }
}

private struct GrokBotLinkModifier: ViewModifier {
    let app: AppModel?
    let feeds: [RealtimeTopic]
    let setLive: (Bool) -> Void
    let consume: (RealtimeTopic, RealtimeFeed) -> Void

    private var sequences: [Int] {
        guard let app else { return [] }
        return feeds.map { app.realtimeFeed(for: $0).sequence }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: app?.realtimeLive ?? false, initial: true) { _, live in setLive(live) }
            .onChange(of: sequences) {
                guard let app else { return }
                for topic in feeds { consume(topic, app.realtimeFeed(for: topic)) }
            }
    }
}

/// The Grok Bots tab: its own stack on iPhone (the roster, a bot pushed on
/// it) and, on iPad, the roster as a sidebar beside the open bot, like the
/// Projects and Hermes tabs. Its path is `Router.grokPath` / `grokSelection`,
/// separate from the Projects stack.
struct GrokBotsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var router = router
        if sizeClass == .regular {
            NavigationSplitView {
                GrokBotsScreen(client: model.client)
            } detail: {
                NavigationStack {
                    if let agentId = router.grokSelection {
                        GrokBotThreadView(client: model.client, agentID: agentId)
                            .id(agentId)
                    } else {
                        ContentUnavailableView(
                            "No Bot Selected",
                            systemImage: "character.bubble",
                            description: Text("Choose a bot from the list.")
                        )
                    }
                }
            }
        } else {
            NavigationStack(path: $router.grokPath) {
                GrokBotsScreen(client: model.client)
                    .navigationDestination(for: GrokBotsDestination.self) { destination in
                        switch destination {
                        case let .bot(agentId):
                            GrokBotThreadView(client: model.client, agentID: agentId)
                        }
                    }
            }
        }
    }
}

struct GrokBotsScreen: View {
    @Environment(Router.self) private var router
    @Environment(AppModel.self) private var app: AppModel?
    let client: CommandCenterAPIClient?

    @State private var bots = GrokBotsStore()
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        Group {
            if let client {
                content(client: client)
            } else {
                ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("Connect to your Mac to read Grok Bot."))
            }
        }
        .navigationTitle("Grok Bots")
        .task { bots.start(client: client, feed: app?.realtimeFeed(for: .grokBots)) }
        .onDisappear { bots.stop() }
        .grokBotLink(app, feeds: [.grokBots], setLive: { bots.setSocketLive($0) }, consume: { _, feed in bots.consume(feed) })
    }

    @ViewBuilder
    private func content(client: CommandCenterAPIClient) -> some View {
        List {
            if let status = bots.status, !status.control.controllable, status.control.remedy != nil {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Grok Bot isn't running with control enabled.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let reason = status.control.blockedReason {
                            Text(reason)
                                .font(.caption.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Button(bots.busy ? "Working…" : "Fix") {
                            Task { await bots.remedy() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(bots.busy)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let error = bots.lastError, bots.roster == nil {
                Section {
                    ContentUnavailableView("Couldn't read Grok Bot", systemImage: "exclamationmark.triangle", description: Text(error))
                }
            }

            if let roster = bots.roster {
                if roster.agents.isEmpty {
                    Section {
                        ContentUnavailableView("No Bots Yet", systemImage: "character.bubble", description: Text("Create one to get started."))
                    }
                }
                ForEach(GrokBotLayout.groups(roster)) { group in
                    Section {
                        ForEach(group.agents) { agent in
                            Button {
                                Haptics.play(.rowSelected)
                                router.openBot(agent.id)
                            } label: {
                                GrokBotRow(agent: agent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("grokBots.bot.\(agent.id)")
                        }
                    } header: {
                        HStack {
                            Text(group.section.name)
                            if group.section.unreadCount > 0 {
                                Text("\(group.section.unreadCount)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .refreshable { await bots.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    creating = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Bot")
            }
        }
        .alert("New Bot", isPresented: $creating) {
            TextField("Name your bot", text: $newName)
            Button("Cancel", role: .cancel) { newName = "" }
            Button("Create") { create(client: client) }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            Text("Created inside Grok Bot itself, so the app owns it.")
        }
    }

    private func create(client: CommandCenterAPIClient) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        newName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                let agent = try await bots.create(name: name)
                router.openBot(agent.id)
            } catch {
                bots.lastError = error.localizedDescription
            }
        }
    }
}

private struct GrokBotRow: View {
    let agent: GrokBotAgent

    var body: some View {
        HStack(spacing: 10) {
            GrokBotAvatar(agent: agent)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.body).lineLimit(1)
                if let preview = agent.lastMessagePreview {
                    Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if agent.hasUnread {
                Circle().fill(.tint).frame(width: 8, height: 8)
            }
        }
        .contentShape(Rectangle())
    }
}

struct GrokBotAvatar: View {
    let agent: GrokBotAgent

    var body: some View {
        Text(String(agent.name.prefix(1)).uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private var background: Color {
        guard let hex = agent.avatarColor else { return .accentColor }
        return Color(hexString: hex) ?? .accentColor
    }
}

/// A bot's thread, read from the replica and sent into the real app.
struct GrokBotThreadView: View {
    let client: CommandCenterAPIClient?
    let agentID: String

    var body: some View {
        if let client {
            GrokBotThreadContent(client: client, model: GrokBotThreadModel(agentID: agentID, client: client))
                .id(agentID)
        } else {
            ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("Connect to your Mac to read Grok Bot."))
        }
    }
}

private struct GrokBotThreadContent: View {
    @Environment(AppModel.self) private var app: AppModel?
    let client: CommandCenterAPIClient
    @State var model: GrokBotThreadModel
    /// Follows the end until the user scrolls away (no scroll on every new entry).
    @State private var pin = ChatScrollPin()
    @State private var composerFocused = false

    private var chatItems: [ChatItem] {
        ChatItems.grokBot(model.transcript, agentID: model.agentID) { model.reactions(for: $0) }
    }

    /// Changes whenever entries arrive or a streaming one grows.
    private var scrollSignature: Int {
        var hasher = Hasher()
        let entries = model.transcript?.entries ?? []
        hasher.combine(entries.count)
        hasher.combine(entries.last?.seq)
        hasher.combine(entries.last?.text.count ?? 0)
        return hasher.finalize()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ChatTranscriptView(
                style: .grokBot,
                pin: $pin,
                proxy: proxy,
                signature: scrollSignature,
                hasContent: !(model.transcript?.entries.isEmpty ?? true)
            ) {
                let surface = GrokBotChatSurface(
                    model: model,
                    jump: { target in withAnimation { proxy.scrollTo(target, anchor: .center) } },
                    reply: { message in
                        Haptics.tap()
                        withAnimation(.snappy(duration: 0.2)) { model.startReply(to: message) }
                        composerFocused = true
                    },
                    edit: { draft in
                        model.startEdit(draft)
                        composerFocused = true
                    },
                    askAgain: {
                        pin.requestEnd()
                        Task {
                            let outcome = await model.askAgain()
                            if outcome == .landed { Haptics.play(.resent) } else if let event = outcome.feedback { Haptics.play(event) }
                            pin.requestEnd()
                        }
                    }
                )
                ForEach(chatItems) { item in
                    ChatItemRow(item: item, surface: surface)
                        .id(item.id)
                }
            } empty: {
                EmptyView()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer(proxy: proxy) }
        }
        .environment(\.chatClient, client)
        .modifier(InAppLinks(allowsHostFiles: false))
        .navigationTitle(model.name ?? "Bot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Open in Grok Bot") {
                    Task { _ = try? await client.openGrokBotWindow() }
                }
            }
        }
        // One loop per open thread: load, then pushes while they flow and the
        // 2 s poll only while they cannot.
        .task(id: model.agentID) {
            await model.run(
                transcriptFeed: app?.realtimeFeed(for: .grokBotTranscript(agentId: model.agentID)),
                botsFeed: app?.realtimeFeed(for: .grokBots)
            )
        }
        .grokBotLink(
            app, feeds: [.grokBotTranscript(agentId: model.agentID), .grokBots],
            setLive: { model.setSocketLive($0) },
            consume: { topic, feed in
                if topic == .grokBots { model.consumeBots(feed) } else { model.consumeTranscript(feed) }
            }
        )
    }

    /// The shared composer, minimal: text only (Grok Bot's send route carries
    /// no files, so no + menu and no recent photos), and Send only while Grok
    /// Bot can be controlled. The draft stays until Grok Bot shows the message.
    private func composer(proxy: ScrollViewProxy) -> some View {
        ChatComposer(
            draft: $model.draft,
            focus: $composerFocused,
            placeholder: model.controllable ? "Message this bot…" : "Open Grok Bot to send",
            ids: .grokBot,
            surface: .grokBot,
            isSending: model.sending,
            canSend: model.canSend,
            isEditable: model.controllable,
            onSend: {
                guard model.canSend else { return }
                pin.requestEnd()
                Task {
                    let outcome = await model.send()
                    if let event = outcome.feedback { Haptics.play(event) }
                    pin.requestEndAfterSend()
                }
            }
        ) { _ in
            if let reply = model.replyTo {
                ChatReplyBar(quote: reply.text) {
                    Haptics.tap()
                    model.replyTo = nil
                } onTap: {
                    Haptics.tap()
                    withAnimation(.snappy) { proxy.scrollTo(ChatItems.grokBotRowID(reply), anchor: .center) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let note = model.note {
                Text(note).font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
            }
        }
    }
}

/// Grok Bot's controls on the shared rows: its own reactions (only where Grok
/// Bot offers them, `canReact`), Reply (only where it offers Reply,
/// `canReply`; sent as `replyTo`), Copy, Ask Again on the newest reply and
/// Edit and Resend on your messages (both a new message through the same
/// text-only send route: Grok Bot has no fork or edit), the "from Grok Bot"
/// stamp, and a reply quote that jumps to its target. `ChatMessageMenu`
/// decides which.
private struct GrokBotChatSurface: ChatSurface {
    let model: GrokBotThreadModel
    let jump: (String) -> Void
    let reply: (GrokBotMessage) -> Void
    let edit: (ChatEditDraft) -> Void
    let askAgain: () -> Void

    var style: ChatSurfaceStyle { .grokBot }

    func activity(_ item: ChatItem) -> EmptyView { EmptyView() }

    private func context(_ source: GrokBotMessage) -> ChatActionContext {
        ChatActionContext(
            canControl: model.controllable,
            isBusy: model.sending,
            canReact: model.canReact(to: source),
            canResendLastTurn: model.canAskAgain
        )
    }

    @ViewBuilder
    func menu(for message: ChatMessage, id: String, selectText: @escaping () -> Void) -> some View {
        if case let .grokBot(source) = message.origin {
            ForEach(ChatMessageMenu.actions(for: message, context: context(source)), id: \.self) { action in
                switch action {
                case .react:
                    reactionMenu(source)
                case .reply:
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { reply(source) }
                case .copy:
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = source.text
                        Haptics.success()
                    }
                case .askAgain:
                    Button(action: askAgain) {
                        Label { Text("Ask Again"); Text("Sends your last message again") } icon: { Image(systemName: "arrow.clockwise") }
                    }
                case .edit:
                    if let draft = ChatResends.edit(message) {
                        Button { edit(draft) } label: {
                            Label { Text("Edit and Resend"); Text("Sends as a new message") } icon: { Image(systemName: "pencil") }
                        }
                    }
                case .selectText, .share, .readAloud, .editInNewBranch, .branch:
                    EmptyView()
                }
            }
        }
    }

    /// Swipe to reply, where Grok Bot offers Reply on the message.
    func swipeReply(for message: ChatMessage, id: String) -> (() -> Void)? {
        guard case let .grokBot(source) = message.origin,
              ChatMessageMenu.actions(for: message, context: context(source)).contains(.reply) else { return nil }
        return { reply(source) }
    }

    @ViewBuilder
    func footer(for message: ChatMessage, id: String) -> some View {
        // The point of the mirror: always say which app holds the thread.
        let stamp = Self.stamp(message.atMs)
        Text(message.role == .user ? stamp : "\(stamp) · from Grok Bot")
            .font(.caption2).foregroundStyle(.secondary)
    }

    func reactions(for message: ChatMessage, id: String) -> ChatReactionControls? {
        guard case let .grokBot(source) = message.origin else { return nil }
        let canReact = model.canReact(to: source)
        let pending = model.pendingReactions[source.entryID ?? ""] != nil
        var accessory: AnyView?
        if canReact || pending {
            accessory = AnyView(HStack(spacing: 4) {
                if canReact {
                    Menu {
                        reactionMenu(source)
                    } label: {
                        Image(systemName: "face.smiling")
                            .font(.caption)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                    }
                    .accessibilityLabel("React")
                }
                if pending { ProgressView().controlSize(.mini) }
            })
        }
        return ChatReactionControls(
            onToggle: canReact ? { emoji in react(source, emoji) } : nil,
            label: { chip in Text("\(chip.emoji), \(chip.count)\(chip.mine ? ", including you" : "")") },
            accessory: accessory
        )
    }

    func quoteAuthor(_ quote: ChatQuote) -> String? {
        switch quote.author {
        case .you: "you"
        case .agent: model.name ?? "Bot"
        case .unknown: nil
        }
    }

    func openQuote(_ quote: ChatQuote) -> (() -> Void)? {
        guard let target = quote.targetID else { return nil }
        return { jump(target) }
    }

    /// Grok Bot's own reaction choices, offered only where it offers them.
    @ViewBuilder
    private func reactionMenu(_ message: GrokBotMessage) -> some View {
        if model.canReact(to: message) {
            let mine = Set(model.reactions(for: message).filter(\.mine).map(\.emoji))
            ForEach(GrokBotReactions.offered, id: \.self) { emoji in
                Button(mine.contains(emoji) ? "\(emoji) (take back)" : emoji) { react(message, emoji) }
            }
        }
    }

    private func react(_ message: GrokBotMessage, _ emoji: String) {
        guard model.canReact(to: message) else { return }
        Haptics.select()
        Task { await model.react(message, emoji: emoji) }
    }

    private static func stamp(_ atMs: Int64?) -> String {
        guard let atMs else { return "" }
        return Date(timeIntervalSince1970: Double(atMs) / 1000).formatted(date: .omitted, time: .shortened)
    }
}

extension Color {
    /// Grok Bot stores avatar colours as hex strings on the replica.
    init?(hexString: String) {
        var hex = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
