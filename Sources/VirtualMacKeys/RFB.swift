import CommonCrypto
import Foundation

/// The few messages of the RFB (VNC) protocol needed to press keys and click: RFC 6143, sections
/// 7.1 to 7.3 (handshake), 7.2.2 (VNC authentication), 7.5.4 (KeyEvent) and 7.5.5 (PointerEvent).
enum RFB {
    static let version = Data("RFB 003.008\n".utf8)

    enum Security: UInt8 {
        case none = 1
        case vncAuthentication = 2
    }

    /// The answer to a VNC authentication challenge: the 16 bytes encrypted with DES, whose key is
    /// the password's first 8 bytes, zero padded, each with its bits in reverse order.
    static func response(toChallenge challenge: Data, password: String) -> Data {
        precondition(challenge.count == 16, "an RFB challenge is 16 bytes")
        var key = Array(password.utf8.prefix(kCCKeySizeDES))
        key += [UInt8](repeating: 0, count: kCCKeySizeDES - key.count)
        key = key.map(\.bitsReversed)

        var output = [UInt8](repeating: 0, count: challenge.count + kCCBlockSizeDES)
        var moved = 0
        let status = challenge.withUnsafeBytes { input in
            CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                key, key.count, nil, input.baseAddress, challenge.count, &output, output.count, &moved
            )
        }
        precondition(status == kCCSuccess && moved == challenge.count, "DES cannot fail on whole blocks")
        return Data(output.prefix(moved))
    }

    /// A key going down or up. `keysym` is an X11 key symbol.
    static func keyEvent(keysym: UInt32, down: Bool) -> Data {
        var message = Data([4, down ? 1 : 0, 0, 0])
        withUnsafeBytes(of: keysym.bigEndian) { message.append(contentsOf: $0) }
        return message
    }

    /// The pointer at a pixel of the display, with the left button down or up.
    static func pointerEvent(x: UInt16, y: UInt16, buttonDown: Bool) -> Data {
        var message = Data([5, buttonDown ? 1 : 0])
        withUnsafeBytes(of: x.bigEndian) { message.append(contentsOf: $0) }
        withUnsafeBytes(of: y.bigEndian) { message.append(contentsOf: $0) }
        return message
    }
}

private extension UInt8 {
    var bitsReversed: UInt8 {
        var value = self
        var reversed: UInt8 = 0
        for _ in 0..<8 {
            reversed = (reversed << 1) | (value & 1)
            value >>= 1
        }
        return reversed
    }
}

/// Keys held together, such as `ctrl+space`: modifiers first, one key last.
struct Chord: Equatable {
    /// X11 key symbols, in the order they go down. They come up in reverse.
    let keysyms: [UInt32]

    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    // Virtualization's VNC server takes the left Alt key symbol for Command: that is how the
    // images' own build presses Command+Space and Command+Q
    // (https://github.com/cirruslabs/macos-image-templates, templates/vanilla-tahoe.pkr.hcl).
    private static let modifiers: [String: UInt32] = [
        "ctrl": 0xFFE3, "control": 0xFFE3,
        "shift": 0xFFE1,
        "cmd": 0xFFE9, "command": 0xFFE9,
    ]

    private static let named: [String: UInt32] = [
        "space": 0x20, "return": 0xFF0D, "enter": 0xFF0D, "tab": 0xFF09, "escape": 0xFF1B, "esc": 0xFF1B,
        "delete": 0xFF08, "left": 0xFF51, "up": 0xFF52, "right": 0xFF53, "down": 0xFF54,
    ]

    init(_ text: String) throws(ParseError) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, !last.isEmpty else {
            throw ParseError(description: "\"\(text)\" names no key")
        }
        var keysyms: [UInt32] = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifiers[part] else {
                throw ParseError(description: "\"\(part)\" in \"\(text)\" is not a modifier: use ctrl, shift or cmd")
            }
            keysyms.append(modifier)
        }
        if let key = Self.named[last] {
            keysyms.append(key)
        } else if last.count == 1, let scalar = last.unicodeScalars.first, scalar.isASCII, scalar.value > 0x20 {
            // A printable ASCII character is its own key symbol.
            keysyms.append(scalar.value)
        } else if last.hasPrefix("f"), let number = UInt32(last.dropFirst()), (1...12).contains(number) {
            keysyms.append(0xFFBD + number)
        } else {
            throw ParseError(description: "\"\(last)\" in \"\(text)\" is not a key this tool knows")
        }
        self.keysyms = keysyms
    }
}
