import AVFoundation
import CSherpaOnnx
import NaturalLanguage

// Local neural text-to-speech: Kokoro v1.0 running through sherpa-onnx.
// Model files live in ~/Library/Application Support/Hark/kokoro
// (downloaded by scripts/fetch-kokoro.sh).

struct KokoroVoice {
    let id: String   // e.g. "af_heart"
    let sid: Int32   // speaker ID in kokoro-multi-lang-v1_0

    /// "Heart · US female"
    var displayName: String {
        let parts = id.split(separator: "_")
        guard parts.count == 2, parts[0].count == 2 else { return id }
        let accent = parts[0].first == "b" ? "UK" : "US"
        let gender = parts[0].last == "m" ? "male" : "female"
        return "\(parts[1].capitalized) · \(accent) \(gender)"
    }
}

enum KokoroVoices {
    static let defaultID = "af_heart"

    /// English voices, IDs from the model's own speaker table, roughly best-first.
    static let english: [KokoroVoice] = [
        ("af_heart", 3), ("af_bella", 2), ("af_nicole", 6), ("af_aoede", 1), ("af_kore", 5),
        ("af_sarah", 9), ("af_nova", 7), ("af_sky", 10), ("af_alloy", 0), ("af_jessica", 4), ("af_river", 8),
        ("am_michael", 16), ("am_fenrir", 14), ("am_puck", 18), ("am_echo", 12), ("am_eric", 13),
        ("am_liam", 15), ("am_onyx", 17), ("am_adam", 11),
        ("bf_emma", 21), ("bf_isabella", 22), ("bf_alice", 20), ("bf_lily", 23),
        ("bm_george", 26), ("bm_fable", 25), ("bm_lewis", 27), ("bm_daniel", 24),
    ].map { KokoroVoice(id: $0.0, sid: Int32($0.1)) }

    static func voice(id: String) -> KokoroVoice? { english.first { $0.id == id } }
}

/// Thin Swift wrapper over the sherpa-onnx offline TTS C API. Not thread-safe:
/// use from one queue.
final class KokoroEngine {
    static let directory = AppPaths.support.appending(path: "kokoro").path
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: directory + "/model.onnx") }

    private let tts: OpaquePointer
    let sampleRate: Double

    init?() {
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        func cString(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            owned.append(p)
            return UnsafePointer(p)
        }

        let dir = Self.directory
        var config = SherpaOnnxOfflineTtsConfig()
        config.model.kokoro.model = cString(dir + "/model.onnx")
        config.model.kokoro.voices = cString(dir + "/voices.bin")
        config.model.kokoro.tokens = cString(dir + "/tokens.txt")
        config.model.kokoro.lexicon = cString(dir + "/lexicon-us-en.txt")
        // espeak-ng pronounces anything the lexicon doesn't know: numbers,
        // currency, acronyms, unusual words (needs sherpa-onnx 1.x).
        config.model.kokoro.data_dir = cString(dir + "/espeak-ng-data")
        config.model.kokoro.dict_dir = cString(dir + "/dict")
        config.model.kokoro.length_scale = 1.0
        config.model.num_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
        config.model.provider = cString("cpu")
        config.max_num_sentences = 1

        guard let tts = SherpaOnnxCreateOfflineTts(&config) else { return nil }
        self.tts = tts
        sampleRate = Double(SherpaOnnxOfflineTtsSampleRate(tts))
    }

    deinit {
        SherpaOnnxDestroyOfflineTts(tts)
    }

    /// Mono float samples in [-1, 1] at `sampleRate`; empty on failure.
    func generate(_ text: String, sid: Int32, speed: Float = 1.0) -> [Float] {
        var generation = SherpaOnnxGenerationConfig()
        generation.sid = sid
        generation.speed = speed
        generation.silence_scale = 0.2
        guard let audio = SherpaOnnxOfflineTtsGenerateWithConfig(tts, text, &generation, nil, nil) else { return [] }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
        let count = Int(audio.pointee.n)
        guard count > 0, let samples = audio.pointee.samples else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: count))
    }
}

/// Owns the engine and the background queue it runs on.
private final class KokoroWorker: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.atins.hark.kokoro", qos: .userInitiated)
    private let lock = NSLock()
    private var _generation = 0
    private var engine: KokoroEngine?
    private var loadAttempted = false

    /// Bumped by stop(); in-flight work for an older generation is dropped.
    var generation: Int { lock.withLock { _generation } }
    func bumpGeneration() { lock.withLock { _generation += 1 } }

    /// Queue only. Loads the model on first use (~2 s), then reuses it.
    func loadedEngine() -> KokoroEngine? {
        if !loadAttempted {
            loadAttempted = true
            let started = Date()
            engine = KokoroEngine()
            if engine != nil {
                Log.listener.info("Kokoro loaded in \(Date().timeIntervalSince(started), format: .fixed(precision: 2), privacy: .public)s")
            } else {
                Log.listener.error("Kokoro failed to load from \(KokoroEngine.directory, privacy: .public)")
            }
        }
        return engine
    }
}

/// Speaks text with Kokoro: splits it into sentences, generates each in the
/// background, and plays them back-to-back so speech starts after the first
/// sentence instead of after the whole reply.
@MainActor
final class KokoroPlayer {
    /// A sentence started playing (for captions).
    var onSentenceStart: ((String) -> Void)?
    /// Everything queued so far has finished playing (more may still arrive if
    /// generation fell behind playback).
    var onFinished: (() -> Void)?

    private let worker = KokoroWorker()
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var connectedFormat: AVAudioFormat?
    private var pendingBuffers = 0
    /// Sentence text for each scheduled buffer, in play order.
    private var captions: [String] = []

    /// Load the model ahead of time so the first reply isn't delayed.
    func warmUp() {
        worker.queue.async { [worker] in _ = worker.loadedEngine() }
    }

    /// `fallback` runs (on main) with the text if Kokoro can't load.
    func speak(_ text: String, voice: KokoroVoice, fallback: @escaping @MainActor (String) -> Void) {
        let token = worker.generation
        let sentences = Self.sentences(in: text)
        worker.queue.async { [worker, weak self] in
            guard let engine = worker.loadedEngine() else {
                DispatchQueue.main.async { MainActor.assumeIsolated { fallback(text) } }
                return
            }
            for sentence in sentences {
                guard worker.generation == token else { return }
                let started = Date()
                let samples = engine.generate(sentence, sid: voice.sid)
                Log.listener.debug("Kokoro generated \(Double(samples.count) / engine.sampleRate, format: .fixed(precision: 1), privacy: .public)s of audio in \(Date().timeIntervalSince(started), format: .fixed(precision: 2), privacy: .public)s")
                guard !samples.isEmpty else { continue }
                let rate = engine.sampleRate
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.enqueue(samples, caption: sentence, sampleRate: rate, token: token) }
                }
            }
        }
    }

    /// Stop playback immediately and drop anything still being generated.
    func stop() {
        worker.bumpGeneration()
        pendingBuffers = 0
        captions.removeAll()
        if playerNode.isPlaying { playerNode.stop() }
        if audioEngine.isRunning { audioEngine.pause() }
    }

    private func enqueue(_ samples: [Float], caption: String, sampleRate: Double, token: Int) {
        guard token == worker.generation,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }

        if connectedFormat != format {
            if connectedFormat == nil { audioEngine.attach(playerNode) }
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            connectedFormat = format
        }
        if !audioEngine.isRunning {
            do { try audioEngine.start() } catch {
                Log.listener.error("Audio output failed to start: \(String(describing: error), privacy: .public)")
                return
            }
        }

        pendingBuffers += 1
        captions.append(caption)
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.bufferFinished(token: token) }
            }
        }
        if !playerNode.isPlaying { playerNode.play() }
        if pendingBuffers == 1 { onSentenceStart?(caption) } // nothing was playing, so it starts now
    }

    /// Advance the caption; pause the output engine once everything has played.
    private func bufferFinished(token: Int) {
        guard token == worker.generation, pendingBuffers > 0 else { return }
        pendingBuffers -= 1
        if !captions.isEmpty { captions.removeFirst() }
        if let next = captions.first {
            onSentenceStart?(next)
        } else {
            audioEngine.pause()
            onFinished?()
        }
    }

    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        return sentences.isEmpty ? [text] : sentences
    }
}
