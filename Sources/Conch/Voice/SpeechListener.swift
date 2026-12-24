import AVFoundation
import Speech

/// The microphone, transcribed on this Mac by the system's speech model. Audio never leaves it. Reports the phrase
/// being spoken as it changes, and once more when the speaker pauses.
///
/// Every phrase gets a recogniser of its own, with the next one kept ready. Asking one to finish a phrase and carry on
/// (`SpeechAnalyzer.finalize`) garbles short phrases after the first: "Scroll down." comes back as "...".
@available(macOS 26, *)
@MainActor
final class SpeechListener {
    enum Event {
        /// The phrase so far. Later guesses can change earlier words.
        case partial(String)
        /// The phrase, finished.
        case phrase(String)
        case level(Float)
        case preparing(String)
        case failed(String)
    }

    enum Source {
        case microphone
        /// Played at speaking speed, for the smoke test.
        case file(URL)
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    var onEvent: ((Event) -> Void)?
    private(set) var isRunning = false
    /// Takes what this Mac is playing out of what the microphone hears. Set before starting, or `filter(_:)` while running.
    private(set) var ignoresMacSound: Bool
    /// The filter was wanted and macOS would not turn it on, so the Mac's own sound is heard too.
    private(set) var filterFailed = false

    private var engine: AVAudioEngine?
    private var feeder: AudioFeeder?
    private var filePlayer: Task<Void, Never>?
    private var configurationObserver: NSObjectProtocol?
    private var locale = Locale(identifier: "en-US")
    private var hints: [String] = []
    private var current: Recogniser?
    private var next: Task<Recogniser, Error>?
    /// The phrase just ended, until its last words are in.
    private var isEndingPhrase = false
    /// Ends a phrase whose words stopped changing, for a room too noisy to hear the pause in.
    private var settling: Task<Void, Never>?
    private var lastText = ""
    /// Longer than the gap between two updates while someone is talking, which is about a second.
    private static let settleTime: TimeInterval = 3

    init(ignoresMacSound: Bool = false) { self.ignoresMacSound = ignoresMacSound }

    /// Restarts the microphone, since the filter can only change while it is stopped. The phrase carries on.
    func filter(_ on: Bool) throws {
        guard on != ignoresMacSound else { return }
        ignoresMacSound = on
        guard engine != nil, let feeder else { return }
        stopMicrophone()
        try startMicrophone(feeder)
    }

    /// - hints: names the model would not know, such as projects.
    func start(_ source: Source = .microphone, hints: [String] = []) async throws {
        guard !isRunning else { return }
        isRunning = true
        do {
            try await begin(source, hints: hints)
        } catch {
            stop()
            throw error
        }
    }

    private func begin(_ source: Source, hints: [String]) async throws {
        if case .microphone = source {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw Failure("Conch needs the microphone. Turn it on in System Settings, Privacy & Security, Microphone.")
            }
        }
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = found else { throw Failure("This Mac has no speech model Conch can use.") }
        self.locale = locale
        self.hints = Array(hints.prefix(100))
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [Recogniser.transcriber(locale)]) {
            onEvent?(.preparing("Downloading the speech model"))
            try await request.downloadAndInstall()
        }
        let first = try await makeRecogniser()
        // Stopped while the model was loading.
        guard isRunning else { return first.cancel() }
        current = first
        prepareNext()
        let feeder = AudioFeeder(first.input) { [weak self] level, phraseEnded in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.onEvent?(.level(level))
                if phraseEnded { await self.endPhrase() }
            }
        }
        self.feeder = feeder

        switch source {
        case .microphone: try startMicrophone(feeder)
        case .file(let url): try play(url, into: feeder)
        }
    }

    private func startMicrophone(_ feeder: AudioFeeder) throws {
        let engine = AVAudioEngine()
        self.engine = engine
        filterFailed = false
        if ignoresMacSound {
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // The filter also turns other sound down, as in a call. As little of that as macOS allows.
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            } catch { filterFailed = true }
        }
        try tap(engine, feeder)
        // Headphones connecting or the default input changing stops the engine and can change its format.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let engine = self.engine else { return }
                engine.inputNode.removeTap(onBus: 0)
                do { try self.tap(engine, feeder) } catch {
                    self.onEvent?(.failed("The microphone went away."))
                }
            }
        }
    }

    private func tap(_ engine: AVAudioEngine, _ feeder: AudioFeeder) throws {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure("No microphone found.") }
        feeder.usesFirstChannel(engine.inputNode.isVoiceProcessingEnabled)
        Self.installTap(on: engine.inputNode, format: format, feeder: feeder)
        engine.prepare()
        try engine.start()
    }

    /// Outside the main actor: the block runs on an audio thread.
    nonisolated private static func installTap(on node: AVAudioInputNode, format: AVAudioFormat, feeder: AudioFeeder) {
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in feeder.feed(buffer) }
    }

    private func play(_ url: URL, into feeder: AudioFeeder) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        filePlayer = Task { [weak self] in
            let frames = AVAudioFrameCount(rate / 20)
            // A second and a half of silence after the end, so the last phrase finishes like a spoken one.
            var silence = 30
            while !Task.isCancelled, self?.isRunning == true {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
                if file.framePosition < file.length {
                    try? file.read(into: buffer, frameCount: frames)
                } else {
                    silence -= 1
                    if silence < 0 { return }
                    buffer.frameLength = frames
                }
                feeder.feed(buffer)
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private func makeRecogniser() async throws -> Recogniser {
        let recogniser = try await Recogniser(locale: locale, hints: hints)
        recogniser.onChange = { [weak self, weak recogniser] in
            // Words of the next phrase wait until the last one has been reported.
            guard let self, let recogniser, self.isRunning, recogniser === self.current, !self.isEndingPhrase else { return }
            guard !recogniser.text.isEmpty else { return }
            if recogniser.text != self.lastText { self.waitForSettling(recogniser) }
            self.onEvent?(.partial(recogniser.text))
        }
        return recogniser
    }

    private func waitForSettling(_ recogniser: Recogniser) {
        lastText = recogniser.text
        settling?.cancel()
        settling = Task { [weak self, weak recogniser] in
            try? await Task.sleep(nanoseconds: UInt64(Self.settleTime * 1_000_000_000))
            guard !Task.isCancelled, let self, let recogniser, recogniser === self.current, !self.isEndingPhrase else { return }
            self.feeder?.takeAsRoom()
            await self.endPhrase()
        }
    }

    private func prepareNext() {
        next = Task { try await makeRecogniser() }
    }

    /// Hands the microphone to the next recogniser and reports what the last one heard. Called on a pause, and when a
    /// held shortcut is let go.
    func endPhrase() async {
        guard let ending = current, let feeder, let next, !isEndingPhrase else { return }
        isEndingPhrase = true
        lastText = ""
        defer { isEndingPhrase = false }
        do {
            guard let following = try await Self.within(10, { try await next.value }) else {
                onEvent?(.failed("Speech stopped responding. Start voice again."))
                return
            }
            guard isRunning else { return following.cancel() }
            current = following
            feeder.switchInput(to: following.input)
            prepareNext()
            // What it had so far, when the last words never come.
            let phrase = try await Self.within(5, { await ending.finish() }) ?? ending.text
            // A cough can come back as punctuation.
            guard isRunning, phrase.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            onEvent?(.phrase(phrase))
        } catch {
            onEvent?(.failed("Speech stopped: \(error.localizedDescription)"))
        }
    }

    /// nil when it took too long. The work itself is left to end by itself.
    private static func within<Value: Sendable>(_ seconds: TimeInterval, _ work: @escaping @MainActor () async throws -> Value) async throws -> Value? {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Value?, Error>) in
            var isDone = false
            func finish(_ result: Result<Value?, Error>) {
                guard !isDone else { return }
                isDone = true
                done.resume(with: result)
            }
            Task { @MainActor in
                do { finish(.success(try await work())) } catch { finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                finish(.success(nil))
            }
        }
    }

    private func stopMicrophone() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    func stop() {
        isRunning = false
        settling?.cancel()
        settling = nil
        lastText = ""
        stopMicrophone()
        filePlayer?.cancel()
        filePlayer = nil
        feeder?.finish()
        feeder = nil
        current?.cancel()
        current = nil
        if let next { Task { (try? await next.value)?.cancel() } }
        next = nil
    }
}

/// Transcribes one phrase.
@available(macOS 26, *)
@MainActor
private final class Recogniser {
    struct Input: Sendable {
        var format: AVAudioFormat
        var continuation: AsyncStream<AnalyzerInput>.Continuation
    }

    let input: Input
    var onChange: (() -> Void)?
    private let analyzer: SpeechAnalyzer
    private var results: Task<Void, Never>?
    private var confirmed = ""
    private var volatile = ""

    var text: String { (confirmed + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    init(locale: Locale, hints: [String]) async throws {
        let transcriber = Self.transcriber(locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechListener.Failure("The speech model is not ready. Try again in a moment.")
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = Input(format: format, continuation: continuation)
        // The model stays loaded between phrases, which is what makes the next one ready in time.
        analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    if result.isFinal { self.confirmed += text; self.volatile = "" } else { self.volatile = text }
                    self.onChange?()
                }
            } catch {}
        }
        try await analyzer.start(inputSequence: stream)
    }

    /// The whole phrase, once the last of its audio has been read.
    func finish() async -> String {
        input.continuation.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await results?.value
        return text
    }

    func cancel() {
        input.continuation.finish()
        results?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// Runs on the audio thread: measures loudness, converts to the model's format and passes it on.
@available(macOS 26, *)
private final class AudioFeeder: @unchecked Sendable {
    private var input: Recogniser.Input
    private let heard: @Sendable (_ level: Float, _ phraseEnded: Bool) -> Void
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var pauses = PauseDetector()
    private var isFinished = false
    private var takesFirstChannel = false

    init(_ input: Recogniser.Input, heard: @escaping @Sendable (Float, Bool) -> Void) {
        self.input = input
        self.heard = heard
    }

    func switchInput(to next: Recogniser.Input) {
        lock.lock()
        defer { lock.unlock() }
        input = next
        converter = nil
    }

    /// The filtered voice comes first. Any channels after it are raw microphones, which must not be mixed back in.
    func usesFirstChannel(_ on: Bool) {
        lock.lock()
        defer { lock.unlock() }
        takesFirstChannel = on
    }

    func feed(_ heard: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, heard.frameLength > 0 else { return }
        let buffer = takesFirstChannel ? Self.firstChannel(heard) : heard
        let level = Self.loudness(buffer)
        if let converted = convert(buffer) { input.continuation.yield(AnalyzerInput(buffer: converted)) }
        let ended = pauses.hear(level: level, for: Double(buffer.frameLength) / buffer.format.sampleRate)
        self.heard(level, ended)
    }

    static func firstChannel(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard buffer.format.channelCount > 1, let from = buffer.floatChannelData?[0],
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength), let to = out.floatChannelData?[0] else { return buffer }
        out.frameLength = buffer.frameLength
        for index in 0..<Int(buffer.frameLength) { to[index] = from[index * buffer.stride] }
        return out
    }

    func takeAsRoom() {
        lock.lock()
        defer { lock.unlock() }
        pauses.takeAsRoom()
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        isFinished = true
    }

    private static func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0] else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index * buffer.stride] * samples[index * buffer.stride] }
        return (sum / Float(buffer.frameLength)).squareRoot()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: input.format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = input.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: capacity) else { return nil }
        var pending: AVAudioPCMBuffer? = buffer
        var error: NSError?
        // noDataNow, not endOfStream: the converter keeps its state for the next buffer.
        let status = converter.convert(to: out, error: &error) { _, state in
            guard let next = pending else {
                state.pointee = .noDataNow
                return nil
            }
            pending = nil
            state.pointee = .haveData
            return next
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}
