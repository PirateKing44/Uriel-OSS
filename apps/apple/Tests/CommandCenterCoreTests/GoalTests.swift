import Foundation
import Testing
@testable import CommandCenterCore

private func decodeGoal(_ json: String) throws -> GoalView {
    try JSONDecoder().decode(GoalView.self, from: Data(json.utf8))
}

private let activeJSON = #"{"id":"g1","revision":3,"objective":"Ship it","phase":"active","maxGoalRounds":25,"roundsStarted":4,"createdAt":1,"updatedAt":2,"activation":"armed"}"#

@Test func goalViewDecodesTheHostShape() throws {
    let goal = try decodeGoal(activeJSON)
    #expect(goal.id == "g1" && goal.revision == 3 && goal.phase == .active)
    #expect(goal.roundsStarted == 4 && goal.maxGoalRounds == 25 && goal.isArmed)
    let blocked = try decodeGoal(#"{"id":"g","revision":1,"objective":"x","phase":"blocked","blockedReason":{"code":"C","message":"Needs a key"},"maxGoalRounds":25,"roundsStarted":0,"activation":"disarmed"}"#)
    #expect(blocked.blockedReason?.message == "Needs a key")
}

@Test func goalBarShowsRoundsAndTheRightButtons() throws {
    let active = try #require(GoalBarState(goal: decodeGoal(activeJSON)))
    #expect(active.phaseLabel == "Active" && active.rounds == "4/25")
    #expect(active.showsPause && !active.showsResume)

    let paused = try #require(GoalBarState(goal: decodeGoal(activeJSON.replacingOccurrences(of: "\"active\"", with: "\"paused\""))))
    #expect(!paused.showsPause && paused.showsResume)

    // Active but disarmed on this host: offer Resume, not Pause.
    let disarmed = try #require(GoalBarState(goal: decodeGoal(activeJSON.replacingOccurrences(of: "armed", with: "disarmed"))))
    #expect(!disarmed.showsPause && disarmed.showsResume)
}

@Test func goalBarHidesWhenThereIsNothingToShow() throws {
    #expect(GoalBarState(goal: nil) == nil)
    let complete = try decodeGoal(activeJSON.replacingOccurrences(of: "\"active\"", with: "\"complete\""))
    #expect(GoalBarState(goal: complete) == nil)
    #expect(GoalBarState(goal: try decodeGoal(activeJSON), clearedGoalID: "g1") == nil)
}

@Test func goalChangedEventCarriesTheGoalOrNull() throws {
    func event(_ json: String) throws -> RealtimeEvent {
        try JSONDecoder().decode(RealtimeEvent.self, from: Data(json.utf8))
    }
    let changed = try #require(GoalChange(event: event(#"{"name":"goal.changed","data":{"userId":"u","conversationId":"c1","goal":\#(activeJSON)}}"#)))
    #expect(changed.conversationID == "c1" && changed.goal?.revision == 3)
    let cleared = try #require(GoalChange(event: event(#"{"name":"goal.changed","data":{"userId":"u","conversationId":"c1","goal":null}}"#)))
    #expect(cleared.goal == nil)
    #expect(GoalChange(event: try event(#"{"name":"message.stream","data":{}}"#)) == nil)
    #expect(GoalChange(event: try event(#"{"name":"goal.changed","data":{"goal":null}}"#)) == nil)
    // An unreadable goal is dropped rather than shown as a cleared goal.
    #expect(GoalChange(event: try event(#"{"name":"goal.changed","data":{"conversationId":"c","goal":{"id":1}}}"#)) == nil)
}

@Test func staleRevisionSurfacesAsItsOwnInlineError() {
    let stale = APIClientError.server(status: 409, message: "GOAL_STALE_REVISION: goal revision 3 is stale")
    #expect(GoalBarState.errorText(for: stale).contains("changed on another device"))
    let other = APIClientError.server(status: 400, message: "GOAL_INVALID_OBJECTIVE: objective must not be empty")
    #expect(GoalBarState.errorText(for: other) == "objective must not be empty")
    #expect(GoalBarState.errorText(for: APIClientError.unauthorized) == "Sign in to continue.")
}
