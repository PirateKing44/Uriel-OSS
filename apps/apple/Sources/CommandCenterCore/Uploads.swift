import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// File-backed uploads.
//
// A picked file is never read into memory: the multipart body is written to a
// temporary file in 1 MiB chunks (`MultipartForm.writeBody`) and sent from that
// file. The app sends through `BackgroundUploadTransport`, a background
// `URLSession`, so an upload keeps going while the phone is locked or the app is
// suspended; tests and previews use `SessionUploadTransport`.

/// multipart/form-data pieces for the host's upload routes.
public enum MultipartForm {
    /// Header values cannot carry quotes or line breaks.
    public static func clean(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    /// The opening boundary and headers of the `file` part.
    public static func fileHead(boundary: String, fileName: String, mimeType: String) -> Data {
        var head = "--\(boundary)\r\n"
        head += "Content-Disposition: form-data; name=\"file\"; filename=\"\(clean(fileName))\"\r\n"
        head += "Content-Type: \(clean(mimeType))\r\n\r\n"
        return Data(head.utf8)
    }

    /// Everything after the file's bytes: any text fields, then the closing boundary.
    public static func tail(boundary: String, fields: [(name: String, value: String)] = []) -> Data {
        var tail = ""
        for field in fields {
            tail += "\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"\(clean(field.name))\"\r\n\r\n\(field.value)"
        }
        tail += "\r\n--\(boundary)--\r\n"
        return Data(tail.utf8)
    }

    /// Where request bodies wait for their upload. The transport deletes each one
    /// when its upload ends; a leftover (the app was killed) is swept later.
    public static var bodyDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("UrielUploadBodies", isDirectory: true)
    }

    public static let chunkSize = 1024 * 1024

    /// Write the whole body to a new temporary file, copying `source` through a
    /// 1 MiB buffer so a 30 MB file never sits in memory. Returns the body file.
    public static func writeBody(
        boundary: String, fileName: String, mimeType: String, source: URL,
        fields: [(name: String, value: String)] = [], in directory: URL = MultipartForm.bodyDirectory
    ) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(UUID().uuidString).multipart")
        guard files.createFile(atPath: destination.path, contents: nil) else {
            throw APIClientError.server(status: 0, message: "The upload could not be prepared on the phone.")
        }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            try output.write(contentsOf: fileHead(boundary: boundary, fileName: fileName, mimeType: mimeType))
            while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: tail(boundary: boundary, fields: fields))
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
        return destination
    }
}

/// Sends a request body that is already in a file.
public protocol UploadTransport: Sendable {
    /// Upload `bodyFile`. The transport owns the file from here and deletes it
    /// when the upload ends, whichever way it ends.
    func upload(_ request: URLRequest, bodyFile: URL, progress: (@Sendable (Double) -> Void)?) async throws -> (Data, HTTPURLResponse)
}

/// A foreground session (tests, previews, and a host that only needs `URLSession`).
public struct SessionUploadTransport: UploadTransport {
    let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    public func upload(_ request: URLRequest, bodyFile: URL, progress: (@Sendable (Double) -> Void)?) async throws -> (Data, HTTPURLResponse) {
        defer { try? FileManager.default.removeItem(at: bodyFile) }
        let delegate = progress.map { UploadProgressDelegate($0) }
        let (data, response) = try await session.upload(for: request, fromFile: bodyFile, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
        return (data, http)
    }
}

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_: URLSession, task _: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        UploadLedger.fraction(sent: totalBytesSent, expected: totalBytesExpectedToSend).map(report)
    }
}

/// The uploads a background session is running for this process: who is
/// waiting for each task, its progress callback, the response bytes so far and
/// the body file to delete. Delegate callbacks look tasks up by identifier.
final class UploadLedger: @unchecked Sendable {
    typealias Waiter = CheckedContinuation<(Data, HTTPURLResponse), Error>

    private struct Pending {
        let bodyFile: URL
        let progress: (@Sendable (Double) -> Void)?
        let waiter: Waiter
        var data = Data()
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]

    static func fraction(sent: Int64, expected: Int64) -> Double? {
        guard expected > 0 else { return nil }
        return min(1, Double(sent) / Double(expected))
    }

    var count: Int { lock.withLock { pending.count } }

    func contains(_ task: Int) -> Bool { lock.withLock { pending[task] != nil } }

    func register(_ task: Int, bodyFile: URL, progress: (@Sendable (Double) -> Void)?, waiter: Waiter) {
        lock.withLock { pending[task] = Pending(bodyFile: bodyFile, progress: progress, waiter: waiter) }
    }

    func sent(_ task: Int, bytes: Int64, of expected: Int64) {
        let report = lock.withLock { pending[task]?.progress }
        if let report, let value = Self.fraction(sent: bytes, expected: expected) { report(value) }
    }

    func received(_ task: Int, _ data: Data) {
        lock.withLock { pending[task]?.data.append(data) }
    }

    /// The task ended. Resumes its waiter, if this process still has one, and
    /// deletes the body file: the registered one, or for a task left over from
    /// an earlier launch, the one named in `taskDescription`.
    func complete(_ task: Int, response: URLResponse?, error: Error?, describedBody: String?) {
        let entry = lock.withLock { pending.removeValue(forKey: task) }
        let body = entry?.bodyFile ?? describedBody.map { URL(fileURLWithPath: $0) }
        if let body { try? FileManager.default.removeItem(at: body) }
        guard let entry else { return }
        if let error {
            entry.waiter.resume(throwing: error)
        } else if let http = response as? HTTPURLResponse {
            entry.waiter.resume(returning: (entry.data, http))
        } else {
            entry.waiter.resume(throwing: APIClientError.invalidResponse)
        }
    }
}

/// Uploads on a background `URLSession`: they continue while the app is
/// suspended or the screen is locked.
///
/// Background sessions only report through delegate callbacks, so each upload
/// registers a continuation in an `UploadLedger` keyed by task identifier, and
/// the delegate resumes it on completion. The composer that awaits `upload`
/// therefore still gets the host's answer or the failure.
///
/// Relaunch: if iOS terminates the app while an upload runs, the system
/// finishes the transfer and relaunches the app in the background with
/// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
/// The app hands that handler to `handleEvents`; this session (same identifier)
/// receives the completions, and since no composer from the old process is
/// waiting, each orphan's body file is deleted and the result dropped: the
/// draft chip died with the process, so the user attaches the file again. On a
/// normal launch, tasks left from an earlier process are cancelled for the same
/// reason, and body files older than a day are swept.
public final class BackgroundUploadTransport: NSObject, UploadTransport, URLSessionDataDelegate, @unchecked Sendable {
    public static let identifier = "org.urieloss.uriel.uploads"

    /// The session settings, kept separate so they can be checked without a session.
    public static func configuration(identifier: String = identifier) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // The user is waiting on the chip: start now, not when iOS finds it convenient.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        // Auth is the explicit bearer plus CSRF pair (`authenticate`), never ambient cookies.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return configuration
    }

    public let identifier: String
    private let ledger = UploadLedger()
    private let lock = NSLock()
    private var session: URLSession?
    private var eventsDone: (() -> Void)?
    private var reclaimed: Task<Void, Never>?

    public init(identifier: String = BackgroundUploadTransport.identifier) {
        self.identifier = identifier
        super.init()
        let session = URLSession(configuration: Self.configuration(identifier: identifier), delegate: self, delegateQueue: nil)
        self.session = session
        let ledger = ledger
        reclaimed = Task {
            // Tasks this process did not start belong to a composer that no longer exists.
            for task in await session.allTasks where !ledger.contains(task.taskIdentifier) {
                task.cancel()
            }
            Self.sweepBodies(olderThan: Date().addingTimeInterval(-24 * 3600))
        }
    }

    /// From the app delegate: keep iOS's completion handler until the session
    /// has delivered every event for this relaunch.
    public func handleEvents(forSession identifier: String, completion: @escaping @Sendable () -> Void) -> Bool {
        guard identifier == self.identifier else { return false }
        lock.withLock { eventsDone = completion }
        return true
    }

    public func upload(_ request: URLRequest, bodyFile: URL, progress: (@Sendable (Double) -> Void)?) async throws -> (Data, HTTPURLResponse) {
        await reclaimed?.value
        guard let session = lock.withLock({ self.session }) else {
            try? FileManager.default.removeItem(at: bodyFile)
            throw APIClientError.invalidResponse
        }
        let task = session.uploadTask(with: request, fromFile: bodyFile)
        // Lets a relaunched process find and delete the body of an orphan.
        task.taskDescription = bodyFile.path
        let ledger = ledger
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                ledger.register(task.taskIdentifier, bodyFile: bodyFile, progress: progress, waiter: waiter)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func sweepBodies(olderThan cutoff: Date) {
        let files = FileManager.default
        let directory = MultipartForm.bodyDirectory
        guard let bodies = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for body in bodies {
            let modified = (try? body.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff { try? files.removeItem(at: body) }
        }
    }

    // MARK: URLSession delegate

    public func urlSession(_: URLSession, task: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        ledger.sent(task.taskIdentifier, bytes: totalBytesSent, of: totalBytesExpectedToSend)
    }

    public func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        ledger.received(dataTask.taskIdentifier, data)
    }

    public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        ledger.complete(task.taskIdentifier, response: task.response, error: error, describedBody: task.taskDescription)
    }

    #if os(iOS)
    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { eventsDone = nil }
            return eventsDone
        }
        guard let done else { return }
        DispatchQueue.main.async { done() }
    }
    #endif
}
