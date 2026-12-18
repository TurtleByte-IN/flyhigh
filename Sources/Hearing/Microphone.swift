import AVFoundation
import Clocks
import Foundation
import Synchronization

/// The Mac's microphone, with the system's voice processing: echo cancellation and noise
/// suppression, so speech is still heard while the Mac itself plays sound.
///
/// Capture runs through `AVAudioEngine` with voice processing switched on at the input node
/// (`AVAudioIONode.setVoiceProcessingEnabled(_:)`, which "takes out any of the audio that is
/// played from the device" per AVAudioIONode.h). Audio is read with an `AVAudioSinkNode`, which
/// is called once per hardware buffer (about 10 ms); a tap on the input node delivers 100 ms
/// at a time on macOS 27.2 whatever size is asked for, which would delay every word by that much.
public final class Microphone: AudioSource, @unchecked Sendable {
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "flyhigh.hearing.microphone")
    private var engine: AVAudioEngine?
    private var capture: Capture?
    private var changeObserver: (any NSObjectProtocol)?

    public init() {}

    /// Builds the audio engine and switches voice processing on. That takes most of a second
    /// the first time (831 ms measured on a Mac17,8, macOS 27.2.1), so do it before the user
    /// first talks. Does not start the microphone and does not prompt.
    public func prepare() async {
        guard MicrophonePermission.isGranted else { return }
        await withCheckedContinuation { done in
            queue.async {
                _ = try? self.readyEngine()
                done.resume()
            }
        }
    }

    /// Starts capture. Never asks for the permission: macOS's question would come up in the
    /// middle of whatever the user is doing. A microphone not allowed, or never asked for,
    /// throws `.microphoneNotPermitted`; ask with `MicrophonePermission.request()` first, at a
    /// moment the user expects it.
    public func chunks() -> AsyncThrowingStream<AudioChunk, any Error> {
        let id = UUID()
        return AsyncThrowingStream { continuation in
            let starting = Task {
                guard MicrophonePermission.isGranted else {
                    continuation.finish(throwing: HearingError.microphoneNotPermitted)
                    return
                }
                self.queue.async {
                    guard !Task.isCancelled else { return }
                    do {
                        try self.start(id, continuation)
                    } catch {
                        self.stop()
                        continuation.finish(throwing: Self.named(error))
                    }
                }
            }
            continuation.onTermination = { _ in
                starting.cancel()
                self.queue.async { self.stop(only: id) }
            }
        }
    }

    // MARK: On the queue

    private func readyEngine() throws -> AVAudioEngine {
        if let engine { return engine }
        // With no input device, asking the engine for its input node raises an exception.
        guard AVCaptureDevice.default(for: .audio) != nil else { throw HearingError.microphoneMissing }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        // Voice processing turns other apps' sound down while it runs. Keep that to the least.
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        self.engine = engine
        changeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // Posted on an internal queue of the engine, which has already stopped itself.
            guard let self else { return }
            self.queue.async { self.deviceChanged() }
        }
        return engine
    }

    private func start(
        _ id: UUID, _ continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation
    ) throws {
        // One capture at a time: a second reader takes the microphone over from the first.
        if let capture { capture.continuation.finish() }
        stop()
        let engine = try readyEngine()
        capture = try Capture(id: id, engine: engine, continuation: continuation, afterDeviceChange: false)
        try engine.start()
    }

    /// Stops capture; with `only`, just when that reader's capture is the one running.
    private func stop(only id: UUID? = nil) {
        guard let capture, id == nil || capture.id == id else { return }
        engine?.stop()
        if let engine { capture.detach(from: engine) }
        self.capture = nil
    }

    /// The engine stopped because the input or output hardware changed its channel count or
    /// sample rate (AVAudioEngine.h, `AVAudioEngineConfigurationChangeNotification`). Capture is
    /// rebuilt for the new format and started again.
    private func deviceChanged() {
        guard let capture, let engine else { return }
        let (id, continuation) = (capture.id, capture.continuation)
        capture.detach(from: engine)
        self.capture = nil
        do {
            guard AVCaptureDevice.default(for: .audio) != nil else { throw HearingError.microphoneMissing }
            self.capture = try Capture(id: id, engine: engine, continuation: continuation, afterDeviceChange: true)
            try engine.start()
        } catch {
            stop()
            continuation.finish(throwing: Self.named(error))
        }
    }

    private static func named(_ error: any Error) -> HearingError {
        (error as? HearingError) ?? .microphoneFailed(error.localizedDescription)
    }
}

/// One run of capture: the node that receives audio on the audio thread, the ring that carries
/// it off that thread, and the thread that resamples it into chunks.
private final class Capture: @unchecked Sendable {
    let id: UUID
    let continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation
    private let sink: AVAudioSinkNode
    private let ring: SlotRing
    private let drain: Drain

    init(
        id: UUID,
        engine: AVAudioEngine,
        continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation,
        afterDeviceChange: Bool
    ) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw HearingError.microphoneMissing }
        guard
            let mono = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false
            ),
            let chunkFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(AudioChunk.sampleRate), channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: mono, to: chunkFormat)
        else { throw HearingError.microphoneFailed("no conversion from \(format) to 16 kHz") }

        let ring = SlotRing()
        self.id = id
        self.continuation = continuation
        self.ring = ring
        drain = Drain(
            ring: ring, converter: converter, from: mono, to: chunkFormat, continuation: continuation,
            afterDeviceChange: afterDeviceChange
        )
        // The audio thread: no allocation, no locks. With voice processing the input has several
        // channels (4 for a stereo microphone on macOS 27.2) that all carry the same processed
        // voice, so the first is taken.
        sink = AVAudioSinkNode { timestamp, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
            guard let first = list.first, let samples = first.mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let stamp = timestamp.pointee
            let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            ring.write(samples, frames: Int(frames), hostTime: host, sampleRate: format.sampleRate)
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        engine.prepare()
        drain.start()
    }

    func detach(from engine: AVAudioEngine) {
        engine.detach(sink)
        drain.stop()
    }
}

/// Carries audio from the audio thread to the drain thread without a lock: one writer, one
/// reader, a fixed set of slots. A slot holds one hardware buffer and when it was captured.
final class SlotRing: @unchecked Sendable {
    static let slots = 64
    static let framesPerSlot = 4096

    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: slots * framesPerSlot)
    private let counts = UnsafeMutablePointer<Int>.allocate(capacity: slots)
    private let hostTimes = UnsafeMutablePointer<UInt64>.allocate(capacity: slots)
    /// Slots ever written and ever read. The writer only moves `written`, the reader only `read`.
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    /// Buffers thrown away because the reader fell a whole ring behind.
    let dropped = Atomic<Int>(0)
    let wake = DispatchSemaphore(value: 0)

    deinit {
        samples.deallocate()
        counts.deallocate()
        hostTimes.deallocate()
    }

    /// Called on the audio thread. `hostTime` is in `mach_absolute_time` ticks.
    func write(_ source: UnsafePointer<Float>, frames: Int, hostTime: UInt64, sampleRate: Double) {
        var offset = 0
        while offset < frames {
            let count = min(frames - offset, Self.framesPerSlot)
            let next = written.load(ordering: .relaxed)
            guard next - read.load(ordering: .acquiring) < Self.slots else {
                dropped.add(1, ordering: .relaxed)
                return
            }
            let slot = next % Self.slots
            (samples + slot * Self.framesPerSlot).update(from: source + offset, count: count)
            counts[slot] = count
            // A buffer longer than a slot is split; later parts were captured that much later.
            hostTimes[slot] = hostTime &+ Self.ticks(seconds: Double(offset) / sampleRate)
            written.store(next + 1, ordering: .releasing)
            offset += count
        }
        wake.signal()
    }

    /// Called on the drain thread. Hands over the oldest unread slot, or returns `false`.
    func read(_ body: (UnsafeBufferPointer<Float>, _ hostTime: UInt64) -> Void) -> Bool {
        let next = read.load(ordering: .relaxed)
        guard next < written.load(ordering: .acquiring) else { return false }
        let slot = next % Self.slots
        body(UnsafeBufferPointer(start: samples + slot * Self.framesPerSlot, count: counts[slot]), hostTimes[slot])
        read.store(next + 1, ordering: .releasing)
        return true
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func ticks(seconds: Double) -> UInt64 {
        UInt64(seconds * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer))
    }
}

/// The thread that takes hardware buffers out of the ring, resamples them to 16 kHz and hands
/// them on as chunks.
private final class Drain: @unchecked Sendable {
    private let ring: SlotRing
    private let converter: AVAudioConverter
    private let source: AVAudioPCMBuffer
    private let target: AVAudioPCMBuffer
    private let continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation
    private var afterDeviceChange: Bool
    private let stopped = Atomic<Bool>(false)

    init(
        ring: SlotRing,
        converter: AVAudioConverter,
        from: AVAudioFormat,
        to: AVAudioFormat,
        continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation,
        afterDeviceChange: Bool
    ) {
        self.ring = ring
        self.converter = converter
        self.continuation = continuation
        self.afterDeviceChange = afterDeviceChange
        source = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(SlotRing.framesPerSlot))!
        let ratio = to.sampleRate / from.sampleRate
        target = AVAudioPCMBuffer(
            pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(SlotRing.framesPerSlot) * ratio) + 64
        )!
    }

    func start() {
        let thread = Thread { [self] in
            while !stopped.load(ordering: .relaxed) {
                _ = ring.wake.wait(timeout: .now() + .milliseconds(200))
                while !stopped.load(ordering: .relaxed), ring.read(convert) {}
            }
        }
        thread.name = "flyhigh.hearing.drain"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        stopped.store(true, ordering: .relaxed)
        ring.wake.signal()
    }

    private func convert(_ samples: UnsafeBufferPointer<Float>, hostTime: UInt64) {
        guard let channel = source.floatChannelData, let base = samples.baseAddress else { return }
        channel[0].update(from: base, count: samples.count)
        source.frameLength = AVAudioFrameCount(samples.count)
        var given = false
        var failure: NSError?
        let status = converter.convert(to: target, error: &failure) { [source] _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return source
        }
        guard status != .error, target.frameLength > 0, let out = target.int16ChannelData else { return }
        let chunk = AudioChunk(
            samples: Array(UnsafeBufferPointer(start: out[0], count: Int(target.frameLength))),
            start: Instant(machAbsoluteTime: hostTime),
            afterDeviceChange: afterDeviceChange
        )
        afterDeviceChange = false
        continuation.yield(chunk)
    }
}
