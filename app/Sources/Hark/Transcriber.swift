import AVFoundation
import Speech

enum TranscriberError: LocalizedError {
    case unavailable
    case noMicrophone
    case dictationDisabled

    var errorDescription: String? {
        switch self {
        case .unavailable: "Speech recognition isn't available right now."
        case .noMicrophone: "No microphone input found."
        case .dictationDisabled: "Dictation is off. Turn it on in System Settings → Keyboard → Dictation, then try again."
        }
    }

    /// Turn known recognizer errors into actionable messages.
    static func friendly(_ error: Error) -> Error {
        let ns = error as NSError
        if ns.domain == "kLSRErrorDomain" && ns.code == 201 { return TranscriberError.dictationDisabled }
        return error
    }
}

/// Live speech-to-text: mic -> AVAudioEngine -> SFSpeechRecognizer.
/// Partial results stream to `onUpdate`; `stop()` ends the
/// audio and returns the final transcript.
@MainActor
final class Transcriber {
    var onUpdate: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    /// Recognizer failed while still listening (not the expected cancel after stop).
    var onError: ((Error) -> Void)?

    private let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Full transcript so far (committed + current).
    private var latest = ""
    /// After a pause the recognizer starts a new utterance and its results only
    /// contain that new segment. Earlier segments are kept here.
    private var committed = ""
    /// Latest result for the utterance in progress.
    private var current = ""
    /// The recognizer flagged the end of an utterance (pause detected).
    private var utteranceEnded = false
    private var finished = false
    private var stopping = false
    private var session = 0 // ignore late callbacks from a previous session
    private var finalWaiter: CheckedContinuation<String, Never>?

    func start() throws {
        cancel()
        guard let recognizer else {
            Log.speech.error("No SFSpeechRecognizer for locale \(Locale.current.identifier, privacy: .public) or en-US")
            throw TranscriberError.unavailable
        }
        Log.speech.info("""
            Recognizer locale=\(recognizer.locale.identifier, privacy: .public) \
            available=\(recognizer.isAvailable, privacy: .public) \
            onDevice=\(recognizer.supportsOnDeviceRecognition, privacy: .public)
            """)
        guard recognizer.isAvailable else { throw TranscriberError.unavailable }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        Log.speech.info("Mic input format: \(format.sampleRate, privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
        guard format.channelCount > 0 else { throw TranscriberError.noMicrophone }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        session += 1
        latest = ""
        committed = ""
        current = ""
        utteranceEnded = false
        finished = false
        stopping = false
        self.request = request

        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.makeTap(request: request, onLevel: { [weak self] level in
                             Task { @MainActor in self?.onLevel?(level) }
                         }))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            Log.speech.error("Audio engine failed to start: \(String(describing: error), privacy: .public)")
            input.removeTap(onBus: 0)
            self.request = nil
            throw error
        }
        Log.speech.info("Audio engine started (session \(self.session, privacy: .public))")

        let session = session
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler { [weak self] text, isFinal, segmentEnded, error in
            Task { @MainActor in
                self?.handle(text: text, isFinal: isFinal, segmentEnded: segmentEnded, error: error, session: session)
            }
        })
    }

    /// Stop listening and return the final transcript (or the latest partial if
    /// the recognizer doesn't finalize within 2 seconds).
    func stop() async -> String {
        guard request != nil else {
            Log.speech.notice("stop() called with no active request")
            return ""
        }
        Log.speech.info("Stopping audio, waiting for final result")
        stopping = true
        stopAudio()
        request?.endAudio()

        let text: String
        if finished {
            text = latest
        } else {
            text = await withCheckedContinuation { continuation in
                finalWaiter = continuation
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if self.finalWaiter != nil {
                        Log.speech.notice("No final result after 2s, using latest partial")
                    }
                    self.resumeWaiter()
                }
            }
        }
        task?.cancel()
        task = nil
        request = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.speech.info("Final transcript: \"\(trimmed, privacy: .public)\"")
        return trimmed
    }

    func cancel() {
        if request != nil { Log.speech.info("Cancelling session \(self.session, privacy: .public)") }
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        session += 1
        resumeWaiter(with: "")
    }

    // MARK: - Private

    private func handle(text: String?, isFinal: Bool, segmentEnded: Bool, error: Error?, session: Int) {
        guard session == self.session else { return }
        if let text, !text.isEmpty {
            if !committed.isEmpty, Self.words(text).starts(with: Self.words(committed)) {
                committed = "" // the recognizer returned the whole transcript itself; don't double it
            } else if Self.isNewUtterance(previous: current, next: text, recognizerSaidEnded: utteranceEnded) {
                committed = Self.join(committed, current)
                Log.speech.info("Pause detected; kept earlier speech: \"\(self.committed, privacy: .public)\"")
            }
            current = text
            latest = Self.join(committed, current)
            onUpdate?(latest)
        }
        // Applies to the *next* result: this one is the utterance's own final wording.
        if segmentEnded { utteranceEnded = true } else if text != nil { utteranceEnded = false }
        if isFinal {
            finished = true
            resumeWaiter()
        }
        if let error, !stopping {
            onError?(TranscriberError.friendly(error))
        }
    }

    /// Does `next` start a new utterance (so `previous` must be kept), rather than
    /// revise or extend it? The recognizer revises words as you speak, so this
    /// only triggers on clear signs of a reset.
    nonisolated static func isNewUtterance(previous: String, next: String, recognizerSaidEnded: Bool) -> Bool {
        let prevWords = words(previous)
        let nextWords = words(next)
        guard !prevWords.isEmpty, !nextWords.isEmpty else { return false }
        if next.lowercased().hasPrefix(previous.lowercased()) { return false } // plain extension
        if recognizerSaidEnded { return true }                                   // recognizer flagged a pause
        if nextWords.count * 2 < prevWords.count { return true }                 // text suddenly much shorter
        // Shorter and starting with a different word: a fresh start, not a revision.
        return prevWords.count >= 2 && nextWords.count < prevWords.count && nextWords[0] != prevWords[0]
    }

    nonisolated private static func words(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    nonisolated private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespaces)
        let b = b.trimmingCharacters(in: .whitespaces)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    private func resumeWaiter(with text: String? = nil) {
        guard let waiter = finalWaiter else { return }
        finalWaiter = nil
        waiter.resume(returning: text ?? latest)
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    // These closures run on audio / recognizer threads, so they're built in
    // nonisolated functions to keep them off the main actor.

    nonisolated private static func makeTap(request: SFSpeechAudioBufferRecognitionRequest,
                                            onLevel: @escaping (Float) -> Void) -> AVAudioNodeTapBlock {
        var buffers = 0
        var peak: Float = 0
        return { buffer, _ in
            request.append(buffer)
            let level = level(of: buffer)
            buffers += 1
            peak = max(peak, level)
            if buffers == 1 {
                Log.speech.info("First audio buffer received (\(buffer.frameLength, privacy: .public) frames)")
            } else if buffers % 50 == 0 {
                // ~1s of audio. Peak near 0 means the mic is silent/muted or the wrong input device.
                Log.speech.debug("Audio: \(buffers, privacy: .public) buffers, peak level \(Double(peak), format: .fixed(precision: 2), privacy: .public)")
                peak = 0
            }
            onLevel(level)
        }
    }

    nonisolated private static func makeResultHandler(
        _ deliver: @escaping (_ text: String?, _ isFinal: Bool, _ segmentEnded: Bool, _ error: Error?) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            // Metadata is attached to the result that closes an utterance (i.e. after a pause).
            let segmentEnded = result?.speechRecognitionMetadata != nil
            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    Log.speech.info("Recognizer final: \"\(text, privacy: .public)\"")
                } else {
                    Log.speech.debug("Partial\(segmentEnded ? " (utterance end)" : "", privacy: .public): \"\(text, privacy: .public)\"")
                }
            }
            if let error {
                let ns = error as NSError
                // A "canceled" error right after stop/cancel is expected noise.
                Log.speech.error("Recognizer error \(ns.domain, privacy: .public) \(ns.code, privacy: .public): \(ns.localizedDescription, privacy: .public)")
            }
            deliver(result?.bestTranscription.formattedString, (result?.isFinal ?? false) || error != nil, segmentEnded, error)
        }
    }

    /// RMS of the buffer mapped from -50 dB…0 dB onto 0…1.
    nonisolated private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let decibels = 20 * log10(max(sqrt(sum / Float(count)), 1e-6))
        return max(0, min(1, (decibels + 50) / 50))
    }
}

enum Permissions {
    /// Ask for speech recognition and microphone access. Returns a message
    /// describing what's missing, or nil if everything is granted.
    static func request() async -> String? {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        Log.speech.info("Speech recognition authorization: \(String(describing: speech), privacy: .public) (\(speech.rawValue, privacy: .public); 3 = authorized)")
        guard speech == .authorized else {
            return "Speech recognition is off. Enable Hark in System Settings → Privacy & Security → Speech Recognition."
        }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        Log.speech.info("Microphone access granted: \(mic, privacy: .public)")
        guard mic else {
            return "Microphone access is off. Enable Hark in System Settings → Privacy & Security → Microphone."
        }
        return nil
    }
}
