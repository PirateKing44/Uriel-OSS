// A hands-free call: listen, send on a pause, speak the answer, listen again.
// Runs on the phone's own speech stack — Apple's speech recognition in, system
// voice out — because that is what the current hosts support; a host-side
// realtime channel can replace the innards later without changing the sheet.
// Recognition stays on the device when the phone supports it for the language.
// When it does not, speech goes to Apple, and the call asks first (VoicePrivacy).
import AVFoundation
import AudioToolbox
import CommandCenterCore
import Observation
import Speech
import SwiftUI

@MainActor
@Observable
final class VoiceCall: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable {
        case listening
        case thinking
        case speaking
        case ended

        var word: String {
            switch self {
            case .listening: "Listening"
            case .thinking: "Thinking"
            case .speaking: "Speaking"
            case .ended: "Call ended"
            }
        }
    }

    private(set) var phase: Phase = .listening
    /// What has been heard so far in this turn.
    private(set) var heard = ""
    /// 0…1, for the waveform.
    private(set) var level: Float = 0
    private(set) var problem: String?
    private(set) var history: [(you: String, them: String?)] = []

    private(set) var muteSelf = false
    /// True while the call waits for the user to agree to speech going to Apple.
    private(set) var needsConsent = false
    var muteAgent = false
    var showsTranscript = true

    /// Called with a finished spoken turn.
    var onTurn: (String) -> Void = { _ in }
    var onEnd: () -> Void = {}

    private let engine = AVAudioEngine()
    private let speech = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var detector = VoiceTurnDetector()
    private var lastHeard = ""
    private var ticker: Task<Void, Never>?
    private var replyDeadline: Task<Void, Never>?
    private var tapped = false
    @ObservationIgnored private let audio = CallAudioState()
    /// Set when we stop the voice ourselves, so its finish callback is a no-op.
    private var ignoreFinish = false

    func start() {
        phase = .listening
        speech.delegate = self
        Task { await begin() }
    }

    func setMuted(_ muted: Bool) {
        muteSelf = muted
        audio.setMuted(muted)
    }

    /// The user agreed to speech going to Apple; the call carries on.
    func grantConsent() {
        UserDefaults.standard.set(true, forKey: VoicePrivacy.consentKey)
        needsConsent = false
        Task { await begin() }
    }

    private func begin() async {
        // The system answers these on its own queues: see SystemCallbacks.
        guard await SystemCallbacks.speechAuthorization() == .authorized else {
            problem = "Speech recognition is off. Turn it on for Uriel in Settings to talk."
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = "Microphone access is off. Turn it on for Uriel in Settings to talk."
            return
        }
        guard phase != .ended else { return }
        guard let recognizer, recognizer.isAvailable else {
            problem = "Speech recognition isn’t available right now."
            return
        }
        let decision = VoicePrivacy.decision(
            supportsOnDevice: recognizer.supportsOnDeviceRecognition,
            consented: UserDefaults.standard.bool(forKey: VoicePrivacy.consentKey)
        )
        if decision == .needsConsent {
            needsConsent = true
            return
        }
        problem = nil
        guard startAudio() else { return }
        beginTurn()
        startTicker()
        AudioServicesPlaySystemSound(1104)
    }

    func end() {
        guard phase != .ended else { return }
        phase = .ended
        ticker?.cancel(); ticker = nil
        replyDeadline?.cancel(); replyDeadline = nil
        speech.stopSpeaking(at: .immediate)
        task?.cancel(); task = nil
        audio.setRequest(nil)
        request?.endAudio(); request = nil
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onEnd()
    }

    /// The agent answered: say it, unless the agent is muted.
    func accept(reply: String) {
        replyDeadline?.cancel(); replyDeadline = nil
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            resumeListening()
            return
        }
        history.append((you: heardForHistory, them: reply))
        heardForHistory = ""
        // The turn is on the record now; the live line hands over to it.
        heard = ""
        guard !muteAgent else {
            resumeListening()
            return
        }
        phase = .speaking
        AudioServicesPlaySystemSound(1105)
        let utterance = AVSpeechUtterance(string: reply)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speech.speak(utterance)
    }

    private var heardForHistory = ""

    /// Stop the agent mid-sentence and start listening again.
    func bargeIn() {
        guard phase == .speaking else { return }
        ignoreFinish = true
        speech.stopSpeaking(at: .immediate)
        resumeListening()
    }

    // MARK: - Listening

    /// False when there is no usable microphone or the session would not start.
    private func startAudio() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker, .duckOthers])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            // No usable input (no mic, a call holding it, a route mid-change): a tap with an
            // empty format raises and would end the app.
            guard format.sampleRate > 0, format.channelCount > 0,
                  input.inputFormat(forBus: 0).sampleRate == format.sampleRate
            else {
                problem = "No microphone is available right now. Try again in a moment."
                return false
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: SystemCallbacks.callTap(audio) { [weak self] level in
                Task { @MainActor in self?.level = level }
            })
            tapped = true
            engine.prepare()
            try engine.start()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private func beginTurn() {
        // Retire the previous take so its task cannot keep reporting.
        task?.cancel(); task = nil
        audio.setRequest(nil)
        request?.endAudio(); request = nil
        heard = ""
        lastHeard = ""
        detector.reset()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        self.request = request
        audio.setRequest(request)
        task = recognizer?.recognitionTask(with: request, resultHandler: SystemCallbacks.recognitionHandler { [weak self] text, finished in
            Task { @MainActor in self?.consume(text: text, isFinal: finished) }
        })
    }

    private func consume(text: String?, isFinal: Bool) {
        guard phase != .ended else { return }
        if let text, !text.isEmpty, !muteSelf {
            heard = text
            if text != lastHeard {
                lastHeard = text
                detector.heard(at: Date())
                if phase == .speaking { bargeIn() }
            }
        }
        if isFinal { commitIfReady() }
        // The handler folds an error into `isFinal`; an empty take just starts over.
        if isFinal, heard.isEmpty, phase == .listening { beginTurn() }
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.phase == .listening, !self.muteSelf else { continue }
                if self.detector.shouldCommit(now: Date()) { self.commit() }
            }
        }
    }

    private func commitIfReady() {
        guard phase == .listening, !heard.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        commit()
    }

    private func commit() {
        guard phase == .listening else { return }
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { detector.reset(); return }
        heardForHistory = text
        detector.reset()
        phase = .thinking
        AudioServicesPlaySystemSound(1113)
        onTurn(text)
        // If nothing comes back, do not sit silent forever.
        replyDeadline = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, self.phase == .thinking else { return }
            self.resumeListening()
        }
    }

    private func resumeListening() {
        guard phase != .ended else { return }
        phase = .listening
        beginTurn()
    }

    // MARK: - Metering and voice

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishedSpeaking() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishedSpeaking() }
    }

    private func finishedSpeaking() {
        if ignoreFinish { ignoreFinish = false; return }
        resumeListening()
    }
}
