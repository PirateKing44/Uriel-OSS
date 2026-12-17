// Unsent text, a pending reply and uploaded attachments, kept per chat on
// this phone (as ChatGPT keeps a draft), so leaving a chat loses nothing.
import CommandCenterCore
import Foundation
import UIKit

struct ComposerDraft: Codable, Equatable {
    struct File: Codable, Equatable {
        var name: String
        var isImage: Bool
        var kind: String
        var path: String?
        var peID: String?
        var relativePath: String?
    }

    var text = ""
    var replyTo: String?
    var files: [File] = []
    /// Long pastes kept as chips. Optional so a draft saved before chips existed still decodes.
    var pastes: [PastedText]?
    /// A Markdown callout selected for an unsent message. Optional so earlier
    /// drafts continue to decode without migration.
    var callout: String?

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && replyTo == nil && files.isEmpty
            && (pastes ?? []).isEmpty && callout == nil
    }
}

@MainActor
enum ComposerDraftStore {
    private static let prefix = "uriel.composerDraft."

    static func load(_ conversationID: String) -> ComposerDraft? {
        guard let data = UserDefaults.standard.data(forKey: prefix + conversationID) else { return nil }
        return try? JSONDecoder().decode(ComposerDraft.self, from: data)
    }

    static func save(_ draft: ComposerDraft, for conversationID: String) {
        if draft.isEmpty {
            UserDefaults.standard.removeObject(forKey: prefix + conversationID)
        } else if let data = try? JSONEncoder().encode(draft) {
            UserDefaults.standard.set(data, forKey: prefix + conversationID)
        }
    }

    /// Only uploaded files can be kept; ones still uploading are dropped.
    static func draft(
        text: String, replyTo: String?, attachments: [ComposerAttachment], pastes: [PastedText] = [], callout: String? = nil
    ) -> ComposerDraft {
        let files: [ComposerDraft.File] = attachments.compactMap { attachment in
            switch attachment.reference {
            case let .upload(path):
                .init(name: attachment.name, isImage: attachment.isImage, kind: "upload", path: path)
            case let .local(path):
                .init(name: attachment.name, isImage: attachment.isImage, kind: "local", path: path)
            case let .project(peID, relativePath):
                .init(name: attachment.name, isImage: attachment.isImage, kind: "project", peID: peID, relativePath: relativePath)
            case nil:
                nil
            }
        }
        return ComposerDraft(text: text, replyTo: replyTo, files: files, pastes: pastes.isEmpty ? nil : pastes, callout: callout)
    }

    static func attachments(_ draft: ComposerDraft) -> [ComposerAttachment] {
        draft.files.compactMap { file in
            let reference: ChatFileReference? = switch file.kind {
            case "upload": file.path.map { .upload(path: $0) }
            case "local": file.path.map { .local(path: $0) }
            case "project":
                if let peID = file.peID, let relativePath = file.relativePath {
                    .project(peID: peID, relativePath: relativePath)
                } else {
                    nil
                }
            default: nil
            }
            guard let reference else { return nil }
            // From the disk cache only: a restored draft never fetches.
            let preview = file.isImage ? MediaLoader.cachedThumbnail(.host(reference)) : nil
            return ComposerAttachment(name: file.name, isImage: file.isImage, preview: preview, reference: reference)
        }
    }
}

#if DEBUG
extension ComposerDraftStore {
    /// The fixtures and UI test hosts start with empty composers: no draft or
    /// pending send from an earlier run whose key starts with `keyPrefix`.
    /// `-UrielKeepDrafts YES` keeps them, to try a relaunch.
    static func removeAll(keyPrefix: String = "") {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "UrielKeepDrafts") else { return }
        for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix("uriel.composerDraft." + keyPrefix) || key.hasPrefix("uriel.composerPending." + keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
#endif

/// Sends on their way, kept in place of the draft from the tap until the host
/// answers (see `PendingSend` and `SendRecovery`). Same keys as the draft: a
/// chat's id, a team board's draft key, a Hermes thread's key. Usually there
/// is none or one; a second only while an earlier one waits unconfirmed.
@MainActor
enum PendingSendStore {
    private static let prefix = "uriel.composerPending."
    /// Posted when a record is kept after its post failed, so a screen that
    /// shows the same chat can offer it. The object is the draft key.
    static let didKeep = Notification.Name("PendingSendStore.didKeep")
    /// Submission keys whose post is running in this process.
    private static var inFlight: Set<String> = []

    static func all(_ key: String) -> [PendingSend<ComposerDraft>] {
        guard let data = UserDefaults.standard.data(forKey: prefix + key) else { return [] }
        return (try? JSONDecoder().decode([PendingSend<ComposerDraft>].self, from: data)) ?? []
    }

    static func contains(_ submissionKey: String, for key: String) -> Bool {
        all(key).contains { $0.submissionKey == submissionKey }
    }

    static func isInFlight(_ submissionKey: String) -> Bool { inFlight.contains(submissionKey) }

    /// The tap: the pending send is written first, then the unsent draft is
    /// removed, so no moment leaves the text saved as a plain draft alone. The
    /// same submission (an unchanged retry) and `replacing` (the composer's own
    /// earlier failed send, which this one is the edit of) make room for it.
    static func tap(_ send: PendingSend<ComposerDraft>, for key: String, replacing: String? = nil) {
        inFlight.insert(send.submissionKey)
        write(all(key).filter { $0.submissionKey != send.submissionKey && $0.submissionKey != replacing } + [send], for: key)
        ComposerDraftStore.save(ComposerDraft(), for: key)
    }

    /// A record is being posted again (Retry).
    static func resume(_ submissionKey: String) { inFlight.insert(submissionKey) }

    /// The host has it, or its text is back in the box: nothing is kept.
    static func finish(_ submissionKey: String, for key: String) {
        inFlight.remove(submissionKey)
        write(all(key).filter { $0.submissionKey != submissionKey }, for: key)
    }

    /// The post failed and the record stays (`SendRecovery.keepsRecord`).
    static func keep(_ submissionKey: String, for key: String) {
        inFlight.remove(submissionKey)
        NotificationCenter.default.post(name: didKeep, object: key)
    }

    /// A record whose chat was created after the tap (New Chat, a new Hermes thread).
    static func save(_ send: PendingSend<ComposerDraft>, for key: String) {
        write(all(key).filter { $0.submissionKey != send.submissionKey } + [send], for: key)
    }

    private static func write(_ sends: [PendingSend<ComposerDraft>], for key: String) {
        if sends.isEmpty {
            UserDefaults.standard.removeObject(forKey: prefix + key)
        } else if let data = try? JSONEncoder().encode(sends) {
            UserDefaults.standard.set(data, forKey: prefix + key)
        }
    }

    /// The draft a relaunched composer shows: not the message that is pending.
    static func relaunchDraft(_ key: String) -> ComposerDraft? {
        SendRecovery.relaunchDraft(ComposerDraftStore.load(key), pending: all(key))
    }
}

/// A send this composer made that failed: its text never left the box, which
/// is the one place it comes back.
struct BoxedSend: Equatable {
    let key: String
    /// The host answered, so it does not have the message.
    let answered: Bool
}
