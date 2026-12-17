// The app's peer tabs (Projects, Activity, Grok Bots, Hermes) and which of them
// show. The view layer (`MainTabView`) only asks these questions; the answers
// are here so they can be tested without SwiftUI.
import Foundation

public enum AppTab: String, Codable, CaseIterable, Hashable, Sendable {
    case projects
    case activity
    case grokBots
    case hermes
}

public enum AppTabs {
    /// Whether the Hermes tab shows. The host's mode decides once it is known
    /// (`off` hides it, as `HermesStore.visible` does). Until the first status
    /// arrives, the last mode this phone saw decides, so a relaunch into the
    /// Hermes tab does not flash Projects first and then jump.
    public static func hermesVisible(mode: HermesAccessMode?, lastKnown: Bool) -> Bool {
        guard let mode else { return lastKnown }
        return mode != .off
    }

    /// Whether the Grok Bots tab shows: the host's "Link Grok Bot" switch.
    /// Until `GET /api/integrations` answers (`switchOn` nil), the last state
    /// this phone saw decides.
    public static func grokBotsVisible(switchOn: Bool?, lastKnown: Bool) -> Bool {
        switchOn ?? lastKnown
    }

    /// Whether the Hermes tab shows: the host's "Link Hermes" switch must be on
    /// and the host's Hermes mode must not be `off`. Switch unknown: the last
    /// known tab state decides, as `hermesVisible(mode:lastKnown:)` does.
    public static func hermesTabVisible(switchOn: Bool?, mode: HermesAccessMode?, lastKnown: Bool) -> Bool {
        guard let switchOn else { return lastKnown }
        return switchOn && hermesVisible(mode: mode, lastKnown: lastKnown)
    }

    /// The tabs in the bar, in order. A tab that is off is absent, not empty.
    public static func visible(grokBotsVisible: Bool = true, hermesVisible: Bool) -> [AppTab] {
        var tabs: [AppTab] = [.projects, .activity]
        if grokBotsVisible { tabs.append(.grokBots) }
        if hermesVisible { tabs.append(.hermes) }
        return tabs
    }

    /// The tab to show for a wanted selection. A tab that is not in the bar
    /// (turned off while it was selected) falls back to Projects.
    public static func resolve(_ wanted: AppTab, grokBotsVisible: Bool = true, hermesVisible: Bool) -> AppTab {
        visible(grokBotsVisible: grokBotsVisible, hermesVisible: hermesVisible).contains(wanted) ? wanted : .projects
    }
}

extension HermesActivity {
    /// The Hermes tab's badge: threads that need the user or finished unseen.
    /// Running threads alone do not count, as with `entryMark`.
    public var entryCount: Int {
        threads.filter { $0.state == HermesThreadActivity.waiting || $0.state == HermesThreadActivity.completed }.count
    }
}
