import Foundation
import Model
import Testing

@Suite struct ModelInterfaceTests {
    private struct ScriptedEngine: ModelEngine {
        let lines: [String]
        func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
            AsyncThrowingStream { continuation in
                lines.forEach { continuation.yield(.commandLine($0)) }
                continuation.finish()
            }
        }
    }

    @Test func aReplyIsReadLineByLineThroughTheInterfaceAlone() async throws {
        let engine: any ModelEngine = ScriptedEngine(lines: ["move 10,20", "click"])
        var lines: [String] = []
        for try await case .commandLine(let line) in engine.respond(to: TurnInput(instruction: "press it")) {
            lines.append(line)
        }
        #expect(lines == ["move 10,20", "click"])
    }

    @Test func aSavedModelChoiceReadsBack() throws {
        // The stored names are a contract with settings already on disk.
        let saved = #"{"provider":"google","model":"gemini-live-duplex","engine":"alwaysListening"}"#
        let choice = try JSONDecoder().decode(ModelChoice.self, from: Data(saved.utf8))
        #expect(choice == ModelChoice(provider: "google", model: "gemini-live-duplex", engine: .alwaysListening))
        #expect(EngineKind(rawValue: "turnBased") == .turnBased)
    }
}
