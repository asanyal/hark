import AVFoundation

/// Speaks the assistant's replies with the voice chosen in the menu bar's Voice
/// menu: a local Kokoro voice (default when installed) or an Apple system
/// voice. Multiple replies queue up and play in order.
@MainActor
final class Speaker {
    enum Choice: Equatable {
        case automatic
        case kokoro(String)  // Kokoro voice id, e.g. "af_heart"
        case apple(String)   // AVSpeechSynthesisVoice identifier

        private static let kokoroPrefix = "kokoro:"

        /// UserDefaults representation: nil = automatic.
        init(storage: String?) {
            guard let storage else { self = .automatic; return }
            self = storage.hasPrefix(Self.kokoroPrefix) ? .kokoro(String(storage.dropFirst(Self.kokoroPrefix.count))) : .apple(storage)
        }

        var storage: String? {
            switch self {
            case .automatic: nil
            case .kokoro(let id): Self.kokoroPrefix + id
            case .apple(let identifier): identifier
            }
        }
    }

    /// A sentence started playing (for captions).
    var onSentenceStart: ((String) -> Void)?
    /// Everything queued so far has finished playing. Not called after `stop()`.
    var onFinished: (() -> Void)?

    private static let voiceDefaultsKey = "voiceIdentifier"
    private let apple = AppleSpeech()
    private let kokoro = KokoroPlayer()
    private var loggedVoice: String?

    init() {
        kokoro.onSentenceStart = { [weak self] in self?.onSentenceStart?($0) }
        kokoro.onFinished = { [weak self] in self?.onFinished?() }
        apple.onSentenceStart = { [weak self] in self?.onSentenceStart?($0) }
        apple.onFinished = { [weak self] in self?.onFinished?() }
    }

    var choice: Choice {
        get { Choice(storage: UserDefaults.standard.string(forKey: Self.voiceDefaultsKey)) }
        set {
            UserDefaults.standard.set(newValue.storage, forKey: Self.voiceDefaultsKey)
            Log.listener.info("Voice set to \(newValue.storage ?? "Automatic", privacy: .public)")
            warmUp()
        }
    }

    /// Load the Kokoro model in the background if it'll be used, so the first reply isn't delayed.
    func warmUp() {
        if case .kokoro = resolve(choice) { kokoro.warmUp() }
    }

    func speak(_ text: String) {
        speak(text, as: choice)
    }

    /// Say a short sample in the given voice.
    func preview(_ choice: Choice) {
        stop()
        speak("Hi, this is how replies will sound.", as: choice)
    }

    /// Stop immediately and drop anything queued.
    func stop() {
        apple.stop()
        kokoro.stop()
    }

    // MARK: - Private

    private func speak(_ text: String, as choice: Choice) {
        let cleaned = Self.cleanForSpeech(text)
        guard !cleaned.isEmpty else { return }

        let resolved = resolve(choice)
        if loggedVoice != resolved.storage {
            loggedVoice = resolved.storage
            Log.listener.info("Speaking with \(resolved.storage ?? "Apple default", privacy: .public)")
        }

        switch resolved {
        case .kokoro(let id):
            let voice = KokoroVoices.voice(id: id) ?? KokoroVoices.voice(id: KokoroVoices.defaultID)!
            kokoro.speak(cleaned, voice: voice) { [apple] text in
                apple.speak(text, voice: nil) // Kokoro couldn't load
            }
        case .apple(let identifier):
            apple.speak(cleaned, voice: AVSpeechSynthesisVoice(identifier: identifier))
        case .automatic:
            apple.speak(cleaned, voice: nil)
        }
    }

    /// Automatic → Kokoro's default voice if installed, else the best Apple voice.
    private func resolve(_ choice: Choice) -> Choice {
        switch choice {
        case .automatic, .kokoro:
            guard KokoroEngine.isInstalled else { return .automatic }
            if case .kokoro(let id) = choice, KokoroVoices.voice(id: id) != nil { return choice }
            return .kokoro(KokoroVoices.defaultID)
        case .apple:
            return choice
        }
    }

    /// Make chat text sound natural: no markdown symbols, and links aren't read at all.
    private static func cleanForSpeech(_ text: String) -> String {
        var s = SpeechNormalizer.removeLinks(text)
        s = SpeechNormalizer.normalize(s) // "Nov 8" → "November 8", your pronunciations
        s = s.replacingOccurrences(of: #"(?m)^\s{0,3}(#{1,6}|>|[-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_`~]+"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Apple's built-in voices (fallback, and for anyone who prefers them).
/// Speaks sentence by sentence so captions can follow along.
@MainActor
final class AppleSpeech: NSObject, AVSpeechSynthesizerDelegate {
    var onSentenceStart: ((String) -> Void)?
    var onFinished: (() -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    /// Utterances queued and not yet finished. Reset by stop(), so cancelled ones are ignored.
    private var queued: Set<ObjectIdentifier> = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// `voice` nil = best installed voice for the system language.
    func speak(_ text: String, voice: AVSpeechSynthesisVoice?) {
        let voice = voice ?? Self.bestVoice()
        for sentence in KokoroPlayer.sentences(in: text) {
            let utterance = AVSpeechUtterance(string: sentence)
            utterance.voice = voice
            queued.insert(ObjectIdentifier(utterance))
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        queued.removeAll()
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let text = utterance.speechString
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.queued.contains(id) else { return }
                self.onSentenceStart?(text)
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.queued.remove(id) != nil else { return } // cancelled by stop()
                if self.queued.isEmpty { self.onFinished?() }
            }
        }
    }

    /// Installed, non-novelty voices in the system language, best quality first.
    static func availableVoices() -> [AVSpeechSynthesisVoice] {
        let languagePrefix = String(AVSpeechSynthesisVoice.currentLanguageCode().prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language.hasPrefix(languagePrefix)
                    && !$0.voiceTraits.contains(.isNoveltyVoice)
                    && !$0.voiceTraits.contains(.isPersonalVoice)
            }
            .sorted {
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                if $0.language != $1.language { return $0.language < $1.language }
                return $0.name < $1.name
            }
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: "Default"
        }
    }

    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        return availableVoices().first { $0.language == language }
            ?? availableVoices().first
            ?? AVSpeechSynthesisVoice(language: language)
    }
}
