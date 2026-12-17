// Callbacks that iOS calls on its own background queues: speech permission,
// the microphone tap, speech results and item-provider file loads.
//
// A closure written inside a main-actor method is main-actor isolated in Swift
// 6, and the runtime traps (`_dispatch_assert_queue_fail`) when the system calls
// it off the main thread; that was the dictation crash in build 21. These are
// made here, outside any actor, and hand their results back as plain values.
import AVFoundation
import Foundation
import Speech
import UniformTypeIdentifiers

/// An item provider handed to `loadFile`, which only uses it to start the load.
struct ProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
    init(_ provider: NSItemProvider) { self.provider = provider }
}

/// What the voice call's audio thread reads: the current recognition request and the mute switch.
/// Locked, because the tap runs on the audio thread while the call changes both from the main actor.
final class CallAudioState: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var muted = false
    nonisolated init() {}
    nonisolated func setRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        self.request = request
    }
    nonisolated func setMuted(_ muted: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.muted = muted
    }
    /// The request to feed, or nil while muted.
    nonisolated var activeRequest: SFSpeechAudioBufferRecognitionRequest? {
        lock.lock(); defer { lock.unlock() }
        return muted ? nil : request
    }
}

enum SystemCallbacks {
    /// The call's microphone tap: meters the level and feeds the recognizer unless muted.
    nonisolated static func callTap(
        _ audio: CallAudioState, level: @escaping @Sendable (Float) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            if let request = audio.activeRequest {
                request.append(buffer)
                level(rms(buffer))
            } else {
                level(0)
            }
        }
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?.pointee else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count { sum += channel[index] * channel[index] }
        return min(1, (sum / Float(count)).squareRoot() * 12)
    }

    nonisolated static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Feeds microphone buffers to the recognizer, on the audio thread.
    nonisolated static func microphoneTap(feeding request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    /// Speech results, delivered as the text so far and whether the take ended.
    nonisolated static func recognitionHandler(
        _ deliver: @escaping @Sendable (String?, Bool) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            deliver(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    /// A provider's plain text, if it has any.
    nonisolated static func loadText(from box: ProviderBox) async -> String? {
        await withCheckedContinuation { continuation in
            _ = box.provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map { $0 as String })
            }
        }
    }

    /// Copy a provider's file and read it while the copy exists (only during the callback).
    nonisolated static func loadFile<T: Sendable>(
        from box: ProviderBox, type: String, read: @escaping @Sendable (URL) -> T?
    ) async -> T? {
        await withCheckedContinuation { continuation in
            _ = box.provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                continuation.resume(returning: url.flatMap(read))
            }
        }
    }
}
