import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RealtimeEvent: Codable, Sendable, Equatable {
    public let name: String
    public let data: JSONValue

    public var isAuthenticationFailure: Bool {
        guard name == "realtime.error",
              case let .object(payload) = data,
              case let .string(code)? = payload["code"]
        else {
            return false
        }
        return code == "REALTIME_AUTH_MISSING" || code == "REALTIME_AUTH_EXPIRED"
    }
}

public enum RealtimeSignal: Sendable, Equatable {
    case connected
    case reconnected
    /// The host cannot replay what this client missed: reload canonical state.
    case resyncRequired(RealtimeResyncReason)
    case event(RealtimeEvent)
    case disconnected(message: String)
    case authenticationRequired
}

public enum RealtimeTransport {
    /// - Parameter cursor: when non-nil the URL opts in to replay and resumes after it.
    public static func webSocketURL(for baseURL: URL, replay: Bool, cursor: RealtimeCursor?) throws -> URL {
        var components = URLComponents(url: try webSocketURL(for: baseURL), resolvingAgainstBaseURL: false)
        if replay { components?.queryItems = RealtimeReplay.query(for: cursor) }
        guard let result = components?.url else { throw APIClientError.invalidResponse }
        return result
    }

    public static func webSocketURL(for baseURL: URL) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw APIClientError.invalidResponse
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: throw APIClientError.invalidResponse
        }
        components.path = "/ws"
        components.query = nil
        components.fragment = nil
        guard let result = components.url else { throw APIClientError.invalidResponse }
        return result
    }

    public static func reconnectDelaySeconds(attempt: Int) -> UInt64 {
        let schedule: [UInt64] = [1, 2, 5, 10, 30]
        return schedule[min(max(attempt, 0), schedule.count - 1)]
    }
}

/// The host heartbeat (`HEARTBEAT_INTERVAL` / `HEARTBEAT_TIMEOUT` in
/// services/aioncore/crates/aionui-realtime/src/types.rs): the host sends
/// `ping` every 30 s and drops a connection that has not answered with `pong`
/// for 60 s. The phone answers each `ping` and watches for silence itself.
public enum RealtimeHeartbeat {
    /// How often the host sends `ping`.
    public static let hostPingInterval: Duration = .seconds(30)
    /// Silence (no `ping`, no frame at all) after which the phone treats the
    /// socket as dead, fails it, and reconnects from its cursor. The host ticks
    /// one shared 30 s interval for every connection, so a ping can land a few
    /// milliseconds after a 30 s deadline; the margin keeps a healthy idle
    /// socket from reconnecting every half minute, and still fails a dead one
    /// before the host's own 60 s timeout.
    public static let defaultTimeout: Duration = .seconds(45)
}

enum RealtimeStreamError: LocalizedError {
    case gap(afterSeq: Int)
    case heartbeatTimeout(Duration)

    var errorDescription: String? {
        switch self {
        case let .gap(seq): "missed a live update after #\(seq)"
        case let .heartbeatTimeout(timeout): "no heartbeat from the host Mac for \(timeout.components.seconds) s"
        }
    }
}

/// The socket `HostRealtimeClient` reads: `URLSessionWebSocketTask` in the app,
/// a scripted fake in tests.
public protocol RealtimeSocket: AnyObject, Sendable {
    func resume()
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: RealtimeSocket {}

/// Opens a socket for an authenticated upgrade request.
public typealias RealtimeSocketFactory = @Sendable (URLRequest) -> any RealtimeSocket

/// One long-lived client per host and signed-in identity. The cursor (the last
/// applied position in the host's sequenced stream) survives reconnects and
/// later `connect` calls, so coming back from the background resumes with
/// `resume_epoch` / `after_seq`. Call `resetCursor()` (or make a new client)
/// when the host or the identity changes.
public actor HostRealtimeClient {
    public typealias TokenProvider = @Sendable () async throws -> String

    public nonisolated let baseURL: URL
    private let makeSocket: RealtimeSocketFactory
    private let heartbeatTimeout: Duration
    private let reconnectDelay: @Sendable (Int) -> Duration
    private var runTask: Task<Void, Never>?
    private var socket: (any RealtimeSocket)?
    /// Bumped by every `connect`; work from an older connect may not touch
    /// the current socket or cursor.
    private var generation = 0
    private var lastFrameAt = ContinuousClock.now
    private var heartbeatExpired: ObjectIdentifier?
    /// Last applied position in the host's stream; kept across reconnects.
    private var cursor: RealtimeCursor?

    public init(
        baseURL: URL,
        session: URLSession = .shared,
        heartbeatTimeout: Duration = RealtimeHeartbeat.defaultTimeout
    ) {
        self.init(baseURL: baseURL, heartbeatTimeout: heartbeatTimeout) { request in
            session.webSocketTask(with: request)
        }
    }

    public init(
        baseURL: URL,
        heartbeatTimeout: Duration = RealtimeHeartbeat.defaultTimeout,
        reconnectDelay: @escaping @Sendable (Int) -> Duration = { .seconds(Int64(RealtimeTransport.reconnectDelaySeconds(attempt: $0))) },
        makeSocket: @escaping RealtimeSocketFactory
    ) {
        self.baseURL = baseURL
        self.heartbeatTimeout = heartbeatTimeout
        self.reconnectDelay = reconnectDelay
        self.makeSocket = makeSocket
    }

    /// The last applied position, or nil before the first `realtime.ready`.
    public var currentCursor: RealtimeCursor? { cursor }

    /// Forget the stream position: the next connection starts fresh.
    public func resetCursor() {
        cursor = nil
    }

    /// Open the stream, replacing any earlier one. Keeps the cursor.
    public func connect(tokenProvider: @escaping TokenProvider) -> AsyncStream<RealtimeSignal> {
        stop()
        generation += 1
        let generation = generation

        let (stream, continuation) = AsyncStream<RealtimeSignal>.makeStream()
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { await self?.stop(generation: generation) }
        }
        runTask = Task { [weak self] in
            await self?.run(generation: generation, continuation: continuation, tokenProvider: tokenProvider)
        }
        return stream
    }

    public func stop() {
        runTask?.cancel()
        runTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// Stop only if `generation` is still the current connect (a stream
    /// ended late must not stop its replacement).
    private func stop(generation: Int) {
        guard generation == self.generation else { return }
        stop()
    }

    private func run(
        generation: Int,
        continuation: AsyncStream<RealtimeSignal>.Continuation,
        tokenProvider: @escaping TokenProvider
    ) async {
        var reconnectAttempt = 0
        var hasConnected = false

        while !Task.isCancelled, generation == self.generation {
            var currentSocket: (any RealtimeSocket)?
            do {
                let token = try await tokenProvider()
                try Task.checkCancellation()
                var request = URLRequest(url: try RealtimeTransport.webSocketURL(for: baseURL, replay: true, cursor: cursor))
                request.timeoutInterval = 20
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

                let opened = makeSocket(request)
                currentSocket = opened
                socket = opened
                lastFrameAt = .now
                opened.resume()

                let watchdog = Task { [weak self] in
                    await self?.watch(opened, generation: generation)
                }
                defer { watchdog.cancel() }

                // Not connected yet: the app hears `.connected` only once the
                // host's `realtime.ready` handshake arrives.
                try await receiveEvents(
                    from: opened,
                    generation: generation,
                    continuation: continuation,
                    hasConnected: &hasConnected,
                    reconnectAttempt: &reconnectAttempt
                )
            } catch APIClientError.unauthorized {
                continuation.yield(.authenticationRequired)
                break
            } catch {
                if Task.isCancelled { break }
                if let currentSocket, heartbeatExpired == ObjectIdentifier(currentSocket) {
                    continuation.yield(.disconnected(message: RealtimeStreamError.heartbeatTimeout(heartbeatTimeout).localizedDescription))
                } else {
                    continuation.yield(.disconnected(message: error.localizedDescription))
                }
            }

            if let currentSocket {
                currentSocket.cancel(with: .goingAway, reason: nil)
                if socket === currentSocket { socket = nil }
                if heartbeatExpired == ObjectIdentifier(currentSocket) { heartbeatExpired = nil }
            }
            if Task.isCancelled { break }

            let delay = reconnectDelay(reconnectAttempt)
            reconnectAttempt += 1
            do {
                try await Task.sleep(for: delay)
            } catch {
                break
            }
        }

        continuation.finish()
    }

    /// Fail `watched` once nothing (not even a `ping`) has arrived for the
    /// heartbeat timeout; the run loop then reconnects from the cursor.
    private func watch(_ watched: any RealtimeSocket, generation: Int) async {
        while !Task.isCancelled {
            guard generation == self.generation, socket === watched else { return }
            let deadline = lastFrameAt.advanced(by: heartbeatTimeout)
            if ContinuousClock.now >= deadline {
                heartbeatExpired = ObjectIdentifier(watched)
                watched.cancel(with: .goingAway, reason: nil)
                return
            }
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
        }
    }

    private func receiveEvents(
        from socket: any RealtimeSocket,
        generation: Int,
        continuation: AsyncStream<RealtimeSignal>.Continuation,
        hasConnected: inout Bool,
        reconnectAttempt: inout Int
    ) async throws {
        let decoder = JSONDecoder()
        let isReconnect = hasConnected
        // Without a cursor a reconnect cannot prove nothing was missed.
        let resumedFromCursor = cursor != nil
        // Set while a resume still owes the app a resync decision: either
        // `realtime.ready` answers it, or the first other frame shows the host
        // does not speak replay.
        var awaitingResumeAnswer = isReconnect || resumedFromCursor
        var ready = false

        while !Task.isCancelled {
            let message = try await socket.receive()
            guard generation == self.generation else { return }
            lastFrameAt = .now
            let data: Data
            switch message {
            case let .string(text): data = Data(text.utf8)
            case let .data(value): data = value
            @unknown default: continue
            }

            guard let event = try? decoder.decode(RealtimeEvent.self, from: data),
                  let frame = try? decoder.decode(JSONValue.self, from: data)
            else {
                continue
            }
            switch RealtimeReplay.classify(cursor: cursor, frame: frame) {
            case let .ready(newCursor, resync):
                cursor = newCursor
                if !ready {
                    // The handshake is the connection: only now is it live.
                    ready = true
                    continuation.yield(isReconnect ? .reconnected : .connected)
                    hasConnected = true
                    reconnectAttempt = 0
                }
                if let resync { continuation.yield(.resyncRequired(resync)) }
                else if awaitingResumeAnswer, !resumedFromCursor {
                    continuation.yield(.resyncRequired(.replayUnavailable))
                }
                awaitingResumeAnswer = false
                continue
            case .duplicate:
                continue
            case .gap:
                // Applying this frame would be out of order: reconnect and let
                // the host replay from the cursor.
                throw RealtimeStreamError.gap(afterSeq: cursor?.seq ?? 0)
            case let .apply(newCursor):
                cursor = newCursor
            case .unsequenced:
                break
            }
            if awaitingResumeAnswer, event.name != "ping" {
                // A host that never sent `realtime.ready` cannot replay.
                awaitingResumeAnswer = false
                continuation.yield(.resyncRequired(.replayUnavailable))
            }
            if event.name == "ping" {
                try await sendPong(over: socket)
            } else if event.isAuthenticationFailure {
                continuation.yield(.authenticationRequired)
                stop(generation: generation)
                return
            } else {
                continuation.yield(.event(event))
            }
        }
    }

    private func sendPong(over socket: any RealtimeSocket) async throws {
        let timestamp = Int64(Date().timeIntervalSince1970 * 1_000)
        try await socket.send(.string(#"{"name":"pong","data":{"timestamp":\#(timestamp)}}"#))
    }
}
