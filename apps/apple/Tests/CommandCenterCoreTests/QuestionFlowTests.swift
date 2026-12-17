import Foundation
import Testing
@testable import CommandCenterCore

private func questions(_ json: String) throws -> [AskQuestion] {
    try JSONDecoder().decode([AskQuestion].self, from: Data(json.utf8))
}

private let twoQuestions = #"[{"header":"Target","question":"Which app?","multi_select":false,"options":[{"label":"iOS (Recommended)"},{"label":"Web"}]},{"question":"Which checks?","multi_select":true,"options":[{"label":"Lint (Recommended)"},{"label":"Tests（推荐）"},{"label":"Docs"}]}]"#

@Test func recommendedLabelsAreSplitAndPreselected() throws {
    #expect(QuestionFlow.parseRecommendedLabel("iOS (Recommended)") == .init(label: "iOS", recommended: true))
    #expect(QuestionFlow.parseRecommendedLabel("Docs（推荐）  ") == .init(label: "Docs", recommended: true))
    #expect(QuestionFlow.parseRecommendedLabel("Use (recommended) mode") == .init(label: "Use (recommended) mode", recommended: false))
    #expect(QuestionFlow.parseRecommendedLabel("Plain") == .init(label: "Plain", recommended: false))

    let qs = try questions(twoQuestions)
    #expect(QuestionFlow.recommendedOptions(qs[0]) == ["iOS (Recommended)"])
    #expect(QuestionFlow.recommendedOptions(qs[1]) == ["Lint (Recommended)", "Tests（推荐）"])
    // Single-select only preselects a recommended FIRST option.
    let later = try questions(#"[{"question":"Q","options":[{"label":"A"},{"label":"B (Recommended)"}]}]"#)
    #expect(QuestionFlow.recommendedOptions(later[0]).isEmpty)
}

@Test func pagerWalksOneQuestionAtATimeAndSubmitsEveryAnswer() throws {
    var pager = QuestionPager(questions: try questions(twoQuestions))
    #expect(pager.pagerLabel == "Question 1 of 2")
    #expect(pager.currentDraft.selected == ["iOS (Recommended)"])
    #expect(pager.canGoNext)
    #expect(pager.allAnswered)  // both questions have a recommended option preselected

    pager.choose("Web")
    #expect(pager.currentDraft.selected == ["Web"])
    pager.next()
    #expect(pager.isLast)
    pager.choose("Docs")  // toggles on beside the recommended picks
    #expect(pager.currentDraft.selected == ["Lint (Recommended)", "Tests（推荐）", "Docs"])
    pager.choose("Lint (Recommended)")  // toggles off
    #expect(pager.currentDraft.selected == ["Tests（推荐）", "Docs"])
    #expect(pager.answers == [
        AskQuestionAnswer(question: "Which app?", labels: ["Web"]),
        AskQuestionAnswer(question: "Which checks?", labels: ["Tests（推荐）", "Docs"]),
    ])
    #expect(pager.replySummary[1].answers == ["Tests", "Docs"])
    pager.back()
    #expect(pager.isFirst)
}

@Test func skipSendsAnEmptyAnswerAndLastQuestionStaysPut() throws {
    var pager = QuestionPager(questions: try questions(twoQuestions))
    pager.skip()
    #expect(pager.index == 1)
    pager.skip()
    #expect(pager.index == 1)
    #expect(pager.allAnswered)
    #expect(pager.answers.map(\.labels) == [[], []])
}

@Test func unansweredQuestionBlocksSubmitUntilAnsweredOrSkipped() throws {
    var pager = QuestionPager(questions: try questions(#"[{"question":"A?","options":[{"label":"x"}]},{"question":"B?","options":[{"label":"y"}]}]"#))
    #expect(!pager.allAnswered)
    #expect(!pager.canGoNext)
    pager.next()  // refused: nothing chosen
    #expect(pager.index == 0)
    pager.choose("x")
    pager.next()
    #expect(!pager.allAnswered)
    pager.setCustom("  my own  ")
    #expect(pager.allAnswered)
    #expect(pager.answers[1].labels == ["my own"])
}

@Test func customTextReplacesASingleSelectPickButAddsToMultiSelect() throws {
    var pager = QuestionPager(questions: try questions(twoQuestions))
    pager.setCustom("something else")
    #expect(pager.currentDraft.selected.isEmpty)
    #expect(pager.answers[0].labels == ["something else"])
    pager.setCustom("   ")  // blank text is not an answer
    #expect(pager.answers[0].labels.isEmpty)
    #expect(!pager.currentDraft.isAnswered)

    pager.skip()  // move to the multi-select question
    pager.setCustom("extra")
    #expect(pager.answers[1].labels == ["Lint (Recommended)", "Tests（推荐）", "extra"])
}

@Test func draftsSurviveARelaunchAndStaleDraftsAreIgnored() throws {
    let suite = "uriel.tests.drafts.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = QuestionDraftStore(defaults: defaults)
    let key = QuestionDraftStore.key(conversationID: "c1", requestID: "r1")
    let qs = try questions(twoQuestions)

    var pager = QuestionPager(questions: qs)
    pager.choose("Web")
    pager.next()
    pager.setCustom("typed so far")
    store.save(key: key, progress: pager.progress)

    // A new store over the same defaults is a relaunch.
    let restored = QuestionPager(questions: qs, restored: QuestionDraftStore(defaults: defaults).load(key: key, questionCount: 2))
    #expect(restored.index == 1)
    #expect(restored.drafts[0].selected == ["Web"])
    #expect(restored.currentDraft.custom == "typed so far")

    // A different batch size (the host asked something else) does not restore.
    #expect(store.load(key: key, questionCount: 3) == nil)
    // Another request is independent.
    #expect(store.load(key: QuestionDraftStore.key(conversationID: "c1", requestID: "r2"), questionCount: 2) == nil)

    store.clear(key: key)
    #expect(store.load(key: key, questionCount: 2) == nil)
    #expect(defaults.data(forKey: QuestionDraftStore.storageKey) == nil)
}

@Test func expiredAndCorruptDraftsAreDropped() throws {
    let suite = "uriel.tests.drafts.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = QuestionDraftStore(defaults: defaults)
    let progress = QuestionDraftProgress(index: 0, drafts: [QuestionDraftAnswer(selected: ["a"])])
    let old = Date(timeIntervalSince1970: 1_000_000)
    store.save(key: "old:1", progress: progress, now: old)
    store.save(key: "new:1", progress: progress, now: old.addingTimeInterval(15 * 24 * 3_600))
    #expect(store.load(key: "old:1", questionCount: 1) == nil)
    #expect(store.load(key: "new:1", questionCount: 1) == progress)

    defaults.set(Data("not json".utf8), forKey: QuestionDraftStore.storageKey)
    #expect(store.load(key: "new:1", questionCount: 1) == nil)
    store.save(key: "after:1", progress: progress)  // recovers from corruption
    #expect(store.load(key: "after:1", questionCount: 1) == progress)
}

@Test func planSummaryTakesTitleAndFirstParagraph() {
    let plan = "\n# **Refactor** the [router](http://x)\n\nWe split `routes.rs`\nand add tests.\n\n- step one\n"
    let summary = PlanReview.summarize(plan)
    #expect(summary.title == "Refactor the router")
    #expect(summary.description == "We split routes.rs and add tests.")
    #expect(PlanReview.summarize("   \n ") == ("", ""))
    #expect(PlanReview.summarize("Only a title").description == "")
}

@Test func submittedPlanComesFromRawInputOrNothing() throws {
    #expect(PlanReview.extractSubmittedPlan(rawInput: .object(["plan": .string("# Do it")])) == "# Do it")
    #expect(PlanReview.extractSubmittedPlan(rawInput: .object(["plan": .string("  ")])) == nil)
    #expect(PlanReview.extractSubmittedPlan(rawInput: .object(["plan": .number(3)])) == nil)
    #expect(PlanReview.extractSubmittedPlan(rawInput: .string("plan")) == nil)
    #expect(PlanReview.extractSubmittedPlan(rawInput: nil) == nil)

    let permission = try JSONDecoder().decode(Message.self, from: Data(##"{"id":"m1","conversation_id":"c1","type":"acp_permission","content":{"tool_call":{"tool_call_id":"call-9","title":"ExitPlanMode","raw_input":{"plan":"# Ship it\n\nDetails"}},"options":[]},"position":"center","status":"work","hidden":false,"created_at":3}"##.utf8))
    #expect(PlanReview.submittedPlan(forCallID: "call-9", in: [permission]) == "# Ship it\n\nDetails")
    #expect(PlanReview.submittedPlan(forCallID: "other", in: [permission]) == nil)
}

private func option(_ label: String, _ value: String) -> ConfirmationOption {
    try! JSONDecoder().decode(ConfirmationOption.self, from: Data(#"{"label":"\#(label)","value":"\#(value)"}"#.utf8))
}

@Test func alwaysAllowIsNeverFirstNorTheDefaultAction() {
    let options = [option("Always allow", "allow_always"), option("Deny", "reject"), option("Allow once", "allow")]
    let ordered = ApprovalOptions.ordered(options)
    #expect(ordered.map(\.label) == ["Allow once", "Deny", "Always allow"])
    #expect(ApprovalOptions.isDefaultAction(ordered[0]))
    #expect(!ApprovalOptions.isDefaultAction(option("Always allow", "proceed_always")))
    #expect(!ApprovalOptions.isDefaultAction(option("Deny", "cancel")))
    // Unknown values are judged by their label.
    #expect(ApprovalOptions.intent(of: option("Always allow for this session", "opt-7")) == .allowAlways)
    #expect(ApprovalOptions.intent(of: option("Something odd", "opt-8")) == .neutral)
}

@Test func planChoicesNeedBothAnApproveAndARejectOption() {
    let both = [option("Approve", "allow"), option("Keep planning", "reject")]
    #expect(ApprovalOptions.planChoices(both)?.approve.label == "Approve")
    #expect(ApprovalOptions.planChoices(both)?.requestChanges.label == "Keep planning")
    #expect(ApprovalOptions.planChoices([option("Approve", "allow")]) == nil)
    #expect(ApprovalOptions.planChoices([option("Always", "allow_always"), option("No", "reject")]) == nil)
}

@Test func modeChangingOptionsAreNeverAllowOnce() {
    let cases: [(String, String)] = [
        ("Yes, and bypass permissions", "bypassPermissions"),
        ("Yes, and auto-accept edits", "acceptEdits"),
        ("Yes, and bypass permissions", "opt-1"),
        ("Yes, and auto-accept edits", "opt-2"),
        ("Yes, and don't ask again", "dontAsk"),
        ("Yes, use auto mode", "auto"),
        ("Yes, accept edits", "x"),
        ("Yes, with full access", "y"),
    ]
    for (label, value) in cases {
        #expect(ApprovalOptions.intent(of: option(label, value)) == .allowWithModeChange, "\(label) / \(value)")
        #expect(!ApprovalOptions.isDefaultAction(option(label, value)))
    }
    #expect(ApprovalOptions.requiresFullAccessConfirmation(option("Yes, and bypass permissions", "bypassPermissions")))
    #expect(ApprovalOptions.requiresFullAccessConfirmation(option("Yes, use auto mode", "auto")))
    #expect(!ApprovalOptions.requiresFullAccessConfirmation(option("Yes, and auto-accept edits", "acceptEdits")))
    #expect(ApprovalOptions.intent(of: option("Yes, and manually approve edits", "default")) == .allowOnce)
}

@Test func planChoicesRefuseListsWithModeChangingOptions() {
    let real = [
        option("Yes, and bypass permissions", "bypassPermissions"),
        option("Yes, and auto-accept edits", "acceptEdits"),
        option("Yes, and manually approve edits", "default"),
        option("No, keep planning", "plan"),
    ]
    #expect(ApprovalOptions.planChoices(real) == nil)
    let withReject = real + [option("Reject", "reject")]
    #expect(ApprovalOptions.planChoices(withReject) == nil)
    let single = [option("Approve", "allow"), option("Yes, and auto-accept edits", "acceptEdits"), option("Reject", "reject")]
    #expect(ApprovalOptions.planChoices(single) == nil)
    #expect(ApprovalOptions.planChoices([option("Approve", "allow"), option("Approve too", "proceed"), option("Reject", "reject")]) == nil)
    // Mode-changing options sort last.
    #expect(ApprovalOptions.ordered(real).last?.value == .string("acceptEdits") || ApprovalOptions.ordered(real).suffix(2).map(\.label).contains("Yes, and bypass permissions"))
    #expect(ApprovalOptions.ordered(real).first?.label == "Yes, and manually approve edits")
}

@Test func answerLockAllowsExactlyOneAnswer() {
    var lock = AnswerLock()
    let first = lock.begin()
    let doubleTap = lock.begin()  // a second tap while the first is in flight
    #expect(first)
    #expect(!doubleTap)
    lock.failed()
    let retry = lock.begin()  // a failed send may be retried
    #expect(retry)
    lock.succeeded()
    let afterSuccess = lock.begin()  // never after success
    #expect(!afterSuccess)
    #expect(!lock.canAnswer)
}

@Test func fullAccessModesMatchTheWebSet() {
    for mode in ["yolo", "yoloNoSandbox", "bypass", "bypassPermissions", "full-access", "agent-full-access"] {
        #expect(FullAccessModes.isFullAccess(mode), Comment(rawValue: mode))
    }
    for mode in ["default", "plan", "acceptEdits", "auto", "read-only", "", "YOLO"] {
        #expect(!FullAccessModes.isFullAccess(mode), Comment(rawValue: mode))
    }
    #expect(!FullAccessModes.isFullAccess(nil))
}
