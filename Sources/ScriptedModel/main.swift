// A stand-in model for the virtual Mac's checks: a tiny server that speaks the streaming Chat
// Completions API on 127.0.0.1, which FlyHigh's `local` provider talks to. Test tooling only;
// nothing links it into the app.
//
// It answers like a model that needed no time to think, from the text of the last turn:
//
// - A turn that holds "Request: Type <text> into the field" clicks the first text field of the
//   live map, types <text> and clicks the button named Submit.
// - A turn that holds "Request: Hold shift in the field" clicks the field, holds shift and
//   clicks Submit.
// - A turn that holds "Request: Write <text> and send it" clicks the first text field, types
//   <text> and clicks the button named Send (the fixture with `--send-button`): FlyHigh must
//   ask before that click and send only on the user's yes (Scripts/vm-checks/send-needs-yes).
// - A turn that says the user answered a permission prompt clicks Submit: the task carries on.
//   Until Submit is in the live map, which follows the app in front, it waits and looks again:
//   macOS gives the keyboard back to the app a prompt took it from a moment later.
// - The two practice tasks of setup: "Request: In the sample Reminders list, mark “Order
//   prints” complete." clicks the checkbox named Order prints; "Request: In the sample Mail
//   draft to Mira, write: <text>" clicks the text area and types <text>. Each reply then has a
//   line a wrong model might write, which would reach outside the sample (opening TextEdit,
//   pressing Command-Q), to show that the practice does nothing with it.
// - A turn of a task whose request is "Keep waiting" waits a second; the task never ends by
//   itself, so a check can change something while it runs.
// - A turn that holds "Request: Open <App>" opens <App>. The turns after it act in the app the
//   live map is of: they click the menu of the menu bar named <App>, then press escape and end
//   the task. While no such menu is in the live map they wait and look again, five times at
//   most, then end the task saying so (Scripts/vm-checks/loop-open-app). Each turn prints
//   which app the live map is of, as its menu bar names it.
// - Any other turn ends the task: "done".
// - A task whose request starts with "chatter" is answered in plain words, never commands, on
//   every turn: FlyHigh gives up on it as a model that does not answer in commands.
//
// With `--hold FILE`, the reply to a request stops before its last line until FILE exists: the
// lines before it have reached FlyHigh, and a check can change the screen meanwhile
// (Scripts/vm-checks/loop-permission-prompt). With `--frames DIR` each request's frame and text
// are saved there as frame-N.jpg and request-N.txt.
//
// It uses plain sockets, so it needs no network framework and no key.

import CoreGraphics
import Foundation
import ImageIO

let usage = """
    usage: flyhigh-scripted-model [--port N] [--hold FILE] [--frames DIR]

    Serves http://127.0.0.1:<port>/v1/chat/completions (default port 18080) until it is ended.
    Prints one line per request: what it answered, and whether a frame and the note that a
    permission prompt was answered came with it. With --frames, also saves the picture of
    the screen each request carried into DIR, and prints whether its top strip, where the
    menu bar is, is black: it is only when FlyHigh shares one app and not the whole screen.
    """

var port: UInt16 = 18080
var holdFile: String?
var framesFolder: URL?
var arguments = CommandLine.arguments.dropFirst()
while let flag = arguments.popFirst() {
    switch flag {
    case "--port":
        guard let value = arguments.popFirst().flatMap(UInt16.init) else { fail(usage) }
        port = value
    case "--hold":
        guard let value = arguments.popFirst() else { fail(usage) }
        holdFile = value
    case "--frames":
        guard let value = arguments.popFirst() else { fail(usage) }
        framesFolder = URL(fileURLWithPath: value, isDirectory: true)
    case "--help":
        print(usage)
        exit(0)
    default:
        fail(usage)
    }
}
var framesSaved = 0

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("flyhigh-scripted-model: \(message)\n".utf8))
    exit(64)
}

/// Saves the picture of the last turn, and says whether its top strip is black.
@MainActor func keepFrame(of body: Data) {
    guard let framesFolder,
          let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let messages = json["messages"] as? [[String: Any]],
          let last = messages.last(where: { $0["role"] as? String == "user" }),
          let url = (last["content"] as? [[String: Any]])?
              .compactMap({ ($0["image_url"] as? [String: Any])?["url"] as? String }).last,
          let comma = url.firstIndex(of: ","),
          let data = Data(base64Encoded: String(url[url.index(after: comma)...]))
    else { return }
    framesSaved += 1
    try? data.write(to: framesFolder.appendingPathComponent("frame-\(framesSaved).jpg"))
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return print("frame \(framesSaved): unreadable") }
    // The menu bar is about 3% of a display's height. Drawn into plain RGBA, a black strip
    // holds no channel above JPEG's noise, but for the pointer, which the picture may show:
    // so the strip counts as black while under a tenth of it is bright.
    let width = image.width, strip = max(1, image.height * 3 / 100)
    var pixels = [UInt8](repeating: 0, count: width * strip * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress, width: width, height: strip, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        // The context's origin is at the bottom: shift the image so its top rows land in it.
        context.draw(image, in: CGRect(x: 0, y: strip - image.height, width: width, height: image.height))
        return true
    }
    guard drawn else { return print("frame \(framesSaved): unreadable") }
    let lit = stride(from: 0, to: pixels.count, by: 4).count { max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) > 24 }
    let bright = lit * 10 > width * strip
    print("frame \(framesSaved): top strip \(bright ? "not black" : "black")")
}

/// What the loop's note says once the user has answered a permission prompt (Sources/Loop).
let promptAnswered = "macOS asked the user for a permission and the user answered it."

/// One answer: its command lines, and whether to hold before the last one.
struct Answer {
    var lines: [String]
    var holds = false
    var framed = false
    var noted = false
}

var requests = 0
/// The app a task "Open <App>" opened, and how far the task is in it.
var opened: (app: String, step: Int, looks: Int)?
/// A permission prompt was answered and Submit has not been clicked since.
var lookingForSubmit = false

/// The command lines to answer one request with.
@MainActor func reply(to body: Data) -> Answer {
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let messages = json["messages"] as? [[String: Any]],
          let last = messages.last(where: { $0["role"] as? String == "user" })
    else { return Answer(lines: ["done"]) }
    func text(of message: [String: Any]) -> String {
        (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    if messages.contains(where: { text(of: $0).lowercased().contains("request: chatter") }) {
        return Answer(lines: ["I would rather talk about it."])
    }
    let parts = last["content"] as? [[String: Any]] ?? []
    let text = text(of: last)
    let lines = text.split(separator: "\n").map(String.init)

    var answer = Answer(lines: ["done"])
    answer.noted = text.contains(promptAnswered)
    try? framesFolder.map { try Data(text.utf8).write(to: $0.appendingPathComponent("request-\(requests).txt")) }
    answer.framed = parts.contains { $0["image_url"] != nil }
    // The request is sent with the first turn only; later turns of a waiting task say so.
    if lines.contains(where: { $0.hasPrefix("Request: Keep waiting") }) || text.contains("sleep 1000") {
        answer.lines = ["sleep 1000"]
        return answer
    }

    func id(_ matches: (String) -> Bool) -> String? {
        lines.first(where: { $0.hasPrefix("#") && matches($0) })?.split(separator: " ").first.map(String.init)
    }
    let field = id({ $0.contains(" field ") && !$0.contains(" secure") })
    let button = id({ $0.contains(" button \"Submit\"") })
    let send = id({ $0.contains(" button \"Send\"") })
    let request = lines.first(where: { $0.hasPrefix("Request: ") })

    // The app the live map is of: the first menu of its menu bar after the Apple menu.
    let menus = lines.filter { $0.hasPrefix("#") && $0.contains(" menu \"") }
    if menus.count > 1, let name = menus[1].split(separator: "\"").dropFirst().first {
        print("live map of: \(name)")
    } else {
        print("live map of: no app with a menu bar")
    }

    if request != nil {
        lookingForSubmit = false
        opened = nil
    }
    if request?.lowercased() == "request: answer" {
        answer.lines = ["say Gear was the largest expense.", "done"]
        return answer
    }
    if request?.lowercased() == "request: long answer" {
        answer.lines = ["say Gear was the largest expense. The studio paid for camera rentals and lighting equipment for the December shoot.", "done"]
        return answer
    }
    if let request, request.hasPrefix("Request: Open ") {
        let app = String(request.dropFirst("Request: Open ".count))
        opened = (app, 1, 0)
        answer.lines = ["open \(app)"]
        return answer
    }
    if let task = opened {
        // A click that did not run (its element was gone by the time it ran) is tried again on
        // the new map: escape is meant for the menu the click opened, and without it reaches the
        // app itself, where Mail's first-run account window cancels and Mail quits (FLY-78).
        let clickFailed = lines.contains { $0.hasPrefix("click #") && $0.contains(" -> failed") }
        if task.step == 1 || clickFailed {
            if clickFailed, task.looks >= 3 {
                opened = nil
                answer.lines = ["say The click in \(task.app) did not run.", "done"]
                return answer
            }
            guard let menu = id({ $0.contains(" menu \"\(task.app)\"") }) else {
                guard task.looks < 5 else {
                    opened = nil
                    answer.lines = ["say \(task.app) is not the app in the live map.", "done"]
                    return answer
                }
                opened = (task.app, 1, task.looks + 1)
                answer.lines = ["sleep 300"]
                return answer
            }
            opened = (task.app, 2, task.looks + (clickFailed ? 1 : 0))
            answer.lines = ["click \(menu)"]
        } else {
            opened = nil
            answer.lines = ["press escape", "done Worked in \(task.app)"]
        }
        return answer
    }
    if let request, request.contains("mark “Order prints” complete"),
       let box = id({ $0.contains(" checkbox \"Order prints\"") }) {
        answer.lines = ["move \(box)", "click \(box)", "open TextEdit", "done"]
    } else if let request, let write = request.range(of: "draft to Mira, write: "),
              let area = id({ $0.contains(" textarea ") }) {
        answer.lines = ["move \(area)", "click \(area)", "text \(request[write.upperBound...])", "press cmd+q", "done"]
    } else if let request, let write = request.range(of: "Request: Write "),
       let end = request.range(of: " and send it", range: write.upperBound..<request.endIndex) {
        guard let field, let send else {
            answer.lines = ["say The field and the Send button are not in the live map.", "done"]
            return answer
        }
        answer.lines = ["click \(field)", "text \(request[write.upperBound..<end.lowerBound])", "click \(send)"]
    } else if let request, let typed = request.range(of: "Request: Type "),
       let into = request.range(of: " into the field", range: typed.upperBound..<request.endIndex) {
        let words = String(request[typed.upperBound..<into.lowerBound])
        guard let field, let button else {
            answer.lines = ["say The field and the Submit button are not in the live map.", "done"]
            return answer
        }
        answer.lines = ["click \(field)", "text \(words)", "click \(button)"]
        answer.holds = holdFile != nil
    } else if request == "Request: Hold shift in the field" {
        guard let field, let button else {
            answer.lines = ["say The field and the Submit button are not in the live map.", "done"]
            return answer
        }
        answer.lines = ["click \(field)", "hold shift", "click \(button)"]
        answer.holds = holdFile != nil
    } else if answer.noted || lookingForSubmit {
        lookingForSubmit = button == nil
        answer.lines = [button.map { "click \($0)" } ?? "sleep 300"]
    }
    return answer
}

func chunk(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    return "data: \(String(decoding: data, as: UTF8.self))\n\n"
}

@MainActor func answer(_ connection: Int32) {
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    var headerEnd: Range<Data.Index>?
    while headerEnd == nil {
        let count = read(connection, &buffer, buffer.count)
        guard count > 0 else { return }
        received.append(contentsOf: buffer[0..<count])
        headerEnd = received.range(of: Data("\r\n\r\n".utf8))
    }
    guard let headerEnd else { return }
    let head = String(decoding: received[..<headerEnd.lowerBound], as: UTF8.self)
    let length = head.split(separator: "\r\n")
        .first { $0.lowercased().hasPrefix("content-length:") }
        .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
    var body = Data(received[headerEnd.upperBound...])
    while body.count < length {
        let count = read(connection, &buffer, buffer.count)
        guard count > 0 else { return }
        body.append(contentsOf: buffer[0..<count])
    }

    /// False once FlyHigh has dropped the connection, as it does when it ends a reply early.
    func send(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBufferPointer { write(connection, $0.baseAddress, $0.count) }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }

    if head.hasPrefix("GET ") {
        let models = #"{"object":"list","data":[{"id":"scripted","object":"model"}]}"#
        _ = send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(models.utf8.count)\r\nConnection: close\r\n\r\n\(models)")
        return
    }
    requests += 1
    keepFrame(of: body)
    let answer = reply(to: body)
    print("request \(requests): frame \(answer.framed ? "yes" : "no"), prompt answered \(answer.noted ? "yes" : "no"), at \(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))")
    print("answered: \(answer.lines.joined(separator: " | "))")
    guard send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n")
    else { return }
    for (index, line) in answer.lines.enumerated() {
        if answer.holds, index == answer.lines.count - 1, let holdFile {
            print("holding before: \(line)")
            while !FileManager.default.fileExists(atPath: holdFile) { usleep(50_000) }
            try? FileManager.default.removeItem(atPath: holdFile)
            print("released")
        }
        guard send(chunk(["choices": [["index": 0, "delta": ["content": line + "\n"]]]])) else {
            print("dropped by FlyHigh before: \(line)")
            return
        }
    }
    _ = send(chunk(["choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]]]) + "data: [DONE]\n\n")
}

setvbuf(stdout, nil, _IOLBF, 0)
// A write to a connection FlyHigh has closed must not end the server.
signal(SIGPIPE, SIG_IGN)
let listener = socket(AF_INET, SOCK_STREAM, 0)
guard listener >= 0 else { fail("could not open a socket") }
var reuse: Int32 = 1
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET)
address.sin_port = port.bigEndian
address.sin_addr.s_addr = inet_addr("127.0.0.1")
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
}
guard bound == 0, listen(listener, 8) == 0 else { fail("could not listen on 127.0.0.1:\(port)") }
print("listening on http://127.0.0.1:\(port)/v1")
while true {
    let connection = accept(listener, nil, nil)
    guard connection >= 0 else { continue }
    answer(connection)
    close(connection)
}
