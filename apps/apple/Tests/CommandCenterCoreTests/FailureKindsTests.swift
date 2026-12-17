import Foundation
import Testing
@testable import CommandCenterCore

private func msg(_ json: String) throws -> Message {
    try JSONDecoder().decode(Message.self, from: Data(json.utf8))
}

private func tip(_ id: String, _ content: String, at: Int = 1) throws -> Message {
    try msg(#"{"id":"\#(id)","conversation_id":"c1","type":"tips","content":\#(content),"position":"center","status":"error","hidden":false,"created_at":\#(at)}"#)
}

private func user(_ id: String, _ text: String, at: Int = 2) throws -> Message {
    try msg(#"{"id":"\#(id)","conversation_id":"c1","type":"text","content":{"content":"\#(text)"},"position":"right","status":"finish","hidden":false,"created_at":\#(at)}"#)
}

@Test func classifiesAionCoreCodesIntoFailureKinds() {
    #expect(FailureKinds.classify("USER_LLM_PROVIDER_AUTH_FAILED") == .auth)
    #expect(FailureKinds.classify("USER_AGENT_AUTH_REQUIRED") == .auth)
    #expect(FailureKinds.classify("USER_LLM_PROVIDER_BILLING_REQUIRED") == .quota)
    #expect(FailureKinds.classify("USER_LLM_PROVIDER_RATE_LIMITED") == .rateLimit)
    #expect(FailureKinds.classify("USER_AGENT_DISCONNECTED") == .processExited)
    #expect(FailureKinds.classify("USER_LLM_PROVIDER_TIMEOUT") == .network)
    #expect(FailureKinds.classify("ACP_EMPTY_TURN_MAX_TOKENS") == .outputLimit)
    #expect(FailureKinds.classify("AGENT_OFFLINE") == nil)
    #expect(FailureKinds.classify(nil) == nil)
}

@Test func authFailureNeverCarriesRawText() throws {
    let leaky = try tip(
        "e1",
        #"{"content":"401 invalid x-api-key sk-ant-REDACTED12345","type":"error","error":{"code":"USER_LLM_PROVIDER_AUTH_FAILED","message":"invalid key sk-ant-REDACTED12345","detail":"key sk-ant-REDACTED12345 rejected"}}"#
    )
    guard case let .failure(failure) = leaky.presentation else {
        Issue.record("expected a failure row")
        return
    }
    #expect(failure.kind == .auth)
    #expect(failure.title == "Model provider authentication failed")
    #expect(failure.detail == nil)
    #expect(!"\(failure)".contains("REDACTED"))
    #expect(failure.isContinuable == false)

    // A bare tip code, with no structured error, is redacted the same way.
    let bare = try tip("e2", #"{"content":"bad key sk-ant-REDACTED12345","type":"error","code":"USER_AGENT_AUTH_REQUIRED"}"#)
    guard case let .failure(second) = bare.presentation else {
        Issue.record("expected a failure row")
        return
    }
    #expect(!"\(second)".contains("REDACTED"))
}

@Test func otherFailuresGetSpecificTextAndKeepTechnicalDetail() throws {
    let limited = try tip(
        "e3",
        #"{"content":"429","type":"error","error":{"code":"USER_LLM_PROVIDER_RATE_LIMITED","message":"429 Too Many Requests"}}"#
    )
    guard case let .failure(failure) = limited.presentation else {
        Issue.record("expected a failure row")
        return
    }
    #expect(failure.kind == .rateLimit)
    #expect(failure.body?.contains("temporarily limiting") == true)
    #expect(failure.detail == "429 Too Many Requests")
    #expect(failure.isContinuable)
}

@Test func outputLimitWarningTellsTheUserToContinue() throws {
    let limit = try tip("w1", #"{"content":"max tokens","type":"warning","code":"ACP_EMPTY_TURN_MAX_TOKENS"}"#)
    guard case let .failure(failure) = limit.presentation else {
        Issue.record("expected a failure row")
        return
    }
    #expect(failure.kind == .outputLimit)
    #expect(failure.isWarning)
    #expect(failure.title == "Output limit reached. Send \"continue\" to let the agent resume.")
}

@Test func codexRetryProgressParsesAndRejectsBadShapes() throws {
    #expect(FailureKinds.parseRetryProgress("Reconnecting... 2/5") == .init(attempt: 2, max: 5))
    #expect(FailureKinds.parseRetryProgress("Reconnecting... 3 / 5 — stream closed") == .init(attempt: 3, max: 5))
    #expect(FailureKinds.parseRetryProgress("Reconnecting... 6/5") == nil)
    #expect(FailureKinds.parseRetryProgress("Reconnecting... 0/5") == nil)
    #expect(FailureKinds.parseRetryProgress("all fine") == nil)
    #expect(FailureKinds.parseRetryProgress(nil) == nil)

    let retry = try tip("r1", #"{"content":"x","type":"warning","code":"CODEX_RETRYING","params":{"detail":"Reconnecting... 2/5","elapsed":"8s"}}"#)
    #expect(retry.presentation == .retry(RetryPresentation(progress: .init(attempt: 2, max: 5), elapsed: "8s")))
    #expect(FailureKinds.retryLabel(.init(attempt: 2, max: 5), elapsed: "8s") == "Retrying (2/5) · 8s")
    #expect(FailureKinds.retryLabel(.init(attempt: 2, max: 5), elapsed: nil) == "Retrying (2/5)")

    // Without a parseable count no number is invented: it stays an ordinary notice.
    let odd = try tip("r2", #"{"content":"Retrying","type":"warning","code":"CODEX_RETRYING","params":{"detail":"soon"}}"#)
    if case .retry = odd.presentation { Issue.record("must not invent a retry count") }
    #expect(FailureKinds.retrySeconds(milliseconds: 100) == 1)
    #expect(FailureKinds.retrySeconds(milliseconds: 2_001) == 3)
}

@Test func continueIsOfferedOnlyAfterAContinuableFailureAsTheLastVisibleEntry() throws {
    let limit = try tip("w1", #"{"content":"x","type":"warning","code":"ACP_EMPTY_TURN_MAX_TOKENS"}"#)
    let auth = try tip("e1", #"{"content":"x","type":"error","error":{"code":"USER_LLM_PROVIDER_AUTH_FAILED"}}"#)
    let rate = try tip("e2", #"{"content":"x","type":"error","error":{"code":"USER_LLM_PROVIDER_RATE_LIMITED"}}"#)
    let hiddenPlan = try msg(#"{"id":"p","conversation_id":"c1","type":"plan","content":{"entries":[]},"position":"center","status":"work","hidden":false,"created_at":9}"#)

    #expect(FailureKinds.endsWithContinuableFailure([limit]))
    #expect(FailureKinds.endsWithContinuableFailure([rate, hiddenPlan]))
    #expect(!FailureKinds.endsWithContinuableFailure([auth]))
    #expect(!FailureKinds.endsWithContinuableFailure([]))
    #expect(!FailureKinds.endsWithContinuableFailure([limit, try user("u", "hello")]))
}

@Test func aSentContinueAfterAFailureIsAReceiptNotABubble() throws {
    let rate = try tip("e2", #"{"content":"x","type":"error","error":{"code":"USER_LLM_PROVIDER_RATE_LIMITED"}}"#)
    let auth = try tip("e1", #"{"content":"x","type":"error","error":{"code":"USER_LLM_PROVIDER_AUTH_FAILED"}}"#)
    let go = try user("u1", " Continue ")
    let other = try user("u2", "continue please")

    #expect(FailureKinds.isContinueReceipt(go, previous: rate))
    #expect(!FailureKinds.isContinueReceipt(go, previous: auth))
    #expect(!FailureKinds.isContinueReceipt(go, previous: nil))
    #expect(!FailureKinds.isContinueReceipt(other, previous: rate))

    let entries = TurnGrouping.entries([rate, go], policy: ChatPresentationPolicy(mode: .verbose), isProcessing: false)
    #expect(entries == [
        .item(rate, live: false, continueReceipt: false),
        .item(go, live: false, continueReceipt: true),
    ])
}

@Test func existingUnclassifiedErrorStaysAnOrdinaryNotice() throws {
    let error = try tip("err1", #"{"content":"Agent stopped","type":"error","error":{"message":"Agent stopped","detail":"Reconnect Codex","code":"AGENT_OFFLINE"}}"#)
    #expect(error.presentation == .notice(NoticePresentation(kind: .error, title: "Agent stopped", detail: "Reconnect Codex")))
}
