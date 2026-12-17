import CommandCenterCore
import CryptoKit
import Foundation
import Observation
import os

/// A durable local outbox for the gap before a conversation ID exists.
/// Each stage is written before its dependent network request. Only immutable
/// request bytes leave the outbox, including after a process restart.
@MainActor @Observable
final class FirstTurnOutbox {
    struct Entry: Codable, Identifiable {
        var turn: FirstTurn
        let projectName: String?
        let backend: String?
        // Preflight and rejected drafts require explicit user action.
        var ready = false
        // A stopped operation may already exist on the host. An explicit
        // restart must keep both keys and both payloads intact.
        var stopped: Bool?
        var id: UUID { turn.id }
        var workspace: String { (try? turn.body.extra.workspace) ?? "" }
    }

    private static let log = Logger(subsystem: "org.urieloss.uriel", category: "new-chat")
    private(set) var entries: [UUID: Entry] = [:]
    private(set) var progress: [UUID: String] = [:]
    private var root: URL?
    private var generation = UUID()
    private var paused: Set<UUID> = []

    static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func bind(host: URL, identity: String) {
        let scope = Self.fingerprint(host.absoluteString + "\n" + identity)
        let directory = URL.applicationSupportDirectory.appending(path: "FirstTurns/\(scope)", directoryHint: .isDirectory)
        guard root != directory else { return }
        reset()
        root = directory
        let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in children where UUID(uuidString: folder.lastPathComponent) != nil {
            do {
                let data = try Data(contentsOf: folder.appending(path: "entry.json"))
                let entry = try JSONDecoder().decode(Entry.self, from: data)
                guard entry.id.uuidString == folder.lastPathComponent else { continue }
                entries[entry.id] = entry
            } catch {
                Self.log.error("Unable to restore a protected new chat draft")
            }
        }
    }

    func reset() {
        generation = UUID()
        root = nil
        entries = [:]
        progress = [:]
        paused = []
    }

    private func folder(_ id: UUID) throws -> URL {
        guard let root else { throw APIClientError.unauthorized }
        return root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    func file(_ id: UUID, _ index: Int) throws -> URL {
        try folder(id).appending(path: "file-\(index)")
    }

    func stage(_ entry: Entry, local: [Int: URL]) throws {
        var destination = try folder(entry.id)
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        do {
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try destination.setResourceValues(properties)
            for (index, source) in local {
                let copy = try file(entry.id, index)
                try manager.copyItem(at: source, to: copy)
                try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: copy.path)
            }
            try save(entry)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    func save(_ entry: Entry) throws {
        try JSONEncoder().encode(entry).write(to: folder(entry.id).appending(path: "entry.json"),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        entries[entry.id] = entry
    }

    func discard(_ id: UUID) throws {
        guard progress[id] == nil else { throw CancellationError() }
        try FileManager.default.removeItem(at: folder(id))
        entries[id] = nil
        paused.remove(id)
    }

    func pause(_ id: UUID) { paused.insert(id) }

    func endReview() { paused.removeAll() }

    func resumeAvailable(model: AppModel) async {
        guard let client = model.client, model.phase == .ready else { return }
        let session = generation
        for entry in Array(entries.values) where entry.ready && !paused.contains(entry.id) && progress[entry.id] == nil {
            guard session == generation, model.client === client else { break }
            do {
                _ = try await deliver(entry.id, client: client)
                guard session == generation else { return }
                ToastCenter.shared.show("First message sent.", systemImage: "checkmark")
                await model.refresh(includeSettings: false)
            } catch {
                // The pending row stays available for explicit recovery.
            }
        }
    }

    func deliver(_ id: UUID, client: CommandCenterAPIClient) async throws -> ChatReference {
        guard var entry = entries[id], entry.ready, progress[id] == nil else { throw CancellationError() }
        let session = generation
        let body = try entry.turn.body
        let started = ContinuousClock.now
        let trace = String(Self.fingerprint(id.uuidString).prefix(12))
        var attempts = 0
        func attempt(_ step: String) throws {
            try check()
            attempts += 1
            Self.log.info("New chat trace=\(trace, privacy: .public) step=\(step, privacy: .public) attempt=\(attempts)")
        }
        func check() throws {
            try Task.checkCancellation()
            guard generation == session, entries[id] != nil else { throw CancellationError() }
        }
        func stage(_ label: String) {
            progress[id] = label
            Self.log.info("New chat trace=\(trace, privacy: .public) stage=\(label, privacy: .public) elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)")
        }
        defer { if generation == session { progress[id] = nil } }
        do {
            if entry.turn.conversation == nil {
                stage(body.extra.workspaceMode == "worktree" ? "Preparing your worktree…" : "Creating chat…")
                let bytes = entry.turn.createPayload
                entry.turn.conversation = try await FirstTurn.confirm {
                    try attempt("create")
                    return try await client.createConversation(payload: bytes, key: id.uuidString)
                }
                try check()
                try save(entry)
            }
            guard let chat = entry.turn.conversation else { throw APIClientError.missingData }
            for index in entry.turn.files.indices where entry.turn.files[index].reference == nil {
                stage("Uploading files…")
                let item = entry.turn.files[index]
                try attempt("upload")
                let reference = try await client.uploadAttachment(
                    fileURL: file(id, index), fileName: item.name, mimeType: item.mime ?? "application/octet-stream",
                    conversationID: chat.id
                )
                try check()
                entry.turn.files[index].reference = reference
                try save(entry)
            }
            if !body.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !entry.turn.files.isEmpty {
                stage("Sending your message…")
                let message = try entry.turn.prepareMessage()
                try save(entry)
                let key = entry.turn.messageID.uuidString
                do {
                    _ = try await FirstTurn.confirm {
                        try attempt("send")
                        return try await client.sendMessage(conversationID: chat.id, payload: message, key: key)
                    }
                } catch {
                    try check()
                    // A receipt can stay pending after a host interruption.
                    // Look only in the created chat, never by title or project.
                    guard isAmbiguousSendFailure(error), let page = try? await client.messages(conversationID: chat.id),
                          SendRecovery.outcome(content: body.name, lastMessageIDAtTap: nil, transcript: page.items) == .delivered
                    else { throw error }
                }
            }
            try check()
            progress[id] = nil
            try discard(id)
            Self.log.info("New chat trace=\(trace, privacy: .public) confirmed after \(attempts) requests")
            return ChatReference(id: chat.id, title: chat.name, projectID: chat.projectID,
                                 projectName: entry.projectName, backend: entry.backend)
        } catch {
            guard generation == session else { throw CancellationError() }
            // Only definitive application rejections unlock editing. Keep an
            // ambiguous create or message bound to its original request.
            if case let APIClientError.server(status, _) = error,
               (400..<500).contains(status), ![408, 429].contains(status),
               entry.turn.conversation == nil || entry.turn.messagePayload != nil {
                entry.ready = false
                try save(entry)
            }
            let code: Int
            if case let APIClientError.server(status, _) = error {
                code = status
            } else {
                code = (error as? SubmissionUnconfirmed)?.status ?? (error as NSError).code
            }
            Self.log.warning("New chat trace=\(trace, privacy: .public) retained for recovery, code=\(code, privacy: .public)")
            throw error
        }
    }
}
