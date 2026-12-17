import CoreGraphics
import FixtureWire
import Foundation
import Testing

@Suite struct WindowOnScreenWaitTests {
    @Test @MainActor func returnsOnlyOnceTheWindowIsListed() async throws {
        var asked = 0
        try await WindowOnScreen.wait(timeout: .seconds(5), every: .milliseconds(1)) {
            asked += 1
            return asked == 4
        }
        #expect(asked == 4)
    }

    @Test @MainActor func givesUpWithAMessageWhenTheWindowNeverAppears() async {
        var asked = 0
        let timeout = Duration.milliseconds(30)
        let error = await #expect(throws: WindowOnScreen.TimedOut.self) {
            try await WindowOnScreen.wait(timeout: timeout, every: .milliseconds(1)) {
                asked += 1
                return false
            }
        }
        #expect(asked > 1)
        #expect(error?.timeout == timeout)
        #expect(error?.description.contains("within 0.03 seconds") == true)
    }
}

/// Starts the real fixture behind every other window, where it takes no keyboard focus, and
/// posts no input. Needs a window server session, so it skips itself where there is none.
@Suite struct FixtureReadyTests {
    static var hasWindowServerSession: Bool { CGSessionCopyCurrentDictionary() != nil }

    @Test(.enabled(if: hasWindowServerSession), .timeLimit(.minutes(1)))
    func reportsReadyOnlyOnceTheWindowServerListsItsWindow() async throws {
        let fixture = Process()
        let output = Pipe()
        fixture.executableURL = try #require(Self.builtProduct(named: "flyhigh-fixture"))
        // The window comes late, as from a slow window server: `ready` printed when the app
        // has launched, instead of when the window is on screen, is then always too early.
        fixture.arguments = ["--behind", "--show-late", "300"]
        fixture.standardOutput = output
        try fixture.run()
        defer { fixture.terminate() }

        var listedAtReady: Bool?
        for try await line in output.fileHandleForReading.bytes.lines {
            guard case .ready = try JSONDecoder().decode(FixtureEvent.self, from: Data(line.utf8)) else { continue }
            listedAtReady = !WindowOnScreen.windowNumbers(ownedBy: fixture.processIdentifier).isEmpty
            break
        }
        #expect(listedAtReady == true)
    }

    /// An executable the package built, found by walking up from this test binary to the
    /// folder that holds it.
    static func builtProduct(named name: String) -> URL? {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let path = info.dli_fname else { return nil }
        var folder = URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent()
        while folder.path != "/" {
            let candidate = folder.appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            folder.deleteLastPathComponent()
        }
        return nil
    }
}
