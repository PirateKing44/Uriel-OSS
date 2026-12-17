//
//  HermesActivityStore.swift
//  CommandCenter
//
//  Which Hermes threads are working, waiting on the user, or finished unseen,
//  across every agent (the host watches them all). The `hermes.activityChanged`
//  push on the host WebSocket is the fast path; a 15 s poll of
//  `GET /api/hermes/activity` covers a socket that is down. Also the small marks
//  drawn from it: the entry point's dot, the agent marks and the thread-row status.
//

import CommandCenterCore
import Observation
import SwiftUI

@MainActor
@Observable
final class HermesActivityStore {
    private(set) var activity: HermesActivity?

    private var poll: Task<Void, Never>?
    private var cursor = 0
    private var started = false
    /// Threads a `seen` call is in flight for, so a re-render does not repeat it.
    private var seeing: Set<String> = []

    func state(profile: String, sessionId: String?) -> String? {
        guard let sessionId else { return nil }
        return activity?.state(profile: profile, sessionId: sessionId)
    }

    func start(client: CommandCenterAPIClient?) {
        guard let client, poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(client: client)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stop() {
        poll?.cancel()
        poll = nil
    }

    func refresh(client: CommandCenterAPIClient?) async {
        guard let client, let next = try? await client.hermesActivity() else { return }
        activity = next
    }

    /// Fold the pushes delivered since the last call. Each carries the full list.
    func consume(_ app: AppModel?, client: CommandCenterAPIClient?) {
        guard let app else { return }
        defer { cursor = app.realtimeEventSequence }
        if !started {
            started = true
            return
        }
        guard let deliveries = app.realtimeEvents(after: cursor) else {
            // Events were missed: ask the host.
            Task { await refresh(client: client) }
            return
        }
        for delivery in deliveries where delivery.event.name == "hermes.activityChanged" {
            if let next = HermesActivity.event(delivery.event.data) { activity = next }
        }
    }

    /// The thread is on screen: drop its "finished" mark here and on the host.
    func markSeen(profile: String, sessionId: String, client: CommandCenterAPIClient?) {
        guard let client else { return }
        let key = "\(profile)/\(sessionId)"
        guard !seeing.contains(key) else { return }
        seeing.insert(key)
        activity = activity?.markingSeen(profile: profile, sessionId: sessionId)
        Task {
            _ = try? await client.markHermesThreadSeen(profile: profile, sessionID: sessionId)
            seeing.remove(key)
        }
    }
}

// MARK: - Marks

enum HermesActivityColors {
    /// Needs you: an approval or a question.
    static let waiting = Color.orange
    /// Finished, not opened yet.
    static let done = Color.blue
}

/// An agent's (or the entry point's) mark: a spinner while one of its threads
/// runs, amber when one needs you, blue when one finished unseen.
struct HermesActivityMarkView: View {
    enum Scope {
        /// One agent, in the picker.
        case agent
        /// The agents other than the one on screen, by the agent switcher.
        case otherAgents
        /// The Hermes row in Uriel's Chats.
        case entry
    }

    let mark: HermesActivityMark?
    var scope = Scope.agent
    var size: CGFloat = 8

    var body: some View {
        switch mark {
        case .working:
            ProgressView().controlSize(.mini).accessibilityLabel(label)
        case .waiting, .done:
            Circle()
                .fill(mark == .waiting ? HermesActivityColors.waiting : HermesActivityColors.done)
                .frame(width: size, height: size)
                .accessibilityElement()
                .accessibilityLabel(label)
        case nil:
            EmptyView()
        }
    }

    private var label: Text {
        switch (mark, scope) {
        case (.working, .otherAgents): Text("Another agent is working")
        case (.waiting, .otherAgents): Text("Another agent needs you")
        case (.done, .otherAgents): Text("Another agent finished a job")
        case (.waiting, .entry): Text("A Hermes thread needs you")
        case (.done, .entry): Text("A Hermes job finished")
        case (.working, _): Text("A thread is running")
        case (.waiting, _): Text("A thread needs your approval or answer")
        case (.done, _): Text("A job finished")
        case (nil, _): Text(verbatim: "")
        }
    }
}

/// The end of a thread row: a spinner, an amber "Waiting", or a blue dot.
struct HermesThreadStatusMark: View {
    let status: HermesThreadStatus

    var body: some View {
        switch status {
        case .running:
            ProgressView().controlSize(.mini).accessibilityLabel("Running")
        case .waiting:
            HStack(spacing: 4) {
                Circle().fill(HermesActivityColors.waiting).frame(width: 6, height: 6)
                Text("Waiting").font(.caption.weight(.medium))
            }
            .foregroundStyle(HermesActivityColors.waiting)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(HermesActivityColors.waiting.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Waiting for your approval or answer")
        case .done:
            Circle().fill(HermesActivityColors.done).frame(width: 8, height: 8)
                .accessibilityElement()
                .accessibilityLabel("Finished, not opened yet")
        case .idle:
            EmptyView()
        }
    }
}
