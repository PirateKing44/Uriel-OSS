// Debug builds only: the Hermes home with sample data, for checking the
// screens in the Simulator without a host. Never compiled into Release.
// It shows as the selected Hermes tab of the app's tab bar, as in the app;
// the Projects and Grok Bots tabs are placeholders here.
//
//   -HermesFixtures 1                    open the Hermes home on a fake host
//   -HermesFixtureScene <name>           what to show first:
//       home      Sample Agent's "Booking drop" thread (text, tools, Thinking)
//       overview  V3 profiles, active work and scheduled-work landing screen
//       draft     a new thread with Example Sales ("What can I help with?")
//       picker    home with the agent picker open
//       drawer    home with the drawer open
//       media     a thread with images and a file card
//       composer  a new thread with a typed message and upload chips
//       approval  a running thread waiting on an approval
//       stopped   a new thread with a stopped agent (Start)
//       reply     the home thread with a reply to Sample Agent's last message started
//
// Every scene has reactions on the home thread, a reply in the creatives
// thread, and activity marks: a waiting and a finished Sample Agent thread, Example
// Sales working, Default finished.
//
// Requests go to an in-process URLProtocol on the client's own URLSession;
// nothing leaves the Simulator. Sending works: the fake host creates the
// thread, streams a short reply and adds it to the transcript.
#if DEBUG
import CommandCenterCore
import Foundation
import SwiftUI
import UIKit

enum HermesFixtures {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "HermesFixtures") }
    static var scene: String { UserDefaults.standard.string(forKey: "HermesFixtureScene") ?? "home" }
    static let storageKey = "hermes.fixtures.lastUsed"

    static func makeClient() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HermesFixtureProtocol.self]
        return CommandCenterAPIClient(
            baseURL: URL(string: "https://hermes-fixtures.invalid")!,
            session: URLSession(configuration: configuration),
            bearerToken: "fixture"
        )
    }

    /// What the home remembers at launch, per scene.
    static func lastUsed(for scene: String) -> HermesLastUsed {
        var stored = HermesLastUsed()
        func thread(_ id: String) -> HermesConversationTarget {
            let row = HermesFixtureHost.shared.thread(profile: "sample-agent", id: id)
            return HermesConversationTarget(profile: "sample-agent", sessionId: id, title: row?["title"] as? String, source: row?["source"] as? String)
        }
        switch scene {
        case "draft": stored.record(.draft("example-sales"))
        case "composer": stored.record(.draft("sample-agent"))
        case "stopped": stored.record(.draft("sample-project"))
        case "media": stored.record(thread("creative"))
        case "approval": stored.record(thread("deploy"))
        default: stored.record(thread("bookings"))
        }
        return stored
    }

    /// Reply to the newest reply in the home thread, as the long-press Reply does.
    @MainActor
    static func prepareReply(_ model: HermesThreadModel) {
        guard scene == "reply", model.sessionID == "bookings" else { return }
        Task { @MainActor in
            for _ in 0 ..< 40 where model.state.items.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let last = model.state.items.last(where: { $0.kind == .assistant }) { model.startReply(to: last) }
        }
    }

    static func panel(for scene: String) -> HermesHomePanel {
        switch scene {
        case "picker": .picker
        case "drawer": .drawer
        default: .none
        }
    }

    /// The composer scene: a typed message and three chips (uploading, ready, failed).
    @MainActor
    static func prepare(_ model: HermesThreadModel) {
        prepareReply(model)
        guard scene == "composer", model.isDraft else { return }
        model.draft = "Here are this week's ad creatives and the booking export. Which ones should we pause?"
        var uploading = HermesPendingAttachment(name: "Creative-A.png", isImage: true, preview: UIImage(data: HermesFixtureArt.png(.creative, seed: 1)))
        uploading.progress = 0.45
        var ready = HermesPendingAttachment(name: "Creative-B.png", isImage: true, preview: UIImage(data: HermesFixtureArt.png(.creative, seed: 2)))
        ready.state = .ready(HermesAttachment(id: "att-b", name: "Creative-B.png", mime: "image/png", size: 182_000, kind: "image"))
        var file = HermesPendingAttachment(name: "bookings-nov.csv", isImage: false)
        file.state = .ready(HermesAttachment(id: "att-c", name: "bookings-nov.csv", mime: "text/csv", size: 48_000, kind: "file"))
        model.pending = [uploading, ready, file]
    }
}

struct HermesFixtureRoot: View {
    private let client = HermesFixtures.makeClient()
    private let scene = HermesFixtures.scene
    @State private var tab = AppTab.hermes
    @State private var badge = 0

    init() {
        ComposerDraftStore.removeAll(keyPrefix: "hermes:")
        UserDefaults.standard.set(HermesFixtures.lastUsed(for: HermesFixtures.scene).storage, forKey: HermesFixtures.storageKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            fixtureTabs
                .toolbar(.hidden, for: .tabBar)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            V3PhoneTabRail(selection: $tab, needsYouCount: 0, grokBotsVisible: true,
                           grokUnread: 0, hermesVisible: true, hermesUnread: badge)
        }
    }

    private var fixtureTabs: some View {
        TabView(selection: $tab) {
            Tab("Projects", systemImage: "folder", value: AppTab.projects) {
                ContentUnavailableView("Projects", systemImage: "folder", description: Text("Not part of the Hermes fixtures."))
            }
            Tab("Activity", systemImage: "waveform.path.ecg", value: AppTab.activity) {
                ContentUnavailableView("Activity", systemImage: "waveform.path.ecg")
            }
            Tab("Grok Bots", systemImage: "character.bubble", value: AppTab.grokBots) {
                ContentUnavailableView("Grok Bots", systemImage: "character.bubble", description: Text("Not part of the Hermes fixtures."))
            }
            Tab("Hermes", systemImage: "bolt.horizontal.circle", value: AppTab.hermes) {
                HermesHomeView(
                    client: client,
                    storageKey: HermesFixtures.storageKey,
                    initialPanel: HermesFixtures.panel(for: scene),
                    // Preserve the existing conversation fixtures. `overview`
                    // exercises the V3 landing surface without a host.
                    startOnOverview: scene == "overview",
                    prepare: { HermesFixtures.prepare($0) }
                )
                .toolbar(.hidden, for: .tabBar)
            }
            .badge(badge)
        }
        .tint(Brand.accent)
        .task { badge = (try? await client.hermesActivity())?.entryCount ?? 0 }
    }
}

// MARK: - The fake host

/// In-memory Hermes: agents, threads, transcripts, and replies to sends.
final class HermesFixtureHost: @unchecked Sendable {
    static let shared = HermesFixtureHost()

    private let lock = NSLock()
    private var threads: [String: [[String: Any]]] = [:]
    private var rows: [String: [[String: Any]]] = [:]
    private var events: [String: [(seq: Int, due: Date, type: String, payload: [String: Any])]] = [:]
    private var handoffPolls: [String: Int] = [:]
    /// A transcript that takes effect at a time (a reply once its turn ends).
    private var later: [String: (due: Date, rows: [[String: Any]])] = [:]
    /// Threads working, waiting or finished unseen (`/api/hermes/activity`).
    private var activity: [[String: Any]] = []
    private var counter = 0
    private let now = Int(Date().timeIntervalSince1970 * 1000)
    /// The mode `status` reports; the navigation UI tests turn Hermes off with it.
    private var mode = "full"

    func setMode(_ mode: String) { lock.withLock { self.mode = mode } }

    private init() { seed() }

    private func ago(hours: Double) -> Int { now - Int(hours * 3_600_000) }

    private func seed() {
        func thread(_ id: String, _ title: String?, _ source: String, hours: Double, running: Bool = false, preview: String? = nil, reply: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["sessionId": id, "source": source, "lastActiveAtMs": ago(hours: hours), "startedAtMs": ago(hours: hours + 1),
                                      "messageCount": 8, "running": running, "pinned": false]
            if let title { row["title"] = title }
            if let preview { row["preview"] = preview }
            if let reply { row["lastReply"] = reply }
            return row
        }
        threads["sample-agent"] = [
            thread("deploy", "Ship the booking widget fix", "gui", hours: 0.2, running: true).merging(["waiting": true]) { $1 },
            thread("bookings", "Why bookings dropped last week", "gui", hours: 0.5),
            thread("creative", "New ad creatives for December", "telegram", hours: 2),
            thread("recap", "Weekly spend recap", "cron", hours: 5, reply: "Spend was flat at $4,120."),
            thread("leads", "Lead follow-ups from Tuesday", "telegram", hours: 27),
            thread("landing", "Fix the landing page build", "cli", hours: 30),
            thread("audit", "Audit Meta pixel events", "gui", hours: 24 * 3),
            thread("keywords", "Negative keywords for search", "telegram", hours: 24 * 5),
            thread("budget", "Q1 budget plan", "gui", hours: 24 * 12),
            thread("onboarding", "Onboarding email sequence", "cli", hours: 24 * 20),
        ]
        threads["example-sales"] = [
            thread("sh1", "Follow up with the sample lead", "telegram", hours: 3),
            thread("sh2", "Trade show booth checklist", "gui", hours: 50),
        ]
        threads["default"] = [thread("d1", "Morning brief", "cron", hours: 6)]
        activity = [
            ["profile": "sample-agent", "sessionId": "deploy", "state": "waiting", "title": "Ship the booking widget fix", "atMs": ago(hours: 0.2)],
            ["profile": "sample-agent", "sessionId": "recap", "state": "completed", "title": "Weekly spend recap", "atMs": ago(hours: 0.3)],
            ["profile": "example-sales", "sessionId": "sh1", "state": "working", "atMs": ago(hours: 0.1)],
            ["profile": "default", "sessionId": "d1", "state": "completed", "atMs": ago(hours: 1)],
        ]

        rows["bookings"] = [
            ["rowId": 1, "role": "user", "kind": "message", "text": "Why did bookings drop last week while ad spend held steady?"],
            ["rowId": 2, "role": "tool", "kind": "message", "toolName": "meta_ads_insights", "toolContext": "account=act_1182 range=last_14d breakdown=day"],
            ["rowId": 3, "role": "tool", "kind": "message", "toolName": "web_fetch", "toolContext": "https://book.example.com/widget.js"],
            ["rowId": 4, "role": "assistant", "kind": "message", "reactions": [["emoji": "❤️", "author": "user", "atMs": ago(hours: 0.6)]], "text": """
            Spend was flat ($4,120 vs $4,090), clicks were flat, but **booking conversions fell 38%** starting Tuesday.

            The cause is on the site, not the ads:

            1. Tuesday's widget release renamed the `booking_complete` event to `bookingComplete`.
            2. Meta stopped receiving the conversion, so the campaigns lost their optimisation signal.
            3. Real bookings dropped only 6%; most of the "drop" is missing tracking.

            I can open a fix that sends both event names until the next release.
            """],
            ["rowId": 5, "role": "user", "kind": "message", "text": "Yes, do that, and show me the daily numbers.",
             "reactions": [["emoji": "👍", "author": "agent", "atMs": ago(hours: 0.55)]]],
            ["rowId": 6, "role": "tool", "kind": "message", "toolName": "terminal", "toolContext": "git checkout -b fix/booking-event && npm test"],
            ["rowId": 7, "role": "assistant", "kind": "message", "text": """
            Done. The branch `fix/booking-event` sends both names, and tests pass.

            | Day | Spend | Tracked | Real |
            |---|---|---|---|
            | Mon | $590 | 41 | 42 |
            | Tue | $585 | 22 | 39 |
            | Wed | $601 | 19 | 40 |

            Want me to deploy it?
            """],
        ]
        rows["creative"] = [
            ["rowId": 1, "role": "user", "kind": "message", "text": "Make three new December creatives and the brief as a PDF."],
            ["rowId": 2, "role": "tool", "kind": "message", "toolName": "image_generate", "toolContext": "3 variants, 1080x1080, brand palette"],
            ["rowId": 3, "role": "assistant", "kind": "message", "text": """
            Here are the three variants. A is the strongest: the offer is readable at thumbnail size.

            ![Creative-A.png](media:0)

            Variants B and C:

            ![Creative-B.png](media:1) ![Creative-C.png](media:2)

            The brief and the export for the ad library:

            [December-brief.pdf](media:3)
            [creatives-1080.zip](media:4)
            """, "media": [
                media("creative", "Creative-A.png", "image"), media("creative", "Creative-B.png", "image"),
                media("creative", "Creative-C.png", "image"), media("creative", "December-brief.pdf", "pdf"),
                media("creative", "creatives-1080.zip", "file"),
            ]],
            ["rowId": 4, "role": "user", "kind": "message", "text": """
            [Replying to your previous message: "Here are the three variants. A is the strongest: the offer is readable at thumbnail size."]

            Use A for the retargeting set.
            """, "reactions": [["emoji": "👍", "author": "agent", "at": Double(ago(hours: 1.9)) / 1000]]],
            ["rowId": 5, "role": "assistant", "kind": "message", "text": "Switched the retargeting ad set to Creative A. It goes live after Meta's review, usually within an hour."],
        ]
        rows["deploy"] = [
            ["rowId": 1, "role": "user", "kind": "message", "text": "Deploy the booking event fix to production."],
            ["rowId": 2, "role": "tool", "kind": "message", "toolName": "terminal", "toolContext": "npm run build"],
            ["rowId": 3, "role": "assistant", "kind": "message", "text": "The build passed. Deploying needs your approval because it pushes to the production branch."],
        ]
        for (profile, list) in threads where profile != "sample-agent" {
            for thread in list {
                let id = thread["sessionId"] as! String
                rows[id] = [
                    ["rowId": 1, "role": "user", "kind": "message", "text": thread["title"] as? String ?? "Hello"],
                    ["rowId": 2, "role": "assistant", "kind": "message", "text": "Here is where that stands."],
                ]
            }
        }
    }

    private func media(_ session: String, _ name: String, _ kind: String) -> [String: Any] {
        let path = "/Users/hermes/.hermes/profiles/sample-agent/out/\(name)"
        let query = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? path
        return ["path": path, "name": name, "kind": kind, "url": "/api/hermes/agents/sample-agent/threads/\(session)/media?path=\(query)"]
    }

    func thread(profile: String, id: String) -> [String: Any]? {
        lock.withLock { threads[profile]?.first { $0["sessionId"] as? String == id } }
    }

    // Routes

    func status() -> Any {
        func agent(_ profile: String, attachable: Bool = true, fenced: Bool = false, canStart: Bool = false, skew: Bool = false, detail: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["profile": profile, "state": attachable ? "ready" : "absent", "attachable": attachable, "connected": attachable,
                                      "updateFenced": fenced, "codeSkew": skew, "canStart": canStart]
            if let detail { row["detail"] = detail }
            return row
        }
        let (started, mode) = lock.withLock { (threads["sample-project"] != nil, self.mode) }
        return ["mode": mode, "installed": true, "checkedAtMs": now, "agents": [
            agent("sample-agent"),
            agent("example-sales"),
            agent("default", skew: true),
            started ? agent("sample-project") : agent("sample-project", attachable: false, canStart: true),
            agent("boundary", attachable: false, fenced: true, canStart: true),
        ]]
    }

    func start(profile: String) -> Any {
        lock.withLock { if threads[profile] == nil { threads[profile] = [] } }
        return ["agent": ["profile": profile, "state": "ready", "attachable": true, "connected": true, "updateFenced": false, "codeSkew": false, "canStart": false], "detail": "started"]
    }

    func list(profile: String, query: String?) -> Any {
        lock.withLock {
            var list = threads[profile] ?? []
            if let query, !query.isEmpty {
                list = list.filter { (($0["title"] as? String) ?? "").localizedCaseInsensitiveContains(query) }
            }
            return ["profile": profile, "threads": list] as [String: Any]
        }
    }

    func create(profile: String) -> Any {
        lock.withLock {
            counter += 1
            let id = "new-\(counter)"
            let row: [String: Any] = ["sessionId": id, "source": "gui", "startedAtMs": Int(Date().timeIntervalSince1970 * 1000),
                                      "lastActiveAtMs": Int(Date().timeIntervalSince1970 * 1000), "messageCount": 0, "running": false, "pinned": false]
            threads[profile, default: []].insert(row, at: 0)
            rows[id] = []
            return row
        }
    }

    func transcript(profile: String, id: String) -> Any {
        lock.withLock {
            if let pending = later[id], pending.due <= Date() {
                rows[id] = pending.rows
                later[id] = nil
            }
            return ["profile": profile, "sessionId": id, "rows": rows[id] ?? []] as [String: Any]
        }
    }

    func open(profile: String, id: String) -> Any {
        lock.withLock {
            let last = events[id]?.last?.seq ?? 0
            var prompts: [[String: Any]] = []
            var state = "idle"
            if id == "deploy" {
                state = "waiting"
                prompts = [[
                    "profile": profile, "sessionId": id, "promptId": "approve-1", "kind": "approval",
                    "command": "git push origin fix/booking-event:production",
                    "description": "Push the fix to the production branch. This deploys book.example.com.",
                    "choices": ["once", "session", "deny"], "questions": [], "timeoutS": 300, "openedAtMs": now,
                ]]
            }
            return ["profile": profile, "sessionId": id, "executionState": state, "prompts": prompts, "lastSeq": last] as [String: Any]
        }
    }

    func events(profile: String, id: String, after: Int) -> Any {
        lock.withLock {
            let due = (events[id] ?? []).filter { $0.seq > after && $0.due <= Date() }
            let list = due.map { ["profile": profile, "sessionId": id, "seq": $0.seq, "type": $0.type, "payload": $0.payload, "atMs": now] as [String: Any] }
            return ["profile": profile, "sessionId": id, "events": list, "lastSeq": due.last?.seq ?? after, "truncated": false] as [String: Any]
        }
    }

    /// Record the message and schedule a short streamed reply.
    func send(profile: String, id: String, text: String) -> Any {
        lock.withLock {
            var transcript = rows[id] ?? []
            let shown = text.isEmpty ? "(attachments)" : text
            transcript.append(["rowId": transcript.count + 1, "role": "user", "kind": "message", "text": shown])
            let reply = "On it. I looked at \u{201C}\(shown.prefix(60))\u{201D} and will report back here."
            var seq = events[id]?.last?.seq ?? 0
            let start = Date()
            var scheduled = events[id] ?? []
            func add(_ delay: Double, _ type: String, _ payload: [String: Any]) {
                seq += 1
                scheduled.append((seq, start.addingTimeInterval(delay), type, payload))
            }
            add(0.3, "message.start", [:])
            add(0.6, "tool.start", ["tool_id": "t\(seq)", "name": "web_search", "context": String(shown.prefix(40))])
            add(1.4, "tool.complete", ["tool_id": "t\(seq - 1)", "name": "web_search", "summary": "3 results", "duration_s": 0.8])
            add(1.8, "message.delta", ["turn_id": "turn", "segment": 0, "offset": 0, "text": String(reply.prefix(20))])
            add(2.4, "message.delta", ["turn_id": "turn", "segment": 0, "offset": reply.prefix(20).utf16.count, "text": String(reply.dropFirst(20))])
            add(2.8, "message.complete", ["text": reply, "status": "complete"])
            events[id] = scheduled
            transcript.append(["rowId": transcript.count + 1, "role": "assistant", "kind": "message", "text": reply])
            // The transcript shows the reply once the turn ends (the client reloads then).
            later[id] = (start.addingTimeInterval(2.7), transcript)
            transcript.removeLast()
            rows[id] = transcript
            if let index = threads[profile]?.firstIndex(where: { $0["sessionId"] as? String == id }) {
                if threads[profile]?[index]["title"] == nil { threads[profile]?[index]["title"] = String(shown.prefix(40)) }
                threads[profile]?[index]["lastActiveAtMs"] = Int(Date().timeIntervalSince1970 * 1000)
            }
            return ["kind": "prompt", "admissionId": "adm-\(seq)", "status": "queued"] as [String: Any]
        }
    }

    func activityList() -> Any {
        lock.withLock { ["threads": activity, "checkedAtMs": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any] }
    }

    func seen(profile: String, id: String) -> Any {
        lock.withLock {
            let before = activity.count
            activity.removeAll { $0["profile"] as? String == profile && $0["sessionId"] as? String == id && $0["state"] as? String == "completed" }
            return ["performed": activity.count != before] as [String: Any]
        }
    }

    /// Tapback rules: one per author, the same emoji again (or null) takes it back.
    func react(id: String, body: [String: Any]) -> Any {
        lock.withLock {
            var transcript = rows[id] ?? []
            let index: Int? = if let rowId = body["rowId"] as? Int {
                transcript.firstIndex { $0["rowId"] as? Int == rowId }
            } else {
                transcript.lastIndex { $0["role"] as? String == body["newestRole"] as? String }
            }
            guard let index else { return ["rowId": 0, "reactions": []] as [String: Any] }
            var reactions = transcript[index]["reactions"] as? [[String: Any]] ?? []
            let previous = reactions.first { $0["author"] as? String == "user" }?["emoji"] as? String
            reactions.removeAll { $0["author"] as? String == "user" }
            if let emoji = body["emoji"] as? String, emoji != previous {
                reactions.append(["emoji": emoji, "author": "user", "atMs": Int(Date().timeIntervalSince1970 * 1000)])
            }
            transcript[index]["reactions"] = reactions
            rows[id] = transcript
            return ["rowId": transcript[index]["rowId"] as? Int ?? 0, "reactions": reactions] as [String: Any]
        }
    }

    func rename(profile: String, id: String, title: String) -> Any {
        lock.withLock {
            if let index = threads[profile]?.firstIndex(where: { $0["sessionId"] as? String == id }) { threads[profile]?[index]["title"] = title }
            return ["performed": true] as [String: Any]
        }
    }

    func archive(profile: String, id: String) -> Any {
        lock.withLock {
            threads[profile]?.removeAll { $0["sessionId"] as? String == id }
            return ["performed": true] as [String: Any]
        }
    }

    func handoff(id: String, starting: Bool) -> Any {
        lock.withLock {
            if starting { handoffPolls[id] = 0 }
            let polls = handoffPolls[id, default: 0]
            handoffPolls[id] = polls + 1
            return ["state": polls >= 3 ? "completed" : "running", "platform": "telegram"] as [String: Any]
        }
    }
}

// MARK: - URL protocol

final class HermesFixtureProtocol: URLProtocol, @unchecked Sendable {
    /// Only Hermes routes, so a harness can register it beside its own fixtures.
    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.hasPrefix("/api/hermes/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let host = HermesFixtureHost.shared
        let parts = url.path.split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let body = (try? JSONSerialization.jsonObject(with: readBody())) as? [String: Any] ?? [:]

        // /api/hermes/...
        guard parts.count >= 3, parts[0] == "api", parts[1] == "hermes" else { return fail() }
        let rest = Array(parts.dropFirst(2))
        let data: Any
        switch rest.count {
        case 1 where rest[0] == "status":
            data = host.status()
        case 1 where rest[0] == "activity":
            data = host.activityList()
        case 3 where rest[0] == "agents":
            let profile = rest[1]
            switch (rest[2], request.httpMethod ?? "GET") {
            case ("start", _): data = host.start(profile: profile)
            case ("threads", "POST"): data = host.create(profile: profile)
            case ("threads", _): data = host.list(profile: profile, query: item("query"))
            case ("commands", _): data = ["profile": profile, "commands": []] as [String: Any]
            case ("attachments", _):
                data = ["id": "att-\(UUID().uuidString.prefix(6))", "name": "Upload", "mime": "image/jpeg", "size": 1000, "kind": "image"] as [String: Any]
            default: return fail()
            }
        case 5 where rest[0] == "agents" && rest[2] == "threads":
            let profile = rest[1], id = rest[3]
            switch rest[4] {
            case "transcript": data = host.transcript(profile: profile, id: id)
            case "open": data = host.open(profile: profile, id: id)
            case "events": data = host.events(profile: profile, id: id, after: Int(item("after") ?? "0") ?? 0)
            case "message": data = host.send(profile: profile, id: id, text: body["text"] as? String ?? "")
            case "rename": data = host.rename(profile: profile, id: id, title: body["title"] as? String ?? "")
            case "archive": data = host.archive(profile: profile, id: id)
            case "react": data = host.react(id: id, body: body)
            case "seen": data = host.seen(profile: profile, id: id)
            case "handoff": data = host.handoff(id: id, starting: request.httpMethod == "POST")
            case "interrupt", "respond": data = ["performed": true] as [String: Any]
            case "media":
                let name = (item("path") ?? "").split(separator: "/").last.map(String.init) ?? "file"
                let seed = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
                return respond(name.hasSuffix(".png") ? HermesFixtureArt.png(.creative, seed: seed) : Data("fixture file".utf8), type: "application/octet-stream")
            default: return fail()
            }
        default:
            return fail()
        }
        let envelope: [String: Any] = ["success": true, "data": data]
        respond((try? JSONSerialization.data(withJSONObject: envelope)) ?? Data(), type: "application/json")
    }

    private func readBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func respond(_ data: Data, type: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func fail() {
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
}

// MARK: - Sample images

enum HermesFixtureArt {
    enum Kind { case creative }

    /// A simple ad-style card: a gradient, a headline bar and an offer badge.
    static func png(_: Kind, seed: Int) -> Data {
        let palettes: [(UIColor, UIColor)] = [
            (UIColor(red: 0.63, green: 0.38, blue: 0.06, alpha: 1), UIColor(red: 0.90, green: 0.69, blue: 0.29, alpha: 1)),
            (UIColor(red: 0.10, green: 0.25, blue: 0.45, alpha: 1), UIColor(red: 0.35, green: 0.65, blue: 0.85, alpha: 1)),
            (UIColor(red: 0.15, green: 0.40, blue: 0.30, alpha: 1), UIColor(red: 0.55, green: 0.80, blue: 0.55, alpha: 1)),
        ]
        let (dark, light) = palettes[abs(seed) % palettes.count]
        let size = CGSize(width: 600, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cg = context.cgContext
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [dark.cgColor, light.cgColor] as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor.white.withAlphaComponent(0.92).setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 380, width: 504, height: 64), cornerRadius: 16).fill()
            UIColor.white.withAlphaComponent(0.6).setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 460, width: 320, height: 36), cornerRadius: 12).fill()
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 400, y: 70, width: 140, height: 140)).fill()
            let badge = NSAttributedString(string: "-20%", attributes: [.font: UIFont.systemFont(ofSize: 40, weight: .heavy), .foregroundColor: dark])
            badge.draw(at: CGPoint(x: 423, y: 115))
            let title = NSAttributedString(string: "December", attributes: [.font: UIFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: UIColor.white])
            title.draw(at: CGPoint(x: 48, y: 250))
        }
        return image.pngData() ?? Data()
    }
}
#endif
