// Debug builds only: launch arguments for checking screens in the Simulator
// without tapping. Never compiled into Release.
//
//   -UrielDebugHost http://127.0.0.1:33140 -UrielDebugBearerToken <token>
//       sign in to a scratch host (the token goes to the Simulator's keychain)
//   -UrielOpen 0          open that chat row (0 = top) once the list shows,
//                         in the Projects tab
//   -UrielTab grokBots    start on that tab (projects, grokBots, hermes)
//   -UrielNewChat YES     open New Chat (-UrielWorkspace /path preselects a project)
//   -UrielNewTeam YES     open New Team (-UrielWorkspace as above)
//   -UrielReorder YES     open Reorder Projects
//   -UrielFocusComposer YES   focus the composer of the opened chat (also the
//                             Hermes thread, with -HermesFixtures)
//   -UrielCall YES        open the voice call over the opened chat
//   -UrielCallOnly YES    the voice call alone, with no host (see CommandCenterApp)
//   -UrielFixtureTranscript 120   fill a chat with that many long markdown
//                         turns (no host needed; the composer UI tests time
//                         the + menu and Photos in a long chat with it)
#if DEBUG
import CommandCenterCore
import Foundation

@MainActor
enum DebugLaunch {
    private static var defaults: UserDefaults { .standard }
    private static var handled = false

    static func seedCredentials(tokenStore: KeychainTokenStore) {
        guard let host = defaults.string(forKey: "UrielDebugHost"),
              let token = defaults.string(forKey: "UrielDebugBearerToken"),
              !host.isEmpty, !token.isEmpty
        else { return }
        guard let url = try? HostURLPolicy.normalize(host) else { return }
        defaults.set(host, forKey: "hostURL")
        try? tokenStore.save(token, host: url)
    }

    static var focusComposer: Bool { defaults.bool(forKey: "UrielFocusComposer") }

    /// `-UrielFixtureTranscript n`: n alternating turns, the replies long
    /// markdown like a real agent's (headings, bold, bullets, code).
    static func fixtureTranscript(conversationID: String) -> [Message]? {
        let count = defaults.integer(forKey: "UrielFixtureTranscript")
        guard count > 0 else { return nil }
        let reply = (1 ... 4).map { section in
            """
            **Part \(section).** The deploy went through staging and primary with a cold backup each time, and the smoke checks passed on both hosts. Nothing was pushed without asking.

            - **CI:** it failed once on `main` after the merge, but only in a database test's cleanup; all 14 of those tests passed on the rerun.
            - **Other session:** it has closed, so it didn't get the "done" message. The vault note and roadmap have everything it needs.
            - **Next:** build \(section + 10) for TestFlight once you say so.

            ```sh
            cloud-run cargo test -p aionui-app
            ```
            """
        }.joined(separator: "\n\n")
        return (0 ..< count).map { index in
            let user = index.isMultiple(of: 2)
            return Message(
                id: "fixture-\(index)", conversationID: conversationID, messageID: "fixture-\(index)", type: "text",
                content: .object(["content": .string(user ? "Question \(index / 2 + 1): can you check the deploy and the read receipts?" : reply)]),
                position: user ? "right" : "left", status: "finished", hidden: false,
                createdAt: Int64(1_764_000_000 + index * 60), backendTurnID: "turn-\(index / 2)"
            )
        }
    }
    static var call: Bool { defaults.bool(forKey: "UrielCall") }

    static func applyOnce(store: ChatStore, router: Router, client: CommandCenterAPIClient?) {
        guard !handled, store.loaded, !store.sections.isEmpty else { return }
        handled = true
        if let tab = defaults.string(forKey: "UrielTab").flatMap(AppTab.init(rawValue:)) {
            router.tab = tab
        }
        // -UrielProjectAction "pin|unpin|up|down|archive|rename=New name" -UrielProjectTitle "Atlas iOS"
        // runs one project-menu action through the same store code a tap does.
        if let action = defaults.string(forKey: "UrielProjectAction"),
           let title = defaults.string(forKey: "UrielProjectTitle"),
           let section = store.sections.first(where: { $0.isProject && $0.title == title }) {
            switch action {
            case "pin", "unpin": store.togglePin(section, client: client)
            case "up": store.move(section, by: -1, client: client)
            case "down": store.move(section, by: 1, client: client)
            case "archive": store.archiveProject(section, client: client)
            case let rename where rename.hasPrefix("rename="):
                store.rename(section, to: String(rename.dropFirst("rename=".count)), client: client)
            default: break
            }
            return
        }
        if defaults.bool(forKey: "UrielNewChat") {
            router.newChat = NewChatRequest(workspace: defaults.string(forKey: "UrielWorkspace"))
            return
        }
        if defaults.bool(forKey: "UrielNewTeam") {
            router.newTeam = NewTeamRequest(workspace: defaults.string(forKey: "UrielWorkspace"))
            return
        }
        if defaults.bool(forKey: "UrielReorder") {
            router.reorder = ReorderProjectsRequest()
            return
        }
        guard defaults.object(forKey: "UrielOpen") != nil else { return }
        let index = defaults.integer(forKey: "UrielOpen")
        let rows = store.sections.flatMap { section in
            section.conversations.map { ChatReference($0, projectName: section.workspace == nil ? nil : section.title) }
        }
        if rows.indices.contains(index) { router.open(.conversation(rows[index])) }
    }
}
#endif
