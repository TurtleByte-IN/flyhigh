// A stand-in model for the virtual Mac's checks: a tiny server that speaks the streaming Chat
// Completions API on 127.0.0.1, which FlyHigh's `local` provider talks to. Test tooling only;
// nothing links it into the app.
//
// It answers like a model that needed no time to think, from the text of the last turn:
//
// - A turn that holds "Request: Type <text> into the field" clicks the first text field of the
//   live map, types <text> and clicks the button named Submit.
// - Any other turn ends the task: "done".
// - A task whose request starts with "chatter" is answered in plain words, never commands, on
//   every turn: FlyHigh gives up on it as a model that does not answer in commands.
//
// It uses plain sockets, so it needs no network framework and no key.

import CoreGraphics
import Foundation
import ImageIO

let usage = """
    usage: flyhigh-scripted-model [--port N] [--frames DIR]

    Serves http://127.0.0.1:<port>/v1/chat/completions (default port 18080) until it is ended.
    Prints one line per request: what it answered. With --frames, also saves the picture of
    the screen each request carried into DIR, and prints whether its top strip, where the
    menu bar is, is black: it is only when FlyHigh shares one app and not the whole screen.
    """

var port: UInt16 = 18080
var framesFolder: URL?
var arguments = CommandLine.arguments.dropFirst()
while let flag = arguments.popFirst() {
    switch flag {
    case "--port":
        guard let value = arguments.popFirst().flatMap(UInt16.init) else { fail(usage) }
        port = value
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

/// The command lines to answer one request with.
func reply(to body: Data) -> [String] {
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let messages = json["messages"] as? [[String: Any]],
          let last = messages.last(where: { $0["role"] as? String == "user" })
    else { return ["done"] }
    func words(of message: [String: Any]) -> String {
        (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    if messages.contains(where: { words(of: $0).lowercased().contains("request: chatter") }) {
        return ["I would rather talk about it."]
    }
    let text = words(of: last)
    let lines = text.split(separator: "\n").map(String.init)

    guard let request = lines.first(where: { $0.hasPrefix("Request: ") }),
          let typed = request.range(of: "Request: Type "),
          let into = request.range(of: " into the field", range: typed.upperBound..<request.endIndex)
    else { return ["done"] }
    let words = String(request[typed.upperBound..<into.lowerBound])

    func id(_ matches: (String) -> Bool) -> String? {
        lines.first(where: { $0.hasPrefix("#") && matches($0) })?.split(separator: " ").first.map(String.init)
    }
    guard let field = id({ $0.contains(" field ") && !$0.contains(" secure") }),
          let button = id({ $0.contains(" button \"Submit\"") })
    else { return ["say The field and the Submit button are not in the live map.", "done"] }
    return ["click \(field)", "text \(words)", "click \(button)"]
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

    var response: String
    if head.hasPrefix("GET ") {
        let models = #"{"object":"list","data":[{"id":"scripted","object":"model"}]}"#
        response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(models.utf8.count)\r\nConnection: close\r\n\r\n\(models)"
    } else {
        keepFrame(of: body)
        let lines = reply(to: body)
        print("answered: \(lines.joined(separator: " | "))")
        response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        for line in lines {
            response += chunk(["choices": [["index": 0, "delta": ["content": line + "\n"]]]])
        }
        response += chunk(["choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]]])
        response += "data: [DONE]\n\n"
    }
    let bytes = Array(response.utf8)
    var sent = 0
    while sent < bytes.count {
        let count = bytes[sent...].withUnsafeBufferPointer { write(connection, $0.baseAddress, $0.count) }
        guard count > 0 else { return }
        sent += count
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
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
