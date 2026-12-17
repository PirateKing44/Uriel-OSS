// Navigation and the app-wide sheets: one property per sheet, so any screen
// can open New Chat or the connection sheet without threading callbacks.
//
// The signed-in app is peer tabs (`AppTab`): Projects, Activity, Grok Bots and
// Hermes. Projects and Grok Bots each keep their own path here (and their own
// iPad selection), so a push in one never touches the other. Hermes swaps its
// thread in place and remembers it itself (`HermesHome`, `hermes.home.lastUsed`).
import CommandCenterCore
import Foundation
import Observation

/// What the Projects tab (the chat list) can open.
enum ChatDestination: Hashable, Codable {
    case conversation(ChatReference)
    case team(id: String, name: String)
}

/// What the Grok Bots tab can push. Grok Bot is a separate app, so bots are
/// not chats: they live in their own tab, never on the Projects stack.
enum GrokBotsDestination: Hashable, Codable {
    case bot(agentId: String)
}

/// Enough about a chat to open it before its messages load.
struct ChatReference: Hashable, Codable {
    let id: String
    var title: String
    var projectID: String?
    var projectName: String?
    var backend: String?

    init(id: String, title: String, projectID: String? = nil, projectName: String? = nil, backend: String? = nil) {
        self.id = id
        self.title = title
        self.projectID = projectID
        self.projectName = projectName
        self.backend = backend
    }

    init(_ conversation: ConversationSummary, projectName: String?) {
        self.init(
            id: conversation.id,
            title: conversation.name,
            projectID: conversation.projectID,
            projectName: projectName,
            backend: conversation.agentBackend
        )
    }

    var agentIcon: ConversationAgentIcon? { backend.flatMap(ConversationAgentIcon.init(backend:)) }
}

struct NewChatRequest: Identifiable {
    var id = UUID()
    /// Preselect this project folder.
    var workspace: String?
}

struct NewTeamRequest: Identifiable {
    let id = UUID()
    /// The project folder the Team works in (the web's `initialWorkspace`).
    var workspace: String?
}

struct ReorderProjectsRequest: Identifiable {
    let id = UUID()
}

/// The tab and each tab's screens, saved for a relaunch (see `MainTabView`).
struct RouterSnapshot: Codable, Equatable {
    var tab: AppTab
    var path: [ChatDestination]
    var selection: ChatDestination?
    var grokPath: [GrokBotsDestination]
    var grokSelection: String?
}

@MainActor
@Observable
final class Router {
    /// The selected tab. `MainTabView` shows Projects instead while Hermes is off.
    var tab: AppTab = .projects
    var requestedHermesThread: HermesThreadActivity?

    /// Projects tab, iPhone: the pushed screens.
    var path: [ChatDestination] = []
    /// Projects tab, iPad: the chat in the detail column.
    var selection: ChatDestination?

    /// Grok Bots tab, iPhone: the bots pushed on the roster.
    var grokPath: [GrokBotsDestination] = []
    /// Grok Bots tab, iPad: the bot in the detail column.
    var grokSelection: String?

    var newChat: NewChatRequest?
    var newTeam: NewTeamRequest?
    var reorder: ReorderProjectsRequest?
    var connection = false
    var usage = false

    /// Open a chat or Team in the Projects tab, from anywhere (the list, New
    /// Chat, New Team, a Debug launch argument), and switch to that tab.
    func open(_ destination: ChatDestination) {
        tab = .projects
        path = [destination]
        selection = destination
    }

    /// Open a bot in the Grok Bots tab, on top of its roster, and switch to that tab.
    func openBot(_ agentId: String) {
        tab = .grokBots
        grokPath = [.bot(agentId: agentId)]
        grokSelection = agentId
    }

    var snapshot: RouterSnapshot {
        RouterSnapshot(tab: tab, path: path, selection: selection, grokPath: grokPath, grokSelection: grokSelection)
    }

    func restore(_ snapshot: RouterSnapshot) {
        tab = snapshot.tab
        path = snapshot.path
        selection = snapshot.selection
        grokPath = snapshot.grokPath
        grokSelection = snapshot.grokSelection
    }

    func reset() {
        requestedHermesThread = nil
        tab = .projects
        path = []
        selection = nil
        grokPath = []
        grokSelection = nil
        newChat = nil
        newTeam = nil
        reorder = nil
        connection = false
        usage = false
    }
}
