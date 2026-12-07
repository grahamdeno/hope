import Foundation
import AVFoundation
import Speech

/// The composer's mic: speech to text on this phone only. `requiresOnDeviceRecognition` is always
/// set, so no audio or text ever goes to Apple's servers; when this phone can't recognize speech on
/// the device, the mic says so and does nothing. Nothing is recorded or kept: audio goes straight
/// from the mic to the recognizer and is dropped.
@MainActor
@Observable
final class Dictation {
    static let shared = Dictation()

    private(set) var isListening = false
    /// Why the mic can't listen (permission off, no on-device speech for this language).
    private(set) var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    /// Bumped at every start and stop. A result that arrives after Stop (the recognizer sends its last
    /// one late) belongs to an old session and is dropped, so it can't refill a box just sent.
    private var session = 0

    /// Starts listening. `onText` gets the whole text heard so far, added after `prefix`.
    func start(prefix: String, onText: @escaping (String) -> Void) {
        guard !isListening else { return }
        problem = nil
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.problem = "Turn on Speech Recognition for Hope in iPhone Settings to use the mic."
                    return
                }
                AVAudioApplication.requestRecordPermission { granted in
                    Task { @MainActor in
                        guard granted else {
                            self.problem = "Turn on the Microphone for Hope in iPhone Settings to use the mic."
                            return
                        }
                        self.begin(prefix: prefix, onText: onText)
                    }
                }
            }
        }
    }

    func stop() {
        guard isListening else { return }
        session += 1
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func begin(prefix: String, onText: @escaping (String) -> Void) {
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            problem = "This phone can't turn speech into text on the device for this language, so the mic is off."
            return
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        // Never on Apple's servers: on this phone or not at all.
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
                request?.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            problem = "The mic couldn't start."
            engine.inputNode.removeTap(onBus: 0)
            self.request = nil
            return
        }
        isListening = true
        session += 1
        let mine = session
        let lead = prefix.isEmpty || prefix.hasSuffix(" ") ? prefix : prefix + " "
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.session == mine else { return }
                if let result {
                    onText(lead + result.bestTranscription.formattedString)
                }
                if error != nil || result?.isFinal == true {
                    self.stop()
                }
            }
        }
    }
}
