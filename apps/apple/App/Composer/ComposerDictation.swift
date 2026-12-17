// Dictation from the composer's mic, as in ChatGPT: speech becomes text in the
// message box as you talk, on the phone, and nothing is sent until you tap Send.
import AVFoundation
import Observation
import Speech

@MainActor
@Observable
final class ComposerDictation {
    private(set) var isRecording = false
    /// What has been heard so far in this take.
    private(set) var transcript = ""

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private let recognizer = SFSpeechRecognizer()

    /// Nil when listening started, otherwise what to tell the user.
    func start() async -> String? {
        guard !isRecording else { return nil }
        // The system answers these on its own queues: see SystemCallbacks.
        let speech = await SystemCallbacks.speechAuthorization()
        guard speech == .authorized else {
            return "Speech recognition is off. Turn it on for Uriel in Settings to dictate."
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            return "Microphone access is off. Turn it on for Uriel in Settings to dictate."
        }
        guard let recognizer, recognizer.isAvailable else {
            return "Dictation isn’t available right now."
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // Steer the recognizer toward the names we actually say.
            request.contextualStrings = DictationStore.shared.contextualStrings
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            // No usable input (no mic, a call holding it, a route mid-change):
            // a tap with an empty format raises and would end the app.
            guard format.sampleRate > 0, format.channelCount > 0,
                  input.inputFormat(forBus: 0).sampleRate == format.sampleRate
            else {
                stop()
                return "No microphone is available right now. Try again in a moment."
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: SystemCallbacks.microphoneTap(feeding: request))
            engine.prepare()
            try engine.start()

            transcript = ""
            isRecording = true
            task = recognizer.recognitionTask(with: request, resultHandler: SystemCallbacks.recognitionHandler { [weak self] text, finished in
                Task { @MainActor in
                    guard let self else { return }
                    if let text { self.transcript = text }
                    if finished { self.stop() }
                }
            })
            return nil
        } catch {
            stop()
            return "Dictation couldn’t start: \(error.localizedDescription)"
        }
    }

    /// Safe to call at any point, including a start that failed halfway.
    func stop() {
        // A take with words is worth keeping, in case it is mis-tapped away.
        if isRecording, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DictationStore.shared.record(transcript)
        }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
