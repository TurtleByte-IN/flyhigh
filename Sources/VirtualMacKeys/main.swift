// Presses keys on a virtual Mac's own keyboard, from the Mac that runs it. Test tooling only.
//
// Keys an app posts from inside a Mac do not fire other apps' global shortcuts (AGENTS.md,
// "What we learnt"). A virtual Mac's keyboard is a device of the virtual machine, so a key
// pressed on it arrives the way a key on a real keyboard does. Virtualization's VNC server, which
// `tart run --vnc-experimental` starts on a local port, is the way to press one without a window.
//
// It speaks to 127.0.0.1 only and never touches this Mac's own keyboard, pointer or front app.

import Foundation

let usage = """
    usage: flyhigh-vm-keys <vnc url> <step>...

    Takes each step, one after another, on the keyboard and pointer of the virtual Mac whose VNC
    server is at <vnc url> (vnc://:<password>@127.0.0.1:<port>, as `tart run --vnc-experimental`
    prints it). A step is a chord or a click.
    A chord is modifiers and one key joined by +: ctrl+space, cmd+q, shift+a, return, f5.
    Modifiers: ctrl, shift, cmd. Keys: a printable ASCII character, space, return, tab, escape,
    delete, left, right, up, down, f1 to f12.
    A click is click@X,Y, the place as fractions of the display's width and height, from its
    top left (click@0.5,0.5 is its middle): the pointer moves there, then the left button goes
    down and up there.
    """

enum Step {
    case chord(Chord)
    case click(x: Double, y: Double)

    init(_ text: String) throws(Chord.ParseError) {
        guard text.hasPrefix("click@") else {
            self = .chord(try Chord(text))
            return
        }
        let parts = text.dropFirst("click@".count).split(separator: ",")
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]),
              (0...1).contains(x), (0...1).contains(y) else {
            throw Chord.ParseError(description: "\"\(text)\" is not click@X,Y with X and Y from 0 to 1")
        }
        self = .click(x: x, y: y)
    }
}

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("flyhigh-vm-keys: \(message)\n".utf8))
    exit(code)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") {
    print(usage)
    exit(0)
}
guard arguments.count >= 2 else { fail(usage, code: 64) }
guard let url = URLComponents(string: arguments[0]), url.scheme == "vnc", url.host == "127.0.0.1",
    let port = url.port.flatMap(UInt16.init(exactly:))
else { fail("\"\(arguments[0])\" is not a vnc://…@127.0.0.1:<port> address", code: 64) }

do {
    let steps = try arguments.dropFirst().map { text throws(Chord.ParseError) in try Step(text) }

    let connection = try Connection(port: port)
    let greeting = try connection.receive(RFB.version.count)
    guard greeting.starts(with: Data("RFB ".utf8)) else { throw KeysError("that port is not a VNC server") }
    try connection.send(RFB.version)

    let offered = try connection.receive(Int(try connection.receive(1)[0]))
    if offered.isEmpty {
        let reason = try connection.receive(Int(try connection.receiveUInt32()))
        throw KeysError("the VNC server refused: \(String(decoding: reason, as: UTF8.self))")
    }
    if offered.contains(RFB.Security.vncAuthentication.rawValue) {
        try connection.send(Data([RFB.Security.vncAuthentication.rawValue]))
        let challenge = try connection.receive(16)
        try connection.send(RFB.response(toChallenge: challenge, password: url.password ?? ""))
    } else if offered.contains(RFB.Security.none.rawValue) {
        try connection.send(Data([RFB.Security.none.rawValue]))
    } else {
        throw KeysError("the VNC server offers no sign-in this tool knows (types \(Array(offered)))")
    }
    guard try connection.receiveUInt32() == 0 else { throw KeysError("the VNC server rejected the password") }

    // ClientInit: share the display. ServerInit: its size and pixel format (20 bytes), then its name.
    try connection.send(Data([1]))
    let display = Array(try connection.receive(20))
    let width = Double(UInt16(display[0]) << 8 | UInt16(display[1]))
    let height = Double(UInt16(display[2]) << 8 | UInt16(display[3]))
    _ = try connection.receive(Int(try connection.receiveUInt32()))

    for step in steps {
        switch step {
        case .chord(let chord):
            for keysym in chord.keysyms {
                try connection.send(RFB.keyEvent(keysym: keysym, down: true))
                usleep(40_000)
            }
            for keysym in chord.keysyms.reversed() {
                try connection.send(RFB.keyEvent(keysym: keysym, down: false))
                usleep(40_000)
            }
        case .click(let fractionX, let fractionY):
            let x = UInt16(min(width - 1, (fractionX * width).rounded(.down)))
            let y = UInt16(min(height - 1, (fractionY * height).rounded(.down)))
            // Move first, as a hand does: a menu highlights the item under the pointer on moving.
            try connection.send(RFB.pointerEvent(x: x, y: y, buttonDown: false))
            usleep(100_000)
            try connection.send(RFB.pointerEvent(x: x, y: y, buttonDown: true))
            usleep(60_000)
            try connection.send(RFB.pointerEvent(x: x, y: y, buttonDown: false))
            usleep(40_000)
        }
    }
    // Let the server hand the last key to the virtual keyboard before the connection goes away.
    usleep(200_000)
} catch let error as Chord.ParseError {
    fail(error.description, code: 64)
} catch {
    fail("\(error)", code: 1)
}
