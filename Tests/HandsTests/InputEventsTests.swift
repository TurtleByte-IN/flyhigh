import Carbon.HIToolbox
import Commands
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

    private func keyCode(_ event: CGEvent) -> Int {
        Int(event.getIntegerValueField(.keyboardEventKeycode))
    }

    private func isTagged(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == flyHighEventTag
    }

    @Test func typesEachCharacterAsAKeyDownAndUpCarryingIt() throws {
        let events = try InputEvents.typing("hé😀", layout: nil, source: nil)
        #expect(events.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        #expect(events.map(typedString) == ["h", "h", "é", "é", "😀", "😀"])
    }

    @Test func typesWithTheKeysOfTheLayoutAndFallsBackToTheCharacter() throws {
        let events = try InputEvents.typing("aB?é\n", layout: .us, source: nil)
        #expect(events.count == 10)
        #expect(events.map(keyCode) == [
            kVK_ANSI_A, kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_B, kVK_ANSI_Slash, kVK_ANSI_Slash, 0, 0, kVK_Return, kVK_Return,
        ])
        #expect(!events[0].flags.contains(.maskShift))
        #expect(events[2].flags.contains(.maskShift))
        #expect(events[4].flags.contains(.maskShift))
        // The US layout has no é: it goes as the character itself.
        #expect(typedString(events[6]) == "é")
    }

    @Test func clicksOnceWhereAsked() throws {
        let point = CGPoint(x: 120, y: 340)
        let events = try InputEvents.click(at: point, button: .left, source: nil)
        #expect(events.map(\.type) == [.leftMouseDown, .leftMouseUp])
        #expect(events.map(\.location) == [point, point])
        #expect(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1])
    }

    @Test func aDoubleClickCountsItsClicksUp() throws {
        let events = try InputEvents.click(at: .zero, button: .left, count: 2, source: nil)
        #expect(events.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        #expect(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
    }

    @Test func clicksWithTheButtonAsked() throws {
        #expect(try InputEvents.click(at: .zero, button: .right, source: nil).map(\.type) == [.rightMouseDown, .rightMouseUp])
        let middle = try InputEvents.click(at: .zero, button: .middle, source: nil)
        #expect(middle.map(\.type) == [.otherMouseDown, .otherMouseUp])
        #expect(middle[0].getIntegerValueField(.mouseEventButtonNumber) == 2)
    }

    @Test func movesWithoutPressingAndDragsWithAButtonHeld() throws {
        let move = try InputEvents.move(to: CGPoint(x: 5, y: 6), source: nil)
        #expect(move.map(\.type) == [.mouseMoved])
        #expect(move.first?.location == CGPoint(x: 5, y: 6))
        #expect(try InputEvents.move(to: .zero, dragging: .left, source: nil).map(\.type) == [.leftMouseDragged])
    }

    @Test func aChordPressesModifiersInOrderAndLetsGoInReverse() throws {
        let events = try InputEvents.chord(
            modifierStrokes: [KeyStroke(keyCode: UInt16(kVK_Command)), KeyStroke(keyCode: UInt16(kVK_Shift))],
            modifiers: [.command, .shift], key: KeyStroke(keyCode: UInt16(kVK_ANSI_T)), source: nil
        )
        #expect(events.map(keyCode) == [kVK_Command, kVK_Shift, kVK_ANSI_T, kVK_ANSI_T, kVK_Shift, kVK_Command])
        #expect(events[0].flags.contains(.maskCommand) && !events[0].flags.contains(.maskShift))
        #expect(events[2].flags.contains([.maskCommand, .maskShift]))
        #expect(events[4].flags.contains(.maskCommand) && !events[4].flags.contains(.maskShift))
        #expect(!events[5].flags.contains(.maskCommand))
    }

    @Test func scrollingDownTurnsTheWheelTheOtherWay() throws {
        let event = try InputEvents.scroll(down: 120, right: -30, source: nil)
        #expect(event.type == .scrollWheel)
        #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -120)
        #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 30)
    }

    @Test func everyEventCarriesFlyHighsTag() throws {
        var events = try InputEvents.typing("aé", layout: .us, source: nil)
        events += try InputEvents.click(at: .zero, button: .middle, count: 2, source: nil)
        events += try InputEvents.move(to: .zero, dragging: .right, source: nil)
        events += try InputEvents.chord(
            modifierStrokes: [KeyStroke(keyCode: UInt16(kVK_Option))], modifiers: [.option], key: nil, source: nil
        )
        events.append(try InputEvents.scroll(down: 1, right: 0, source: nil))
        #expect(flyHighEventTag == 0x464C5948)
        #expect(events.allSatisfy(isTagged))
    }
}

@Suite struct KeyboardLayoutTests {
    @Test func aShortcutLetterFallsBackToItsPlaceOnAUSKeyboard() {
        // A layout with no Latin letters at all.
        let layout = KeyboardLayout(identifier: "test", strokes: ["ф": KeyStroke(keyCode: 0)])
        #expect(layout.stroke(for: Key.character("c")) == KeyStroke(keyCode: UInt16(kVK_ANSI_C)))
        #expect(layout.stroke(for: Character("c")) == nil)
        #expect(layout.stroke(for: Key.function(5)) == KeyStroke(keyCode: UInt16(kVK_F5)))
        #expect(layout.stroke(for: Key.rightShift) == KeyStroke(keyCode: UInt16(kVK_RightShift)))
    }

    @Test @MainActor func readsTheLayoutInUse() {
        let layout = KeyboardLayout.current()
        #expect(layout.stroke(for: Character(" ")) == KeyStroke(keyCode: UInt16(kVK_Space)))
        #expect(layout.stroke(for: Character("\n")) == KeyStroke(keyCode: UInt16(kVK_Return)))
    }
}
