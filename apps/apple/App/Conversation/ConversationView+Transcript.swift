// The transcript: the scrolling message column — the empty state, the rows,
// the working row, the loading skeletons and the "earlier messages" button.
// Split out of ConversationView so that file stays a screen.
import CommandCenterCore
import SwiftUI

extension ConversationView {
    /// The screen with its draft saving. Split from `layout` so neither
    /// modifier chain is too long for the type checker.
    var screen: some View {
        layout
            // Typing writes the draft at most every 0.4 s instead of encoding and
            // writing it on every keystroke (see `scheduleDraftSave`).
            .onChange(of: draft) { scheduleDraftSave() }
            .onChange(of: replyTo) { scheduleDraftSave() }
            .onChange(of: replyToID) { scheduleDraftSave() }
            .onChange(of: attachments) { scheduleDraftSave() }
            .onChange(of: pastes) { scheduleDraftSave() }
            .onChange(of: scenePhase) {
                // Before suspension, so a draft typed a moment ago is not lost.
                if scenePhase != .active { flushPendingDraftSave() }
            }
            .onAppear { onScreen = true }
            .onDisappear {
                onScreen = false
                flushPendingDraftSave()
            }
            // A send from a screen since closed ended without an answer.
            .onReceive(NotificationCenter.default.publisher(for: PendingSendStore.didKeep)) { note in
                if note.object as? String == conversationID, loadedOnce { resolvePendingSends() }
            }
    }

    private var layout: some View {
        ScrollViewReader { proxy in
            transcript(proxy: proxy)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    composerArea(proxy: proxy)
                        // Same readable column as the transcript, so a wide
                        // screen centres the composer instead of stretching it.
                        .frame(maxWidth: ChatLayout.readableColumn)
                        .frame(maxWidth: .infinity)
                }
        }
        .navigationTitle(embedded ? "" : displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.background, for: .navigationBar)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .principal) {
                    if teamTarget == nil {
                        // As in ChatGPT, the title opens the chat's model and mode.
                        Button {
                            Haptics.tap()
                            showingComposerControls = true
                        } label: {
                            ConversationTitleCapsule(icon: agentIcon ?? summary?.agentIcon, title: displayTitle, caption: projectName)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows the model and mode for this chat")
                        .accessibilityIdentifier("conversation.title")
                    } else {
                        ConversationTitleCapsule(icon: agentIcon ?? summary?.agentIcon, title: displayTitle, caption: projectName)
                    }
                }
                .sharedBackgroundVisibility(.hidden)
                if !helperAgents.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        helperAgentsButton
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    conversationMenu
                }
            }
        }
        .task {
            restoreDraft()
            #if DEBUG
            if let fixture = DebugLaunch.fixtureTranscript(conversationID: conversationID) { live.resync(fixture) }
            #endif
            live.attach(realtimeFeed)
            async let settings: Void = loadWorkDetails()
            async let runtimeControls: Void = loadComposerRuntimeControls()
            await load()
            await settings
            await runtimeControls
            #if DEBUG
            if DebugLaunch.focusComposer {
                try? await Task.sleep(for: .milliseconds(600))
                composerFocused = true
            }
            if DebugLaunch.call, teamTarget == nil {
                try? await Task.sleep(for: .milliseconds(400))
                showingCall = true
            }
            #endif
            // The Team API takes text and files only, so a member has no skills menu.
            if teamTarget == nil {
                await loadSkills()
                async let commands = model.client?.agentSlashCommands(conversationID: conversationID)
                async let currentGoal: Void = refreshGoal()
                agentCommands = await commands ?? []
                await currentGoal
            }
        }
        .task { await pullRequests.load(model) }
        .task { await hostActions.loadApps(model.client) }
        // Only this chat's feed, and only once per transcript flush: another
        // chat's stream does not wake this view, and neither does every token.
        .onChange(of: live.batchSequence) {
            applyRealtimeBatch()
            pullRequests.consume(model)
        }
        .onChange(of: agentRunning) {
            if !agentRunning { Task { await drainQueue() } }
        }
        .onChange(of: model.realtimeStatus) {
            if model.realtimeStatus == .connected {
                Task {
                    await load()
                    await refreshGoal()
                }
                Task { await pullRequests.load(model) }
            }
        }
        .refreshable { await load() }
    }

    /// The transcript as chat items: turns, folds, confirmations, the working row.
    var chatItems: [ChatItem] {
        ChatItems.project(
            transcriptEntries,
            visible: visibleMessages,
            isRunning: isRunning,
            confirmations: confirmations,
            working: isRunning && confirmations.isEmpty && waitingForReply,
            workspace: workspacePath
        )
    }

    /// The shared rows with this chat's actions and approval cards.
    var surface: ProjectsChatSurface {
        ProjectsChatSurface(actions: chatActions) { confirmation in
            PendingDecisionCard(
                client: model.client,
                conversationID: conversationID,
                confirmation: confirmation,
                planText: PlanReview.submittedPlan(forCallID: confirmation.callID, in: messages),
                onResolved: { await load() }
            )
        }
    }

    func transcript(proxy: ScrollViewProxy) -> some View {
        let surface = surface
        return ChatTranscriptView(
            style: surface.style,
            pin: $pin,
            proxy: proxy,
            signature: scrollSignature,
            hasContent: !visibleMessages.isEmpty
        ) {
            if embedded {
                embeddedHeader
            }
            if hasEarlier {
                earlierRow(proxy: proxy)
            }
            ForEach(chatItems) { item in
                ChatItemRow(item: item, surface: surface)
                    .id(item.id)
            }
        } empty: {
            if !loadedOnce, visibleMessages.isEmpty {
                ProgressView()
            } else if loadedOnce, visibleMessages.isEmpty, confirmations.isEmpty, errorMessage == nil {
                ContentUnavailableView(
                    "Say Hello",
                    systemImage: "bubble.left.and.text.bubble.right",
                    description: Text("Your message goes to the agent on your host Mac.")
                )
            }
        }
        // A tap on the chat puts the keyboard away, as in ChatGPT.
        .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
        // Photos and files dragged in (iPad split view) attach to the next message.
        .onDrop(of: [.image, .fileURL, .item], isTargeted: nil) { providers in
            Task { await dropFiles(providers) }
            return true
        }
        .modifier(InAppLinks())
        .environment(\.chatActions, chatActions)
        .environment(\.hostWorkspace, workspacePath)
        .environment(\.chatClient, model.client)
    }

    // MARK: Loading and live updates


    func earlierRow(proxy: ScrollViewProxy) -> some View {
        HStack {
            Spacer()
            if loadingEarlier {
                ProgressView()
            } else {
                Button("Load earlier messages") { Task { await loadEarlier(proxy: proxy) } }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.glass)
            }
            Spacer()
        }
        .frame(minHeight: 36)
        // Scrolling to the top loads the page before, as in ChatGPT.
        .onAppear { Task { await loadEarlier(proxy: proxy) } }
        .accessibilityIdentifier("conversation.loadEarlier")
    }

    func loadEarlier(proxy: ScrollViewProxy) async {
        guard let client = model.client, hasEarlier, !loadingEarlier, loadedOnce, let cursor = earlierCursor else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        let anchor = visibleMessages.first?.id
        do {
            let page = try await client.messages(conversationID: conversationID, limit: 100, before: cursor)
            let known = Set(allMessages.map(\.id))
            earlierMessages = page.items.filter { !known.contains($0.id) } + earlierMessages
            earlierCursor = page.oldestCursor
            hasEarlier = page.hasMoreBefore && page.oldestCursor != nil && !page.items.isEmpty
            // Keep the message that was at the top where it was.
            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
        } catch {
            errorMessage = "Earlier messages didn’t load: \(error.localizedDescription)"
        }
    }
}
