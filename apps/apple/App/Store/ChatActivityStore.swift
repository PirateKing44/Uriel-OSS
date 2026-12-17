// Per-chat activity for the Chats list: what each chat waits on, which finished
// unseen, and which have scheduled tasks. Folds the live events AppModel
// already receives (it needs no change to AppModel), and asks the host for
// `confirmation.list` after a reload, as the web's list sync does.
import CommandCenterCore
import Foundation
import Observation

@MainActor
@Observable
final class ChatActivityStore {
    private(set) var tracker = ChatActivityTracker()
    /// Scheduled tasks by chat (`GET /api/cron/jobs`).
    private(set) var jobs: [String: [CronJob]] = [:]

    private var cursor = 0
    private var reconciled: Set<String> = []
    private var started = false

    func pendingInteraction(for id: String) -> PendingInteraction? { tracker.pendingInteraction(for: id) }
    /// Used by the global Activity surface to refresh only newly discovered
    /// decisions after a realtime permission frame.
    var pendingConversationIDs: Set<String> { Set(tracker.pending.keys) }
    func isWaiting(_ id: String) -> Bool { tracker.isWaiting(id) }
    func hasCompletionUnread(_ id: String) -> Bool { tracker.hasCompletionUnread(id) }
    /// The agent is working on a turn (live frames, or the host's runtime).
    func isGenerating(_ id: String) -> Bool { tracker.isGenerating(id) }
    func schedule(for id: String) -> SessionScheduleFacts { SessionSchedule.facts(jobs[id]) }

    func markOpened(_ id: String) { tracker.markOpened(id) }

    /// Fold the events delivered since the last call. Returns true when a
    /// scheduled task changed (so the jobs should be reloaded) or events were
    /// missed (so everything should be reconciled).
    func consume(_ model: AppModel, activeChatID: String?) -> Bool {
        defer { cursor = model.realtimeEventSequence }
        if !started {
            started = true
            return false
        }
        guard let deliveries = model.realtimeEvents(after: cursor) else { return true }
        var jobsChanged = false
        for delivery in deliveries {
            tracker.apply(delivery.event, activeConversationID: activeChatID)
            if delivery.event.name.hasPrefix("cron.job") { jobsChanged = true }
        }
        return jobsChanged
    }

    func loadJobs(client: CommandCenterAPIClient?) async {
        guard let client, let all = try? await client.cronJobs() else { return }
        jobs = SessionSchedule.byConversation(all)
    }

    /// The stored status stays "finished" while a turn runs, so ask the host's
    /// runtime about the chats most likely busy: the ones lit now and the
    /// most recently active. At most 15 per pass.
    func reconcileRunning(client: CommandCenterAPIClient?, conversations: [ConversationSummary], activeChatID: String?) async {
        guard let client else { return }
        let lit = conversations.filter { tracker.isGenerating($0.id) }.map(\.id)
        let recent = conversations
            // The list now carries an optional active-runtime summary. Avoid
            // opening a detail request for rows where that answer is current.
            .filter { $0.runtime == nil }
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(12)
            .map(\.id)
        let ids = Array(NSOrderedSet(array: lit + recent).array.compactMap { $0 as? String }.prefix(15))
        guard !ids.isEmpty else { return }
        let results: [(String, Bool)] = await withTaskGroup(of: (String, Bool)?.self) { group in
            for id in ids {
                group.addTask {
                    guard let detail = try? await client.conversation(conversationID: id) else { return nil }
                    return (id, detail.runtime?.isActive ?? (detail.status == "running"))
                }
            }
            var all: [(String, Bool)] = []
            for await result in group { if let result { all.append(result) } }
            return all
        }
        for (id, running) in results {
            tracker.reconcileRunning(id, isRunning: running, activeConversationID: activeChatID)
        }
    }

    /// Ask the host what the running chats (and any chat believed to be
    /// waiting) are waiting for. `force` re-checks chats already checked, after
    /// a reconnect. At most 30 chats per pass.
    @discardableResult
    func reconcile(client: CommandCenterAPIClient?, conversations: [ConversationSummary], force: Bool) async -> [String: [PendingConfirmation]] {
        guard let client else { return [:] }
        let running = Set(conversations.filter(\.isRunning).map(\.id))
        reconciled.formIntersection(running)
        var targets = running.filter { force || !reconciled.contains($0) }
        if force { targets.formUnion(tracker.pending.keys) }
        let ids = Array(targets.sorted().prefix(30))
        guard !ids.isEmpty else { return [:] }
        reconciled.formUnion(ids.filter(running.contains))
        let before = Dictionary(uniqueKeysWithValues: ids.map { ($0, tracker.pending[$0]) })
        let results: [(String, [PendingConfirmation])] = await withTaskGroup(of: (String, [PendingConfirmation])?.self) { group in
            for id in ids {
                group.addTask { (try? await client.confirmations(conversationID: id)).map { (id, $0) } }
            }
            var all: [(String, [PendingConfirmation])] = []
            for await result in group { if let result { all.append(result) } }
            return all
        }
        for (id, confirmations) in results where tracker.pending[id] == before[id] {
            tracker.reconcile(id, confirmations: confirmations)
        }
        return Dictionary(uniqueKeysWithValues: results)
    }
}
