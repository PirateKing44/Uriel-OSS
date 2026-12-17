//
//  HermesHome.swift
//  CommandCenter
//
//  The Hermes home, built like the ChatGPT app: it opens straight into a
//  conversation (the last thread of the last agent, or a new thread). The
//  bar has the sidebar button, the agent name (tap to switch agents) and New
//  thread. Picking an agent starts a new, empty thread with it; the thread is
//  created on the first send. Threads live in the drawer (iPhone) or a
//  persistent sidebar (iPad).
//
//  It is the Hermes tab of `MainTabView`: the conversation's `NavigationStack`
//  is the tab's stack, and the tab bar replaces the drawer's old "Uriel Chats" row.
//

import CommandCenterCore
import SwiftUI
import UIKit

enum HermesHomePanel {
    case none, drawer, picker
}

/// A thread a menu acts on (rename, archive).
private struct HermesThreadAction: Identifiable {
    let profile: String
    let sessionId: String
    let title: String
    var id: String { sessionId }
}

struct HermesHomeView: View {
    let client: CommandCenterAPIClient?
    let initialPanel: HermesHomePanel
    let startOnOverview: Bool
    /// Lets a caller adjust each conversation model as it is made (Debug fixtures).
    let prepare: ((HermesThreadModel) -> Void)?

    @AppStorage private var stored: String
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// The app's realtime stream, for `hermes.activityChanged` (absent in the Debug fixtures).
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(Router.self) private var router: Router?

    @State private var hermes = HermesStore()
    @State private var activity = HermesActivityStore()
    @State private var home = HermesHome()
    @State private var restored = false
    @State private var model: HermesThreadModel?
    @State private var list = HermesThreadListModel()
    @State private var drawerOpen = false
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    @State private var showPicker = false
    @State private var showSkills = false
    @State private var confirmStart: HermesAgent?
    @State private var renaming: HermesThreadAction?
    @State private var renameText = ""
    @State private var archiving: HermesThreadAction?
    @State private var searchTask: Task<Void, Never>?
    @State private var columns: NavigationSplitViewVisibility = .all
    /// V3 starts with the operational overview. Threads remain one tap away,
    /// but profiles, scheduled work and anything waiting are visible first.
    @State private var showingOverview: Bool
    /// The thread list follows `hermes.threadsChanged` while the socket is up
    /// and polls only while it is down.
    @State private var threadsLink = PushOrPoll()
    @State private var directoryCursor = RealtimeFeedCursor()

    init(
        client: CommandCenterAPIClient?, storageKey: String = "hermes.home.lastUsed", initialPanel: HermesHomePanel = .none,
        startOnOverview: Bool = true,
        prepare: ((HermesThreadModel) -> Void)? = nil
    ) {
        self.client = client
        self.initialPanel = initialPanel
        self.startOnOverview = startOnOverview
        self.prepare = prepare
        _stored = AppStorage(wrappedValue: "", storageKey)
        _showingOverview = State(initialValue: startOnOverview)
    }

    private var profile: String? { home.target?.profile }
    private var agent: HermesAgent? { hermes.agent(profile) }
    private var agentName: String { agent?.displayName ?? profile.map(HermesNaming.prettify) ?? "Hermes" }

    /// Changes when the open thread's activity, or whether the app is in front, changes.
    private var seenKey: String {
        let state = model.flatMap { activity.state(profile: $0.profile, sessionId: $0.sessionID) } ?? ""
        return "\(model?.profile ?? "")/\(model?.sessionID ?? "")/\(state)/\(scenePhase == .active)"
    }

    var body: some View {
        trackingActivity(layout)
    }

    private var layout: some View {
        Group {
            if sizeClass == .regular {
                splitLayout
            } else {
                drawerLayout
            }
        }
        .overlay { ToastOverlay() }
        .environment(\.chatClient, client)
        .task {
            // A tab keeps its state when another tab is chosen but stops these
            // on disappear (below), so start them on every appearance; both
            // ignore a second start.
            let directory = app?.realtimeFeed(for: .hermesDirectory)
            defer {
                hermes.start(client: client, feed: directory, live: app?.realtimeLive ?? false)
                activity.start(client: client)
            }
            if let target = router?.requestedHermesThread {
                if !restored {
                    restored = true
                    home = HermesHome(lastUsed: HermesLastUsed(storage: stored))
                    if let directory { directoryCursor.start(at: directory) }
                }
                router?.requestedHermesThread = nil
                drawerOpen = false
                showingOverview = false
                home.open(HermesThread(sessionId: target.sessionId, title: target.title, source: ""), profile: target.profile)
                sync()
                return
            }
            guard !restored else { return }
            restored = true
            home = HermesHome(lastUsed: HermesLastUsed(storage: stored))
            home.restore(agents: nil)
            sync()
            if let directory { directoryCursor.start(at: directory) }
            switch initialPanel {
            case .drawer: if sizeClass != .regular { drawerOpen = true }
            case .picker: showPicker = true
            case .none: break
            }
        }
        .onDisappear {
            hermes.stop()
            activity.stop()
        }
        .onChange(of: hermes.status?.agents) {
            if home.restore(agents: hermes.status?.agents) { sync() }
        }
        .task(id: profile) { await pollThreads() }
        .onChange(of: list.query) { search() }
        .sheet(isPresented: $showSkills) {
            HostSkillsView(client: client)
        }
        .sheet(isPresented: $showPicker) {
            HermesAgentPicker(
                agents: hermes.status?.agents ?? [],
                loading: hermes.status == nil,
                current: profile,
                activity: activity.activity,
                readOnly: !hermes.canControl,
                starting: hermes.starting,
                onPick: { agent in
                    showPicker = false
                    pickAgent(agent.profile)
                },
                onStart: { agent in
                    guard let client else { return }
                    Task { await hermes.startAgent(agent.profile, client: client) }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .hermesStartConfirmation($confirmStart) { agent in
            guard let client else { return }
            Task { await hermes.startAgent(agent.profile, client: client) }
        }
        .alert("Rename Thread", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { action in
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { await rename(action, to: title) }
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "Archive this thread?", isPresented: Binding(get: { archiving != nil }, set: { if !$0 { archiving = nil } }),
            titleVisibility: .visible, presenting: archiving
        ) { action in
            Button("Archive", role: .destructive) { Task { await archive(action) } }
        } message: { action in
            Text("\u{201C}\(action.title)\u{201D} leaves the list. Hermes keeps it.")
        }
    }

    /// Threads working, waiting and finished, on every agent.
    private func trackingActivity(_ content: some View) -> some View {
        content
            .onChange(of: app?.realtimeEventSequence) { activity.consume(app, client: client) }
            // Agents and threads: pushed while the socket is up, polled while it is down.
            .onChange(of: app?.realtimeLive ?? false, initial: true) { _, live in
                hermes.setLive(live)
                threadsLink.setLive(live)
            }
            .onChange(of: app?.realtimeFeed(for: .hermesDirectory).sequence) { directoryChanged() }
            // A finished job counts as seen once its thread is on screen with the app in front.
            .task(id: seenKey) { markSeenIfFinished() }
            .onChange(of: activity.activity) {
                // Running and waiting on the rows come from the thread list: catch it up.
                if showingOverview || drawerOpen || sizeClass == .regular { Task { await list.load(client: client, quiet: true) } }
            }
    }

    // MARK: Layouts

    /// iPhone: the conversation, with the drawer sliding in from the left and
    /// pushing it aside under a dimmed scrim. Swipe or tap the scrim to close.
    private var drawerLayout: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width * 0.84, 330)
            let progress = min(1, max(0, (drawerOpen ? 1 : 0) + drag / width))
            ZStack(alignment: .topLeading) {
                NavigationStack {
                    conversation
                        .toolbar { toolbar(showsSidebarButton: true) }
                        // The open drawer covers the whole screen, as before Hermes was a tab.
                        .toolbar(drawerOpen ? .hidden : .automatic, for: .tabBar)
                }
                .overlay {
                    Color.black.opacity(0.3 * progress)
                        .ignoresSafeArea()
                        .allowsHitTesting(progress > 0)
                        .onTapGesture { setDrawer(false) }
                        .accessibilityHidden(progress == 0)
                        .accessibilityLabel("Close threads")
                        .accessibilityAddTraits(.isButton)
                }
                .offset(x: progress * width)

                drawer
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemBackground).ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5).ignoresSafeArea()
                    }
                    .offset(x: (progress - 1) * width)
                    .allowsHitTesting(progress > 0)
                    .accessibilityHidden(progress == 0)
            }
            .simultaneousGesture(drawerDrag(width: width))
        }
    }

    /// iPad: a persistent sidebar beside the conversation.
    private var splitLayout: some View {
        NavigationSplitView(columnVisibility: $columns) {
            drawer
                .navigationTitle("Hermes")
                .navigationBarTitleDisplayMode(.inline)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 380)
        } detail: {
            NavigationStack {
                conversation
                    .toolbar { toolbar(showsSidebarButton: false) }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func drawerDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let dx = value.translation.width
                if !dragging {
                    guard abs(dx) > abs(value.translation.height) * 1.4 else { return }
                    guard drawerOpen ? dx < 0 : dx > 0 else { return }
                    dragging = true
                    if !drawerOpen { dismissKeyboard() }
                }
                drag = dx
            }
            .onEnded { value in
                guard dragging else { return }
                dragging = false
                let predicted = value.predictedEndTranslation.width
                let open = drawerOpen ? predicted > -width / 3 : predicted > width / 3
                withAnimation(.snappy(duration: 0.28)) {
                    drawerOpen = open
                    drag = 0
                }
                if open { Haptics.select(); Task { await list.load(client: client, quiet: true) } }
            }
    }

    private func setDrawer(_ open: Bool) {
        if open { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.28)) {
            drawerOpen = open
            drag = 0
        }
        if open { Task { await list.load(client: client, quiet: true) } }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: Pieces

    private var drawer: some View {
        HermesDrawer(
            list: list,
            agentName: agentName,
            agent: agent,
            currentSessionId: model?.sessionID,
            activity: activity.activity,
            canControl: hermes.canControl,
            onNewThread: {
                newThread()
                setDrawer(false)
            },
            onPickAgent: {
                setDrawer(false)
                showPicker = true
            },
            onOpen: { thread in
                open(thread)
                setDrawer(false)
            },
            onRename: { thread in
                guard let profile else { return }
                renameText = thread.displayTitle
                renaming = HermesThreadAction(profile: profile, sessionId: thread.sessionId, title: thread.displayTitle)
            },
            onTelegram: { thread in
                let opened = open(thread)
                setDrawer(false)
                Task { await opened?.continueInTelegram() }
            },
            onArchive: { thread in
                guard let profile else { return }
                archiving = HermesThreadAction(profile: profile, sessionId: thread.sessionId, title: thread.displayTitle)
            },
            onLoadMore: { await list.load(client: client, more: true) },
            onRefresh: { await list.load(client: client) }
        )
    }

    @ViewBuilder
    private var conversation: some View {
        Group {
            if client == nil {
                ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("Connect to your Mac to use Hermes."))
            } else if hermes.status?.mode == .off {
                ContentUnavailableView("Hermes Is Off", systemImage: "bolt.horizontal.circle", description: Text("Hermes is turned off on this Mac."))
            } else if let status = hermes.status, !status.installed {
                ContentUnavailableView("Hermes Not Installed", systemImage: "questionmark.folder", description: Text("No ~/.hermes on the host Mac."))
            } else if let status = hermes.status, status.agents.isEmpty {
                ContentUnavailableView("No Agents", systemImage: "person.crop.circle.badge.questionmark", description: Text("Create a Hermes profile on the host Mac."))
            } else if showingOverview {
                overview
            } else if let model {
                HermesConversationView(
                    model: model,
                    context: HermesAgentContext(
                        name: agentName,
                        agent: agent,
                        canControl: hermes.canControl,
                        starting: hermes.starting.contains(model.profile),
                        onStart: { confirmStart = agent }
                    )
                )
                .id(ObjectIdentifier(model))
            } else if let error = hermes.lastError, hermes.status == nil {
                ContentUnavailableView {
                    Label("Couldn't Reach Hermes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { if let client { Task { await hermes.refresh(client: client) } } }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Profiles").font(.title2.weight(.bold))
                    Spacer()
                    if agent?.connected == true {
                        Label("Gateway online", systemImage: "checkmark.circle")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.green)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 9) {
                        ForEach(hermes.status?.agents ?? []) { item in
                            profileButton(item)
                        }
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agentName).font(.subheadline.weight(.semibold))
                        Text(HermesAgentStatus.subtitle(agent)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Skills", systemImage: "sparkles") { showSkills = true }
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Button { showPicker = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 38, height: 44)
                    }.accessibilityLabel("Agent settings")
                }.buttonStyle(.plain)
                HStack {
                    Text("Threads").font(.headline)
                    Spacer()
                    if hermes.canControl {
                        Button(action: newThread) {
                            Label("New thread", systemImage: "square.and.pencil")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Color(.systemBackground))
                                .padding(.horizontal, 13).frame(minHeight: 44)
                                .background(Color.primary, in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).disabled(agent?.attachable != true)
                    }
                }
                if let error = list.error, list.visible.isEmpty {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try again") { Task { await list.load(client: client) } }
                } else if !list.loaded {
                    ProgressView()
                } else if list.visible.isEmpty {
                    Text("No threads yet").foregroundStyle(.secondary)
                }
                overviewThreads(scheduled: false)
                if list.visible.contains(where: { $0.source.lowercased() == "cron" }) {
                    Text("Scheduled work").font(.headline)
                    overviewThreads(scheduled: true)
                }
                if list.cursor != nil {
                    Button("Load more") { Task { await list.load(client: client, more: true) } }
                }
            }
            .padding(16)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .refreshable { await list.load(client: client) }
        .accessibilityIdentifier("hermes.overview")
    }

    private func profileButton(_ item: HermesAgent) -> some View {
        let selected = item.profile == profile
        return Button {
            if item.attachable { pickAgent(item.profile) }
            else { showPicker = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                Text(item.displayName).font(.subheadline.weight(.semibold))
                HermesActivityMarkView(mark: activity.activity?.mark(profile: item.profile))
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .foregroundStyle(selected ? Brand.accent : Color.primary)
            .background(selected ? Brand.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(selected ? 0 : 0.12)) }
        }.buttonStyle(.plain)
    }

    private func overviewThreads(scheduled: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(list.visible.filter { ($0.source.lowercased() == "cron") == scheduled }) { thread in
                Button {
                    open(thread)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: HermesSource.symbol(thread.source)).foregroundStyle(.secondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(thread.displayTitle).font(.body.weight(.semibold)).lineLimit(1)
                            Text(thread.sourceBadge).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if thread.waiting || activity.state(profile: profile ?? "", sessionId: thread.sessionId) == HermesThreadActivity.waiting {
                            Text("Waiting").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                        } else if thread.running { ProgressView().controlSize(.small) }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 13).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider()
            }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(showsSidebarButton: Bool) -> some ToolbarContent {
        if !showingOverview {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingOverview = true } label: { Image(systemName: "square.grid.2x2") }
                    .accessibilityLabel("Hermes overview")
                    .accessibilityIdentifier("hermes.overviewButton")
            }
        }
        if showsSidebarButton {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Haptics.tap()
                    setDrawer(true)
                } label: {
                    Image(systemName: "line.3.horizontal")
                }
                .accessibilityLabel("Threads")
                .accessibilityIdentifier("hermes.sidebar")
            }
        }
        ToolbarItem(placement: .principal) {
            Button {
                Haptics.tap()
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    HermesStatusDot(agent: agent, size: 8)
                    Text(showingOverview ? "Hermes" : agentName).font(.headline).lineLimit(1)
                    HermesActivityMarkView(mark: activity.activity?.otherAgentsMark(excluding: profile), scope: .otherAgents, size: 7)
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(agentName), \(HermesAgentStatus.subtitle(agent)). Switch agent")
            .accessibilityIdentifier("hermes.agentPicker")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Haptics.tap()
                newThread()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .disabled(profile == nil || !hermes.canControl)
            .accessibilityLabel("New thread")
            .accessibilityIdentifier("hermes.newThread")
        }
        if let model, let sessionId = model.sessionID {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let inFlight = model.handoff?.isInFlight == true
                    Button(inFlight ? "Continuing in Telegram…" : "Continue in Telegram", systemImage: "paperplane") {
                        Task { await model.continueInTelegram() }
                    }
                    .disabled(!hermes.canControl || inFlight)
                    Button("Rename", systemImage: "pencil") {
                        renameText = model.title
                        renaming = HermesThreadAction(profile: model.profile, sessionId: sessionId, title: model.title)
                    }
                    .disabled(!hermes.canControl)
                    Divider()
                    Button("Archive", systemImage: "archivebox", role: .destructive) {
                        archiving = HermesThreadAction(profile: model.profile, sessionId: sessionId, title: model.title)
                    }
                    .disabled(!hermes.canControl)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Thread options")
                .accessibilityIdentifier("hermes.threadMenu")
            }
        }
    }

    // MARK: Actions

    /// Make what is on screen match `home.target`, and remember it.
    @discardableResult
    private func sync() -> HermesThreadModel? {
        stored = home.lastUsed.storage
        guard let target = home.target, let client else { return model }
        list.show(profile: target.profile)
        if let model, model.matches(target) {
            if let title = target.title, model.title != title { model.title = title }
            return model
        }
        // Save what was typed in the thread being left before the next one reads its own draft.
        model?.leave()
        let next = HermesThreadModel(client: client, target: target)
        next.onCreated = { thread in
            home.created(thread, profile: next.profile)
            list.inserted(thread)
            stored = home.lastUsed.storage
        }
        prepare?(next)
        model = next
        return next
    }

    private func markSeenIfFinished() {
        guard scenePhase == .active, let model, let sessionId = model.sessionID,
              activity.state(profile: model.profile, sessionId: sessionId) == HermesThreadActivity.completed
        else { return }
        activity.markSeen(profile: model.profile, sessionId: sessionId, client: client)
    }

    private func pickAgent(_ profile: String) {
        Haptics.select()
        home.pickAgent(profile)
        sync()
    }

    private func newThread() {
        showingOverview = false
        home.newThread()
        sync()
    }

    @discardableResult
    private func open(_ thread: HermesThread) -> HermesThreadModel? {
        guard let profile else { return nil }
        home.open(thread, profile: profile)
        showingOverview = false
        return sync()
    }

    private func rename(_ action: HermesThreadAction, to title: String) async {
        guard let client, !title.isEmpty else { return }
        do {
            _ = try await client.renameHermesThread(profile: action.profile, sessionID: action.sessionId, title: title)
            list.renamed(action.sessionId, to: title)
            home.renamed(sessionId: action.sessionId, title: title)
            if model?.sessionID == action.sessionId { model?.title = title }
            stored = home.lastUsed.storage
            Haptics.success()
        } catch {
            ToastCenter.shared.show("Couldn't rename: \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
    }

    private func archive(_ action: HermesThreadAction) async {
        guard let client else { return }
        do {
            _ = try await client.archiveHermesThread(profile: action.profile, sessionID: action.sessionId, archived: true)
            list.removed(action.sessionId)
            home.archived(sessionId: action.sessionId, profile: action.profile)
            sync()
            ToastCenter.shared.show("Archived", systemImage: "archivebox")
        } catch {
            ToastCenter.shared.show("Couldn't archive: \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
    }

    /// Load the agent's threads, then keep them current while they are on
    /// screen (running indicators and new threads change under us): from
    /// `hermes.threadsChanged` while the socket is up, a quiet 5 s poll only
    /// while it is down.
    private func pollThreads() async {
        guard profile != nil else { return }
        await list.load(client: client)
        await threadsLink.run(interval: { .seconds(5) }) { await reloadVisibleThreads() }
    }

    private func reloadVisibleThreads() async {
        if list.query.isEmpty, showingOverview || drawerOpen || sizeClass == .regular {
            await list.load(client: client, quiet: true)
        }
    }

    /// Hermes directory pushes: agents for the store, threads (and the
    /// waiting marks of prompts) for this agent's list.
    private func directoryChanged() {
        guard let app else { return }
        let feed = app.realtimeFeed(for: .hermesDirectory)
        hermes.consume(feed)
        let names: Set<String> = ["hermes.threadsChanged", "hermes.promptOpened", "hermes.promptSettled"]
        if let deliveries = directoryCursor.take(from: feed),
           !deliveries.contains(where: { names.contains($0.event.name) && $0.event.data["profile"]?.stringValue == profile }) {
            return
        }
        Task { await reloadVisibleThreads() }
    }

    /// The host's search, 300 ms after the last keystroke. The list filters
    /// locally in the meantime.
    private func search() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await list.load(client: client)
        }
    }
}

// MARK: - Agent picker

/// Every agent with its status, as a sheet. Picking one starts a new thread
/// with it. A stopped agent offers Start; one being updated is disabled.
struct HermesAgentPicker: View {
    let agents: [HermesAgent]
    let loading: Bool
    let current: String?
    /// Each agent's mark: a spinner while one of its threads runs, amber when one
    /// needs you, blue when one finished unseen.
    let activity: HermesActivity?
    let readOnly: Bool
    let starting: Set<String>
    let onPick: (HermesAgent) -> Void
    let onStart: (HermesAgent) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmStart: HermesAgent?

    var body: some View {
        NavigationStack {
            List {
                if readOnly {
                    Label("View only. Hermes can't be changed from here.", systemImage: "eye")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    if loading, agents.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                    ForEach(agents) { agent in row(agent) }
                } header: {
                    Text("Choosing an agent starts a new thread with it. Its earlier threads are in the sidebar.")
                        .textCase(nil)
                }
            }
            .navigationTitle("Agents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .hermesStartConfirmation($confirmStart, onConfirm: onStart)
        }
    }

    private func row(_ agent: HermesAgent) -> some View {
        HStack(spacing: 12) {
            Button {
                if agent.attachable {
                    onPick(agent)
                } else if agent.canStart, !readOnly {
                    confirmStart = agent
                }
            } label: {
                HStack(spacing: 12) {
                    HermesAgentAvatar(name: agent.displayName, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName).font(.body.weight(.medium)).foregroundStyle(.primary)
                        HStack(spacing: 5) {
                            HermesStatusDot(agent: agent)
                            Text(HermesAgentStatus.subtitle(agent)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    HermesActivityMarkView(mark: activity?.mark(profile: agent.profile))
                    if agent.profile == current {
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                            .accessibilityLabel("Current")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hermes.agent.\(agent.profile)")
            if agent.updateFenced {
                Text("Updating")
                    .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            } else if agent.canStart, !agent.attachable {
                if starting.contains(agent.profile) {
                    ProgressView()
                } else {
                    Button("Start") { confirmStart = agent }
                        .buttonStyle(.glass)
                        .disabled(readOnly)
                        .accessibilityIdentifier("hermes.start.\(agent.profile)")
                }
            }
        }
        .disabled(agent.updateFenced)
        .opacity(agent.updateFenced ? 0.55 : 1)
    }
}

private extension View {
    /// The Start confirmation: starting a gateway takes a while, so ask first.
    func hermesStartConfirmation(_ agent: Binding<HermesAgent?>, onConfirm: @escaping (HermesAgent) -> Void) -> some View {
        alert(
            "Start \(agent.wrappedValue?.displayName ?? "agent")?",
            isPresented: Binding(get: { agent.wrappedValue != nil }, set: { if !$0 { agent.wrappedValue = nil } }),
            presenting: agent.wrappedValue
        ) { value in
            Button("Cancel", role: .cancel) {}
            Button("Start") { onConfirm(value) }
        } message: { _ in
            Text("This starts the agent's gateway on the host Mac. It can take about a minute and a half.")
        }
    }
}


private struct HostSkillsView: View {
    let client: CommandCenterAPIClient?
    @Environment(\.dismiss) private var dismiss
    @State private var skills: [AvailableSkill]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let skills {
                    if skills.isEmpty { Text("No skills available on this host.") }
                    ForEach(skills) { skill in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skill.name).font(.headline)
                            Text(skill.description).font(.subheadline).foregroundStyle(.secondary)
                            Text(skill.source).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if let error { Text(error) }
                else { ProgressView() }
            }
            .navigationTitle("Host skills")
            .toolbar { Button("Done") { dismiss() } }
            .task {
                guard let client else { error = "Connect to a host to load skills."; return }
                do { skills = try await client.availableSkills() }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}
