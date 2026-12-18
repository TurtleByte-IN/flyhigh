import AVFAudio
import Foundation
import Speech

/// What the transcriber makes of one request so far.
struct Transcript: Sendable, Equatable {
    var text: String
    /// The mean over the words the transcriber has settled on; `nil` until it settles on any.
    var confidence: Double?

    /// `false` for nothing, and for the lone full stop a transcriber can make of a noise.
    var hasWords: Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }
}

/// The transcription of one request: audio in, text out.
protocol TranscriptionSession: Sendable {
    /// The text so far, again each time it changes. Ends after `finish()` or `cancel()`.
    var results: AsyncThrowingStream<Transcript, any Error> { get }
    func feed(_ chunk: AudioChunk)
    /// No more audio follows. The last result arrives, then `results` ends.
    func finish() async
    /// Drops the request. `results` ends without a last result.
    func cancel() async
}

/// Something that turns speech into text, one session per request.
protocol Transcribing: Sendable {
    /// The language it reads, as a BCP 47 tag.
    var language: String { get }
    func open() async throws -> any TranscriptionSession
}

/// Apple's on-device transcribers, run by `SpeechAnalyzer` (macOS 26). Audio goes to the Speech
/// framework in this process and nowhere else; neither transcriber has a server mode.
/// https://developer.apple.com/documentation/speech/speechanalyzer
struct AppleSpeech: Transcribing {
    let engine: HearingSettings.Engine
    let locale: Locale

    var language: String {
        locale.identifier(.bcp47)
    }

    /// Resolves the language and checks that its model is on this Mac.
    static func make(_ settings: HearingSettings) async throws -> AppleSpeech {
        let locale = try await SpeechLanguages.locale(pinned: settings.language, engine: settings.engine)
        let speech = AppleSpeech(engine: settings.engine, locale: locale)
        guard await SpeechLanguages.state(of: speech.module().any) == .installed else {
            throw HearingError.speechModelMissing(language: speech.language)
        }
        return speech
    }

    enum Module {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var any: any SpeechModule {
            switch self {
            case .speech(let module): module
            case .dictation(let module): module
            }
        }
    }

    func module() -> Module {
        switch engine {
        case .speech:
            // `fastResults` shortens the stretch of audio the model waits for before it answers.
            .speech(
                SpeechTranscriber(
                    locale: locale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: [.transcriptionConfidence]
                ))
        case .dictation:
            .dictation(
                DictationTranscriber(
                    locale: locale,
                    contentHints: [],
                    transcriptionOptions: [.punctuation],
                    reportingOptions: [.volatileResults, .frequentFinalization],
                    attributeOptions: [.transcriptionConfidence]
                ))
        }
    }

    /// Both transcribers list this among their formats; it is also `AudioChunk`'s.
    static func format() -> AVAudioFormat {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: Double(AudioChunk.sampleRate), channels: 1, interleaved: false
        )!
    }

    func open() async throws -> any TranscriptionSession {
        let module = module()
        let results =
            switch module {
            case .speech(let module): Self.results(of: module, language: language) { $0.text }
            case .dictation(let module): Self.results(of: module, language: language) { $0.text }
            }
        // The model stays loaded until the app quits, so a request minutes later starts as fast.
        let analyzer = SpeechAnalyzer(
            modules: [module.any], options: .init(priority: .userInitiated, modelRetention: .processLifetime)
        )
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do {
            try await analyzer.prepareToAnalyze(in: Self.format())
            try await analyzer.start(inputSequence: input)
        } catch {
            throw Self.named(error, language: language)
        }
        return Session(analyzer: analyzer, feed: feed, results: results)
    }

    /// The transcriber's results as text. A final result settles its stretch of audio; a
    /// volatile one is the current guess for what follows the settled text.
    private static func results<M: SpeechModule>(
        of module: M, language: String, text: @escaping @Sendable (M.Result) -> AttributedString
    ) -> AsyncThrowingStream<Transcript, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var settled = ""
                var confidences: [Double] = []
                do {
                    for try await result in module.results {
                        let text = text(result)
                        var whole = settled + String(text.characters)
                        if result.isFinal {
                            settled = whole
                            confidences += text.runs.compactMap(\.transcriptionConfidence)
                        }
                        whole = whole.trimmingCharacters(in: .whitespacesAndNewlines)
                        let confidence =
                            confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count)
                        continuation.yield(Transcript(text: whole, confidence: confidence))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: named(error, language: language))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func named(_ error: any Error, language: String) -> HearingError {
        if let error = error as? HearingError { return error }
        if let error = error as? SFSpeechError, [.noModel, .assetLocaleNotAllocated].contains(error.code) {
            return .speechModelMissing(language: language)
        }
        return .speechFailed(error.localizedDescription)
    }

    private final class Session: TranscriptionSession, @unchecked Sendable {
        let results: AsyncThrowingStream<Transcript, any Error>
        private let analyzer: SpeechAnalyzer
        private let feed: AsyncStream<AnalyzerInput>.Continuation
        private let format = AppleSpeech.format()

        init(
            analyzer: SpeechAnalyzer,
            feed: AsyncStream<AnalyzerInput>.Continuation,
            results: AsyncThrowingStream<Transcript, any Error>
        ) {
            self.analyzer = analyzer
            self.feed = feed
            self.results = results
        }

        func feed(_ chunk: AudioChunk) {
            let count = AVAudioFrameCount(chunk.samples.count)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                let target = buffer.int16ChannelData
            else { return }
            buffer.frameLength = count
            chunk.samples.withUnsafeBufferPointer { samples in
                target[0].update(from: samples.baseAddress!, count: samples.count)
            }
            feed.yield(AnalyzerInput(buffer: buffer))
        }

        func finish() async {
            feed.finish()
            // A failure here also ends `results` with the same error, which is where it is read.
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        func cancel() async {
            feed.finish()
            await analyzer.cancelAndFinishNow()
        }
    }
}

/// Which languages can be read on this Mac, and fetching the model of one that is not here yet.
/// The model comes from Apple through the system; FlyHigh sends nothing.
/// https://developer.apple.com/documentation/speech/assetinventory
public enum SpeechLanguages {
    public enum State: Sendable, Equatable {
        /// Ready to use.
        case installed
        /// Supported; the system has to download the model first.
        case downloadable
        case unsupported
    }

    /// The language hearing will use: the pinned one, or the first of the user's system
    /// languages that the transcriber reads. A BCP 47 tag.
    public static func language(
        pinned: String?, engine: HearingSettings.Engine, preferred: [String] = Locale.preferredLanguages
    ) async throws -> String {
        try await locale(pinned: pinned, engine: engine, preferred: preferred).identifier(.bcp47)
    }

    /// Every language the transcriber can read, installed or not, as BCP 47 tags.
    public static func supported(engine: HearingSettings.Engine) async -> [String] {
        let locales =
            switch engine {
            case .speech: await SpeechTranscriber.supportedLocales
            case .dictation: await DictationTranscriber.supportedLocales
            }
        return locales.map { $0.identifier(.bcp47) }.sorted()
    }

    public static func state(language: String, engine: HearingSettings.Engine) async -> State {
        guard let locale = await supported(Locale(identifier: language), engine: engine) else { return .unsupported }
        return await state(of: AppleSpeech(engine: engine, locale: locale).module().any)
    }

    /// Downloads and installs the model for a language. Returns at once when it is installed.
    /// `progress` is called with 0 to 1.
    public static func download(
        language: String, engine: HearingSettings.Engine, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard let locale = await supported(Locale(identifier: language), engine: engine) else {
            throw HearingError.languageUnsupported(language)
        }
        let module = AppleSpeech(engine: engine, locale: locale).module().any
        do {
            // A process that never used the language is "not subscribed" to its model and may
            // not even ask about it: it takes one of its reservations first. The documentation
            // says this happens by itself; for a tool it did not (macOS 26.6.2, 18 December 2026).
            try await AssetInventory.reserve(locale: locale)
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
                return
            }
            let watching = progress.map { progress in
                request.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
            }
            defer { watching?.invalidate() }
            try await request.downloadAndInstall()
        } catch {
            throw AppleSpeech.named(error, language: language)
        }
    }

    static func locale(
        pinned: String?, engine: HearingSettings.Engine, preferred: [String] = Locale.preferredLanguages
    ) async throws -> Locale {
        if let pinned {
            guard let locale = await supported(Locale(identifier: pinned), engine: engine) else {
                throw HearingError.languageUnsupported(pinned)
            }
            return locale
        }
        for tag in preferred {
            if let locale = await supported(Locale(identifier: tag), engine: engine) { return locale }
        }
        throw HearingError.languageUnsupported(preferred.first ?? Locale.current.identifier(.bcp47))
    }

    private static func supported(_ locale: Locale, engine: HearingSettings.Engine) async -> Locale? {
        switch engine {
        case .speech: await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        case .dictation: await DictationTranscriber.supportedLocale(equivalentTo: locale)
        }
    }

    /// Installed means the system has nothing left to fetch for the module.
    static func state(of module: any SpeechModule) async -> State {
        if await AssetInventory.status(forModules: [module]) == .unsupported { return .unsupported }
        do {
            let request = try await AssetInventory.assetInstallationRequest(supporting: [module])
            return request == nil ? .installed : .downloadable
        } catch {
            return .unsupported
        }
    }
}
