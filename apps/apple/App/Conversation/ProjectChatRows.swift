// Projects on the shared chat rows (`ChatItemRow`): the owner's messages in a
// tinted bubble, agent replies full width as native markdown, both drawn by the
// shared views in `App/Chat`. What only Projects has lives here as its own row
// kinds: thinking, plan, tools and terminal output fold into one-line rows that
// expand on tap; failures, retries, notices and a finished turn's fold.
import CommandCenterCore
import SwiftUI
import UIKit

/// Projects' controls on the shared rows: the long-press menus (Copy, Select
/// Text, Edit, Reply, Share, Ask Again, Branch), the action row under a
/// finished reply, swipe to reply, and the approval cards.
struct ProjectsChatSurface: ChatSurface {
    var actions: ChatActions?
    var confirmationCard: (PendingConfirmation) -> PendingDecisionCard

    var style: ChatSurfaceStyle { .projects }

    @ViewBuilder
    func activity(_ item: ChatItem) -> some View {
        switch item.kind {
        case let .projectActivity(message):
            ProjectActivityRow(message: message)
        case let .projectFold(fold):
            TurnFoldRow(fold: fold, surface: self)
        case .continueReceipt:
            ContinueReceiptRow()
        case let .projectConfirmation(confirmation):
            confirmationCard(confirmation)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func menu(for message: ChatMessage, id: String, selectText: @escaping () -> Void) -> some View {
        let selecting = Binding(get: { false }, set: { if $0 { selectText() } })
        let offered = ChatMessageMenu.actions(for: message, context: context(id))
        switch message.role {
        case .user:
            UserMenuItems(
                raw: rawMessage(message) ?? message.rawText, messageID: id, createdAt: message.atMs ?? 0,
                offered: offered, selecting: selecting
            )
        case .assistant:
            ReplyMenuItems(text: message.copyText, messageID: id, offered: offered, selecting: selecting)
        case .system:
            EmptyView()
        }
    }

    @ViewBuilder
    func footer(for message: ChatMessage, id: String) -> some View {
        if message.role == .assistant, !message.streaming, let turnReply = message.turnReply, !turnReply.isEmpty {
            ReplyActionRow(
                text: turnReply,
                canAskAgain: ChatMessageMenu.actions(for: message, context: context(id)).contains(.askAgain),
                messageID: id
            )
        }
    }

    /// What this chat allows at a message: no actions at all without a chat
    /// screen behind the rows; Ask Again and Branch wait while it works.
    private func context(_ id: String) -> ChatActionContext {
        guard let actions else { return ChatActionContext(canControl: false) }
        return ChatActionContext(
            canControl: true,
            isBusy: actions.isBusy,
            isTeamChat: actions.isTeamChat,
            canBranch: actions.canBranch(id),
            canEditInBranch: actions.canEditInBranch(id)
        )
    }

    func reactions(for message: ChatMessage, id: String) -> ChatReactionControls? { nil }

    /// Swipe a user message or a reply to quote it; not thinking, tools or output.
    func swipeReply(for message: ChatMessage, id: String) -> (() -> Void)? {
        let text: String
        switch message.role {
        case .user: text = message.text
        case .assistant: text = message.rawText
        case .system: return nil
        }
        return { actions?.reply(text, id) }
    }

    func quoteAuthor(_ quote: ChatQuote) -> String? { nil }

    /// The message as sent, with its file list, for Edit.
    private func rawMessage(_ message: ChatMessage) -> String? {
        guard case let .project(source) = message.origin, case let .text(_, text) = source.presentation else { return nil }
        return text
    }
}

/// A Projects row that is not a message: thinking, plan, tools, status,
/// notices, terminal output, failures and retries.
struct ProjectActivityRow: View {
    let message: Message

    var body: some View {
        switch message.presentation {
        case let .failure(failure):
            FailureRow(failure: failure)
        case let .retry(retry):
            RetryRow(retry: retry)
        case .text:
            // Messages are `ChatItem.Kind.message`; never drawn here.
            EmptyView()
        case let .thinking(thought):
            ThinkingRow(thought: thought)
        case let .plan(entries):
            PlanCard(entries: entries)
        case let .tool(tool):
            ToolRow(tool: tool)
        case let .toolGroup(tools):
            ToolGroupRow(tools: tools)
        case let .agentStatus(status):
            AgentStatusRow(status: status)
        case let .notice(notice):
            NoticeRow(notice: notice)
        case let .terminal(terminal):
            TerminalRow(terminal: terminal)
        case let .unknown(type, detail):
            DisclosureRow(
                symbol: "ellipsis.curlybraces",
                title: "\(type.replacingOccurrences(of: "_", with: " ").capitalized) activity"
            ) {
                MonospacedDetail(text: detail)
            }
        }
    }
}

/// A compact, one-line summary that expands to its details.
struct DisclosureRow<Detail: View>: View {
    let symbol: String
    var symbolColor: Color = .secondary
    var running = false
    let title: String
    var subtitle: String?
    var initiallyExpanded = false
    var titleLineLimit = 1
    @ViewBuilder let detail: () -> Detail

    @State private var expanded: Bool?

    var body: some View {
        let isExpanded = expanded ?? initiallyExpanded
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Haptics.select()
                withAnimation(.snappy(duration: 0.25)) { expanded = !isExpanded }
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if running {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: symbol)
                                .foregroundStyle(symbolColor)
                        }
                    }
                    .frame(width: 18)
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(titleLineLimit)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                detail()
                    .padding(.leading, 26)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct MonospacedDetail: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: true)
                .padding(10)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: 320)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ThinkingRow: View {
    let thought: ThoughtPresentation

    var body: some View {
        DisclosureRow(
            symbol: "brain",
            running: !thought.isComplete,
            title: summary
        ) {
            if !thought.text.isEmpty {
                Text(thought.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summary: String {
        guard thought.isComplete else { return thought.subject.isEmpty ? "Thinking…" : thought.subject }
        guard let duration = thought.durationMilliseconds else { return "Thought" }
        let seconds = Int(duration / 1_000)
        return "Thought for " + (seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s")
    }
}

private struct PlanCard: View {
    let entries: [PlanEntryPresentation]

    var body: some View {
        DisclosureRow(
            symbol: "checklist",
            symbolColor: Brand.accent,
            title: "Plan",
            subtitle: "\(entries.filter { $0.status == "completed" }.count) of \(entries.count) done",
            initiallyExpanded: true
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: icon(entry.status))
                            .foregroundStyle(entry.status == "completed" ? .green : entry.status == "in_progress" ? Brand.accent : .secondary)
                        Text(entry.text)
                            .font(.subheadline)
                            .foregroundStyle(entry.status == "in_progress" ? .primary : .secondary)
                            .strikethrough(entry.status == "completed", color: .secondary)
                    }
                }
            }
        }
    }

    private func icon(_ status: String) -> String {
        switch status {
        case "completed": "checkmark.circle.fill"
        case "in_progress": "circle.dotted.circle"
        default: "circle"
        }
    }
}

struct ToolRow: View {
    let tool: ToolPresentation

    var body: some View {
        DisclosureRow(
            symbol: tool.isFailure ? "xmark.circle.fill" : "checkmark.circle",
            symbolColor: tool.isFailure ? .red : .secondary,
            running: tool.isRunning,
            title: ProductBranding.display(tool.name),
            subtitle: tool.detail == tool.name ? nil : tool.detail
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if let input = tool.input, !input.isEmpty {
                    labeled("Input", input)
                }
                if let output = tool.output, !output.isEmpty {
                    labeled(tool.isFailure ? "Error" : "Output", output)
                }
                if (tool.input ?? "").isEmpty, (tool.output ?? "").isEmpty {
                    Text("No details").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func labeled(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            MonospacedDetail(text: value)
        }
    }
}

private struct ToolGroupRow: View {
    let tools: [ToolPresentation]

    var body: some View {
        DisclosureRow(
            symbol: tools.contains(where: \.isFailure) ? "exclamationmark.triangle" : "wrench.and.screwdriver",
            symbolColor: tools.contains(where: \.isFailure) ? .orange : .secondary,
            running: tools.contains(where: \.isRunning),
            title: tools.count == 1 ? ProductBranding.display(tools[0].name) : "\(tools.count) tool actions",
            subtitle: tools.count == 1 ? tools[0].detail : nil
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(tools) { tool in
                    ToolRow(tool: tool)
                }
            }
        }
    }
}

private struct AgentStatusRow: View {
    let status: AgentStatusPresentation

    var body: some View {
        Label {
            Text("\(ProductBranding.display(status.agent)) is \(AgentStatusText.label(status.status))")
        } icon: {
            Image(systemName: AgentStatusText.symbol(status.status))
                .foregroundStyle(AgentStatusText.isProblem(status.status) ? .red : .secondary)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct NoticeRow: View {
    let notice: NoticePresentation

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(ProductBranding.display(notice.title))
                    .font(.subheadline.weight(.medium))
                if let detail = notice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private var color: Color {
        switch notice.kind {
        case .information: .secondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }

    private var icon: String {
        switch notice.kind {
        case .information: "info.circle"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

private struct TerminalRow: View {
    let terminal: TerminalPresentation

    var body: some View {
        DisclosureRow(
            symbol: "terminal",
            symbolColor: terminal.exitCode.map { $0 == 0 ? Color.secondary : Color.red } ?? .secondary,
            running: terminal.isRunning,
            title: terminal.command,
            subtitle: terminal.exitCode.map { $0 == 0 ? nil : "exit \($0)" } ?? nil
        ) {
            MonospacedDetail(text: terminal.output.isEmpty ? "No output" : terminal.output)
        }
    }
}

/// One specific sentence for a failed or truncated turn (D4). An auth failure carries no raw text.
private struct FailureRow: View {
    let failure: FailurePresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: failure.isWarning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(failure.isWarning ? Color.orange : Color.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure.title)
                        .font(.subheadline.weight(.medium))
                    if let body = failure.body {
                        Text(body)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if failure.isContinuable, !failure.isWarning {
                        Text("Tap Continue below the transcript to let the agent try again.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let code = failure.code, failure.isWarning {
                    Text(code)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            if let detail = failure.detail, !detail.isEmpty {
                DisclosureRow(symbol: "wrench.and.screwdriver", title: "Technical details") {
                    MonospacedDetail(text: [failure.code.map { "Error code: \($0)" }, detail].compactMap { $0 }.joined(separator: "\n"))
                }
            } else if let code = failure.code, !failure.isWarning {
                Text("Error code: \(code)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
    }
}

/// "Retrying (2/5) · 8s", Codex's own reconnect progress.
private struct RetryRow: View {
    let retry: RetryPresentation

    var body: some View {
        Label(retry.label, systemImage: "arrow.clockwise")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .accessibilityElement(children: .combine)
    }
}

/// Stands in for the "continue" request. Not a user bubble.
private struct ContinueReceiptRow: View {
    var body: some View {
        Text(FailureKinds.continueReceiptText)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }
}

/// A finished turn's work behind one line, e.g. "Edited files, Ran commands · Completed in 1m3s".
struct TurnFoldRow: View {
    let fold: TurnFold
    let surface: ProjectsChatSurface

    @Environment(\.hostWorkspace) private var workspace

    var body: some View {
        DisclosureRow(symbol: "list.bullet.indent", title: fold.header, titleLineLimit: 2) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(fold.items) { message in
                    ChatItemRow(item: ChatItems.project(message, workspace: workspace), surface: surface)
                }
            }
        }
        .accessibilityIdentifier("conversation.turnFold")
    }
}
