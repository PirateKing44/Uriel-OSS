import Foundation
import Testing
@testable import CommandCenterCore

@Test func realtimeTransportMapsSecureAndLoopbackSchemes() throws {
    let secure = try #require(URL(string: "https://mac-mini.example.ts.net"))
    let loopback = try #require(URL(string: "http://127.0.0.1:25808"))

    #expect(try RealtimeTransport.webSocketURL(for: secure).absoluteString == "wss://mac-mini.example.ts.net/ws")
    #expect(try RealtimeTransport.webSocketURL(for: loopback).absoluteString == "ws://127.0.0.1:25808/ws")
}

@Test func realtimeReconnectBackoffIsBounded() {
    #expect(RealtimeTransport.reconnectDelaySeconds(attempt: 0) == 1)
    #expect(RealtimeTransport.reconnectDelaySeconds(attempt: 1) == 2)
    #expect(RealtimeTransport.reconnectDelaySeconds(attempt: 2) == 5)
    #expect(RealtimeTransport.reconnectDelaySeconds(attempt: 3) == 10)
    #expect(RealtimeTransport.reconnectDelaySeconds(attempt: 99) == 30)
}

@Test func decodesRealtimeEnvelope() throws {
    let data = Data(#"{"name":"message.stream","data":{"conversation_id":"c1","type":"content"}}"#.utf8)
    let event = try JSONDecoder().decode(RealtimeEvent.self, from: data)

    #expect(event.name == "message.stream")
    #expect(event.data == .object([
        "conversation_id": .string("c1"),
        "type": .string("content"),
    ]))
    #expect(!event.isAuthenticationFailure)
}

@Test func recognizesTerminalRealtimeAuthenticationFailure() throws {
    let data = Data(#"{"name":"realtime.error","data":{"code":"REALTIME_AUTH_EXPIRED","recoverable":false}}"#.utf8)
    let event = try JSONDecoder().decode(RealtimeEvent.self, from: data)

    #expect(event.isAuthenticationFailure)
}

// MARK: - HostRealtimeClient over a scripted socket

/// A socket the test drives: frames pushed in are what `receive()` returns.
final class FakeRealtimeSocket: RealtimeSocket, @unchecked Sendable {
    let request: URLRequest
    private let lock = NSLock()
    private var queued: [URLSessionWebSocketTask.Message] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var sentFrames: [String] = []
    private var wasResumed = false
    private var wasCancelled = false
    private var failure: Error?

    init(request: URLRequest) {
        self.request = request
    }

    var url: String { request.url?.absoluteString ?? "" }
    var sent: [String] { lock.withLock { sentFrames } }
    var resumed: Bool { lock.withLock { wasResumed } }
    var cancelled: Bool { lock.withLock { wasCancelled } }

    func push(_ text: String) {
        let pending: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            guard !wasCancelled, failure == nil else { return nil }
            if let waiter {
                self.waiter = nil
                return waiter
            }
            queued.append(.string(text))
            return nil
        }
        pending?.resume(returning: .string(text))
    }

    /// The network dropped the connection.
    func drop() {
        let pending: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            failure = URLError(.networkConnectionLost)
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(throwing: URLError(.networkConnectionLost))
    }

    func resume() {
        lock.withLock { wasResumed = true }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if wasCancelled {
                lock.unlock()
                continuation.resume(throwing: URLError(.cancelled))
            } else if let failure {
                lock.unlock()
                continuation.resume(throwing: failure)
            } else if !queued.isEmpty {
                let next = queued.removeFirst()
                lock.unlock()
                continuation.resume(returning: next)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        if case let .string(text) = message { lock.withLock { sentFrames.append(text) } }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let pending: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            wasCancelled = true
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(throwing: URLError(.cancelled))
    }
}

final class FakeSocketFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [FakeRealtimeSocket] = []

    var sockets: [FakeRealtimeSocket] { lock.withLock { opened } }

    func make(_ request: URLRequest) -> any RealtimeSocket {
        let socket = FakeRealtimeSocket(request: request)
        lock.withLock { opened.append(socket) }
        return socket
    }

    func socket(_ index: Int) async throws -> FakeRealtimeSocket {
        try await eventually("socket #\(index) opened") { self.sockets.count > index }
        return sockets[index]
    }
}

/// Collects what the client yields, as AppModel's loop would read it.
final class SignalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [RealtimeSignal] = []
    private(set) var task: Task<Void, Never>?

    var signals: [RealtimeSignal] { lock.withLock { received } }

    func record(_ stream: AsyncStream<RealtimeSignal>) {
        task = Task {
            for await signal in stream {
                self.lock.withLock { self.received.append(signal) }
            }
        }
    }
}

struct EventuallyTimeout: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

func eventually(_ what: String, timeout: Duration = .seconds(3), _ condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw EventuallyTimeout(what: what)
}

private func streamFrame(_ seq: Int, conversation: String = "c1", epoch: String = "e1") -> String {
    #"{"name":"message.stream","data":{"conversation_id":"\#(conversation)","type":"content","data":"t\#(seq)"},"seq":\#(seq),"epoch":"\#(epoch)"}"#
}

private func readyFrame(_ seq: Int, resumed: Bool, epoch: String = "e1") -> String {
    #"{"name":"realtime.ready","data":{"epoch":"\#(epoch)","seq":\#(seq),"resumed":\#(resumed)}}"#
}

private let pingFrame = #"{"name":"ping","data":{"timestamp":1700000000000}}"#

private func isPong(_ text: String) -> Bool {
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let data = object["data"] as? [String: Any]
    else { return false }
    return object.count == 2 && object["name"] as? String == "pong"
        && data.count == 1 && data["timestamp"] is NSNumber
}

private func makeClient(
    _ factory: FakeSocketFactory,
    heartbeatTimeout: Duration = .seconds(60)
) -> HostRealtimeClient {
    HostRealtimeClient(
        baseURL: URL(string: "https://mac-mini.example.ts.net")!,
        heartbeatTimeout: heartbeatTimeout,
        reconnectDelay: { _ in .milliseconds(1) },
        makeSocket: factory.make
    )
}

private let token: HostRealtimeClient.TokenProvider = { "ws-token" }

@Suite struct HostRealtimeClientTests {
    @Test func cursorSurvivesBackgroundingAndAppModelStyleReconnect() async throws {
        let factory = FakeSocketFactory()
        let client = makeClient(factory)

        // First foreground: AppModel.startRealtime -> connect.
        let first = SignalRecorder()
        first.record(await client.connect(tokenProvider: token))
        let socket0 = try await factory.socket(0)
        #expect(socket0.url == "wss://mac-mini.example.ts.net/ws?replay=1")
        #expect(socket0.request.value(forHTTPHeaderField: "Authorization") == "Bearer ws-token")
        socket0.push(readyFrame(4, resumed: false))
        socket0.push(streamFrame(5))
        try await eventually("the sequenced frame") {
            first.signals.contains { if case .event = $0 { true } else { false } }
        }
        #expect(await client.currentCursor == RealtimeCursor(epoch: "e1", seq: 5))

        // .background: AppModel.suspendRealtime cancels its loop over the stream.
        first.task?.cancel()
        try await eventually("the socket closed on suspend") { socket0.cancelled }

        // .active: AppModel.resumeRealtime -> startRealtime -> connect on the same client.
        let second = SignalRecorder()
        second.record(await client.connect(tokenProvider: token))
        let socket1 = try await factory.socket(1)
        #expect(socket1.url == "wss://mac-mini.example.ts.net/ws?replay=1&resume_epoch=e1&after_seq=5")
        #expect(await client.currentCursor == RealtimeCursor(epoch: "e1", seq: 5))

        // The stale stream's late termination must not stop the new socket.
        try await Task.sleep(for: .milliseconds(50))
        #expect(!socket1.cancelled)

        // Resumed: replay lands in order and advances the cursor.
        socket1.push(readyFrame(5, resumed: true))
        socket1.push(streamFrame(6))
        try await eventually("the replayed frame") {
            second.signals.contains { if case .event = $0 { true } else { false } }
        }
        #expect(second.signals.first == .connected)
        #expect(!second.signals.contains { if case .resyncRequired = $0 { true } else { false } })
        #expect(await client.currentCursor == RealtimeCursor(epoch: "e1", seq: 6))
        second.task?.cancel()
    }

    @Test func resetCursorStartsTheNextConnectionFresh() async throws {
        let factory = FakeSocketFactory()
        let client = makeClient(factory)
        let first = SignalRecorder()
        first.record(await client.connect(tokenProvider: token))
        let socket0 = try await factory.socket(0)
        socket0.push(readyFrame(9, resumed: false))
        try await eventually("the cursor") { await client.currentCursor != nil }

        // Sign-out or another host.
        await client.stop()
        await client.resetCursor()
        let second = SignalRecorder()
        second.record(await client.connect(tokenProvider: token))
        let socket1 = try await factory.socket(1)
        #expect(socket1.url == "wss://mac-mini.example.ts.net/ws?replay=1")
        second.task?.cancel()
    }

    @Test func connectedOnlyAfterTheReadyHandshake() async throws {
        let factory = FakeSocketFactory()
        let client = makeClient(factory)
        let recorder = SignalRecorder()
        recorder.record(await client.connect(tokenProvider: token))

        let socket0 = try await factory.socket(0)
        try await eventually("resume()") { socket0.resumed }
        // Resumed and even pinged, but no handshake yet: still connecting.
        socket0.push(pingFrame)
        try await eventually("the pong") { socket0.sent.count == 1 }
        #expect(recorder.signals.isEmpty)

        socket0.push(readyFrame(3, resumed: false))
        try await eventually(".connected") { recorder.signals == [.connected] }

        // The network drops; the reconnect is not live until its handshake either.
        socket0.drop()
        let socket1 = try await factory.socket(1)
        #expect(socket1.url == "wss://mac-mini.example.ts.net/ws?replay=1&resume_epoch=e1&after_seq=3")
        try await eventually("resume() of the reconnect") { socket1.resumed }
        socket1.push(pingFrame)
        try await eventually("the reconnect's pong") { socket1.sent.count == 1 }
        #expect(recorder.signals.count == 2)
        guard case .disconnected = recorder.signals.last else {
            Issue.record("expected .disconnected, got \(recorder.signals)")
            return
        }

        socket1.push(readyFrame(3, resumed: true))
        try await eventually(".reconnected") { recorder.signals.last == .reconnected }
        #expect(!recorder.signals.contains { if case .resyncRequired = $0 { true } else { false } })
        recorder.task?.cancel()
    }

    @Test func silentSocketFailsAndReconnectsFromTheCursorAndPingsKeepItAlive() async throws {
        let factory = FakeSocketFactory()
        // Generous against the ping cadence below, so a loaded machine (a
        // parallel cargo build) cannot stretch a gap past it.
        let client = makeClient(factory, heartbeatTimeout: .seconds(2))
        let recorder = SignalRecorder()
        recorder.record(await client.connect(tokenProvider: token))

        let socket0 = try await factory.socket(0)
        socket0.push(readyFrame(1, resumed: false))
        socket0.push(streamFrame(2))
        try await eventually("the frame") { recorder.signals.count == 2 }

        // Host pings well inside the timeout: every one is answered, the socket stays up.
        // Each ping waits for its pong, so the gap tracks the client, not a sleep.
        for index in 0..<8 {
            socket0.push(pingFrame)
            try await eventually("pong \(index + 1)") { socket0.sent.count == index + 1 }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!socket0.cancelled)
        #expect(factory.sockets.count == 1)
        #expect(socket0.sent.count == 8)
        #expect(socket0.sent.allSatisfy(isPong))

        // Then silence past the timeout: the client fails the socket itself.
        try await eventually("the watchdog to fail the socket", timeout: .seconds(6)) { socket0.cancelled }
        let socket1 = try await factory.socket(1)
        #expect(socket1.url == "wss://mac-mini.example.ts.net/ws?replay=1&resume_epoch=e1&after_seq=2")
        let disconnect = recorder.signals.compactMap { signal -> String? in
            if case let .disconnected(message) = signal { message } else { nil }
        }
        #expect(disconnect.count == 1)
        #expect(disconnect.first?.contains("heartbeat") == true)

        socket1.push(readyFrame(2, resumed: true))
        try await eventually(".reconnected") { recorder.signals.last == .reconnected }
        recorder.task?.cancel()
    }
}
