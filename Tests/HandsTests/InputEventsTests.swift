import CoreGraphics
import Testing

@testable import Hands

@Suite struct InputEventsTests {
    private func typedString(_ event: CGEvent) -> String {
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return String(utf16CodeUnits: units, count: length)
    }

    @Test func typesEachCharacterAsAKeyDownAndUpCarryingIt() throws {
        let events = try InputEvents.typing("hé😀", source: nil)
        #expect(events.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        #expect(events.map(typedString) == ["h", "h", "é", "é", "😀", "😀"])
    }

    @Test func clicksOnceWhereAsked() throws {
        let point = CGPoint(x: 120, y: 340)
        let events = try InputEvents.click(at: point, button: .left, source: nil)
        #expect(events.map(\.type) == [.leftMouseDown, .leftMouseUp])
        #expect(events.map(\.location) == [point, point])
        #expect(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1])
    }

    @Test func rightClicksWithTheRightButton() throws {
        let events = try InputEvents.click(at: .zero, button: .right, source: nil)
        #expect(events.map(\.type) == [.rightMouseDown, .rightMouseUp])
    }

    @Test func movesWithoutPressing() throws {
        let events = try InputEvents.move(to: CGPoint(x: 5, y: 6), source: nil)
        #expect(events.map(\.type) == [.mouseMoved])
        #expect(events.first?.location == CGPoint(x: 5, y: 6))
    }
}
