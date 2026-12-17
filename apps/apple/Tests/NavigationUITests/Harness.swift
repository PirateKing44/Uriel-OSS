import CommandCenterCore
import Foundation
import SwiftUI

// Exercise the production workspace with synthetic, in-process API responses.
// This target has its own bundle/keychain and never restores a saved host.
//
// It shows the signed-in tab bar (`MainTabView`): Projects from the fixtures
// below, Grok Bots from `grokbot` fixtures below, Hermes from the Debug
// `HermesFixtureHost` (the same fake host as `-HermesFixtures`).
//
//   -NavHermesMode off        the host reports Hermes off from the start
//   -NavHermesOffAfter 4      the host turns Hermes off after that many seconds
@main
struct NavigationHarness: App {
    @State private var model = AppModel()
    @State private var router = Router()
    @State private var ready = false

    init() {
        URLProtocol.registerClass(NavigationFixtureProtocol.self)
        // Registered last, so it is asked first; it takes only /api/hermes/ routes.
        URLProtocol.registerClass(HermesFixtureProtocol.self)
        NavigationFixtureProtocol.resetNewChatRecovery()
        // Drafts are kept per chat and thread across launches; each run starts without.
        ComposerDraftStore.removeAll()
        let defaults = UserDefaults.standard
        // Each launch starts on the fixture's home thread with no remembered Hermes mode.
        defaults.set(HermesFixtures.lastUsed(for: "home").storage, forKey: "hermes.home.lastUsed")
        defaults.set(false, forKey: "hermes.tabVisible")
        if defaults.string(forKey: "NavHermesMode") == "off" {
            HermesFixtureHost.shared.setMode("off")
        }
        let offAfter = defaults.double(forKey: "NavHermesOffAfter")
        if offAfter > 0 {
            Task.detached {
                try? await Task.sleep(for: .seconds(offAfter))
                HermesFixtureHost.shared.setMode("off")
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if ready {
                    // RootView owns the production New Chat sheet. Keeping it in
                    // this harness is important: it exercises the same recovery
                    // handoff and dismissal path as a paired iPhone.
                    RootView(restoresState: false)
                        .environment(model)
                        .environment(model.store)
                        .environment(router)
                        .tint(Brand.ink)
                } else {
                    ProgressView("Loading navigation fixtures")
                }
            }
            .task {
                guard !ready else { return }
                model.hostInput = "http://127.0.0.1:19876"
                await model.connect(save: false)
                await model.refresh()
                if UserDefaults.standard.string(forKey: "FixtureProjectTranscript") != nil {
                    model.store.setExpanded("/fixture-project", true)
                    router.open(.conversation(ChatReference(id: "fixture-long-project", title: "Long project transcript",
                                                           projectID: "fixture-project", projectName: "Fixture project", backend: "codex")))
                }
                // The fixture never signs in, so nothing loads the host's switches by itself.
                await model.setIntegrations(UpdateIntegrationsRequest(grokBotEnabled: true, hermesEnabled: true))
                ready = true
            }
        }
    }
}

private final class NavigationFixtureProtocol: URLProtocol, @unchecked Sendable {
    /// The New Chat recovery fixture returns a pending receipt once, then the
    /// completed receipt for the identical idempotency key. The lock also lets
    /// the UI test assert that recovery did not create a second conversation.
    private static let createLock = NSLock()
    nonisolated(unsafe) private static var createAttempts = 0
    nonisolated(unsafe) private static var firstCreateKey: String?
    nonisolated(unsafe) private static var receivedMessages: [String] = []
    nonisolated(unsafe) private static var firstMessageAttempts = 0
    private static var busyProject: Bool {
        UserDefaults.standard.string(forKey: "FixtureProjectTranscript") == "busy"
    }

    static func resetNewChatRecovery() {
        createLock.lock()
        defer { createLock.unlock() }
        createAttempts = 0
        firstCreateKey = nil
        receivedMessages = []
        firstMessageAttempts = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let data: String
        var status = 200
        switch (request.httpMethod ?? "GET", url.path) {
        case (_, "/health"):
            data = #"{"status":"ok","version":"test","build_time":"test"}"#
        case (_, "/api/sidebar"):
            data = envelope(#"{"groups":[{"scope":{"type":"chats"},"items":[{"type":"team","team_id":"parent","name":"Parent team","updated_at":1,"pinned":false,"member_conversation_ids":["chat-parent"]},{"type":"team","team_id":"child","name":"GTM subteam","updated_at":1,"pinned":false,"member_conversation_ids":["chat-child"]}],"has_more":false}],"has_more_groups":false}"#)
        case (_, "/api/integrations"):
            // The host owner with both switches on; `-NavHermesMode` decides Hermes.
            data = envelope(#"{"grokBotEnabled":true,"hermesEnabled":true,"isOwner":true}"#)
        case ("GET", "/api/conversations"):
            let items = UserDefaults.standard.string(forKey: "FixtureProjectTranscript") != nil ? Self.longProjectConversation : "[]"
            data = envelope("{\"items\":\(items),\"has_more\":false}")
        case ("POST", "/api/conversations"):
            Self.createLock.lock()
            defer { Self.createLock.unlock() }
            Self.createAttempts += 1
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")
            if Self.createAttempts == 1 {
                Self.firstCreateKey = key
                status = 409
                data = #"{"success":false,"error":"The original submission may still have been accepted. Refresh before sending it again.","code":"SUBMISSION_OUTCOME_UNKNOWN"}"#
            } else if key == Self.firstCreateKey {
                status = 201
                data = envelope(#"{"id":"fixture-recovered-chat","name":"Recovered first prompt","status":"pending","project_id":"fixture-project"}"#)
            } else {
                status = 409
                data = #"{"success":false,"error":"Recovery changed the submission identity","code":"IDEMPOTENCY_KEY_REUSED"}"#
            }
        case ("POST", "/api/conversations/fixture-recovered-chat/messages"):
            let body = Self.body(of: request)
            Self.createLock.lock()
            Self.firstMessageAttempts += 1
            let acceptsOriginal = Self.receivedMessages.isEmpty && body.contains("Recover this exact first prompt")
            if acceptsOriginal { Self.receivedMessages.append(body) }
            Self.createLock.unlock()
            if acceptsOriginal {
                status = 202
                data = envelope(#"{"msg_id":"fixture-first-message","turn_id":"fixture-first-turn"}"#)
            } else {
                status = 409
                data = #"{"success":false,"error":"The fixture accepts the original first prompt once","code":"DUPLICATE_FIRST_MESSAGE"}"#
            }
        case ("GET", "/api/conversations/fixture-recovered-chat"):
            data = envelope(#"{"id":"fixture-recovered-chat","name":"Recovered first prompt","type":"acp","status":"pending","project_id":"fixture-project","extra":{"workspace":"/fixture-project","backend":"codex"},"runtime":{"state":"idle","is_processing":false}}"#)
        case ("GET", "/api/conversations/fixture-recovered-chat/messages"):
            Self.createLock.lock()
            let hasFirstMessage = !Self.receivedMessages.isEmpty
            let duplicate = Self.firstMessageAttempts > 1
            Self.createLock.unlock()
            var items: [String] = hasFirstMessage
                ? [#"{"id":"fixture-first-message","conversation_id":"fixture-recovered-chat","msg_id":"fixture-first-message","type":"user","content":{"text":"Recover this exact first prompt"},"hidden":false,"created_at":1}"#]
                : []
            if duplicate {
                items.append(#"{"id":"fixture-duplicate","conversation_id":"fixture-recovered-chat","msg_id":"fixture-duplicate","type":"user","content":{"text":"FIXTURE DUPLICATE FIRST MESSAGE"},"hidden":false,"created_at":2}"#)
            }
            data = envelope("{\"items\":[\(items.joined(separator: ","))],\"has_more_before\":false,\"has_more_after\":false}")
        case ("GET", "/api/conversations/fixture-long-project") where Self.busyProject:
            data = envelope(#"{"id":"fixture-long-project","name":"Calendar sync","type":"acp","status":"running","project_id":"fixture-project","extra":{"workspace":"/fixture-project","backend":"codex"},"runtime":{"state":"running","is_processing":true,"supports_midturn_delivery":true}}"#)
        case ("POST", "/api/conversations/fixture-long-project/messages") where Self.busyProject:
            let body = Self.body(of: request)
            Self.createLock.lock()
            Self.firstMessageAttempts += 1
            let accepted = body.contains("Check the calendar") && Self.firstMessageAttempts == 1
            Self.createLock.unlock()
            if accepted {
                status = 202
                data = envelope(#"{"msg_id":"steer","turn_id":"running-turn"}"#)
            } else {
                status = 409
                data = #"{"success":false,"error":"Unexpected follow-up","code":"CONFLICT"}"#
            }
        case ("GET", "/api/conversations/fixture-long-project/messages") where Self.busyProject:
            Self.createLock.lock()
            let sent = Self.firstMessageAttempts == 1
            Self.createLock.unlock()
            let user = sent ? "Check the calendar" : "Done. Signed in."
            let id = sent ? "steer" : "original"
            data = envelope(#"{"items":[{"id":"reply","conversation_id":"fixture-long-project","msg_id":"reply","type":"assistant","content":{"text":"I’ll check that the dashboard loads."},"hidden":false,"created_at":1},{"id":"\#(id)","conversation_id":"fixture-long-project","msg_id":"\#(id)","type":"user","content":{"text":"\#(user)"},"hidden":false,"created_at":2}],"has_more_before":false,"has_more_after":false}"#)
        case ("GET", "/api/conversations/fixture-long-project"):
            data = envelope(#"{"id":"fixture-long-project","name":"Long project transcript","type":"acp","status":"finished","project_id":"fixture-project","extra":{"workspace":"/fixture-project","custom_workspace":true,"backend":"codex"},"runtime":{"state":"idle","is_processing":false}}"#)
        case ("GET", "/api/conversations/fixture-long-project/messages"):
            // Delayed so the initial anchor is tested after SwiftUI has drawn
            // its empty state and then receives a long transcript.
            Thread.sleep(forTimeInterval: 0.45)
            data = envelope(Self.longProjectMessages)
        case (_, "/api/teams"):
            data = envelope(#"[{"id":"parent","name":"Parent team","workspace":"/fixture","workspace_mode":"isolated","member_count":1,"created_at":1,"updated_at":2},{"id":"child","name":"GTM subteam","workspace":"/fixture","workspace_mode":"isolated","parent_team_id":"parent","member_count":1,"created_at":1,"updated_at":1}]"#)
        case (_, "/api/teams/parent"):
            data = envelope(team(id: "parent", name: "Parent team"))
        case (_, "/api/teams/child"):
            data = envelope(team(id: "child", name: "GTM subteam"))
        case (_, "/api/teams/parent/subteams"):
            data = envelope(#"[{"child_team_id":"child","parent_team_id":"parent","project_id":"project","name":"GTM subteam","brief":"Test navigation","base_commit":"abc","state":"ready"}]"#)
        case (_, "/api/teams/child/subteams"), (_, "/api/teams/parent/tasks"), (_, "/api/teams/child/tasks"):
            data = envelope("[]")
        case (_, "/api/assistants"):
            data = envelope(#"[{"id":"fixture-assistant","name":"Fixture Codex","enabled":true,"agent_id":"fixture-agent","agent_status":"online","source":"builtin","sort_order":0,"agent":{"type":"acp","acp_backend":"codex"}}]"#)
        case (_, "/api/agents/management"), ("POST", "/api/agents/fixture-agent/health-check"):
            data = envelope(#"[{"id":"fixture-agent","name":"Fixture Codex","backend":"codex","enabled":true,"status":"online","agent_source":"builtin","config_options":[{"id":"model","category":"model","type":"select","current_value":"gpt-6.3-astra","options":[{"value":"gpt-6.3-astra","label":"GPT-6.3 Astra"}]},{"id":"thought_level","category":"thought_level","type":"select","current_value":"high","options":[{"value":"high","label":"High"}]},{"id":"mode","category":"mode","type":"select","current_value":"default","options":[{"value":"default","label":"Ask first"},{"value":"full-access","label":"Full Access"}]}]}]"#)
        case (_, "/api/assistants/fixture-assistant"):
            data = envelope(#"{"id":"fixture-assistant","default_model":"gpt-6.3-astra","default_mode":"default","default_thought_level":"high"}"#)
        case (_, "/api/model-providers"), (_, "/api/skills"):
            data = envelope("[]")
        case (_, "/api/settings/client"):
            data = envelope(#"{"workspace.projects":[{"workspace":"/fixture-project","added_at":1}],"workspace.projectNames":{"/fixture-project":"Fixture project"}}"#)
        case (_, "/api/worktrees/recovery"):
            data = envelope(#"{"worktrees":[{"conversation_id":"chat-parent","project_id":"project","team_id":"parent","worktree_path":"/fixture","branch_name":"test","base_ref":"main","base_commit":"abc","state":"ready","dirty":false,"conflicted":false}],"integrations":[],"unavailable_projects":[]}"#)
        case (_, "/api/projects/project"):
            data = envelope(#"{"project_id":"project","name":"Fixture project","explorer":{"workspace_pe_id":"entry","entries":[{"pe_id":"entry","role":"workspace","display_path":"/fixture","order_index":0,"runtime_status":"available"}]}}"#)
        case (_, "/api/fs/project-dir"):
            data = envelope(#"[{"name":"Test folder","relative_path":"folder","is_dir":true}]"#)
        case (_, "/api/grokbot/status"):
            data = envelope(#"{"storePresent":true,"storeDir":"/fixture","accountSlot":null,"control":{"appRunning":true,"controllable":true,"controlPort":9334,"windowPresent":true,"blockedReason":null,"remedy":null},"checkedAtMs":1,"pushEvents":false}"#)
        case (_, "/api/grokbot/roster"):
            data = envelope(##"{"sections":[{"id":"s1","name":"Fixture bots","agentCount":3,"unreadCount":3}],"agents":[{"id":"sage","name":"Sage","description":"","sectionId":"s1","avatarColor":"#33aaff","hasUnread":true,"unreadCount":3,"lastMessagePreview":"shipped the thing","awaitingUserResponse":false},{"id":"rex","name":"Rex","description":"","sectionId":"s1","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false},{"id":"longbot","name":"Long thread","description":"","sectionId":"s1","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false}],"selectedAgentId":null,"unreadTotal":3,"fingerprint":"fp","live":true}"##)
        case (_, "/api/grokbot/agents/longbot/transcript"):
            data = envelope(Self.longTranscript)
        case (_, "/api/grokbot/agents/longbot/message"):
            // Lands after 1.5 s, as a real send waits for Grok Bot to show it
            // (the Send-during-a-flick test); the thread itself stays the same.
            Thread.sleep(forTimeInterval: 1.5)
            data = envelope(#"{"agentId":"longbot","landed":true,"seq":81,"openedAgent":false,"waitedMs":1500}"#)
        case (_, let path) where path.hasPrefix("/api/grokbot/agents/") && path.hasSuffix("/transcript"):
            let agent = path.split(separator: "/")[3]
            data = envelope(#"{"agentId":"\#(agent)","entries":[{"seq":1,"kind":"user_message","role":"user","text":"Status?","streaming":false},{"seq":2,"kind":"assistant_message","role":"agent","text":"Fixture reply from \#(agent).","streaming":false}],"truncated":false,"fingerprint":"fp-\#(agent)"}"#)
        case (_, let path) where path.hasSuffix("/messages"):
            data = envelope(#"{"items":[],"has_more_before":false,"has_more_after":false}"#)
        case (_, let path) where path.hasSuffix("/confirmations"):
            data = envelope("[]")
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A thread long enough for a hard flick to keep moving for a while (the
    /// jump-to-latest test): 80 turns, the last one "Long thread final reply."
    private static let longTranscript: String = {
        let filler = "This line is here to make the thread long, so a flick keeps scrolling for a moment."
        let entries = (1...80).map { seq in
            let user = seq % 2 == 1
            let text = seq == 80 ? "Long thread final reply." : "Long row \(seq). " + Array(repeating: filler, count: user ? 1 : 3).joined(separator: " ")
            return #"{"seq":\#(seq),"kind":"\#(user ? "user_message" : "assistant_message")","role":"\#(user ? "user" : "agent")","text":"\#(text)","streaming":false}"#
        }
        return #"{"agentId":"longbot","entries":[\#(entries.joined(separator: ","))],"truncated":false,"fingerprint":"fp-longbot"}"#
    }()

    private static let longProjectConversation = #"[{"id":"fixture-long-project","name":"Long project transcript","type":"acp","status":"finished","pinned":false,"project_id":"fixture-project","created_at":1,"modified_at":2,"assistant":{"backend":"codex"},"extra":{"workspace":"/fixture-project","custom_workspace":true,"backend":"codex"}}]"#

    private static let longProjectMessages: String = {
        let filler = "A delayed project row keeps the transcript taller than the phone viewport."
        let entries = (1...60).map { sequence in
            let text = sequence == 60
                ? "Project transcript final reply"
                : "Project row \(sequence). " + Array(repeating: filler, count: sequence.isMultiple(of: 2) ? 3 : 1).joined(separator: " ")
            let type = sequence.isMultiple(of: 2) ? "assistant" : "user"
            return #"{"id":"project-message-\#(sequence)","conversation_id":"fixture-long-project","msg_id":"project-message-\#(sequence)","type":"\#(type)","content":{"text":"\#(text)"},"hidden":false,"created_at":\#(sequence)}"#
        }
        return #"{"items":[\#(entries.joined(separator: ","))],"has_more_before":false,"has_more_after":false}"#
    }()

    private func envelope(_ data: String) -> String { "{\"success\":true,\"data\":\(data)}" }

    /// URLSession normally supplies `httpBody`, while a streamed upload uses
    /// `httpBodyStream`. The fixture checks both paths so a test cannot pass
    /// merely because the protocol failed to inspect a streamed first prompt.
    private static func body(of request: URLRequest) -> String {
        if let body = request.httpBody { return String(data: body, encoding: .utf8) ?? "" }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func team(id: String, name: String) -> String {
        """
        {"id":"\(id)","name":"\(name)","workspace":"/fixture","workspace_mode":"isolated","assistants":[{"slot_id":"lead","assistant_name":"Fixture \(id) agent","name":"Fixture \(id) agent","role":"lead","conversation_id":"chat-\(id)","assistant_backend":"codex","backend":"codex","model":"test","pending_confirmations":0}],"created_at":1,"updated_at":1}
        """
    }
}
