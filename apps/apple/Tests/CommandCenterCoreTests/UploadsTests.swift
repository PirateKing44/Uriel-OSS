import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

/// Records what the client hands its upload transport: the request and the
/// body file, read back from disk the way a session would stream it.
private final class RecordingTransport: UploadTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var request: URLRequest?
    private(set) var body: Data?
    private(set) var bodyFile: URL?
    let reply: String
    let status: Int

    init(status: Int = 200, reply: String) {
        self.status = status
        self.reply = reply
    }

    func upload(_ request: URLRequest, bodyFile: URL, progress: (@Sendable (Double) -> Void)?) async throws -> (Data, HTTPURLResponse) {
        let data = try Data(contentsOf: bodyFile)
        lock.withLock {
            self.request = request
            self.body = data
            self.bodyFile = bodyFile
        }
        try? FileManager.default.removeItem(at: bodyFile)
        progress?(1)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(reply.utf8), response)
    }
}

private func tempFile(_ name: String, bytes: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try bytes.write(to: url)
    return url
}

@Suite struct UploadsTests {
    @Test func theStreamedBodyHasTheSameLayoutAsTheInMemoryOne() throws {
        let source = try tempFile("a\"b.png", bytes: Data([1, 2, 3]))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let scratch = source.deletingLastPathComponent().appendingPathComponent("bodies", isDirectory: true)
        let body = try MultipartForm.writeBody(boundary: "B", fileName: "a\"b.png", mimeType: "image/png", source: source, in: scratch)
        #expect(try Data(contentsOf: body) == HermesMultipart.body(boundary: "B", fileName: "a\"b.png", mimeType: "image/png", data: Data([1, 2, 3])))
    }

    @Test func aLargeFileIsCopiedThroughTheBufferIntact() throws {
        // Larger than several chunks and not a multiple of one.
        var bytes = Data(count: MultipartForm.chunkSize * 3 + 12345)
        bytes.withUnsafeMutableBytes { buffer in
            for index in buffer.indices { buffer[index] = UInt8(truncatingIfNeeded: index &* 31) }
        }
        let source = try tempFile("IMG_0001.HEIC", bytes: bytes)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let scratch = source.deletingLastPathComponent().appendingPathComponent("bodies", isDirectory: true)
        let fields = [(name: "file_name", value: "IMG_0001.HEIC"), (name: "conversation_id", value: "c1")]
        let body = try MultipartForm.writeBody(boundary: "X", fileName: "IMG_0001.HEIC", mimeType: "image/heic", source: source, fields: fields, in: scratch)
        let written = try Data(contentsOf: body)
        let head = MultipartForm.fileHead(boundary: "X", fileName: "IMG_0001.HEIC", mimeType: "image/heic")
        let tail = MultipartForm.tail(boundary: "X", fields: fields)
        #expect(written.count == head.count + bytes.count + tail.count)
        #expect(written.prefix(head.count) == head)
        #expect(written.dropFirst(head.count).prefix(bytes.count) == bytes)
        #expect(written.suffix(tail.count) == tail)
        #expect(String(decoding: tail, as: UTF8.self) == "\r\n--X\r\nContent-Disposition: form-data; name=\"file_name\"\r\n\r\nIMG_0001.HEIC\r\n--X\r\nContent-Disposition: form-data; name=\"conversation_id\"\r\n\r\nc1\r\n--X--\r\n")
    }

    @Test func projectUploadSendsAHEICFileAsHEICFromABodyFile() async throws {
        let photo = Data([0, 0, 0, 0x18]) + Data("ftypheic".utf8) + Data(repeating: 7, count: 64)
        let source = try tempFile("IMG_0042.HEIC", bytes: photo)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let transport = RecordingTransport(reply: #"{"success":true,"data":"/tmp/aionui/c1/IMG_0042.HEIC"}"#)
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, bearerToken: "t", uploads: transport)
        let progress = ProgressBox()

        let reference = try await client.uploadAttachment(
            fileURL: source, fileName: "IMG_0042.HEIC", mimeType: "image/heic", conversationID: "c1",
            progress: { progress.set($0) }
        )

        #expect(reference == .upload(path: "/tmp/aionui/c1/IMG_0042.HEIC"))
        let request = try #require(transport.request)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/fs/upload")
        #expect(request.httpBody == nil && request.httpBodyStream == nil, "the body is the file, not the request")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let csrf = try #require(request.value(forHTTPHeaderField: "x-csrf-token"))
        #expect(request.value(forHTTPHeaderField: "Cookie") == "aionui-csrf-token=\(csrf)")
        let boundary = try #require(request.value(forHTTPHeaderField: "Content-Type")?.components(separatedBy: "boundary=").last)
        let body = try #require(transport.body)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"IMG_0042.HEIC\"\r\nContent-Type: image/heic\r\n\r\n"))
        #expect(body.range(of: photo) != nil, "HEIC bytes go as they are, not re-encoded")
        #expect(text.hasSuffix("--\(boundary)--\r\n"))
        #expect(progress.value == 1)
        // The body file was a separate temporary file; the picked photo is untouched.
        #expect(transport.bodyFile != source)
        #expect(try Data(contentsOf: source) == photo)
    }

    @Test func hermesUploadSendsHEICAsHEIC() async throws {
        let source = try tempFile("IMG_0042.HEIC", bytes: Data("ftypheic-bytes".utf8))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let transport = RecordingTransport(reply: #"{"success":true,"data":{"id":"att1","name":"IMG_0042.jpg","mime":"image/jpeg","size":9,"kind":"image"}}"#)
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, bearerToken: "t", uploads: transport)
        let attachment = try await client.uploadHermesAttachment(profile: "sample-agent", fileURL: source, fileName: "IMG_0042.HEIC", mimeType: "image/heic")
        #expect(attachment.isImage)
        #expect(transport.request?.url?.path == "/api/hermes/agents/sample-agent/attachments")
        let text = String(decoding: try #require(transport.body), as: UTF8.self)
        #expect(text.contains("filename=\"IMG_0042.HEIC\"\r\nContent-Type: image/heic\r\n\r\nftypheic-bytes\r\n"))
    }

    @Test func aRejectedUploadReportsTheHostsReason() async throws {
        let source = try tempFile("big.mov", bytes: Data([1]))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let client = CommandCenterAPIClient(
            baseURL: URL(string: "https://host.test")!, bearerToken: "t",
            uploads: RecordingTransport(status: 413, reply: "")
        )
        await #expect(throws: APIClientError.server(status: 413, message: "The attachment is larger than 30 MB.")) {
            _ = try await client.uploadAttachment(fileURL: source, fileName: "big.mov", mimeType: "video/quicktime", conversationID: "c1")
        }
    }

    @Test func theBackgroundSessionIsConfiguredForUploadsThatOutliveTheApp() {
        let configuration = BackgroundUploadTransport.configuration()
        #expect(configuration.identifier == "org.urieloss.uriel.uploads")
        #expect(configuration.sessionSendsLaunchEvents)
        #expect(!configuration.isDiscretionary)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieStorage == nil)
    }

    // MARK: The ledger behind the background session's delegate

    @Test func theLedgerResumesTheWaiterWithTheResponseAndDeletesTheBody() async throws {
        let ledger = UploadLedger()
        let body = try tempFile("body.multipart", bytes: Data([1]))
        defer { try? FileManager.default.removeItem(at: body.deletingLastPathComponent()) }
        let progress = ProgressBox()
        let url = URL(string: "https://host.test/api/fs/upload")!
        let result: (Data, HTTPURLResponse) = try await withCheckedThrowingContinuation { waiter in
            ledger.register(7, bodyFile: body, progress: { progress.set($0) }, waiter: waiter)
            ledger.sent(7, bytes: 50, of: 200)
            ledger.received(7, Data(#"{"success":"#.utf8))
            ledger.received(7, Data("true}".utf8))
            ledger.complete(7, response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil), error: nil, describedBody: nil)
        }
        #expect(String(decoding: result.0, as: UTF8.self) == #"{"success":true}"#)
        #expect(result.1.statusCode == 200)
        #expect(progress.value == 0.25)
        #expect(!FileManager.default.fileExists(atPath: body.path))
        #expect(ledger.count == 0)
    }

    @Test func theLedgerPassesAFailureOn() async throws {
        let ledger = UploadLedger()
        let body = try tempFile("body.multipart", bytes: Data([1]))
        defer { try? FileManager.default.removeItem(at: body.deletingLastPathComponent()) }
        await #expect(throws: URLError.self) {
            let _: (Data, HTTPURLResponse) = try await withCheckedThrowingContinuation { waiter in
                ledger.register(8, bodyFile: body, progress: nil, waiter: waiter)
                ledger.complete(8, response: nil, error: URLError(.networkConnectionLost), describedBody: nil)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: body.path))
    }

    @Test func anOrphanFromAnEarlierLaunchOnlyHasItsBodyDeleted() throws {
        let ledger = UploadLedger()
        let body = try tempFile("orphan.multipart", bytes: Data([1]))
        defer { try? FileManager.default.removeItem(at: body.deletingLastPathComponent()) }
        // No waiter in this process: nothing to resume, nothing to crash on.
        ledger.complete(99, response: nil, error: nil, describedBody: body.path)
        #expect(!FileManager.default.fileExists(atPath: body.path))
        #expect(UploadLedger.fraction(sent: 1, expected: 0) == nil)
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Double?
    var value: Double? { lock.withLock { stored } }
    func set(_ value: Double) { lock.withLock { stored = value } }
}
