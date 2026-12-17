import Foundation
import Testing

@testable import CommandCenterCore

private func activityChat(_ id: String, status: String = "finished", modifiedAt: Int64 = 0)
  -> ConversationSummary
{
  ConversationSummary(id: id, name: id, status: status, modifiedAt: modifiedAt)
}

@Test func activityKeepsEachChatInItsHighestPriorityGroup() {
  let now = Date(timeIntervalSince1970: 2_000)
  let overview = ActivityOverview(
    conversations: [
      activityChat("needs-you", status: "running", modifiedAt: 1_999_000),
      activityChat("running", status: "running", modifiedAt: 1_998_000),
      activityChat("done", modifiedAt: 1_997_000),
    ],
    pending: { $0 == "needs-you" },
    generating: { _ in false },
    unread: { $0 == "done" },
    now: now
  )
  #expect(overview.waiting.map(\.id) == ["needs-you"])
  #expect(overview.running.map(\.id) == ["running"])
  #expect(overview.completed.map(\.id) == ["done"])
}

@Test func activityShowsRecentFinishedChatsAfterAColdReload() {
  let now = Date(timeIntervalSince1970: 2_000)
  let overview = ActivityOverview(
    conversations: [
      activityChat("recent", modifiedAt: 1_950_000),
      activityChat("old", modifiedAt: 1_000_000),
    ],
    pending: { _ in false }, generating: { _ in false }, unread: { _ in false }, now: now,
    recentFinishedWindow: 60
  )
  #expect(overview.completed.map(\.id) == ["recent"])
}
