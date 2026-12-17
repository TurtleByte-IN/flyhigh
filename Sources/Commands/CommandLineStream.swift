/// Cuts a model's streaming reply into lines and reads each as soon as it is complete, so a
/// command can run while the rest of the reply is still arriving.
public struct CommandLineStream: Sendable {
    public struct Line: Sendable, Hashable {
        /// The line as the model wrote it, without its line break.
        public let text: String
        public let parsed: ParsedLine
    }

    private var pending = ""

    public init() {}

    /// Takes the next piece of the reply and returns the lines it completed. Blank lines and
    /// code fences are left out.
    public mutating func push(_ chunk: String) -> [Line] {
        var lines: [Line] = []
        for character in chunk {
            // "\r\n" is one Character in Swift, so it is caught here too.
            if character.isNewline {
                take(into: &lines)
            } else {
                pending.append(character)
            }
        }
        return lines
    }

    /// The reply ended: returns its last line, when it had no line break.
    public mutating func finish() -> [Line] {
        var lines: [Line] = []
        take(into: &lines)
        return lines
    }

    private mutating func take(into lines: inout [Line]) {
        let parsed = CommandParser.parse(pending)
        if parsed != .blank {
            lines.append(Line(text: pending, parsed: parsed))
        }
        pending = ""
    }
}
