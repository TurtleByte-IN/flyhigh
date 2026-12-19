import Clocks
import Foundation
import Testing

@testable import Hearing

@Suite struct EndpointerTests {
    private func at(_ seconds: Double) -> Instant {
        Instant(nanoseconds: UInt64((seconds * 1000).rounded()) * 1_000_000)
    }

    /// Feeds 10 ms steps from `from` to `to` and returns the events they caused.
    private func hear(
        _ endpointer: inout Endpointer, loud: Bool, from: Double, to: Double
    ) -> [Endpointer.Event] {
        let steps = Int((from * 100).rounded())..<Int((to * 100).rounded())
        return steps.compactMap {
            endpointer.hear(loud: loud, from: at(Double($0) / 100), to: at(Double($0 + 1) / 100))
        }
    }

    @Test func speechBeginsWhereTheSoundBeganOnceItHasLasted() {
        var endpointer = Endpointer(pause: 0.6)
        #expect(hear(&endpointer, loud: true, from: 1, to: 1.05).isEmpty)
        #expect(hear(&endpointer, loud: true, from: 1.05, to: 1.3) == [.began(at(1))])
    }

    @Test func aShortSoundIsForgotten() {
        var endpointer = Endpointer(pause: 0.6)
        #expect(hear(&endpointer, loud: true, from: 1, to: 1.04).isEmpty)
        #expect(hear(&endpointer, loud: false, from: 1.04, to: 1.2).isEmpty)
        // Not added to the earlier click: this one starts the count again.
        #expect(hear(&endpointer, loud: true, from: 1.2, to: 1.24).isEmpty)
        #expect(endpointer.speechStart == nil)
    }

    @Test func thePauseEndsSpeechAtTheLastSound() {
        var endpointer = Endpointer(pause: 0.6)
        _ = hear(&endpointer, loud: true, from: 1, to: 2)
        #expect(hear(&endpointer, loud: false, from: 2, to: 2.59).isEmpty)
        #expect(hear(&endpointer, loud: true, from: 2.59, to: 3).isEmpty)
        #expect(hear(&endpointer, loud: false, from: 3, to: 4) == [.ended(at(3))])
        #expect(endpointer.speechStart == nil)
    }
}

@Suite struct LoudnessGateTests {
    private func chunk(amplitude: Int16) -> AudioChunk {
        AudioChunk(samples: (0..<160).map { $0 % 2 == 0 ? amplitude : -amplitude }, start: .now)
    }

    @Test func speechOverAQuietRoomIsLoud() {
        var gate = LoudnessGate()
        let loud = [30, 3000, 30].map { gate.isLoud(chunk(amplitude: $0)) }
        #expect(loud == [false, true, false])
    }

    @Test func aSteadyNoiseStopsCountingAfterAWhile() {
        var gate = LoudnessGate()
        _ = gate.isLoud(chunk(amplitude: 30))
        // A fan comes on, 26 dB above the room: loud at first, part of the room 3 s later.
        let atFirst = gate.isLoud(chunk(amplitude: 600))
        for _ in 0..<300 { _ = gate.isLoud(chunk(amplitude: 600)) }
        let later = gate.isLoud(chunk(amplitude: 600))
        let speechOverIt = gate.isLoud(chunk(amplitude: 6000))
        #expect([atFirst, later, speechOverIt] == [true, false, true])
    }
}

@Suite struct SilenceWatchTests {
    private func second(of sample: Int16) -> AudioChunk {
        AudioChunk(samples: [Int16](repeating: sample, count: AudioChunk.sampleRate), start: .now)
    }

    @Test func reportsOnceAfterThreeSecondsOfNothing() {
        var watch = SilenceWatch()
        #expect((0..<5).map { _ in watch.hear(second(of: 0)) } == [false, false, true, false, false])
    }

    @Test func aQuietRoomIsNotSilence() {
        var watch = SilenceWatch()
        #expect((0..<5).allSatisfy { _ in !watch.hear(second(of: 12)) })
    }

    @Test func reportsAgainAfterSoundCameBack() {
        var watch = SilenceWatch()
        for _ in 0..<3 { _ = watch.hear(second(of: 0)) }
        _ = watch.hear(second(of: 500))
        #expect((0..<3).map { _ in watch.hear(second(of: 0)) } == [false, false, true])
    }
}

@Suite struct HearingSettingsTests {
    private func emptyStore() -> UserDefaults {
        let name = "flyhigh.tests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return store
    }

    @Test func nothingStoredGivesTheDefaults() {
        #expect(HearingSettings.load(from: emptyStore()) == HearingSettings())
    }

    @Test func eachFieldIsStoredUnderTheModulesPrefix() {
        let store = emptyStore()
        var settings = HearingSettings()
        settings.mode = .pushToTalk
        settings.pauseSeconds = 0.9
        settings.carryOnSeconds = 3
        settings.language = "en-GB"
        settings.engine = .dictation
        settings.keepsMicrophoneOpen = false
        settings.save(to: store)

        #expect(store.string(forKey: "flyhigh.hearing.mode") == "pushToTalk")
        #expect(store.double(forKey: "flyhigh.hearing.pauseSeconds") == 0.9)
        #expect(store.string(forKey: "flyhigh.hearing.language") == "en-GB")
        #expect(HearingSettings.load(from: store) == settings)

        // Following the system language again removes the pin.
        settings.language = nil
        settings.save(to: store)
        #expect(store.object(forKey: "flyhigh.hearing.language") == nil)
        #expect(HearingSettings.load(from: store) == settings)
    }

    @Test func aFieldWrittenByHandIsRead() {
        let store = emptyStore()
        store.set(1.5, forKey: "flyhigh.hearing.pauseSeconds")
        var expected = HearingSettings()
        expected.pauseSeconds = 1.5
        #expect(HearingSettings.load(from: store) == expected)
    }

    @Test func thePauseInUseStaysWithinReason() {
        var settings = HearingSettings()
        settings.pauseSeconds = 0
        #expect(settings.pause == 0.2)
        settings.pauseSeconds = 60
        #expect(settings.pause == 5)
    }
}

@Suite struct SlotRingTests {
    @Test func buffersComeOutInOrderWithTheirTimes() {
        let ring = SlotRing()
        let samples = (0..<512).map(Float.init)
        ring.write(samples, frames: 512, hostTime: 100, sampleRate: 48_000)
        ring.write(samples.reversed(), frames: 512, hostTime: 200, sampleRate: 48_000)

        var seen: [(first: Float, count: Int, time: UInt64)] = []
        while ring.read({ seen.append(($0[0], $0.count, $1)) }) {}
        #expect(seen.map(\.first) == [0, 511])
        #expect(seen.map(\.count) == [512, 512])
        #expect(seen.map(\.time) == [100, 200])
    }

    @Test func aBufferLongerThanASlotIsSplitAndStampedLater() {
        let ring = SlotRing()
        let frames = SlotRing.framesPerSlot + 100
        ring.write([Float](repeating: 1, count: frames), frames: frames, hostTime: 1000, sampleRate: 48_000)

        var seen: [(count: Int, time: UInt64)] = []
        while ring.read({ seen.append(($0.count, $1)) }) {}
        #expect(seen.map(\.count) == [SlotRing.framesPerSlot, 100])
        #expect(seen[1].time == 1000 + SlotRing.ticks(seconds: Double(SlotRing.framesPerSlot) / 48_000))
    }

    @Test func aReaderThatFellBehindLosesTheNewestNotTheOldest() {
        let ring = SlotRing()
        for number in 0..<(SlotRing.slots + 5) {
            ring.write([Float(number)], frames: 1, hostTime: 0, sampleRate: 48_000)
        }
        var seen: [Float] = []
        while ring.read({ samples, _ in seen.append(samples[0]) }) {}
        #expect(seen == (0..<SlotRing.slots).map(Float.init))
        #expect(ring.dropped.load(ordering: .relaxed) == 5)
    }
}
