import Foundation
import Testing
@testable import CommandCenterCore

@MainActor
@Suite struct LatestTaskRunnerTests {
    /// What ConversationView.load() does: fetch, then apply only if still current.
    @Test func canonicalReloadCancelsTheLoadInFlight() async throws {
        let runner = LatestTaskRunner()
        var applied: [String] = []
        var firstSawCancel = false
        var started = 0

        let first = Task { @MainActor in
            await runner.run { ticket in
                started += 1
                // A slow `GET /messages` that a live event overtakes.
                try? await Task.sleep(for: .seconds(30))
                firstSawCancel = Task.isCancelled
                guard runner.isCurrent(ticket) else { return }
                applied.append("stale")
            }
        }
        try await eventually("the first load to start") { await MainActor.run { started == 1 } }
        #expect(runner.isRunning)

        // applyRealtimeEvents: needsCanonicalReload -> load().
        let clock = ContinuousClock()
        let began = clock.now
        let second = await runner.run { ticket in
            started += 1
            await Task.yield()
            guard runner.isCurrent(ticket) else { return }
            applied.append("canonical")
        }
        let firstFinishedCurrent = await first.value

        #expect(firstSawCancel)
        #expect(!firstFinishedCurrent)
        #expect(second)
        #expect(applied == ["canonical"])
        #expect(clock.now - began < .seconds(5))
        #expect(!runner.isRunning)
    }

    @Test func onlyTheLatestOfOverlappingRunsApplies() async throws {
        let runner = LatestTaskRunner()
        var applied: [Int] = []
        var tasks: [Task<Bool, Never>] = []
        for index in 0..<5 {
            tasks.append(Task { @MainActor in
                await runner.run { ticket in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard runner.isCurrent(ticket) else { return }
                    applied.append(index)
                }
            })
            try await eventually("run \(index) to start") { await MainActor.run { runner.isRunning } }
        }
        var finishedCurrent: [Bool] = []
        for task in tasks { finishedCurrent.append(await task.value) }
        #expect(finishedCurrent == [false, false, false, false, true])
        #expect(applied == [4])
        #expect(!runner.isRunning)
    }

    @Test func cancellingTheCallerCancelsTheRun() async throws {
        let runner = LatestTaskRunner()
        var sawCancel = false
        let caller = Task { @MainActor in
            await runner.run { ticket in
                try? await Task.sleep(for: .seconds(30))
                sawCancel = !runner.isCurrent(ticket)
            }
        }
        try await eventually("the run to start") { await MainActor.run { runner.isRunning } }
        caller.cancel()
        #expect(await caller.value == false)
        #expect(sawCancel)
    }
}
