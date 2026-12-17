// Ported from DeepSeek Harness (MIT, (c) 2026 DeepSeek) packages/client/ui-goal GoalBar.tsx
// (commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159) via Uriel web port
// apps/aionui/packages/desktop/src/renderer/components/chat/GoalBar/index.tsx.
// The goal docked above the composer: phase, objective, round counter, and
// pause / resume / edit / clear. Errors stay inline in the bar.
import CommandCenterCore
import SwiftUI

struct GoalBarView: View {
    let goal: GoalView?
    /// Each action returns an error message, or nil on success.
    let onEdit: (String) async -> String?
    let onPause: () async -> String?
    let onResume: () async -> String?
    let onClear: () async -> String?

    @State private var editing = false
    @State private var draft = ""
    @State private var pending = false
    @State private var actionError: String?
    @State private var clearedGoalID: String?

    var body: some View {
        Group {
            if let goal, let state = GoalBarState(goal: goal, clearedGoalID: clearedGoalID) {
                VStack(alignment: .leading, spacing: 6) {
                    if editing { editor(goal) } else { summary(goal, state) }
                    if let actionError {
                        Label(actionError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("goal.error")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityIdentifier("goal.bar")
            }
        }
        // A new goal invalidates local edit state: a draft must never be saved over another goal.
        .onChange(of: goal?.id) {
            editing = false
            actionError = nil
            clearedGoalID = nil
        }
    }

    private func summary(_ goal: GoalView, _ state: GoalBarState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "target").foregroundStyle(.secondary)
                Text(state.phaseLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(goal.phase == .blocked ? Color.orange : Color.primary)
                Spacer(minLength: 4)
                Text("Round \(state.rounds)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if pending { ProgressView().controlSize(.small) }
                if state.showsPause { iconButton("Pause goal", "pause.fill") { await run(onPause) } }
                if state.showsResume { iconButton("Resume goal", "play.fill") { await run(onResume) } }
                iconButton("Edit goal", "pencil") {
                    draft = goal.objective
                    actionError = nil
                    editing = true
                }
                iconButton("Clear goal", "trash") {
                    if await run(onClear) { clearedGoalID = goal.id }
                }
            }
            Text(state.objective)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            if let blocked = state.blockedMessage {
                Text(blocked).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func editor(_ goal: GoalView) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Goal objective", text: $draft, axis: .vertical)
                .lineLimit(1 ... 6)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("goal.editField")
            HStack {
                Button("Cancel") { editing = false; actionError = nil }
                    .disabled(pending)
                Spacer()
                Button("Save") {
                    Task { if await run({ await onEdit(draft.trimmingCharacters(in: .whitespacesAndNewlines)) }) { editing = false } }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.subheadline)
        }
    }

    private func iconButton(_ label: String, _ symbol: String, _ action: @escaping () async -> Void) -> some View {
        Button {
            Haptics.tap()
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.subheadline)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pending)
        .accessibilityLabel(label)
    }

    /// One action at a time; rapid taps cannot submit the same compare-and-set twice.
    @discardableResult
    private func run(_ action: () async -> String?) async -> Bool {
        guard !pending else { return false }
        pending = true
        actionError = nil
        defer { pending = false }
        if let failure = await action() {
            Haptics.warn()
            actionError = failure
            return false
        }
        return true
    }
}

/// `/` suggestions above the composer: the agent's own commands, then Uriel's,
/// then skills. Selecting one inserts `/name ` so an argument can be typed.
struct SlashSuggestionsView: View {
    let items: [SlashCommandItem]
    let onSelect: (SlashCommandItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                Button {
                    Haptics.select()
                    onSelect(item)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("/\(item.name)").font(.subheadline.weight(.semibold))
                        Text(item.hint ?? item.description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.id != items.last?.id { Divider().padding(.leading, 12) }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("composer.slashSuggestions")
    }
}

/// The result of a typed command (`/goal status`, `/permission plan`), shown above
/// the composer until dismissed or the next command.
struct CommandNoteView: View {
    let text: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(isError ? Color.orange : Color.secondary)
            Text(text)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("composer.commandNote")
    }
}
