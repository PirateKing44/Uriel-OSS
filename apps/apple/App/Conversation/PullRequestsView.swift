// Pull requests linked to a chat: a compact strip above the composer, and the
// list (cards, add by URL, refresh, dismiss, Mark ready, Merge) that opens from
// the chat menu or the workspace drawer. Status logic lives in CommandCenterCore
// (`PullRequestStatus`); this file only draws it.
//
// Mirrors the web's `renderer/pages/conversation/PullRequests/*` (ported from
// DeepSeek Harness, MIT, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
// `packages/experimental/client-ui-forge/src/client/`) via Uriel web port
// `apps/aionui/packages/desktop/src/renderer/pages/conversation/PullRequests/`.
import CommandCenterCore
import SwiftUI

/// One chat's pull requests, kept live by `forge.pullRequestChanged`.
@MainActor
@Observable
final class PullRequestsModel {
    let conversationID: String
    private(set) var list = PullRequestList()
    private(set) var busyIDs: Set<String> = []
    private(set) var isAdding = false
    private(set) var loaded = false
    var errorMessage: String?
    private var cursor = 0

    init(conversationID: String) {
        self.conversationID = conversationID
    }

    var visible: [PullRequestLink] { list.visible }

    func load(_ app: AppModel) async {
        guard let client = app.client else { return }
        cursor = app.realtimeFeed(for: conversationID).sequence
        do {
            list.replace(with: try await client.pullRequests(conversationID: conversationID))
        } catch {
            if !loaded { errorMessage = error.localizedDescription }
        }
        loaded = true
    }

    /// Applies live events delivered to this chat's feed since the last call
    /// (`forge.pullRequestChanged` names the chat by `conversationId`).
    func consume(_ app: AppModel) {
        let feed = app.realtimeFeed(for: conversationID)
        guard let deliveries = feed.events(after: cursor) else {
            cursor = feed.sequence
            Task { await load(app) }
            return
        }
        for delivery in deliveries {
            list.apply(delivery.event, conversationID: conversationID)
            cursor = delivery.sequence
        }
    }

    func add(url text: String, app: AppModel) async -> Bool {
        guard let client = app.client else { return false }
        guard let url = PullRequestURL.normalized(text) else {
            errorMessage = "Paste a full pull request URL, such as https://github.com/owner/repo/pull/12."
            return false
        }
        isAdding = true
        defer { isAdding = false }
        do {
            list.upsert(try await client.trackPullRequest(conversationID: conversationID, url: url))
            Haptics.success()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func refresh(_ link: PullRequestLink, app: AppModel) async {
        await run(link, app: app) { client in
            try await client.refreshPullRequest(conversationID: self.conversationID, id: link.id)
        }
    }

    func dismiss(_ link: PullRequestLink, app: AppModel) async {
        await run(link, app: app) { client in
            try await client.dismissPullRequest(conversationID: self.conversationID, id: link.id)
        }
    }

    func markReady(_ link: PullRequestLink, app: AppModel) async {
        await run(link, app: app) { client in
            self.list.upsert(try await client.markPullRequestReady(conversationID: self.conversationID, id: link.id))
        }
    }

    func merge(_ link: PullRequestLink, method: MergeMethod, headSha: String, app: AppModel) async {
        await run(link, app: app) { client in
            self.list.upsert(try await client.mergePullRequest(conversationID: self.conversationID, id: link.id, method: method, headSha: headSha))
        }
    }

    /// Runs one action, shows the host's refusal if there is one, and reads the list again.
    private func run(_ link: PullRequestLink, app: AppModel, _ work: (CommandCenterAPIClient) async throws -> Void) async {
        guard let client = app.client else { return }
        busyIDs.insert(link.id)
        do {
            try await work(client)
            Haptics.success()
        } catch {
            Haptics.warn()
            errorMessage = error.localizedDescription
        }
        busyIDs.remove(link.id)
        await load(app)
    }
}

private extension ChangeRequestTone {
    var color: Color {
        switch self {
        case .open: .green
        case .blocked, .closed: .red
        case .draft, .unknown: .secondary
        case .merged: .purple
        }
    }
}

private struct ToneChip: View {
    let tone: ChangeRequestTone

    var body: some View {
        Text(tone.title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tone.color.opacity(0.15), in: Capsule())
    }
}

// MARK: Strip above the composer

/// One line per pull request, nothing (and no space) until the chat has one.
struct PullRequestStrip: View {
    @Environment(AppModel.self) private var app
    let model: PullRequestsModel
    let onOpen: () -> Void

    var body: some View {
        let links = model.visible
        if !links.isEmpty {
            Button {
                Haptics.tap()
                onOpen()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(links.prefix(2)) { link in
                        line(link)
                    }
                    if links.count > 2 {
                        Text("+\(links.count - 2) more")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .accessibilityHint("Opens the pull request list.")
        }
    }

    private func line(_ link: PullRequestLink) -> some View {
        let snapshot = link.snapshot
        let ci = snapshot?.state == .open ? snapshot.map(PullRequestStatus.ciSummary) : nil
        return HStack(spacing: 8) {
            ToneChip(tone: PullRequestStatus.tone(of: snapshot))
            Text("\(link.numberLabel) \(snapshot?.title ?? "")")
                .font(.footnote)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let ci, let title = ci.title {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(ci.isFailure ? Color.red : .secondary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: List

/// The Pull requests list: add by URL, then one card per linked pull request.
struct PullRequestListView: View {
    @Environment(AppModel.self) private var app
    let model: PullRequestsModel

    @State private var url = ""
    @State private var chosen: Set<String>?
    @FocusState private var urlFocused: Bool

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("Paste a pull request URL", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .focused($urlFocused)
                        .onSubmit { Task { await add() } }
                    Button("Add") { Task { await add() } }
                        .buttonStyle(.bordered)
                        .disabled(model.isAdding || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if model.visible.isEmpty {
                Section {
                    if model.loaded {
                        ContentUnavailableView(
                            "No Pull Requests",
                            systemImage: "arrow.triangle.pull",
                            description: Text("None linked to this chat yet. One is added when the agent runs gh pr create, gh pr view or git push.")
                        )
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                let expanded = model.list.expandedIDs(chosen: chosen)
                ForEach(model.visible) { link in
                    PullRequestCard(
                        link: link,
                        model: model,
                        expanded: expanded.contains(link.id),
                        onToggle: {
                            var next = expanded
                            if next.contains(link.id) { next.remove(link.id) } else { next.insert(link.id) }
                            chosen = next
                        }
                    )
                }
            }
        }
        .refreshable { await model.load(app) }
        .task { await model.load(app) }
        .onChange(of: app.realtimeFeed(for: model.conversationID).sequence) { model.consume(app) }
        .alert("Pull request", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func add() async {
        guard await model.add(url: url, app: app) else { return }
        url = ""
        urlFocused = false
    }
}

/// The chat menu's Pull requests sheet.
struct PullRequestsSheet: View {
    let model: PullRequestsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PullRequestListView(model: model)
                .navigationTitle("Pull Requests")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

// MARK: Card

private enum PullRequestConfirmation: Identifiable {
    case ready
    case merge(MergeMethod, headSha: String)

    var id: String {
        switch self {
        case .ready: "ready"
        case let .merge(method, sha): "merge-\(method.rawValue)-\(sha)"
        }
    }
}

struct PullRequestCard: View {
    @Environment(AppModel.self) private var app
    let link: PullRequestLink
    let model: PullRequestsModel
    let expanded: Bool
    let onToggle: () -> Void

    @State private var confirmation: PullRequestConfirmation?

    private var snapshot: ChangeRequestSnapshot? { link.snapshot }
    private var busy: Bool { model.busyIDs.contains(link.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let failure = link.failure {
                HStack {
                    Text(failure.displayMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry", systemImage: "arrow.clockwise") { Task { await model.refresh(link, app: app) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(busy)
                }
            }
            if let snapshot, link.failure == nil {
                if expanded { details(snapshot) } else { summary(snapshot) }
            }
        }
        .padding(.vertical, 4)
        .alert(
            confirmationTitle,
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { pending in
            Button(pending.confirmLabel) { perform(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(message(for: pending))
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ToneChip(tone: PullRequestStatus.tone(of: snapshot))
            Button(action: onToggle) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                    Text(link.numberLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hides details." : "Shows details.")
            Menu {
                if let url = URL(string: link.url) {
                    Link(destination: url) { Label("Open on GitHub", systemImage: "safari") }
                }
                Button { UIPasteboard.general.string = link.url; Haptics.success() } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
                Button { Task { await model.refresh(link, app: app) } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                Button(role: .destructive) { Task { await model.dismiss(link, app: app) } } label: {
                    Label("Remove from This Chat", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
            }
            .accessibilityLabel("Pull request options")
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private func summary(_ snapshot: ChangeRequestSnapshot) -> some View {
        let ci = snapshot.state == .open ? PullRequestStatus.ciSummary(snapshot) : nil
        let flag = PullRequestStatus.flag(of: snapshot)
        return HStack(spacing: 10) {
            if let ci, let title = ci.title {
                Text(title).foregroundStyle(ci.isFailure ? Color.red : .secondary)
            }
            if let flag { Text(flag.title) }
            if snapshot.state != .open, let closedAt = snapshot.closedAt,
               let ago = PullRequestFormat.ago(closedAt, now: Date()) {
                Text("\(PullRequestStatus.tone(of: snapshot).title) · \(ago)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func details(_ snapshot: ChangeRequestSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Branch", "\(snapshot.headBranch) → \(snapshot.baseBranch)")
            if snapshot.state == .open {
                row("Checks", PullRequestStatus.checksRowValue(snapshot), tint: snapshot.checksRollup == .failure ? .red : nil)
                if !snapshot.checks.isEmpty { checksList(snapshot) }
                row(
                    "Review", PullRequestStatus.reviewRowValue(snapshot),
                    tint: snapshot.reviewDecision == .changesRequested ? .red : snapshot.reviewDecision == .approved ? .green : nil
                )
                row("Merge", PullRequestStatus.mergeabilityTitle(snapshot), tint: snapshot.mergeability == .conflicting ? .red : nil)
            }
            row("Changes", PullRequestFormat.changes(additions: snapshot.additions, deletions: snapshot.deletions))
            actions(snapshot)
        }
    }

    private func row(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.footnote)
                .foregroundStyle(tint ?? .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func checksList(_ snapshot: ChangeRequestSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(PullRequestStatus.sortedChecks(snapshot.checks).enumerated()), id: \.offset) { _, check in
                let suffix: String = check.state == .pending
                    ? " · running"
                    : PullRequestStatus.checkDuration(check).map { " · \(PullRequestFormat.duration($0))" } ?? ""
                let text = Text("\(check.name)\(suffix)")
                    .font(.caption)
                    .foregroundStyle(check.state == .failure ? Color.red : .secondary)
                if let urlString = check.url, let url = URL(string: urlString) {
                    Link(destination: url) { text }
                } else {
                    text
                }
            }
        }
        .padding(.leading, 72)
    }

    @ViewBuilder
    private func actions(_ snapshot: ChangeRequestSnapshot) -> some View {
        HStack {
            Spacer()
            if PullRequestStatus.canMarkReady(snapshot) {
                Button("Mark ready for review") { confirmation = .ready }
                    .buttonStyle(.bordered)
                    .disabled(busy)
            }
            if PullRequestStatus.canMerge(snapshot) {
                Menu {
                    ForEach(snapshot.mergeMethods, id: \.self) { method in
                        // The commit on screen now is the one the host is told to merge.
                        Button(method.title) { confirmation = .merge(method, headSha: snapshot.headSha) }
                    }
                } label: {
                    Label("Merge", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
        }
        .overlay(alignment: .leading) { if busy { ProgressView() } }
        .padding(.top, 4)
    }

    // MARK: Confirmation

    private var confirmationTitle: String {
        switch confirmation {
        case .ready: "Mark \(link.numberLabel) ready for review?"
        case .merge: snapshot.map { PullRequestStatus.mergeConfirmationTitle(number: link.numberLabel, snapshot: $0) } ?? "Merge?"
        case nil: ""
        }
    }

    private func message(for pending: PullRequestConfirmation) -> String {
        switch pending {
        case .ready: "The draft leaves draft state and reviewers are notified."
        case let .merge(method, _): PullRequestStatus.mergeConfirmationMessage(method: method)
        }
    }

    private func perform(_ pending: PullRequestConfirmation) {
        switch pending {
        case .ready:
            Task { await model.markReady(link, app: app) }
        case let .merge(method, headSha):
            Task { await model.merge(link, method: method, headSha: headSha, app: app) }
        }
    }
}

private extension PullRequestConfirmation {
    var confirmLabel: String {
        switch self {
        case .ready: "Mark Ready"
        case let .merge(method, _): method.title
        }
    }
}
