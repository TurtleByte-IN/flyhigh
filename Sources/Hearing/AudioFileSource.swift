import AVFAudio
import Clocks
import Foundation

/// Plays a recorded file as if it came from the microphone. For tests and the bench: the same
/// words every time, with a known start and end.
public struct AudioFileSource: AudioSource {
    /// A 16 kHz mono PCM file.
    public var url: URL
    /// `true` delivers each chunk when a microphone would have captured it; `false` delivers
    /// them as fast as they are read, still stamped 10 ms apart.
    public var realTime: Bool
    /// Digital silence added before and after the file, in seconds.
    public var leadingSilence: Double
    public var trailingSilence: Double

    /// 10 ms, about what the microphone delivers.
    static let chunkSamples = AudioChunk.sampleRate / 100

    public init(url: URL, realTime: Bool = true, leadingSilence: Double = 0, trailingSilence: Double = 0) {
        self.url = url
        self.realTime = realTime
        self.leadingSilence = leadingSilence
        self.trailingSilence = trailingSilence
    }

    public func prepare() async {}

    /// The file's samples. Throws `HearingError.audioFileUnusable` unless it is 16 kHz mono.
    public static func samples(of url: URL) throws -> [Int16] {
        do {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
            let format = file.processingFormat
            guard Int(format.sampleRate) == AudioChunk.sampleRate, format.channelCount == 1 else {
                throw HearingError.audioFileUnusable("\(url.lastPathComponent) is not 16 kHz mono")
            }
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
                throw HearingError.audioFileUnusable("\(url.lastPathComponent) is empty")
            }
            try file.read(into: buffer)
            guard let samples = buffer.int16ChannelData else {
                throw HearingError.audioFileUnusable("\(url.lastPathComponent) has no 16-bit samples")
            }
            return Array(UnsafeBufferPointer(start: samples[0], count: Int(buffer.frameLength)))
        } catch let error as HearingError {
            throw error
        } catch {
            throw HearingError.audioFileUnusable("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public func chunks() -> AsyncThrowingStream<AudioChunk, any Error> {
        AsyncThrowingStream { continuation in
            let playing = Task {
                do {
                    let silence = { (seconds: Double) in
                        [Int16](repeating: 0, count: Int(seconds * Double(AudioChunk.sampleRate)))
                    }
                    let samples = try silence(leadingSilence) + Self.samples(of: url) + silence(trailingSilence)
                    let began = Instant.now
                    let clock = ContinuousClock()
                    let clockBegan = clock.now
                    var offset = 0
                    while offset < samples.count, !Task.isCancelled {
                        let end = min(offset + Self.chunkSamples, samples.count)
                        if realTime {
                            // A microphone hands a chunk over once its last sample has been captured.
                            let due = Duration.seconds(Double(end) / Double(AudioChunk.sampleRate))
                            try await clock.sleep(until: clockBegan + due)
                        }
                        continuation.yield(
                            AudioChunk(
                                samples: Array(samples[offset..<end]),
                                start: began.advanced(bySeconds: Double(offset) / Double(AudioChunk.sampleRate))
                            ))
                        offset = end
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in playing.cancel() }
        }
    }
}
