import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
@testable import Loop
import Model
import Overlay
import Safety
import Testing

/// A sample in setup: a checkbox and a text area in a 400 by 200 point area at 100,100.
@MainActor final class FakeSample: PracticeSurface {
    var screenRect: CGRect? = CGRect(x: 100, y: 100, width: 400, height: 200)
    var ticked = false
    var draft = ""
    var hasKeyboard = false
    var clicks: [UInt32] = []
    var version: UInt64 = 1

    var elements: [PracticeElement] {
        [
            PracticeElement(id: 1, role: "checkbox", name: "Order prints", frame: CGRect(x: 120, y: 120, width: 200, height: 20)),
            PracticeElement(id: 3, role: "textarea", name: "Message to Mira", frame: CGRect(x: 120, y: 160, width: 300, height: 40),
                            isFocused: hasKeyboard)
        ]
    }

    /// Drawn at two pixels a point, as on a Retina display.
    func picture() -> CGImage? {
        let context = CGContext(
            data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
        return context?.makeImage()
    }

    func click(_ id: UInt32) {
        clicks.append(id)
        if id == 1 { ticked.toggle() }
        if id == 3 { hasKeyboard = true }
        version += 1
    }

    func type(_ text: String) -> Bool {
        guard hasKeyboard else { return false }
        draft += text
        version += 1
        return true
    }
}

/// The task loop with the practice's own eyes, hands and surroundings, and a scripted model.
@MainActor struct PracticeHarness {
    let sample = FakeSample()
    let engine: ScriptedEngine
    let hands: PracticeHands
    let loop: TaskLoop
    private let seen = StateLog()
    private let final = Latch()

    init(_ engine: ScriptedEngine) {
        self.engine = engine
        let hands = PracticeHands(
            surface: sample, sample: SeenApp(processIdentifier: 1, bundleIdentifier: "in.turtlebyte.flyhigh.practice", name: "Sample"),
            speed: .fast, pointer: CGPoint(x: 10, y: 10)
        )
        self.hands = hands
        loop = TaskLoop(parts: LoopParts(
            eyes: PracticeEyes(surface: sample), hands: hands,
            surroundings: PracticeSurroundings(hands: hands, base: ScriptedSurroundings()), showing: ScriptedShowing(),
            rules: { LocalRules(settings: SafetySettings()) },
            model: { LoopModel(engine: engine, settings: LoopSettings()) }
        ))
        let seen = seen, final = final, loop = loop
        Task {
            for await state in loop.states {
                seen.states.withLock { $0.append(state) }
                if state.isFinal { final.open() }
            }
        }
    }

    var states: [TaskState] { seen.states.withLock { $0 } }

    func run() async -> TaskState? {
        await loop.start("Mark “Order prints” complete")
        return await finished()
    }

    func finished() async -> TaskState? {
        await final.wait()
        return states.last
    }

    func reached(_ matches: @Sendable (TaskState) -> Bool) async throws {
        for _ in 0..<2000 where !states.contains(where: matches) {
            try await Task.sleep(for: .milliseconds(2))
        }
        let hit = states.contains(where: matches)
        #expect(hit)
    }

    /// What the model was told about each line of the reply before the last turn.
    var results: [String] {
        engine.turns.withLock { $0.last?.confirmed.map(\.result) ?? [] }
    }
}

@Suite @MainActor struct PracticeTests {
    @Test func theModelSeesTheSampleAloneAndItsTaskChangesIt() async throws {
        let harness = PracticeHarness(ScriptedEngine(lines: [["click #1", "done Marked it"]]))
        #expect(await harness.run() == .finished(summary: "Marked it"))
        #expect(harness.sample.ticked)
        #expect(harness.sample.clicks == [1])

        let turn = try #require(harness.engine.turns.withLock { $0.first })
        #expect(turn.frame?.pixelWidth == 800)
        #expect(turn.frame?.pixelHeight == 400)
        // The live map in the frame's pixels, written as Hands writes the real one.
        #expect(turn.liveMap == [
            "#1 checkbox \"Order prints\" 40,40,400,40",
            "#3 textarea \"Message to Mira\" 40,120,600,80"
        ])
    }

    @Test func aClickByPictureLandsOnTheElementThere() async throws {
        // 240,60 is the middle of the checkbox: 220,130 on screen.
        let harness = PracticeHarness(ScriptedEngine(lines: [["click 240,60"], ["done"]]))
        #expect(await harness.run() == .finished(summary: ""))
        #expect(harness.sample.clicks == [1])
        #expect(harness.results == ["ok"])
    }

    @Test(arguments: ["click 900,900", "open Terminal", "press cmd+q", "scroll 5", "hotkey spotlight", "click #7"])
    func nothingOutsideTheSampleIsTouched(line: String) async throws {
        let harness = PracticeHarness(ScriptedEngine(lines: [[line], ["done"]]))
        #expect(await harness.run() == .finished(summary: ""))
        #expect(harness.sample.clicks.isEmpty)
        #expect(!harness.sample.ticked)
        let result = try #require(harness.results.first)
        #expect(result.hasPrefix("failed"))
    }

    @Test func textGoesOnlyWhereTheSampleHasTheKeyboard() async throws {
        let harness = PracticeHarness(ScriptedEngine(lines: [
            ["text Thanks"], ["click #3", "text Thanks for reviewing the layouts, Mira!"], ["done"]
        ]))
        #expect(await harness.run() == .finished(summary: ""))
        #expect(harness.sample.draft == "Thanks for reviewing the layouts, Mira!")
        let told = harness.engine.turns.withLock { $0[1].confirmed.map(\.result) }
        #expect(told.first?.hasPrefix("failed (keyboardElsewhere)") == true)
    }

    @Test func flyHighsPointerGoesWhereTheClickLands() async throws {
        let harness = PracticeHarness(ScriptedEngine(lines: [["click #1", "done"]]))
        _ = await harness.run()
        var events: [String] = []
        for await event in harness.hands.pointer {
            switch event {
            case .sampledMove(let point): events.append("move \(Int(point.x)),\(Int(point.y))")
            case .pressed(let point): events.append("press \(Int(point.x)),\(Int(point.y))")
            case .released(let point): events.append("release \(Int(point.x)),\(Int(point.y))")
            default: events.append("other")
            }
            if events.count == 3 { break }
        }
        #expect(events == ["move 220,130", "press 220,130", "release 220,130"])
    }

    @Test func stoppingMidPracticeLeavesTheSampleAsItIs() async throws {
        let asked = Latch(), latch = Latch()
        let harness = PracticeHarness(ScriptedEngine([[.signal(asked), .hold(latch), .line("click #1")]]))
        await harness.loop.start("Mark “Order prints” complete")
        // The model is writing its reply.
        await asked.wait()
        await harness.loop.stop(.escapePressedTwice)
        latch.open()
        #expect(await harness.finished() == .stopped)
        #expect(harness.sample.clicks.isEmpty)
    }

    @Test func takingOverMidPracticeHoldsItUntilResumed() async throws {
        let asked = Latch(), latch = Latch()
        let harness = PracticeHarness(ScriptedEngine([[.signal(asked), .hold(latch), .line("click #1")], [.line("done")]]))
        await harness.loop.start("Mark “Order prints” complete")
        // The model is writing its reply when the user takes over.
        await asked.wait()
        await harness.loop.pause()
        try await harness.reached { $0 == .takenOver }
        latch.open()
        await harness.loop.resume()
        #expect(await harness.finished() == .finished(summary: ""))
        // The reply that was under way when the user took over was dropped, and the model was
        // asked again, told that the user had the Mac.
        #expect(harness.sample.clicks.isEmpty)
        let second = try #require(harness.engine.turns.withLock { $0.count == 2 ? $0[1] : nil })
        #expect(second.confirmed.contains { $0.result.contains("The user took over") })
    }
}
