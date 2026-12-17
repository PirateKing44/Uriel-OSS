//
//  HermesDrawer.swift
//  CommandCenter
//
//  The Hermes sidebar, as in ChatGPT: search, New thread, the current agent,
//  its threads by date (with source icons and their status: a spinner while
//  running, an amber "Waiting" when one needs you, a blue dot and bold title when
//  one finished unseen), a long press for Rename / Continue in Telegram /
//  Archive, and the way back to Uriel's Chats. A slide-over drawer on iPhone, a persistent sidebar on iPad.
//

import CommandCenterCore
import Observation
import SwiftUI

/// One agent's threads for the drawer.
@MainActor
@Observable
final class HermesThreadListModel {
    private(set) var profile: String?
    private(set) var threads: [HermesThread] = []
    /// Threads created here that the host may not list yet.
    private var created: [HermesThread] = []
    private(set) var cursor: String?
    private(set) var error: String?
    private(set) var loaded = false
    var query = ""
    /// The query the host last answered. Until it answers, the previous list is
    /// filtered locally so search responds as you type.
    private var answered = ""

    var visible: [HermesThread] {
        answered == query ? threads : HermesThreadList.filter(threads, query: query)
    }

    var sections: [HermesThreadGrouping.Section] { HermesThreadGrouping.sections(visible) }

    func show(profile: String) {
        guard profile != self.profile else { return }
        self.profile = profile
        threads = []
        created = []
        cursor = nil
        error = nil
        loaded = false
        answered = ""
        query = ""
    }

    func load(client: CommandCenterAPIClient?, more: Bool = false, quiet: Bool = false) async {
        guard let client, let profile else { return }
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let page = try await client.hermesThreads(profile: profile, query: asked.isEmpty ? nil : asked, cursor: more ? cursor : nil, limit: 40)
            guard profile == self.profile else { return }
            if more {
                threads += page.threads.filter { thread in !threads.contains { $0.sessionId == thread.sessionId } }
                cursor = page.nextCursor
            } else if asked.isEmpty {
                let listed = Set(page.threads.map(\.sessionId))
                created.removeAll { listed.contains($0.sessionId) }
                threads = HermesThreadList.merging(page: page.threads, keeping: created)
                if !quiet || cursor == nil { cursor = page.nextCursor }
            } else {
                threads = page.threads
                cursor = page.nextCursor
            }
            answered = query
            error = nil
            loaded = true
        } catch {
            if !quiet { self.error = error.localizedDescription }
            loaded = true
        }
    }

    func inserted(_ thread: HermesThread) {
        created = HermesThreadList.upserting(thread, into: created)
        threads = HermesThreadList.upserting(thread, into: threads)
    }

    func renamed(_ sessionId: String, to title: String) {
        threads = HermesThreadList.renaming(sessionId, to: title, in: threads)
        created = HermesThreadList.renaming(sessionId, to: title, in: created)
    }

    func removed(_ sessionId: String) {
        threads = HermesThreadList.removing(sessionId, from: threads)
        created = HermesThreadList.removing(sessionId, from: created)
    }
}

struct HermesDrawer: View {
    @Bindable var list: HermesThreadListModel
    let agentName: String
    let agent: HermesAgent?
    let currentSessionId: String?
    /// What the host saw the threads doing, across agents.
    let activity: HermesActivity?
    let canControl: Bool
    let onNewThread: () -> Void
    let onPickAgent: () -> Void
    let onOpen: (HermesThread) -> Void
    let onRename: (HermesThread) -> Void
    let onTelegram: (HermesThread) -> Void
    let onArchive: (HermesThread) -> Void
    let onLoadMore: () async -> Void
    let onRefresh: () async -> Void

    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if list.query.isEmpty {
                        actionRow("New thread", systemImage: "square.and.pencil", identifier: "hermes.drawer.new", action: onNewThread)
                            .disabled(!canControl)
                        agentRow
                            .padding(.bottom, 8)
                    }
                    if let error = list.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    if list.loaded, list.visible.isEmpty {
                        Text(list.query.isEmpty ? "No threads yet. Send a message to start one." : "No matching threads")
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                    } else if !list.loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                    }
                    ForEach(list.sections) { section in
                        Text(section.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.threads) { thread in
                            threadRow(thread)
                        }
                    }
                    if list.cursor != nil, list.loaded {
                        Button("Show more") { Task { await onLoadMore() } }
                            .font(.footnote)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await onRefresh() }
            // No "Uriel Chats" row: Hermes is a tab, and the tab bar goes back to Projects.
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search threads", text: $list.query)
                .focused($searching)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("hermes.drawer.search")
            if !list.query.isEmpty {
                Button { list.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func actionRow(_ title: String, systemImage: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Label {
                Text(title).font(.body.weight(.medium))
            } icon: {
                Image(systemName: systemImage).frame(width: 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(DrawerRowStyle(selected: false))
        .accessibilityIdentifier(identifier)
    }

    private var agentRow: some View {
        Button {
            Haptics.tap()
            onPickAgent()
        } label: {
            HStack(spacing: 10) {
                HermesAgentAvatar(name: agentName, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agentName).font(.body.weight(.medium)).lineLimit(1)
                    HStack(spacing: 5) {
                        HermesStatusDot(agent: agent)
                        Text(HermesAgentStatus.subtitle(agent)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                HermesActivityMarkView(mark: activity?.otherAgentsMark(excluding: list.profile), scope: .otherAgents)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(DrawerRowStyle(selected: false))
        .accessibilityLabel("Agent: \(agentName). Switch agent")
        .accessibilityIdentifier("hermes.drawer.agent")
    }

    private func threadRow(_ thread: HermesThread) -> some View {
        let selected = thread.sessionId == currentSessionId
        let state = list.profile.flatMap { activity?.state(profile: $0, sessionId: thread.sessionId) }
        let status = HermesThreadStatus.of(thread, activity: state, selected: selected)
        return Button {
            Haptics.play(.rowSelected)
            onOpen(thread)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: HermesSource.symbol(thread.source))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityLabel(thread.sourceBadge)
                Text(thread.displayTitle)
                    .font(status == .done ? .body.weight(.semibold) : .body)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HermesThreadStatusMark(status: status)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(DrawerRowStyle(selected: selected))
        .contextMenu {
            Button("Rename", systemImage: "pencil") { onRename(thread) }
                .disabled(!canControl)
            Button("Continue in Telegram", systemImage: "paperplane") { onTelegram(thread) }
                .disabled(!canControl)
            Divider()
            Button("Archive", systemImage: "archivebox", role: .destructive) { onArchive(thread) }
                .disabled(!canControl)
        } preview: {
            HermesThreadPreview(thread: thread)
        }
        .accessibilityIdentifier("hermes.thread.\(thread.sessionId)")
    }
}

/// What a long press previews: title, source and the latest line.
private struct HermesThreadPreview: View {
    let thread: HermesThread

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(thread.sourceBadge, systemImage: HermesSource.symbol(thread.source))
                .font(.caption).foregroundStyle(.secondary)
            Text(thread.displayTitle).font(.headline).lineLimit(2)
            if let line = thread.lastReply ?? thread.preview, !line.isEmpty {
                Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}

/// Rounded highlight for the selected and pressed row.
private struct DrawerRowStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.09 : (configuration.isPressed ? 0.06 : 0)))
            )
    }
}

// MARK: - Agent status

enum HermesAgentStatus {
    static func color(_ agent: HermesAgent?) -> Color {
        guard let agent else { return .gray }
        if agent.updateFenced { return .orange }
        if agent.attachable { return agent.connected ? .green : .yellow }
        return agent.canStart ? .gray : .orange
    }

    static func subtitle(_ agent: HermesAgent?) -> String {
        guard let agent else { return "Checking…" }
        if agent.updateFenced { return "Updating" }
        if agent.attachable { return agent.codeSkew ? "Running. Restart recommended." : "Running" }
        return agent.detail ?? (agent.canStart ? "Stopped" : agent.state.capitalized)
    }
}

struct HermesStatusDot: View {
    let agent: HermesAgent?
    var size: CGFloat = 7

    var body: some View {
        Circle().fill(HermesAgentStatus.color(agent)).frame(width: size, height: size).accessibilityHidden(true)
    }
}
