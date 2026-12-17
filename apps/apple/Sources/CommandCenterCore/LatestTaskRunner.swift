import Foundation

/// Runs one job at a time for a screen, latest wins: starting a run cancels
/// the one in flight, and a superseded run can tell (`isCurrent`) that it must
/// not apply what it fetched. `ConversationView.load()` goes through one, so a
/// canonical reload started by a live event cancels the load already running.
@MainActor
public final class LatestTaskRunner {
    /// Identifies one run; ask `isCurrent` before applying results.
    public struct Ticket: Sendable, Equatable {
        let generation: Int
    }

    private var generation = 0
    private var inFlight: Task<Bool, Never>?

    public init() {}

    /// Whether a run is in flight.
    public var isRunning: Bool { inFlight != nil }

    /// True while `ticket` is the latest run and its task was not cancelled.
    /// Call it from inside the operation, after each `await`.
    public func isCurrent(_ ticket: Ticket) -> Bool {
        !Task.isCancelled && ticket.generation == generation
    }

    /// Cancel the run in flight, then run `operation` as the only current one
    /// and wait for it. Cancelling the caller cancels the run.
    /// - Returns: true when the run finished still current (nothing replaced it).
    @discardableResult
    public func run(_ operation: @escaping @MainActor (Ticket) async -> Void) async -> Bool {
        inFlight?.cancel()
        generation += 1
        let ticket = Ticket(generation: generation)
        let task = Task { @MainActor [weak self] () -> Bool in
            await operation(ticket)
            return self?.isCurrent(ticket) ?? false
        }
        inFlight = task
        let finishedCurrent = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if ticket.generation == generation { inFlight = nil }
        return finishedCurrent
    }

    /// Cancel the run in flight; its results will not apply.
    public func cancel() {
        inFlight?.cancel()
        inFlight = nil
        generation += 1
    }
}
