/// Why a line could not be read as a command.
public struct Rejection: Error, Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// The first word is not an action verb. Drawing lines land here; route them by
        /// `CommandParser.verb(of:)` first.
        case unknownVerb
        case missingArgument
        case extraArgument
        case badTarget
        case badNumber
        case badButton
        case badKey
        case badName
        case tooLong
    }

    public let kind: Kind
    /// The line as the model wrote it.
    public let line: String
    /// What the model should be told.
    public let message: String

    public init(kind: Kind, line: String, message: String) {
        self.kind = kind
        self.line = line
        self.message = message
    }
}

public enum ParsedLine: Sendable, Hashable {
    case command(Command)
    /// Nothing to run: an empty line, or a code fence.
    case blank
    case rejected(Rejection)
}

/// Reads one line of a model's reply as an action command.
///
/// The small slips models make are forgiven where the meaning is certain: a list bullet or
/// number in front, backticks around the line, a code fence, any letter case in verbs and names,
/// a space after the comma of a coordinate, a coordinate in brackets, a decimal coordinate.
/// Anything else is rejected with the form to use; nothing is guessed.
public enum CommandParser {
    /// The longest `text`, `say` or `done` argument, in characters.
    public static let longestText = 4000
    /// The longest `sleep` or `confirm`, in milliseconds.
    public static let longestPauseMilliseconds = 60_000.0

    public static func parse(_ line: String) -> ParsedLine {
        let cleaned = clean(line)
        guard !cleaned.isEmpty else { return .blank }
        let (word, rest) = split(cleaned)
        guard let verb = Command.Kind(rawValue: word.lowercased()) else {
            return .rejected(Rejection(
                kind: .unknownVerb, line: line,
                message: "Unknown command \"\(word)\". Start each line with one of: "
                    + Command.Kind.allCases.map(\.rawValue).joined(separator: ", ") + "."
            ))
        }
        do {
            return .command(try command(verb, rest))
        } catch {
            return .rejected(Rejection(kind: error.kind, line: line, message: error.message))
        }
    }

    /// The first word of a line, lower case, after the same clean-up `parse` does; `nil` for a
    /// blank line. For telling action lines from drawing lines before parsing either.
    public static func verb(of line: String) -> String? {
        let cleaned = clean(line)
        return cleaned.isEmpty ? nil : split(cleaned).word.lowercased()
    }

    /// The line without what a model may wrap around a command: indentation, a list bullet or
    /// number, surrounding backticks. A code fence cleans to nothing.
    public static func clean(_ line: String) -> Substring {
        var text = line[...]
        while text.last?.isNewline == true { text.removeLast() }
        text = text.drop(while: \.isWhitespace)
        if text.hasPrefix("```") { return "" }

        if let first = text.first, "-*•–".contains(first), text.dropFirst().first?.isWhitespace == true {
            text = text.dropFirst().drop(while: \.isWhitespace)
        } else {
            let digits = text.prefix(while: \.isWholeNumber)
            let after = text.dropFirst(digits.count)
            if !digits.isEmpty, let mark = after.first, mark == "." || mark == ")",
               after.dropFirst().first?.isWhitespace == true {
                text = after.dropFirst().drop(while: \.isWhitespace)
            }
        }

        if text.first == "`" {
            var end = text.endIndex
            while end > text.startIndex, text[text.index(before: end)].isWhitespace {
                end = text.index(before: end)
            }
            let trimmed = text[..<end]
            if trimmed.count >= 2, trimmed.last == "`" {
                text = trimmed.dropFirst().dropLast()
            }
        }
        return text
    }

    // MARK: - Verbs

    private struct Failure: Error {
        let kind: Rejection.Kind
        let message: String
    }

    private static func command(_ verb: Command.Kind, _ rest: Substring) throws(Failure) -> Command {
        // `text`, `say`, `done` and `open` take the rest of the line as it is.
        switch verb {
        case .text:
            guard !rest.isEmpty else { throw Failure(kind: .missingArgument, message: usage(verb)) }
            try checkLength(rest, verb)
            return .text(unescaped(rest))
        case .say:
            let text = trimmed(rest)
            guard !text.isEmpty else { throw Failure(kind: .missingArgument, message: usage(verb)) }
            try checkLength(text, verb)
            return .say(String(text))
        case .done:
            let summary = trimmed(rest)
            try checkLength(summary, verb)
            return .done(summary: summary.isEmpty ? nil : String(summary))
        case .open:
            let name = trimmed(rest)
            guard !name.isEmpty else { throw Failure(kind: .missingArgument, message: usage(verb)) }
            guard name.count <= 1024 else { throw Failure(kind: .tooLong, message: "The app name is too long.") }
            return .open(String(name))
        default:
            break
        }

        var arguments = words(rest)
        func next() -> Substring? { arguments.isEmpty ? nil : arguments.removeFirst() }
        func finish(_ command: Command) throws(Failure) -> Command {
            guard arguments.isEmpty else {
                throw Failure(kind: .extraArgument, message: "Too many arguments. " + usage(verb))
            }
            return command
        }
        func missing() -> Failure { Failure(kind: .missingArgument, message: usage(verb)) }

        switch verb {
        case .move:
            guard let where_ = next() else { throw missing() }
            let target = try target(where_, verb)
            var speed: Double?
            if let word = next() {
                guard let value = Double(word), value.isFinite, value >= 1 else {
                    throw Failure(
                        kind: .badNumber,
                        message: "Move speed must be finite and at least 1 desktop point per second."
                    )
                }
                speed = value
            }
            return try finish(.move(to: target, speed: speed))

        case .click:
            guard let where_ = next() else { throw missing() }
            let target = try target(where_, verb)
            var button = MouseButton.left
            var count = 1
            var sawButton = false
            var sawCount = false
            while let word = next() {
                if let number = Int(word) {
                    guard !sawCount, (1...3).contains(number) else {
                        throw Failure(kind: .badNumber, message: "The click count is 1, 2 or 3. " + usage(verb))
                    }
                    count = number
                    sawCount = true
                } else if let named = MouseButton(rawValue: word.lowercased()), !sawButton {
                    button = named
                    sawButton = true
                } else {
                    throw Failure(
                        kind: .badButton,
                        message: "Choose left, right, or middle for a mouse button. " + usage(verb)
                    )
                }
            }
            return .click(at: target, button: button, count: count)

        case .hold:
            guard let word = next() else { throw missing() }
            if word.lowercased() == "mouse" {
                var button = MouseButton.left
                if let name = next() {
                    guard let named = MouseButton(rawValue: name.lowercased()) else {
                        throw Failure(kind: .badButton, message: "Choose left, right, or middle for a mouse button.")
                    }
                    button = named
                }
                return try finish(.holdMouse(button))
            }
            guard let key = Key(name: word) else { throw unknownKey(word) }
            return try finish(.holdKey(key))

        case .release:
            guard arguments.isEmpty else {
                throw Failure(kind: .extraArgument, message: "release takes no arguments and clears all holds.")
            }
            return .release

        case .press:
            guard let word = next() else { throw missing() }
            return try finish(.press(try chord(word)))

        case .hotkey:
            guard let word = next() else { throw missing() }
            let name = word.lowercased()
            guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                throw Failure(kind: .badName, message: "A hotkey name has only letters, digits and underscores.")
            }
            return try finish(.hotkey(name))

        case .scroll:
            guard let word = next() else { throw missing() }
            let parts = word.split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let dy = wholeNumber(parts[0]),
                  let dx = parts.count == 2 ? wholeNumber(parts[1]) : 0 else {
                throw Failure(kind: .badNumber, message: usage(verb))
            }
            return try finish(.scroll(dy: dy, dx: dx))

        case .sleep:
            guard let word = next() else { return .sleep(milliseconds: nil) }
            return try finish(.sleep(milliseconds: try pause(word, allowZero: true)))

        case .wait:
            guard let word = next() else { throw missing() }
            guard let timestamp = Double(word), timestamp.isFinite, timestamp >= 0 else {
                throw Failure(kind: .badNumber, message: usage(verb))
            }
            return try finish(.wait(until: timestamp))

        case .confirm:
            guard let word = next() else { throw missing() }
            if word.lowercased() == "cancel" { return try finish(.confirmCancel) }
            let milliseconds = try pause(word, allowZero: false)
            guard let where_ = next() else { throw missing() }
            return try finish(.confirm(milliseconds: milliseconds, at: try target(where_, verb)))

        case .text, .say, .done, .open:
            fatalError("handled above")
        }
    }

    private static func usage(_ verb: Command.Kind) -> String {
        switch verb {
        case .move: "Use move X,Y [SPEED] or move #ID [SPEED]."
        case .click: "Use click X,Y [left|right|middle] [COUNT] or click #ID [left|right|middle] [COUNT]."
        case .hold: "Use hold KEY or hold mouse [left|right|middle]."
        case .release: "Use release with no arguments."
        case .press: "Use press KEY or press KEY+KEY, for example press cmd+shift+t."
        case .hotkey: "Use hotkey NAME, for example hotkey spotlight."
        case .text: "Use text followed by the literal text to type."
        case .scroll: "Use scroll DY or scroll DY,DX with integer pixels."
        case .sleep: "Use sleep or sleep MILLISECONDS."
        case .wait: "Use wait TIMESTAMP with one finite, nonnegative monotonic timestamp in seconds."
        case .confirm: "Use confirm MILLISECONDS X,Y with a positive duration, or confirm cancel."
        case .open: "Use open NAME with an app name, bundle identifier or path, or a link or a file's path."
        case .say: "Use say TEXT."
        case .done: "Use done or done SUMMARY."
        }
    }

    // MARK: - Arguments

    private static func target(_ word: Substring, _ verb: Command.Kind) throws(Failure) -> Target {
        if word.first == "#" {
            guard let number = UInt32(word.dropFirst()) else {
                throw Failure(kind: .badTarget, message: "An element is written #ID with the number from the live map.")
            }
            return .element(ElementID(rawValue: number))
        }
        var pair = word
        if pair.first == "(", pair.last == ")" { pair = pair.dropFirst().dropLast() }
        if pair.first == "+" || pair.first == "-" {
            throw Failure(
                kind: .badTarget,
                message: "Relative coordinates are not supported. Use absolute picture coordinates. " + usage(verb)
            )
        }
        let parts = pair.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = wholeNumber(parts[0]), let y = wholeNumber(parts[1]), x >= 0, y >= 0 else {
            throw Failure(
                kind: .badTarget,
                message: "Coordinates are two whole pixels of the picture, X,Y. " + usage(verb)
            )
        }
        return .pixel(PixelPoint(x: x, y: y))
    }

    /// A whole number, or a decimal rounded to one.
    private static func wholeNumber(_ text: Substring) -> Int? {
        if let whole = Int(text) { return whole }
        guard text.contains("."), let value = Double(text), value.isFinite, abs(value) < 1e9 else { return nil }
        return Int(value.rounded())
    }

    private static func pause(_ word: Substring, allowZero: Bool) throws(Failure) -> Double {
        guard let value = Double(word), value.isFinite, value >= 0, allowZero || value > 0 else {
            throw Failure(
                kind: .badNumber,
                message: "Duration must be a finite, \(allowZero ? "non-negative" : "positive") number of milliseconds."
            )
        }
        guard value <= longestPauseMilliseconds else {
            throw Failure(kind: .badNumber, message: "The duration is too long. The longest is 60000 milliseconds.")
        }
        return value
    }

    private static func chord(_ word: Substring) throws(Failure) -> KeyChord {
        var names = word.split(separator: "+", omittingEmptySubsequences: false)
        // A chord that ends in the plus key itself: "+" or "cmd++".
        if names.count >= 2, names[names.count - 1].isEmpty, names[names.count - 2].isEmpty {
            names.removeLast(2)
            names.append("+")
        }
        var chord = KeyChord()
        for name in names {
            guard let key = Key(name: name) else { throw unknownKey(name) }
            if key.isModifier {
                guard !chord.modifiers.contains(key) else {
                    throw Failure(kind: .badKey, message: "\(key.name) is named twice.")
                }
                chord.modifiers.append(key)
            } else {
                guard chord.key == nil else {
                    throw Failure(
                        kind: .badKey,
                        message: "A press is modifiers and one key. Send two press lines for two keys."
                    )
                }
                chord.key = key
            }
        }
        return chord
    }

    private static func unknownKey(_ name: Substring) -> Failure {
        Failure(
            kind: .badKey,
            message: "Unknown key \"\(name)\". Use a single character or a key name such as cmd, shift, option, "
                + "ctrl, enter, tab, space, escape, delete, left, f1. Use text for literal text."
        )
    }

    private static func checkLength(_ text: Substring, _ verb: Command.Kind) throws(Failure) {
        guard text.count <= longestText else {
            throw Failure(
                kind: .tooLong,
                message: "Oversized \(verb.rawValue) command. The longest is \(longestText) characters; split it."
            )
        }
    }

    /// `\n` is a line break and `\\` a backslash; any other backslash stands for itself.
    private static func unescaped(_ text: Substring) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var characters = text.makeIterator()
        while let character = characters.next() {
            guard character == "\\" else {
                result.append(character)
                continue
            }
            switch characters.next() {
            case "n": result.append("\n")
            case "\\": result.append("\\")
            case let other?:
                result.append("\\")
                result.append(other)
            case nil: result.append("\\")
            }
        }
        return result
    }

    // MARK: - Splitting

    /// The first word, and what follows its one separating space or tab.
    private static func split(_ text: Substring) -> (word: Substring, rest: Substring) {
        let word = text.prefix { !$0.isWhitespace }
        return (word, text.dropFirst(word.count).dropFirst())
    }

    private static func trimmed(_ text: Substring) -> Substring {
        var text = text.drop(while: \.isWhitespace)
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }

    /// Arguments separated by spaces, with the space a model may put after a coordinate's comma
    /// taken out first: `10, 20` is one argument.
    private static func words(_ text: Substring) -> [Substring] {
        var joined = ""
        var afterComma = false
        for character in text {
            if afterComma, character.isWhitespace { continue }
            afterComma = character == ","
            joined.append(character)
        }
        // The pieces must outlive `joined`, so they are copied.
        return joined.split(whereSeparator: \.isWhitespace).map { Substring(String($0)) }
    }
}
