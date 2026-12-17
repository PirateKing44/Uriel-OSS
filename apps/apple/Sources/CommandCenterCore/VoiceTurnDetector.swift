import Foundation

/// Decides when a spoken turn is over, so a call can send on a pause instead of
/// on a button. Pure timing, no audio: the caller reports speech and ticks.
public struct VoiceTurnDetector: Sendable {
    /// Quiet needed after the last word before the turn counts as finished.
    public var silenceToEnd: TimeInterval
    /// Ignore a blip shorter than this (a cough is not a turn).
    public var minimumTurn: TimeInterval
    /// Send anyway once a turn has run this long, so a ramble still gets through.
    public var maximumTurn: TimeInterval

    private var startedAt: Date?
    private var lastSpeechAt: Date?

    public init(
        silenceToEnd: TimeInterval = 1.1,
        minimumTurn: TimeInterval = 0.35,
        maximumTurn: TimeInterval = 30
    ) {
        self.silenceToEnd = silenceToEnd
        self.minimumTurn = minimumTurn
        self.maximumTurn = maximumTurn
    }

    /// Whether a turn is currently being spoken.
    public var isSpeaking: Bool { startedAt != nil }

    /// Report that words were heard at `now` (call only when the text actually
    /// grew, so a repeated partial does not count as fresh speech).
    public mutating func heard(at now: Date) {
        if startedAt == nil { startedAt = now }
        lastSpeechAt = now
    }

    /// True when the turn should be sent now.
    public func shouldCommit(now: Date) -> Bool {
        guard let startedAt, let lastSpeechAt else { return false }
        let spokenFor = now.timeIntervalSince(startedAt)
        if spokenFor >= maximumTurn { return true }
        guard spokenFor >= minimumTurn else { return false }
        return now.timeIntervalSince(lastSpeechAt) >= silenceToEnd
    }

    public mutating func reset() {
        startedAt = nil
        lastSpeechAt = nil
    }
}
