import Foundation
import Testing

@testable import Hearing

/// The recorded phrases under `Samples/`, spoken by the system voice, and what each one says.
enum Samples {
    static let folder = Bundle.module.url(forResource: "Samples", withExtension: nil)!

    static let phrases: [String: String] = {
        let data = try! Data(contentsOf: folder.appending(path: "phrases.json"))
        return try! JSONDecoder().decode([String: String].self, from: data)
    }()

    /// Lower case, no punctuation: what was said, whatever the transcriber's style.
    static func words(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func modelInstalled(_ engine: HearingSettings.Engine) async -> Bool {
        await SpeechLanguages.state(language: "en-US", engine: engine) == .installed
    }
}

/// The real transcribers. These run only where the English speech model is on the Mac, which
/// a CI runner's is not.
@Suite(.timeLimit(.minutes(2))) struct TranscriptionTests {
    private func finals(of file: String, engine: HearingSettings.Engine) async throws -> [HeardPhrase] {
        var settings = HearingSettings.open
        settings.language = "en-US"
        settings.engine = engine
        let source = AudioFileSource(
            url: Samples.folder.appending(path: file), realTime: false, leadingSilence: 0.3, trailingSilence: 1
        )
        let listener = SpeechListener(source: source, settings: settings)
        // Played faster than speech, so the request is over before a revision could come; the
        // bench plays the same files at speaking speed and counts the revisions.
        var finals: [HeardPhrase] = []
        for try await phrase in listener.phrases() where phrase.isFinal { finals.append(phrase) }
        return finals
    }

    @Test(.enabled("needs the en-US model of SpeechTranscriber") { await Samples.modelInstalled(.speech) })
    func theSpeechTranscriberHearsEachSample() async throws {
        for (file, said) in Samples.phrases.sorted(by: { $0.key < $1.key }) {
            let finals = try await finals(of: file, engine: .speech)
            #expect(finals.map { Samples.words($0.text) } == [Samples.words(said)], "\(file)")
            #expect(finals.first?.language == "en-US")
            #expect((finals.first?.confidence ?? 0) > 0.3, "\(file)")
        }
    }

    @Test(.enabled("needs the en-US model of DictationTranscriber") { await Samples.modelInstalled(.dictation) })
    func theDictationTranscriberHearsEachSample() async throws {
        for (file, said) in Samples.phrases.sorted(by: { $0.key < $1.key }) {
            let finals = try await finals(of: file, engine: .dictation)
            #expect(finals.count == 1, "\(file)")
            // This engine can leave a word it revised in its final text ("flight flights"), so
            // the phrase's words are looked for in order, not as the whole text.
            var heard = Samples.words(finals.first?.text ?? "").split(separator: " ")[...]
            for word in Samples.words(said).split(separator: " ") {
                let found = heard.firstIndex(of: word)
                #expect(found != nil, "\(file): \"\(word)\" is missing from \"\(finals.first?.text ?? "")\"")
                heard = heard[(found.map { $0 + 1 } ?? heard.startIndex)...]
            }
        }
    }

    @Test func aLanguageNoModelReadsIsRefusedByName() async {
        await #expect(throws: HearingError.languageUnsupported("tlh")) {
            _ = try await SpeechLanguages.language(pinned: "tlh", engine: .speech)
        }
        #expect(await SpeechLanguages.state(language: "tlh", engine: .dictation) == .unsupported)
    }

    @Test func aFileThatIsNotSixteenKilohertzMonoIsRefused() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "flyhigh-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        // A 44-byte header for 44.1 kHz stereo and one frame of silence.
        var wav = Data("RIFF".utf8)
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        func append(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        append(UInt32(40))
        wav.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(2))
        append(UInt32(44_100))
        append(UInt32(176_400))
        append(UInt16(4))
        append(UInt16(16))
        wav.append(Data("data".utf8))
        append(UInt32(4))
        append(UInt32(0))
        try wav.write(to: url)

        #expect(throws: HearingError.audioFileUnusable("\(url.lastPathComponent) is not 16 kHz mono")) {
            _ = try AudioFileSource.samples(of: url)
        }
    }

    @Test func aSampleFileComesOutAsTenMillisecondChunks() async throws {
        let url = Samples.folder.appending(path: "stop.wav")
        let samples = try AudioFileSource.samples(of: url)
        var played: [Int16] = []
        var chunks = 0
        for try await chunk in AudioFileSource(url: url, realTime: false).chunks() {
            played += chunk.samples
            chunks += 1
        }
        #expect(played == samples)
        #expect(chunks == (samples.count + 159) / 160)
    }
}
