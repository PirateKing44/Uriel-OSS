// The signed-in app: peer tabs, each with its own navigation.
//
//   Projects   the chat list (`ChatsScreen`): a stack on iPhone, a split view on iPad
//   Activity   decisions and active work from all projects
//   Grok Bots  the bot roster (`GrokBotsTab`): a stack on iPhone, a split view on iPad
//   Hermes     the Hermes home (`HermesHomeView`): its own drawer, header and
//              agent switcher on iPhone, its own sidebar on iPad
//
// Projects and Grok Bots keep their paths in `Router` (`path` / `grokPath`), so a
// push in one leaves the other alone. Hermes swaps threads in place and remembers
// the open one itself. Each of the Grok Bots and Hermes tabs is absent while the
// host's matching integration switch is off (`AppTabs`, `AppModel.integrations`);
// Hermes is also absent while its mode is off. If the selected tab goes away,
// Projects shows.
//
// The tab items carry what the Chats list rows used to: Grok Bots' unread count,
// and Hermes' threads that need you or finished unseen.
import CommandCenterCore
import SwiftUI

struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(ChatStore.self) private var chats
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Save and restore the tab and each tab's screens across a relaunch. Off in
    /// the UI-test harnesses, so one test's screens never leak into the next.
    var restoresState = true

    @SceneStorage("router.snapshot") private var savedSnapshot: Data?
    @State private var restored = false

    /// Only for the Grok Bots tab's unread badge; the roster screen has its own.
    @State private var bots = GrokBotsStore()
    /// Only decides whether the Hermes tab shows (mode != off).
    @State private var hermes = HermesStore()
    /// The Hermes tab's badge: threads that need you or finished unseen.
    @State private var hermesActivity = HermesActivityStore()
    @State private var chatActivity = ChatActivityStore()
    /// The last mode the host reported, so a relaunch shows the Hermes tab at
    /// once instead of after the first status call.
    @AppStorage("hermes.tabVisible") private var hermesLastKnown = false

    /// The host's switches last seen, so a relaunch shows the right tabs at
    /// once instead of after the first `GET /api/integrations`.
    @AppStorage("integrations.grokBotTabVisible") private var grokBotsLastKnown = false
    @AppStorage("integrations.hermesSwitchOn") private var hermesSwitchLastKnown = false

    private var grokBotsVisible: Bool {
        AppTabs.grokBotsVisible(switchOn: model.integrations?.grokBotAvailable, lastKnown: grokBotsLastKnown)
    }

    private var hermesVisible: Bool {
        // Switch off (or not the host owner): no mode check needed. Switch
        // unknown: the last switch seen.
        let switchOn = model.integrations?.hermesAvailable ?? hermesSwitchLastKnown
        return AppTabs.hermesTabVisible(switchOn: switchOn, mode: hermes.status?.mode, lastKnown: hermesLastKnown)
    }

    private var selection: Binding<AppTab> {
        Binding(
            get: { AppTabs.resolve(router.tab, grokBotsVisible: grokBotsVisible, hermesVisible: hermesVisible) },
            // Only a tap in the tab bar sets this; restores and Hermes going off do not buzz.
            set: { tab in
                if tab != router.tab { Haptics.play(.tabSelected) }
                router.tab = tab
            }
        )
    }

    private var needsYouCount: Int {
        let hermesWaiting = hermesActivity.activity?.threads.filter { $0.state == HermesThreadActivity.waiting }.count ?? 0
        return chatActivity.pendingConversationIDs.count + (hermesVisible ? hermesWaiting : 0)
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                tabs
                    .tint(Brand.accent)
            } else {
                // Reserve space outside the tab controller. Its child navigation
                // stacks can otherwise lay the composer under a safe-area inset.
                VStack(spacing: 0) {
                    tabs
                        .toolbar(.hidden, for: .tabBar)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    V3PhoneTabRail(
                        selection: selection,
                        needsYouCount: needsYouCount,
                        grokBotsVisible: grokBotsVisible,
                        grokUnread: bots.unreadTotal,
                        hermesVisible: hermesVisible,
                        hermesUnread: hermesActivity.activity?.entryCount ?? 0
                    )
                }
            }
        }
        .task {
            restoreOnce()
            _ = chatActivity.consume(model, activeChatID: nil)
            bots.start(client: model.client, feed: model.realtimeFeed(for: .grokBots))
            hermes.start(client: model.client, feed: model.realtimeFeed(for: .hermesDirectory), live: model.realtimeLive)
        }
        .task(id: chats.loaded) {
            guard chats.loaded else { return }
            _ = await chatActivity.reconcile(client: model.client, conversations: chats.conversations, force: false)
        }
        // Grok Bot and Hermes push their changes while the socket is up; the
        // stores poll only while it is down.
        .grokBotLink(model, feeds: [.grokBots], setLive: { bots.setSocketLive($0) }, consume: { _, feed in bots.consume(feed) })
        .onChange(of: model.realtimeLive) { hermes.setLive(model.realtimeLive) }
        .onChange(of: model.realtimeFeed(for: .hermesDirectory).sequence) {
            hermes.consume(model.realtimeFeed(for: .hermesDirectory))
        }
        .onChange(of: model.integrations, initial: true) { _, settings in
            guard let settings else { return }
            grokBotsLastKnown = settings.grokBotAvailable
            hermesSwitchLastKnown = settings.hermesAvailable
            // Turned off (or not ours) while selected: Projects, not an empty tab.
            if !settings.grokBotAvailable, router.tab == .grokBots { router.tab = .projects }
        }
        .onChange(of: hermes.status?.mode) { _, mode in
            if let mode { hermesLastKnown = mode != .off }
        }
        .onChange(of: hermesVisible, initial: true) { _, visible in
            if visible {
                hermesActivity.start(client: model.client)
            } else {
                hermesActivity.stop()
                // Hermes went off while its tab was selected: Projects, not an empty tab.
                if router.tab == .hermes { router.tab = .projects }
            }
        }
        .onChange(of: model.realtimeEventSequence) {
            _ = chatActivity.consume(model, activeChatID: nil)
            if hermesVisible { hermesActivity.consume(model, client: model.client) }
        }
        .onChange(of: router.tab) { old, _ in
            // Threads opened in the Hermes tab were marked seen there.
            if old == .hermes && hermesVisible { Task { await hermesActivity.refresh(client: model.client) } }
        }
        .onChange(of: router.snapshot) { _, snapshot in
            guard restoresState, restored else { return }
            savedSnapshot = try? JSONEncoder().encode(snapshot)
        }
    }

    private var tabs: some View {
        TabView(selection: selection) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: AppTab.projects) {
                ChatsScreen()
                    .toolbar(sizeClass == .regular ? .automatic : .hidden, for: .tabBar)
            }
            .accessibilityIdentifier("tab.projects")

            Tab("Activity", systemImage: "waveform.path.ecg", value: AppTab.activity) {
                ActivityHomeView(activity: chatActivity, hermesActivity: hermesVisible ? hermesActivity : nil)
                    .toolbar(sizeClass == .regular ? .automatic : .hidden, for: .tabBar)
            }
            .badge(needsYouCount)
            .accessibilityIdentifier("tab.activity")

            if grokBotsVisible {
                Tab("Grok Bots", systemImage: "character.bubble", value: AppTab.grokBots) {
                    GrokBotsTab()
                    .toolbar(sizeClass == .regular ? .automatic : .hidden, for: .tabBar)
                }
                .badge(bots.unreadTotal)
                .accessibilityIdentifier("tab.grokBots")
            }

            if hermesVisible {
                Tab("Hermes", systemImage: "bolt.horizontal.circle", value: AppTab.hermes) {
                    HermesHomeView(client: model.client)
                    .toolbar(sizeClass == .regular ? .automatic : .hidden, for: .tabBar)
                }
                .badge(hermesActivity.activity?.entryCount ?? 0)
                .accessibilityIdentifier("tab.hermes")
            }
        }
    }

    /// The tab and screens from the last run, once per launch. A sign-out resets
    /// the router, and this view is rebuilt on the next sign-in without restoring.
    private func restoreOnce() {
        guard !restored else { return }
        defer { restored = true }
        guard restoresState, !Self.restoredThisLaunch else { return }
        Self.restoredThisLaunch = true
        guard let savedSnapshot, let snapshot = try? JSONDecoder().decode(RouterSnapshot.self, from: savedSnapshot) else { return }
        router.restore(snapshot)
    }

    @MainActor private static var restoredThisLaunch = false
}

struct V3PhoneTabRail: View {
    let selection: Binding<AppTab>
    let needsYouCount: Int
    let grokBotsVisible: Bool
    let grokUnread: Int
    let hermesVisible: Bool
    let hermesUnread: Int

    var body: some View {
        HStack(spacing: 0) {
            item(.projects, title: "Chats", icon: "bubble.left.and.bubble.right", count: 0, identifier: "tab.projects")
            item(.activity, title: "Activity", icon: "waveform.path.ecg", count: needsYouCount, identifier: "tab.activity")
            if grokBotsVisible {
                item(.grokBots, title: "Grok", icon: "character.bubble", count: grokUnread, identifier: "tab.grokBots")
            }
            if hermesVisible {
                item(.hermes, title: "Hermes", icon: "bolt.horizontal.circle", count: hermesUnread, identifier: "tab.hermes")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.10)).frame(height: 0.5) }
        .accessibilityElement(children: .contain)
    }

    private func item(_ tab: AppTab, title: String, icon: String, count: Int, identifier: String) -> some View {
        let selected = selection.wrappedValue == tab
        return Button {
            selection.wrappedValue = tab
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                Text(title).font(.system(size: 14, weight: selected ? .bold : .semibold))
                if count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(Brand.accent)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Brand.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(selected ? Brand.accent : Color(.secondaryLabel))
            .frame(maxWidth: .infinity, minHeight: 43)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(count > 0 ? "\(title), \(count) needs attention" : title)
    }
}
