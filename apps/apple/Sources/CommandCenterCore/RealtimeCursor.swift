import Foundation

// Cursor for the host's sequenced realtime stream.
//
// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// packages/api/session-controller/src/client/transport.ts (an increment is
// applied only when it follows the cursor, `right === left + 1`) and
// packages/api/gateway/src/client/journal-stream.ts (an opening frame sets the
// cursor; later frames advance it).
// via Uriel web port apps/aionui/packages/desktop/src/common/adapter/realtimeCursor.ts
//
// Uriel's host stamps each user frame with `seq` and `epoch` and answers a
// `replay=1` connection with `realtime.ready`.

/// Last applied position in the host's stream.
public struct RealtimeCursor: Sendable, Equatable {
    public let epoch: String
    public let seq: Int

    public init(epoch: String, seq: Int) {
        self.epoch = epoch
        self.seq = seq
    }
}

/// Why a client must reload its state instead of replaying.
public enum RealtimeResyncReason: String, Sendable, Equatable {
    case hostRestarted = "host-restarted"
    case replayWindowExceeded = "replay-window-exceeded"
    /// iPhone only: the host never sent `realtime.ready`, or it was never
    /// reached with a cursor, so nothing proves the stream was gap-free.
    case replayUnavailable = "replay-unavailable"
}

/// What to do with one incoming frame.
public enum RealtimeFrameDecision: Sendable, Equatable {
    /// `realtime.ready`: adopt `cursor`; reload state first when `resync` is set.
    case ready(cursor: RealtimeCursor, resync: RealtimeResyncReason?)
    /// The next frame in order: dispatch it and adopt `cursor`.
    case apply(cursor: RealtimeCursor)
    /// Already applied (a replay overlapping live delivery): drop it.
    case duplicate
    /// A frame is missing: drop this one and reconnect to resume from the cursor.
    case gap
    /// Not part of the sequenced stream (pings, errors, global events): dispatch as-is.
    case unsequenced
}

public enum RealtimeReplay {
    /// Opening frame sent to a client that connected with `replay=1`.
    public static let readyEventName = "realtime.ready"

    /// Query items for the realtime upgrade URL: always opts in to replay, and
    /// asks to resume after the cursor when one is known.
    public static func query(for cursor: RealtimeCursor?) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "replay", value: "1")]
        if let cursor {
            items.append(URLQueryItem(name: "resume_epoch", value: cursor.epoch))
            items.append(URLQueryItem(name: "after_seq", value: String(cursor.seq)))
        }
        return items
    }

    /// Decide how to handle one parsed frame given the current cursor.
    /// - Parameters:
    ///   - cursor: last applied position, or nil before the first `realtime.ready`.
    ///   - frame: parsed JSON frame from the socket.
    public static func classify(cursor: RealtimeCursor?, frame: JSONValue) -> RealtimeFrameDecision {
        guard case let .object(fields) = frame else { return .unsequenced }

        if case .string(readyEventName)? = fields["name"] {
            if case let .object(data)? = fields["data"],
               case let .string(epoch)? = data["epoch"],
               let seq = sequence(data["seq"]) {
                let next = RealtimeCursor(epoch: epoch, seq: seq)
                let resumed = data["resumed"] == .bool(true)
                if resumed || cursor == nil {
                    return .ready(cursor: next, resync: nil)
                }
                return .ready(
                    cursor: next,
                    resync: cursor?.epoch == epoch ? .replayWindowExceeded : .hostRestarted
                )
            }
            // A malformed ready frame must not move the cursor; fall through
            // exactly as the web does (it has no seq/epoch of its own).
        }

        guard let seq = sequence(fields["seq"]), case let .string(epoch)? = fields["epoch"] else {
            return .unsequenced
        }
        guard let cursor else {
            // Before the opening frame there is nothing to compare against.
            return .apply(cursor: RealtimeCursor(epoch: epoch, seq: seq))
        }
        if epoch != cursor.epoch { return .gap }
        if seq <= cursor.seq { return .duplicate }
        if seq == cursor.seq + 1 { return .apply(cursor: RealtimeCursor(epoch: epoch, seq: seq)) }
        return .gap
    }

    private static func sequence(_ value: JSONValue?) -> Int? {
        guard case let .number(number)? = value,
              number >= 0, number <= 9_007_199_254_740_991, number.rounded() == number
        else { return nil }
        return Int(number)
    }
}
