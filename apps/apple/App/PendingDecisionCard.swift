import CommandCenterCore
import SwiftUI

struct PendingDecisionCard: View {
    let client: CommandCenterAPIClient?
    let conversationID: String
    let confirmation: PendingConfirmation
    var source: ConversationSummary? = nil
    /// The plan Claude submitted with this request (ExitPlanMode), when the transcript has it.
    var planText: String?
    let onResolved: () async -> Void

    var body: some View {
        if let questions = confirmation.questions, !questions.isEmpty {
            StructuredQuestionCard(
                client: client,
                conversationID: conversationID,
                requestID: confirmation.callID,
                questions: questions,
                onResolved: onResolved
            )
        } else if let planText {
            // One Approve button only when the list has a single plain allow; otherwise every
            // option is shown under its own label (see ApprovalOptions.planChoices).
            let choices = ApprovalOptions.planChoices(confirmation.options)
            PlanReviewCard(
                client: client,
                conversationID: conversationID,
                confirmation: confirmation,
                plan: planText,
                choices: choices.map { (approve: $0.approve, requestChanges: $0.requestChanges) },
                onResolved: onResolved
            )
        } else {
            ToolApprovalCard(
                client: client,
                conversationID: conversationID,
                confirmation: confirmation,
                source: source,
                onResolved: onResolved
            )
        }
    }
}

private struct ToolApprovalCard: View {
    let client: CommandCenterAPIClient?
    let conversationID: String
    let confirmation: PendingConfirmation
    let source: ConversationSummary?
    let onResolved: () async -> Void

    @State private var lock = AnswerLock()
    @State private var errorMessage: String?
    @State private var pendingFullAccess: ConfirmationOption?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Label("Approval needed", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                Spacer()
                if let source {
                    AgentMark(icon: source.agentIcon, size: 19)
                    Text(source.agentIcon?.displayName ?? ProductBranding.display(source.agentBackend))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            Text(confirmation.title ?? "Review this action")
                .font(.headline.weight(.bold))
            if let commandType = confirmation.commandType, !commandType.isEmpty {
                Text(commandType)
                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                    .textSelection(.enabled).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            if !confirmation.description.isEmpty && confirmation.description != confirmation.title {
                Text(confirmation.description)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let branch = source?.extra?.worktree?.branch, !branch.isEmpty {
                Label(branch, systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if lock.isDone {
                Label("Response sent", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                let options = ApprovalOptions.ordered(confirmation.options)
                if options.count == 2, let pair = ApprovalOptions.planChoices(options) {
                    HStack(spacing: 10) {
                        optionButton(pair.requestChanges)
                        optionButton(pair.approve)
                    }
                } else {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        optionButton(option)
                    }
                }
            }
        }
        .padding(source == nil ? 14 : 0)
        .overlay { if source == nil { RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.3)) } }
        .fullAccessConfirmation($pendingFullAccess) { respond(with: $0) }
    }

    private func choose(_ option: ConfirmationOption) {
        if ApprovalOptions.requiresFullAccessConfirmation(option) {
            pendingFullAccess = option
        } else {
            respond(with: option)
        }
    }

    private func respond(with option: ConfirmationOption) {
        // The lock closes synchronously, so a second tap before the request returns does nothing.
        guard let client, lock.begin() else { return }
        errorMessage = nil
        Task {
            do {
                let value = option.value
                try await client.confirm(
                    conversationID: conversationID,
                    confirmation: confirmation,
                    value: value,
                    alwaysAllow: value == .string("proceed_always")
                )
                lock.succeeded()
                await onResolved()
            } catch {
                lock.failed()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func optionButton(_ option: ConfirmationOption) -> some View {
        let primary = ApprovalOptions.isDefaultAction(option)
        return Button {
            choose(option)
        } label: {
            HStack(spacing: 5) {
                if primary { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(option.label).font(.subheadline.weight(.semibold))
                if lock.isBusy { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(primary ? Color(.systemBackground) : Color.primary)
            .background(primary ? Color.primary : Color(.systemBackground), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.14)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .disabled(!lock.canAnswer)
    }
}

/// Claude's ExitPlanMode: a two-line summary, the full plan in a sheet, Approve or Request changes.
private struct PlanReviewCard: View {
    let client: CommandCenterAPIClient?
    let conversationID: String
    let confirmation: PendingConfirmation
    let plan: String
    /// Set only when the options are exactly one plain allow-once and one reject.
    let choices: (approve: ConfirmationOption, requestChanges: ConfirmationOption)?
    let onResolved: () async -> Void

    @State private var lock = AnswerLock()
    @State private var errorMessage: String?
    @State private var viewingPlan = false
    @State private var pendingFullAccess: ConfirmationOption?

    var body: some View {
        let summary = PlanReview.summarize(plan)
        VStack(alignment: .leading, spacing: 12) {
            Label("Plan ready for review", systemImage: "list.bullet.clipboard")
                .font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                if !summary.title.isEmpty {
                    Text(summary.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }
                if !summary.description.isEmpty {
                    Text(summary.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Button("View full plan", systemImage: "doc.text") { viewingPlan = true }
                .font(.subheadline)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if lock.isDone {
                Label("Response sent", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if let choices {
                    HStack(spacing: 10) {
                        Button("Request changes") { respond(with: choices.requestChanges) }
                            .buttonStyle(.glass)
                            .disabled(!lock.canAnswer)
                        Button { respond(with: choices.approve) } label: {
                            HStack(spacing: 6) {
                                Text("Approve")
                                if lock.isBusy { ProgressView().controlSize(.small) }
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(!lock.canAnswer)
                    }
                } else {
                    // Each option under its own label; mode-changing ones last.
                    ForEach(Array(ApprovalOptions.ordered(confirmation.options).enumerated()), id: \.offset) { _, option in
                        Button {
                            if ApprovalOptions.requiresFullAccessConfirmation(option) {
                                pendingFullAccess = option
                            } else {
                                respond(with: option)
                            }
                        } label: {
                            HStack {
                                Text(option.label)
                                Spacer()
                                if lock.isBusy { ProgressView().controlSize(.small) }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(!lock.canAnswer)
                    }
                }
            }
        }
        .decisionCardStyle()
        .fullAccessConfirmation($pendingFullAccess) { respond(with: $0) }
        .sheet(isPresented: $viewingPlan) {
            NavigationStack {
                ScrollView {
                    MarkdownView(plan)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modifier(InAppLinks(allowsHostFiles: false))
                .navigationTitle(summary.title.isEmpty ? "Plan" : summary.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { viewingPlan = false }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private func respond(with option: ConfirmationOption) {
        guard let client, lock.begin() else { return }
        errorMessage = nil
        Task {
            do {
                try await client.confirm(
                    conversationID: conversationID,
                    confirmation: confirmation,
                    value: option.value,
                    alwaysAllow: false
                )
                lock.succeeded()
                await onResolved()
            } catch {
                lock.failed()
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// One question at a time with Back, Next and Skip. One Submit answers every question. Recommended
/// options start selected, and drafts survive an app relaunch.
private struct StructuredQuestionCard: View {
    let client: CommandCenterAPIClient?
    let conversationID: String
    let requestID: String
    let questions: [AskQuestion]
    let onResolved: () async -> Void

    @State private var pager: QuestionPager
    @State private var lock = AnswerLock()
    @State private var errorMessage: String?
    @State private var sent: String?
    private let store = QuestionDraftStore()
    private let draftKey: String

    init(
        client: CommandCenterAPIClient?,
        conversationID: String,
        requestID: String,
        questions: [AskQuestion],
        onResolved: @escaping () async -> Void
    ) {
        self.client = client
        self.conversationID = conversationID
        self.requestID = requestID
        self.questions = questions
        self.onResolved = onResolved
        let key = QuestionDraftStore.key(conversationID: conversationID, requestID: requestID)
        draftKey = key
        _pager = State(
            initialValue: QuestionPager(
                questions: questions,
                restored: QuestionDraftStore().load(key: key, questionCount: questions.count)
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Claude needs your input", systemImage: "questionmark.bubble.fill")
                .font(.headline)

            if let sent {
                Label(sent, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ForEach(Array(pager.replySummary.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.question).font(.footnote).foregroundStyle(.secondary)
                        Text(item.answers.isEmpty ? "Skipped" : item.answers.joined(separator: ", "))
                            .font(.subheadline)
                    }
                }
            } else {
                questionBody
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                actions
            }
        }
        .decisionCardStyle()
        .onChange(of: pager.progress) {
            if sent == nil { store.save(key: draftKey, progress: pager.progress) }
        }
    }

    private var questionBody: some View {
        let question = pager.current
        let multi = question.multiSelect
        return VStack(alignment: .leading, spacing: 9) {
            if let label = pager.pagerLabel {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if let header = question.header, !header.isEmpty, header != question.question {
                Text(header.uppercased())
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            Text(question.question)
                .font(.subheadline.weight(.semibold))
            ForEach(question.options) { option in
                let display = QuestionFlow.parseRecommendedLabel(option.label)
                let selected = pager.currentDraft.selected.contains(option.label)
                Button {
                    Haptics.select()
                    pager.choose(option.label)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: multi
                            ? (selected ? "checkmark.square.fill" : "square")
                            : (selected ? "checkmark.circle.fill" : "circle"))
                            .foregroundStyle(selected ? Brand.accent : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(display.label)
                                if display.recommended {
                                    Text("Recommended")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Brand.accent.opacity(0.16), in: Capsule())
                                        .foregroundStyle(Brand.accent)
                                }
                            }
                            if let description = option.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!lock.canAnswer)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            TextField("Other answer", text: Binding(get: { pager.currentDraft.custom }, set: { pager.setCustom($0) }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .disabled(!lock.canAnswer)
        }
    }

    private var actions: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 8) {
                if !pager.isFirst {
                    Button("Back") { pager.back() }
                        .buttonStyle(.glass)
                }
                Button("Skip") { pager.skip() }
                    .buttonStyle(.glass)
                Spacer(minLength: 0)
                if pager.isLast {
                    Button { submit() } label: {
                        HStack(spacing: 6) {
                            Text("Submit")
                            if lock.isBusy { ProgressView().controlSize(.small) }
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!pager.allAnswered)
                } else {
                    Button("Next") { pager.next() }
                        .buttonStyle(.glassProminent)
                        .disabled(!pager.canGoNext)
                }
            }
            // Declining is a separate, quieter action under the row.
            Button("Decline", role: .destructive) { decline() }
                .font(.footnote)
        }
        .disabled(!lock.canAnswer)
    }

    private func submit() {
        guard let client, pager.allAnswered, lock.begin() else { return }
        errorMessage = nil
        let answers = pager.answers
        Task {
            do {
                try await client.answerQuestions(conversationID: conversationID, requestID: requestID, answers: answers)
                lock.succeeded()
                store.clear(key: draftKey)
                sent = "Answers sent"
                await onResolved()
            } catch {
                lock.failed()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func decline() {
        guard let client, lock.begin() else { return }
        errorMessage = nil
        Task {
            do {
                try await client.declineQuestions(conversationID: conversationID, requestID: requestID)
                lock.succeeded()
                store.clear(key: draftKey)
                sent = "Declined"
                await onResolved()
            } catch {
                lock.failed()
                errorMessage = error.localizedDescription
            }
        }
    }
}

private extension View {
    /// The app's full-access confirmation, shown before a bypass-style option is sent.
    func fullAccessConfirmation(_ pending: Binding<ConfirmationOption?>, confirm: @escaping (ConfirmationOption) -> Void) -> some View {
        alert(
            FullAccessModes.alertTitle,
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } })
        ) {
            Button(FullAccessModes.cancelLabel, role: .cancel) { pending.wrappedValue = nil }
            Button(FullAccessModes.confirmLabel, role: .destructive) {
                if let option = pending.wrappedValue { confirm(option) }
                pending.wrappedValue = nil
            }
        } message: {
            Text(FullAccessModes.alertMessage)
        }
    }

    func decisionCardStyle() -> some View {
        padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
            }
    }
}
