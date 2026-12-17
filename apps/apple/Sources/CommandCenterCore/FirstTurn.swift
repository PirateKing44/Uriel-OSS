import Foundation

/// A pending receipt is different from a rejected command. A 503 can also
/// mean the handler finished but its response could not be recorded.
public struct SubmissionUnconfirmed: LocalizedError, Equatable, Sendable {
    public let status: Int
    public var errorDescription: String? { "Waiting for the Mac to confirm this request." }
}

/// Persist the wire bytes as well as the UI state. The host hashes the raw
/// request, so even a change in JSON field order would invalidate a retry.
public struct FirstTurn: Codable, Sendable, Identifiable {
    public struct File: Codable, Sendable {
        public let name: String
        public let mime: String?
        public var reference: ChatFileReference?

        public init(name: String, mime: String?, reference: ChatFileReference?) {
            self.name = name
            self.mime = mime
            self.reference = reference
        }
    }

    public let id: UUID
    public let messageID: UUID
    public let createPayload: Data
    public let text: String
    public let pastes: [PastedText]
    public let skills: [String]
    public var files: [File]
    public var conversation: CreatedConversation?
    public private(set) var messagePayload: Data?
    public var body: NewChatRequestBody { get throws { try JSONDecoder().decode(NewChatRequestBody.self, from: createPayload) } }

    public init(body: NewChatRequestBody, text: String, pastes: [PastedText], skills: [String], files: [File]) throws {
        id = UUID()
        messageID = UUID()
        createPayload = try JSONEncoder().encode(body)
        self.text = text
        self.pastes = pastes
        self.skills = skills
        self.files = files
    }

    /// Checkpoint this payload before sending. Never silently drop a file.
    public mutating func prepareMessage() throws -> Data {
        if let messagePayload { return messagePayload }
        let references = files.compactMap(\.reference)
        guard references.count == files.count else { throw APIClientError.missingData }
        let bytes = try CommandCenterAPIClient.messagePayload(content: body.name, files: references, injectSkills: skills)
        messagePayload = bytes
        return bytes
    }

    /// Only the guard's specific pending response warrants polling. Replaying
    /// an ordinary 409 or a failed receipt write cannot advance the operation.
    public static func confirm<T: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        operation: () async throws -> T
    ) async throws -> T {
        var delays = [1, 2, 4, 8, 15, 30].makeIterator()
        while true {
            try Task.checkCancellation()
            do { return try await operation() }
            catch let error as SubmissionUnconfirmed where error.status == 409 {
                guard let seconds = delays.next() else { throw error }
                try await sleep(.seconds(seconds))
            }
        }
    }
}
