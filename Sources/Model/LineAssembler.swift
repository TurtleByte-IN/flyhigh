/// Turns streamed text into command lines. A line is handed out the moment its line break
/// arrives, never earlier and never twice.
struct LineAssembler {
    private var pending = ""

    /// Adds streamed text and returns the lines it completed.
    mutating func add(_ text: String) -> [String] {
        guard text.utf8.contains(UInt8(ascii: "\n")) else {
            pending += text
            return []
        }
        var lines: [String] = []
        var rest = Substring(text)
        while let lineBreak = rest.utf8.firstIndex(of: UInt8(ascii: "\n")) {
            pending += rest[..<lineBreak]
            if let line = Self.command(pending) { lines.append(line) }
            pending = ""
            rest = rest[rest.utf8.index(after: lineBreak)...]
        }
        pending += rest
        return lines
    }

    /// The unfinished last line, when the reply ended without a line break.
    mutating func finish() -> String? {
        defer { pending = "" }
        return Self.command(pending)
    }

    /// Forgets text that never became a line, before a request is sent again.
    mutating func reset() {
        pending = ""
    }

    /// A line with its carriage return removed, or `nil` for a blank line. The text is otherwise
    /// untouched: `text` types the rest of its line literally, spaces included.
    private static func command(_ line: String) -> String? {
        var line = line
        if line.utf8.last == UInt8(ascii: "\r") { line.removeLast() }
        return line.utf8.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }) ? nil : line
    }
}
