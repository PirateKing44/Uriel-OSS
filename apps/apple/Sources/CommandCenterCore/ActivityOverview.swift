// Pure, cross-project Activity grouping. The view supplies live confirmation
// and runtime state; this keeps category priority stable during a reconnect.
import Foundation

public struct ActivityOverview: Sendable, Equatable {
  public let waiting: [ConversationSummary]
  public let running: [ConversationSummary]
  public let completed: [ConversationSummary]

  public init(
    conversations: [ConversationSummary],
    pending: (String) -> Bool,
    generating: (String) -> Bool,
    unread: (String) -> Bool,
    now: Date = .now,
    recentFinishedWindow: TimeInterval = 60 * 60
  ) {
    let cutoff = Int64((now.timeIntervalSince1970 - recentFinishedWindow) * 1_000)
    var waiting: [ConversationSummary] = []
    var running: [ConversationSummary] = []
    var completed: [ConversationSummary] = []
    for conversation in conversations.sorted(by: { $0.modifiedAt > $1.modifiedAt }) {
      // A chat appears once. A decision always wins, then live work,
      // then a recently completed or still-unread result.
      if pending(conversation.id) {
        waiting.append(conversation)
      } else if conversation.isRunning || generating(conversation.id) {
        running.append(conversation)
      } else if unread(conversation.id)
        || (conversation.status.lowercased() == "finished" && conversation.modifiedAt >= cutoff)
      {
        completed.append(conversation)
      }
    }
    self.waiting = waiting
    self.running = running
    self.completed = completed
  }
}
