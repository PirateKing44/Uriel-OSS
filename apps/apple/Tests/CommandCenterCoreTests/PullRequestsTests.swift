import Foundation
import Testing
@testable import CommandCenterCore

private func snap(
    state: ChangeRequestState = .open, draft: Bool = false, rollup: ChecksRollup = .none,
    review: ReviewDecision = .none, merge: Mergeability = .mergeable, checks: [ChangeRequestCheck] = [],
    truncated: Bool = false, mergeReady: Bool = false, methods: [MergeMethod] = []
) -> ChangeRequestSnapshot {
    ChangeRequestSnapshot(
        title: "T", state: state, draft: draft, mergeability: merge, mergeReady: mergeReady, mergeMethods: methods,
        reviewDecision: review, checks: checks, checksRollup: rollup, checksTruncated: truncated
    )
}

private func check(_ state: CheckState, start: String? = nil, end: String? = nil) -> ChangeRequestCheck {
    ChangeRequestCheck(name: "c", state: state, startedAt: start, completedAt: end)
}

struct PullRequestStatusTests {
    @Test func toneFollowsStateThenBlockers() {
        #expect(PullRequestStatus.tone(of: nil) == .unknown)
        #expect(PullRequestStatus.tone(of: snap(state: .merged, rollup: .failure)) == .merged)
        #expect(PullRequestStatus.tone(of: snap(state: .closed)) == .closed)
        #expect(PullRequestStatus.tone(of: snap(draft: true, rollup: .failure)) == .draft)
        #expect(PullRequestStatus.tone(of: snap(rollup: .failure)) == .blocked)
        #expect(PullRequestStatus.tone(of: snap(review: .changesRequested)) == .blocked)
        #expect(PullRequestStatus.tone(of: snap(merge: .conflicting)) == .blocked)
        // Waiting is not blocking.
        #expect(PullRequestStatus.tone(of: snap(rollup: .pending, review: .reviewRequired, merge: .unknown)) == .open)
    }

    @Test func ciSummaryCountsFailuresAndCancellations() {
        #expect(PullRequestStatus.ciSummary(snap(rollup: .none)) == CiSummary.none)
        #expect(PullRequestStatus.ciSummary(snap(rollup: .pending)) == .running)
        #expect(PullRequestStatus.ciSummary(snap(rollup: .success)) == .passed)
        let failed = snap(rollup: .failure, checks: [check(.failure), check(.failure), check(.cancelled)])
        #expect(PullRequestStatus.ciSummary(failed) == .failed(count: 2))
        let cancelled = snap(rollup: .failure, checks: [check(.cancelled), check(.success)])
        #expect(PullRequestStatus.ciSummary(cancelled) == .cancelled(count: 1))
        // A truncated list cannot be counted.
        #expect(PullRequestStatus.ciSummary(snap(rollup: .failure, checks: [check(.failure)], truncated: true)) == .failed(count: 0))
        #expect(CiSummary.failed(count: 2).title == "2 checks failed")
        #expect(CiSummary.none.title == nil)
    }

    @Test func flagPrefersChangesThenConflictThenDraftAndOnlyWhenOpen() {
        #expect(PullRequestStatus.flag(of: snap(draft: true, review: .changesRequested, merge: .conflicting)) == .changesRequested)
        #expect(PullRequestStatus.flag(of: snap(draft: true, merge: .conflicting)) == .conflicting)
        #expect(PullRequestStatus.flag(of: snap(draft: true)) == .draft)
        #expect(PullRequestStatus.flag(of: snap()) == nil)
        #expect(PullRequestStatus.flag(of: snap(state: .merged, merge: .conflicting)) == nil)
    }

    @Test func checkDurationIgnoresMissingAndBackwardsTimes() {
        #expect(PullRequestStatus.checkDuration(check(.success, start: "2026-01-01T00:00:00Z", end: "2026-01-01T00:03:12Z")) == 192)
        #expect(PullRequestStatus.checkDuration(check(.success, start: "2026-01-01T00:00:00.500Z", end: "2026-01-01T00:00:01Z")) == 0.5)
        #expect(PullRequestStatus.checkDuration(check(.pending, start: "2026-01-01T00:00:00Z", end: nil)) == nil)
        #expect(PullRequestStatus.checkDuration(check(.success, start: "2026-01-01T00:05:00Z", end: "2026-01-01T00:00:00Z")) == nil)
        #expect(PullRequestStatus.checkDuration(check(.success, start: "nope", end: "2026-01-01T00:00:00Z")) == nil)
    }

    @Test func checksSortFailedRunningPassedThenOthersStably() {
        let list = [check(.success), check(.skipped), check(.failure), check(.pending), check(.cancelled)]
        #expect(PullRequestStatus.sortedChecks(list).map(\.state) == [.failure, .pending, .success, .skipped, .cancelled])
    }

    @Test func rowsReadLikeTheWebCard() {
        let s = snap(review: .changesRequested, merge: .conflicting, checks: [check(.failure), check(.pending), check(.success), check(.success)])
        #expect(PullRequestStatus.checksRowValue(s) == "1 ✗ · 1 … · 2 ✓")
        #expect(PullRequestStatus.checksRowValue(snap()) == "No checks")
        #expect(PullRequestStatus.reviewRowValue(s) == "Changes requested")
        let threads = ChangeRequestSnapshot(title: "T", reviewDecision: .approved, unresolvedThreads: 3)
        #expect(PullRequestStatus.reviewRowValue(threads) == "Approved · 3 unresolved threads")
        #expect(PullRequestStatus.mergeabilityTitle(s) == "Conflicts with main")
    }

    @Test func actionsAppearOnlyWhenTheHostAllowsThem() {
        #expect(PullRequestStatus.canMarkReady(snap(draft: true)))
        #expect(!PullRequestStatus.canMarkReady(snap(state: .closed, draft: true)))
        #expect(!PullRequestStatus.canMarkReady(snap()))
        #expect(PullRequestStatus.canMerge(snap(mergeReady: true, methods: [.squash])))
        #expect(!PullRequestStatus.canMerge(snap(mergeReady: false, methods: [.squash])))
        #expect(!PullRequestStatus.canMerge(snap(mergeReady: true, methods: [])))
        #expect(!PullRequestStatus.canMerge(snap(draft: true, mergeReady: true, methods: [.merge])))
        #expect(!PullRequestStatus.canMerge(snap(state: .merged, mergeReady: true, methods: [.merge])))
        #expect(PullRequestStatus.mergeConfirmationTitle(number: "#7", snapshot: snap()) == "Merge #7 into main?")
    }
}

struct PullRequestFormatTests {
    @Test func durationUsesTheLargestTwoUnits() {
        #expect(PullRequestFormat.duration(9) == "9s")
        #expect(PullRequestFormat.duration(192) == "3m 12s")
        #expect(PullRequestFormat.duration(3900) == "1h 5m")
        #expect(PullRequestFormat.duration(0.4) == "0s")
    }

    @Test func agoIsRelativeAndRejectsGarbage() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let twoHoursAgo = ISO8601DateFormatter().string(from: now.addingTimeInterval(-7200))
        #expect(PullRequestFormat.ago(twoHoursAgo, now: now, locale: Locale(identifier: "en_US")) == "2 hours ago")
        #expect(PullRequestFormat.ago("not a date", now: now) == nil)
    }

    @Test func changesFormatsThousands() {
        #expect(PullRequestFormat.changes(additions: 1234, deletions: 5, locale: Locale(identifier: "en_US")) == "+1,234 −5")
    }

    @Test func urlsAreTrimmedAndMustBeHTTP() {
        #expect(PullRequestURL.normalized("  https://github.com/o/r/pull/9 \n") == "https://github.com/o/r/pull/9")
        #expect(PullRequestURL.normalized("") == nil)
        #expect(PullRequestURL.normalized("github.com/o/r/pull/9") == nil)
        #expect(PullRequestURL.normalized("javascript:alert(1)") == nil)
        #expect(PullRequestURL.normalized("https://") == nil)
    }
}

private let linkJSON = """
{"id":"pr1","conversationId":"chat","url":"https://github.com/o/r/pull/7","origin":"tracked","dismissed":false,
 "reference":{"number":7,"repository":{"host":"github.com","owner":"o","name":"r"}},
 "snapshot":{"url":"https://github.com/o/r/pull/7","title":"Add thing","state":"open","draft":true,"author":"a","headBranch":"f","headSha":"deadbeef","baseBranch":"main",
  "additions":3,"deletions":1,"mergeability":"weird-new-value","mergeReady":false,"mergeMethods":["squash","future"],"reviewDecision":"review-required",
  "checks":[{"name":"ci","state":"success","url":null,"workflow":null,"startedAt":null,"completedAt":null}],"checksRollup":"success","checksTruncated":false,
  "unresolvedThreads":2,"updatedAt":"2026-11-01T00:00:00Z","closedAt":null},
 "failure":null,"fetchedAt":1,"createdAt":2}
"""

struct PullRequestWireTests {
    @Test func decodesTheHostShapeAndToleratesNewVocabulary() throws {
        let link = try JSONDecoder().decode(PullRequestLink.self, from: Data(linkJSON.utf8))
        #expect(link.numberLabel == "#7")
        #expect(link.snapshot?.mergeability == .unknown)
        #expect(link.snapshot?.mergeMethods == [.squash])
        #expect(link.snapshot?.reviewDecision == .reviewRequired)
        #expect(link.snapshot?.headSha == "deadbeef")
    }

    @Test func oneUnreadableRowDoesNotHideTheRest() throws {
        let body = "{\"pullRequests\":[\(linkJSON),{\"id\":\"broken\"}]}"
        let list = try JSONDecoder().decode(PullRequestListResponse.self, from: Data(body.utf8))
        #expect(list.pullRequests.map(\.id) == ["pr1"])
    }

    @Test func titleFallsBackToTheURLBeforeTheFirstRead() {
        #expect(PullRequestLink(id: "a", url: "https://github.com/o/r/pull/1").displayTitle == "github.com/o/r/pull/1")
        #expect(PullRequestLink(id: "a", snapshot: snap()).displayTitle == "T")
    }

    @Test func failureMessagesMatchTheWeb() {
        #expect(ForgeFailure(code: "not-found", message: "x").displayMessage == "GitHub does not show this pull request.")
        #expect(ForgeFailure(code: "unauthenticated", message: "x").displayMessage == "Sign in with gh auth login on the host.")
        #expect(ForgeFailure(code: "too-large", message: "x").displayMessage == "GitHub could not be reached.")
    }
}

private func event(_ name: String, conversation: String, link: String) throws -> RealtimeEvent {
    let json = "{\"name\":\"\(name)\",\"data\":{\"conversationId\":\"\(conversation)\",\"pullRequest\":\(link)}}"
    return try JSONDecoder().decode(RealtimeEvent.self, from: Data(json.utf8))
}

struct PullRequestListTests {
    @Test func eventReplacesKnownEntryAndAppendsNewOne() throws {
        var list = PullRequestList([PullRequestLink(id: "pr1", snapshot: snap(draft: true))])
        let changed = try list.apply(event("forge.pullRequestChanged", conversation: "chat", link: linkJSON), conversationID: "chat")
        #expect(changed)
        #expect(list.all.count == 1)
        #expect(list.all[0].reference.number == 7)
        let other = linkJSON.replacingOccurrences(of: "\"id\":\"pr1\"", with: "\"id\":\"pr2\"")
        try list.apply(event("forge.pullRequestChanged", conversation: "chat", link: other), conversationID: "chat")
        #expect(list.all.map(\.id) == ["pr1", "pr2"])
    }

    @Test func eventsForOtherChatsOrNamesAreIgnored() throws {
        var list = PullRequestList()
        let elsewhere = try list.apply(event("forge.pullRequestChanged", conversation: "elsewhere", link: linkJSON), conversationID: "chat")
        let otherName = try list.apply(event("message.stream", conversation: "chat", link: linkJSON), conversationID: "chat")
        #expect(!elsewhere)
        #expect(!otherName)
        let garbage = try JSONDecoder().decode(RealtimeEvent.self, from: Data(#"{"name":"forge.pullRequestChanged","data":{"conversationId":"chat","pullRequest":{"id":1}}}"#.utf8))
        let applied = list.apply(garbage, conversationID: "chat")
        #expect(!applied)
        #expect(list.all.isEmpty)
    }

    @Test func dismissedEntriesAreHidden() {
        let list = PullRequestList([PullRequestLink(id: "a"), PullRequestLink(id: "b", dismissed: true)])
        #expect(list.visible.map(\.id) == ["a"])
    }

    @Test func theOnlyOpenPullRequestStartsExpanded() {
        let open = PullRequestLink(id: "a", snapshot: snap())
        let merged = PullRequestLink(id: "b", snapshot: snap(state: .merged))
        #expect(PullRequestList([open, merged]).expandedIDs(chosen: nil) == ["a"])
        #expect(PullRequestList([open, PullRequestLink(id: "c", snapshot: snap())]).expandedIDs(chosen: nil).isEmpty)
        #expect(PullRequestList([open]).expandedIDs(chosen: []).isEmpty)
    }
}

private final class PRMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func bodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let n = stream.read(&buffer, maxLength: buffer.count)
        if n <= 0 { break }
        data.append(buffer, count: n)
    }
    return data
}

private final class SeenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ value: String) { lock.lock(); items.append(value); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite(.serialized)
struct PullRequestClientTests {
    private func client() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PRMockProtocol.self]
        return CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: URLSession(configuration: configuration))
    }

    @Test func listTrackRefreshDismissUseTheForgeRoutes() async throws {
        defer { PRMockProtocol.handler = nil }
        let seen = SeenBox()
        PRMockProtocol.handler = { request in
            seen.append("\(request.httpMethod ?? "") \(request.url!.path)")
            switch request.url!.path {
            case "/api/conversations/chat 1/pull-requests" where request.httpMethod == "GET":
                return (200, "{\"success\":true,\"data\":{\"pullRequests\":[\(linkJSON)]}}")
            case "/api/conversations/chat 1/pull-requests":
                #expect(try! JSONDecoder().decode([String: String].self, from: bodyData(request)) == ["url": "https://github.com/o/r/pull/7"])
                return (200, "{\"success\":true,\"data\":\(linkJSON)}")
            default:
                return (200, "{\"success\":true}")
            }
        }
        let api = client()
        #expect(try await api.pullRequests(conversationID: "chat 1").count == 1)
        #expect(try await api.trackPullRequest(conversationID: "chat 1", url: "https://github.com/o/r/pull/7").id == "pr1")
        try await api.refreshPullRequest(conversationID: "chat 1", id: "pr1")
        try await api.dismissPullRequest(conversationID: "chat 1", id: "pr1")
        #expect(seen.values.suffix(2) == [
            "POST /api/conversations/chat 1/pull-requests/pr1/refresh",
            "POST /api/conversations/chat 1/pull-requests/pr1/dismiss",
        ])
    }

    @Test func mergeSendsTheMethodAndTheHeadTheUserSaw() async throws {
        defer { PRMockProtocol.handler = nil }
        PRMockProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url!.path == "/api/conversations/chat/pull-requests/pr1/merge")
            let body = try! JSONDecoder().decode([String: String].self, from: bodyData(request))
            #expect(body == ["method": "squash", "headSha": "deadbeef"])
            return (200, "{\"success\":true,\"data\":\(linkJSON)}")
        }
        _ = try await client().mergePullRequest(conversationID: "chat", id: "pr1", method: .squash, headSha: "deadbeef")
    }

    @Test func aMovedHeadSurfacesTheHostsStaleMessage() async throws {
        defer { PRMockProtocol.handler = nil }
        PRMockProtocol.handler = { _ in
            (409, #"{"success":false,"error":"The pull request changed since you looked at it.","code":"forge_stale"}"#)
        }
        await #expect(throws: APIClientError.server(status: 409, message: "The pull request changed since you looked at it.")) {
            _ = try await client().mergePullRequest(conversationID: "chat", id: "pr1", method: .merge, headSha: "old")
        }
    }

    @Test func markReadyPostsAnEmptyObject() async throws {
        defer { PRMockProtocol.handler = nil }
        PRMockProtocol.handler = { request in
            #expect(request.url!.path == "/api/conversations/chat/pull-requests/pr1/ready")
            #expect(String(data: bodyData(request), encoding: .utf8) == "{}")
            return (200, "{\"success\":true,\"data\":\(linkJSON)}")
        }
        #expect(try await client().markPullRequestReady(conversationID: "chat", id: "pr1").id == "pr1")
    }
}
