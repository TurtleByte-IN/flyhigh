import Foundation
import Testing

@testable import VirtualMacKeys

@Suite struct RFBTests {
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    // Expected values made with `openssl enc -des-ecb` on a key whose bytes had their bits reversed.
    @Test func answersAChallengeWithTheBitReversedPasswordAsTheKey() {
        let challenge = Data(0..<16)
        #expect(hex(RFB.response(toChallenge: challenge, password: "password")) == "b866924125c8eebb9debc1db61c538e2")
    }

    @Test func usesOnlyTheFirstEightBytesOfAPasswordAndPadsAShortOne() {
        let challenge = Data(0..<16)
        #expect(
            RFB.response(toChallenge: challenge, password: "password-and-more")
                == RFB.response(toChallenge: challenge, password: "password")
        )
        #expect(hex(RFB.response(toChallenge: challenge, password: "ab")) == "fe01155de95da3e28adf6cc730f06f08")
    }

    @Test func encodesAKeyGoingDownAndUp() {
        #expect(hex(RFB.keyEvent(keysym: 0xFFE3, down: true)) == "040100000000ffe3")
        #expect(hex(RFB.keyEvent(keysym: 0x20, down: false)) == "0400000000000020")
    }

    @Test func readsAChordAsModifiersThenOneKey() throws {
        #expect(try Chord("ctrl+space").keysyms == [0xFFE3, 0x20])
        #expect(try Chord("Cmd+Shift+a").keysyms == [0xFFE9, 0xFFE1, 0x61])
        #expect(try Chord("return").keysyms == [0xFF0D])
        #expect(try Chord("f5").keysyms == [0xFFC2])
        #expect(try Chord("f").keysyms == [0x66])
    }

    @Test func refusesWhatItCannotPress() {
        #expect(throws: Chord.ParseError.self) { try Chord("hyper+space") }
        #expect(throws: Chord.ParseError.self) { try Chord("ctrl+") }
        #expect(throws: Chord.ParseError.self) { try Chord("ctrl+pageup") }
        #expect(throws: Chord.ParseError.self) { try Chord("f13") }
    }
}
