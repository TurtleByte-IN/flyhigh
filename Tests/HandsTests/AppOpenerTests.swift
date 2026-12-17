import Foundation
import Testing

@testable import Hands

/// What `open` is given is read as an app, or as a link or a file to open (FLY-39). Nothing is
/// opened here.
@Suite struct AppOpenerTests {
    @Test func namesIdentifiersAndAppPathsAreApps() {
        for name in ["Safari", "System Settings", "com.apple.TextEdit", "/Applications/Safari.app", "~/Applications/Tool.app"] {
            #expect(AppOpener.target(name) == .app(name))
        }
        #expect(AppOpener.target("file:///Applications/Safari.app") == .app("/Applications/Safari.app"))
    }

    @Test func linksAndOtherPathsAreDocuments() {
        for link in [
            "https://example.com/a?b=c", "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            "mailto:someone@example.com", "file:///tmp/notes.txt",
        ] {
            #expect(AppOpener.target(link) == .document(URL(string: link)!))
        }
        #expect(AppOpener.target("/tmp/notes.txt") == .document(URL(fileURLWithPath: "/tmp/notes.txt")))
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("notes.txt")
        #expect(AppOpener.target("~/notes.txt") == .document(URL(fileURLWithPath: home.path)))
    }

    @MainActor
    @Test func theAppThatWouldOpenALinkIsNamedWithoutOpeningIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("flyhigh-open-\(UUID()).txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(AppOpener.application(opening: file.path)?.bundleIdentifier != nil)
        #expect(AppOpener.application(opening: "no-such-scheme-4711:x") == nil)
        #expect(AppOpener.application(opening: "No Such App 4711") == nil)
    }
}
