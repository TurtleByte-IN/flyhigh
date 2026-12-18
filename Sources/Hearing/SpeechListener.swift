import Clocks
import Foundation

/// Hears the user: captures audio, finds where a request starts and ends, and turns it into
/// text on this Mac.
///
/// - Open listening: a request starts when speech starts and ends after a pause
///   (`HearingSettings.pauseSeconds`). Speech that resumes soon after carries the request on:
///   its phrases keep the request's number and hold the earlier text too.
/// - Push to talk: a request runs from `beginTalking()` to `endTalking()`.
///
/// Audio reaches the transcriber only during a request, so nothing is transcribed while the room
/// is quiet. Revisions are handed out as the transcriber produces them; the final phrase follows
/// the end of the request.
public final class SpeechListener: Listener {
    private let core: Core

    /// Listens to the microphone with the stored settings.
    public convenience init(source: any AudioSource = Microphone(), settings: HearingSettings = .load()) {
        self.init(source: source, settings: settings) { try await AppleSpeech.make($0) }
    }

    init(
        source: any AudioSource,
        settings: HearingSettings,
        transcribing: @escaping @Sendable (HearingSettings) async throws -> any Transcribing
    ) {
        core = Core(source: source, settings: settings, makeTranscribing: transcribing)
    }

    /// Does the slow one-time setup, so the first request is as fast as the rest: builds the
    /// microphone's audio engine and loads the speech model. Starts no capture.
    public func prepare() async {
        await core.prepare()
    }

    /// Changes the settings in use. A new language or engine applies from the next request.
    public func apply(_ settings: HearingSettings) async {
        await core.apply(settings)
    }

    public func phrases() -> AsyncThrowingStream<HeardPhrase, any Error> {
        let id = UUID()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [core] _ in Task { await core.stopPhrases(id) } }
            Task { [core] in await core.startPhrases(id, continuation) }
        }
    }

    public func notices() async -> AsyncStream<HearingError> {
        await core.notices()
    }

    public func audio() async -> AsyncStream<AudioChunk> {
        await core.audio()
    }

    public func speech() async -> AsyncStream<SpeechMoment> {
        await core.speech()
    }

    public func muteStates() async -> AsyncStream<Bool> {
        await core.muteStates()
    }

    public var isMuted: Bool {
        get async { await core.muted }
    }

    public func setMuted(_ muted: Bool) async {
        await core.setMuted(muted)
    }

    public func beginTalking() async {
        await core.beginTalking()
    }

    public func endTalking() async {
        await core.endTalking()
    }
}

private actor Core {
    /// How much audio from before the speech opens a request. It keeps the first sound from
    /// being clipped, and it sets when the first words come: `SpeechTranscriber` answers about
    /// once per second of audio it was given, so the first answer comes about a second less
    /// this after the speech began, provided it holds a whole word by then.
    /// Measured on the samples (Mac17,8, macOS 27.2.1): 0.2 gave first words after 855 ms,
    /// 0.45 after 620 ms, and 0.65 after 1,390 ms, because the first answer was then empty.
    static let onsetPrerollSeconds = 0.4
    /// Push to talk: people start to speak as they press, sometimes a little before.
    static let talkPrerollSeconds = 0.3
    /// Push to talk: audio still on its way through the audio system when the key comes up.
    static let releaseTail = Duration.milliseconds(100)
    static let recentSeconds = 0.8

    private let source: any AudioSource
    private let makeTranscribing: @Sendable (HearingSettings) async throws -> any Transcribing
    private var settings: HearingSettings
    private var transcribing: Task<any Transcribing, any Error>?

    private var phrasesOut: (id: UUID, continuation: AsyncThrowingStream<HeardPhrase, any Error>.Continuation)?
    private var ended: Set<UUID> = []
    private var noticeOuts: [UUID: AsyncStream<HearingError>.Continuation] = [:]
    private var audioOuts: [UUID: AsyncStream<AudioChunk>.Continuation] = [:]
    private var muteOuts: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private var speechOuts: [UUID: AsyncStream<SpeechMoment>.Continuation] = [:]
    /// The start of the speech that `speech()` was told of and that has not ended yet.
    private var speechOpen: Instant?

    private(set) var muted = false
    private var talking = false
    private var releasing = false

    private var captureTask: Task<Void, Never>?
    private var captureNumber = 0
    /// The source ran out by itself (a file). Capture is not started again for these phrases.
    private var exhausted = false

    private var gate = LoudnessGate()
    private var endpointer: Endpointer
    private var silence = SilenceWatch()
    private var recent: [AudioChunk] = []

    /// One stretch of audio sent to the transcriber: a request, or the part of one after a pause.
    private struct Segment {
        let audio: AsyncStream<AudioChunk>.Continuation
        var speechStart: Instant?
        var speechEnd: Instant?
        var language: String?
        var request: Int?
        /// The request's text from before the pause, when this segment carries a request on.
        var prefix = ""
        var last = Transcript(text: "", confidence: nil)
        var handedOut: String?
        var abandoned = false
        /// Push to talk: audio held back until speech is found in it. `nil` once audio flows
        /// to the transcriber.
        var waiting: [AudioChunk]?
    }
    private var segments: [Int: Segment] = [:]
    private var segmentCount = 0
    /// The segment audio is going to now.
    private var feeding: Int?
    private var lastSegment: Task<Void, Never>?
    private var lastFinal: (request: Int, text: String, speechEnd: Instant?)?
    private var requests = 0

    init(
        source: any AudioSource,
        settings: HearingSettings,
        makeTranscribing: @escaping @Sendable (HearingSettings) async throws -> any Transcribing
    ) {
        self.source = source
        self.settings = settings
        self.makeTranscribing = makeTranscribing
        endpointer = Endpointer(pause: settings.pause)
    }

    // MARK: Setup

    func prepare() async {
        await source.prepare()
        // Opening a session loads the model; dropping it leaves the model loaded.
        if let session = try? await transcriber().value.open() {
            await session.cancel()
        }
    }

    func apply(_ new: HearingSettings) {
        let old = settings
        settings = new
        endpointer.pause = new.pause
        if old.language != new.language || old.engine != new.engine {
            transcribing = nil
        }
        if old.mode != new.mode {
            abandon()
            talking = false
            releasing = false
        }
        reconcileCapture()
    }

    private func transcriber() -> Task<any Transcribing, any Error> {
        if let transcribing { return transcribing }
        let task = Task { [makeTranscribing, settings] in try await makeTranscribing(settings) }
        transcribing = task
        return task
    }

    // MARK: Readers

    func startPhrases(_ id: UUID, _ continuation: AsyncThrowingStream<HeardPhrase, any Error>.Continuation) async {
        guard ended.remove(id) == nil else { return }
        phrasesOut?.continuation.finish()
        phrasesOut = (id, continuation)
        exhausted = false
        reconcileCapture()
        // An unsupported language or a missing model is known before anyone speaks.
        do {
            _ = try await transcriber().value
        } catch {
            if phrasesOut?.id == id { fail(error) }
        }
    }

    func stopPhrases(_ id: UUID) {
        guard phrasesOut?.id == id else {
            ended.insert(id)
            return
        }
        phrasesOut = nil
        abandon()
        talking = false
        releasing = false
        reconcileCapture()
    }

    func notices() -> AsyncStream<HearingError> {
        let (stream, continuation) = AsyncStream.makeStream(of: HearingError.self)
        noticeOuts[watch(continuation)] = continuation
        return stream
    }

    func audio() -> AsyncStream<AudioChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        audioOuts[watch(continuation)] = continuation
        restartIfRunOut()
        reconcileCapture()
        return stream
    }

    func speech() -> AsyncStream<SpeechMoment> {
        let (stream, continuation) = AsyncStream.makeStream(of: SpeechMoment.self)
        speechOuts[watch(continuation)] = continuation
        restartIfRunOut()
        if let speechOpen {
            continuation.yield(.started(speechOpen))
        }
        reconcileCapture()
        return stream
    }

    /// A source that ran out (a file) is started again for a reader that arrives once nothing
    /// captures any more, as `phrases()` does: a new listening, not the end of the old one.
    private func restartIfRunOut() {
        if captureTask == nil { exhausted = false }
    }

    func muteStates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        muteOuts[watch(continuation)] = continuation
        continuation.yield(muted)
        return stream
    }

    /// Forgets a reader when it stops reading.
    private func watch<Element>(_ continuation: AsyncStream<Element>.Continuation) -> UUID {
        let id = UUID()
        continuation.onTermination = { _ in Task { await self.remove(id) } }
        return id
    }

    private func remove(_ id: UUID) {
        noticeOuts[id] = nil
        muteOuts[id] = nil
        let audio = audioOuts.removeValue(forKey: id) != nil
        let speech = speechOuts.removeValue(forKey: id) != nil
        if audio || speech {
            reconcileCapture()
        }
    }

    // MARK: Mute and the talk key

    func setMuted(_ muted: Bool) {
        guard self.muted != muted else { return }
        self.muted = muted
        if muted {
            abandon()
            talking = false
            releasing = false
        }
        reconcileCapture()
        for out in muteOuts.values { out.yield(muted) }
    }

    func beginTalking() {
        guard settings.mode == .pushToTalk, !muted, !talking else { return }
        if releasing {
            release(feeding)
        }
        talking = true
        reconcileCapture()
        if let start = endpointer.speechStart {
            speechBegan(start)
        }
        // Already speaking as the key goes down: transcribe from here. Otherwise hold the audio
        // until speech is found, so the request opens the same way as in open listening.
        startSegment(
            speechStart: endpointer.speechStart,
            from: Instant.now.advanced(bySeconds: -Self.talkPrerollSeconds),
            waitsForSpeech: endpointer.speechStart == nil
        )
    }

    func endTalking() {
        guard talking else { return }
        talking = false
        releasing = true
        let id = feeding
        Task {
            try? await Task.sleep(for: Self.releaseTail)
            self.release(id)
        }
    }

    private func release(_ id: Int?) {
        guard releasing, feeding == id else { return }
        releasing = false
        closeSegment(speechEnd: endpointer.lastLoud)
        reconcileCapture()
    }

    // MARK: Capture

    private var listening: Bool {
        settings.mode == .open || talking || releasing
    }

    private func reconcileCapture() {
        // Push to talk with the key up: whatever speech was reported is over for its readers.
        if !listening {
            speechOver(endpointer.lastLoud)
        }
        let wanted =
            (phrasesOut != nil || !audioOuts.isEmpty || !speechOuts.isEmpty) && !muted && !exhausted
            && (listening || settings.keepsMicrophoneOpen)
        if wanted, captureTask == nil {
            captureNumber += 1
            let number = captureNumber
            captureTask = Task { [source] in
                do {
                    for try await chunk in source.chunks() {
                        self.hear(chunk, capture: number)
                    }
                    self.captureEnded(number, error: nil)
                } catch {
                    self.captureEnded(number, error: error)
                }
            }
        } else if !wanted, let captureTask {
            captureTask.cancel()
            self.captureTask = nil
            captureNumber += 1
            recent = []
            speechOver(endpointer.lastLoud)
            endpointer.reset()
            silence = SilenceWatch()
        }
    }

    private func captureEnded(_ number: Int, error: (any Error)?) {
        guard number == captureNumber else { return }
        captureTask = nil
        speechOver(endpointer.lastLoud)
        if let error {
            fail(error)
            return
        }
        exhausted = true
        closeSegment(speechEnd: endpointer.lastLoud)
        let id = phrasesOut?.id
        let last = lastSegment
        Task {
            await last?.value
            self.finishPhrases(id)
        }
    }

    private func finishPhrases(_ id: UUID?) {
        guard let phrasesOut, phrasesOut.id == id else { return }
        phrasesOut.continuation.finish()
        self.phrasesOut = nil
    }

    private func fail(_ error: any Error) {
        phrasesOut?.continuation.finish(throwing: error)
        phrasesOut = nil
        abandon()
        talking = false
        releasing = false
        reconcileCapture()
    }

    private func notice(_ trouble: HearingError) {
        for out in noticeOuts.values { out.yield(trouble) }
    }

    // MARK: Speech moments

    private func speechBegan(_ start: Instant) {
        guard speechOpen == nil else { return }
        speechOpen = start
        for out in speechOuts.values { out.yield(.started(start)) }
    }

    /// Ends the speech that was reported as started, if any. `nil`: it was cut off now.
    private func speechOver(_ end: Instant?) {
        guard speechOpen != nil else { return }
        speechOpen = nil
        let end = end ?? .now
        for out in speechOuts.values { out.yield(.ended(end)) }
    }

    private func hear(_ chunk: AudioChunk, capture number: Int) {
        guard number == captureNumber, !muted else { return }
        if chunk.afterDeviceChange {
            notice(.microphoneChanged)
        }
        if silence.hear(chunk) {
            notice(.microphoneSilent)
        }
        let event = endpointer.hear(loud: gate.isLoud(chunk), from: chunk.start, to: chunk.end)
        recent.append(chunk)
        let oldest = chunk.end.advanced(bySeconds: -Self.recentSeconds)
        recent.removeFirst(recent.prefix { $0.end <= oldest }.count)

        // Push to talk with the key up: the audio goes no further.
        guard listening else { return }
        for out in audioOuts.values { out.yield(chunk) }
        // The endpointer's own decisions go out here, before any transcriber is involved.
        switch event {
        case .began(let start): speechBegan(start)
        case .ended(let end): speechOver(end)
        case nil: break
        }

        switch settings.mode {
        case .open:
            if case .began(let start) = event, feeding == nil, phrasesOut != nil {
                // `recent` holds this chunk already.
                startSegment(speechStart: start, from: start.advanced(bySeconds: -Self.onsetPrerollSeconds))
                return
            }
            guard let feeding else { return }
            segments[feeding]?.audio.yield(chunk)
            if case .ended(let end) = event {
                closeSegment(speechEnd: end)
            }
        case .pushToTalk:
            guard let feeding else { return }
            switch event {
            case .began(let start) where segments[feeding]?.speechStart == nil:
                segments[feeding]?.speechStart = start
            case .ended(let end):
                segments[feeding]?.speechEnd = end
            default:
                break
            }
            guard segments[feeding]?.waiting != nil else {
                segments[feeding]?.audio.yield(chunk)
                return
            }
            segments[feeding]?.waiting?.append(chunk)
            if case .began(let start) = event, let segment = segments[feeding], let waiting = segment.waiting {
                let from = start.advanced(bySeconds: -Self.onsetPrerollSeconds)
                Self.give(waiting.drop { $0.end <= from }, paddedFrom: from, to: segment.audio)
                segments[feeding]?.waiting = nil
            }
        }
    }

    // MARK: Requests

    /// Gives audio to a request's transcriber. With `paddedFrom`, silence makes up for audio
    /// from that instant on that is not there, as when the microphone had only just started.
    private static func give(
        _ chunks: ArraySlice<AudioChunk>, paddedFrom from: Instant?, to feed: AsyncStream<AudioChunk>.Continuation
    ) {
        if let from, let first = chunks.first, first.start > from {
            let missing = Int(first.start.seconds(since: from) * Double(AudioChunk.sampleRate))
            feed.yield(AudioChunk(samples: [Int16](repeating: 0, count: missing), start: from))
        }
        for chunk in chunks {
            feed.yield(chunk)
        }
    }

    /// Starts a request with the audio since `from`. In open listening that is a set stretch
    /// before the speech (`onsetPrerollSeconds`). With `waitsForSpeech` the audio is held back
    /// until speech is found in it.
    private func startSegment(speechStart: Instant?, from: Instant, waitsForSpeech: Bool = false) {
        let (audio, feed) = AsyncStream.makeStream(of: AudioChunk.self)
        segmentCount += 1
        let id = segmentCount
        let kept = recent.drop { $0.end <= from }
        segments[id] = Segment(audio: feed, speechStart: speechStart, waiting: waitsForSpeech ? Array(kept) : nil)
        feeding = id
        if !waitsForSpeech {
            Self.give(kept, paddedFrom: settings.mode == .open ? from : nil, to: feed)
        }
        let previous = lastSegment
        lastSegment = Task {
            await self.transcribe(id, audio: audio, after: previous)
        }
    }

    private func closeSegment(speechEnd: Instant?) {
        guard let id = feeding else { return }
        feeding = nil
        if let speechEnd {
            segments[id]?.speechEnd = speechEnd
        }
        // No speech was found while the key was held: let the transcriber judge all of it.
        if let segment = segments[id], let waiting = segment.waiting {
            Self.give(waiting[...], paddedFrom: nil, to: segment.audio)
            segments[id]?.waiting = nil
        }
        segments[id]?.audio.finish()
    }

    /// Drops the request being heard: no final phrase follows.
    private func abandon() {
        guard let id = feeding else { return }
        feeding = nil
        segments[id]?.abandoned = true
        segments[id]?.audio.finish()
    }

    private func isAbandoned(_ id: Int) -> Bool {
        segments[id]?.abandoned ?? true
    }

    private func transcribe(_ id: Int, audio: AsyncStream<AudioChunk>, after previous: Task<Void, Never>?) async {
        do {
            let transcribing = try await transcriber().value
            let session = try await transcribing.open()
            segments[id]?.language = transcribing.language
            let feeder = Task.detached {
                for await chunk in audio {
                    session.feed(chunk)
                }
                if await self.isAbandoned(id) {
                    await session.cancel()
                } else {
                    await session.finish()
                }
            }
            // Phrases leave in the order the user spoke: the request before this one first.
            await previous?.value
            for try await transcript in session.results {
                heard(transcript, in: id)
            }
            await feeder.value
            finished(id)
        } catch {
            segments[id] = nil
            if feeding == id { feeding = nil }
            fail(error)
        }
    }

    /// Gives the segment its request: the last one, when the user carried on soon enough after
    /// its pause; otherwise a new one.
    private func assignRequest(_ segment: inout Segment) {
        guard segment.request == nil else { return }
        if settings.mode == .open, let lastFinal, let start = segment.speechStart, let end = lastFinal.speechEnd,
            start.seconds(since: end) <= settings.carryOnSeconds
        {
            segment.request = lastFinal.request
            segment.prefix = lastFinal.text
        } else {
            requests += 1
            segment.request = requests
        }
    }

    private func phrase(_ segment: Segment, isFinal: Bool) -> HeardPhrase {
        HeardPhrase(
            text: segment.prefix.isEmpty ? segment.last.text : segment.prefix + " " + segment.last.text,
            isFinal: isFinal,
            request: segment.request ?? 0,
            language: segment.language,
            confidence: isFinal ? segment.last.confidence : nil,
            speechStart: segment.speechStart,
            speechEnd: isFinal ? segment.speechEnd : nil,
            heardAt: .now
        )
    }

    private func heard(_ transcript: Transcript, in id: Int) {
        guard var segment = segments[id], !segment.abandoned else { return }
        segment.last = transcript
        // Once the request has ended, the final phrase is moments away; no revision goes before it.
        if feeding == id, transcript.hasWords, transcript.text != segment.handedOut {
            assignRequest(&segment)
            segment.handedOut = transcript.text
            phrasesOut?.continuation.yield(phrase(segment, isFinal: false))
        }
        segments[id] = segment
    }

    private func finished(_ id: Int) {
        // A segment with no words in it was a noise, not a request.
        guard var segment = segments.removeValue(forKey: id), !segment.abandoned, segment.last.hasWords else {
            return
        }
        assignRequest(&segment)
        let final = phrase(segment, isFinal: true)
        lastFinal = (final.request, final.text, final.speechEnd)
        phrasesOut?.continuation.yield(final)
    }
}
