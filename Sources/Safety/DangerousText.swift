/// Shell text FlyHigh never types into a terminal, even one the user allowed: the only place
/// these patterns are written.
///
/// The text is read the way a shell would split it, not run and not expanded. A command counts
/// only where a shell would run it: at the start of a line or after `;`, `&&`, `||`, `|`, `(`
/// or a backtick, after wrappers such as `env` or `xargs`, and after `sh -c`. Text built from
/// variables, encodings or aliases is not seen.
enum DangerousText {
    enum Danger: Sendable, Equatable {
        case deletes
        case formats
        case escalates
        case downloadsAndRuns

        var reason: String {
            switch self {
            case .deletes: "FlyHigh does not type commands that delete files for good."
            case .formats: "FlyHigh does not type commands that erase or format a disk."
            case .escalates: "FlyHigh does not type commands that ask for administrator rights."
            case .downloadsAndRuns: "FlyHigh does not type commands that download a program and run it."
            }
        }
    }

    // MARK: The patterns

    /// Deleting: `rm` with a recursive or force flag, `find … -delete`, and these.
    private static let deleters: Set<String> = ["srm", "shred"]
    /// Formatting: `diskutil` with one of these verbs (or any starting `erase`), `dd of=…`,
    /// and any `mkfs…` or `newfs…`.
    private static let diskutilVerbs: Set<String> = [
        "secureerase", "zerodisk", "randomdisk", "partitiondisk", "reformat", "deletecontainer", "deletevolume",
    ]
    /// Escalating: these, and AppleScript's `with administrator privileges`.
    private static let escalators: Set<String> = ["sudo", "su", "doas"]
    private static let administratorPhrase = "with administrator privileges"
    /// Download-and-run: one of the downloaders piped into, or substituted into, one of the runners.
    private static let downloaders: Set<String> = ["curl", "wget"]
    private static let runners: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish", "python", "python3", "perl", "ruby", "node", "osascript", "php",
        "eval", "source", ".",
    ]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    /// Words that only pass the command after them on.
    private static let wrappers: Set<String> = [
        "env", "command", "exec", "nohup", "time", "nice", "builtin", "xargs", "then", "do", "else", "!",
    ]

    // MARK: Reading

    static func danger(in text: String) -> Danger? {
        let lowered = text.lowercased()
        if lowered.contains(administratorPhrase) { return .escalates }

        let segments = Self.segments(of: lowered)
        var commands: [[Command]] = []
        commands.reserveCapacity(segments.count)
        for segment in segments {
            let found = Self.commands(in: segment.words[...])
            for command in found {
                if let danger = Self.danger(of: command) { return danger }
            }
            commands.append(found)
        }

        for (index, found) in commands.enumerated() where found.contains(where: { downloaders.contains($0.name) }) {
            let segment = segments[index]
            // Piped on: curl … | sh
            for later in (index + 1)..<segments.count where segments[later].pipeline == segment.pipeline {
                if commands[later].contains(where: { runners.contains($0.name) }) { return .downloadsAndRuns }
            }
            // Substituted in: bash -c "$(curl …)", sh <(curl …)
            var parent = segment.parent
            while let outer = parent {
                if commands[outer].contains(where: { runners.contains($0.name) }) { return .downloadsAndRuns }
                parent = segments[outer].parent
            }
        }
        return nil
    }

    private struct Command {
        let name: String
        let arguments: ArraySlice<String>
    }

    private static func danger(of command: Command) -> Danger? {
        let name = command.name
        if escalators.contains(name) { return .escalates }
        if deleters.contains(name) { return .deletes }
        switch name {
        case "rm":
            for argument in command.arguments where argument.hasPrefix("-") {
                if argument.hasPrefix("--") {
                    if argument == "--recursive" || argument == "--force" { return .deletes }
                } else if argument.contains("r") || argument.contains("f") {
                    return .deletes
                }
            }
        case "find":
            if command.arguments.contains("-delete") { return .deletes }
        case "diskutil":
            for argument in command.arguments where argument.hasPrefix("erase") || diskutilVerbs.contains(argument) {
                return .formats
            }
        case "dd":
            if command.arguments.contains(where: { $0.hasPrefix("of=") }) { return .formats }
        default:
            if name.hasPrefix("mkfs") || name.hasPrefix("newfs") { return .formats }
        }
        return nil
    }

    /// The command a run of words starts, and the one a shell's `-c` passes on, if any.
    private static func commands(in words: ArraySlice<String>) -> [Command] {
        var found: [Command] = []
        var rest = words
        while true {
            var afterWrapper = false
            while let word = rest.first {
                if wrappers.contains(basename(word)) {
                    afterWrapper = true
                } else if !(isAssignment(word) || (afterWrapper && word.hasPrefix("-"))) {
                    break
                }
                rest = rest.dropFirst()
            }
            guard let first = rest.first else { return found }
            let command = Command(name: basename(first), arguments: rest.dropFirst())
            found.append(command)
            guard shells.contains(command.name), let flag = command.arguments.firstIndex(of: "-c") else { return found }
            rest = command.arguments[(flag + 1)...]
        }
    }

    private static func basename(_ word: String) -> String {
        var name = word[...]
        if let slash = name.lastIndex(of: "/") { name = name[name.index(after: slash)...] }
        return String(name)
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private struct Segment {
        var words: [String] = []
        /// Segments joined by `|` share a number.
        var pipeline: Int
        /// The segment this one is substituted into or grouped in.
        var parent: Int?
    }

    private static func segments(of text: String) -> [Segment] {
        var segments = [Segment(pipeline: 0, parent: nil)]
        var current = 0
        var open: [Int] = []
        var pipelines = 1
        var word = ""
        var inBackticks = false

        func endWord() {
            guard !word.isEmpty else { return }
            segments[current].words.append(word)
            word = ""
        }
        func begin(pipeline: Int, parent: Int?) {
            segments.append(Segment(pipeline: pipeline, parent: parent))
            current = segments.count - 1
        }
        func newPipeline() -> Int {
            pipelines += 1
            return pipelines - 1
        }
        func descend() {
            open.append(current)
            begin(pipeline: newPipeline(), parent: current)
        }
        func ascend() {
            if let outer = open.popLast() { current = outer }
        }

        var previous: Character = " "
        for character in text {
            defer { previous = character }
            switch character {
            case " ", "\t", "'", "\"", "$", "<", ">", "\\":
                endWord()
            case "\n", "\r", ";":
                endWord()
                begin(pipeline: newPipeline(), parent: segments[current].parent)
            case "&":
                endWord()
                if previous != "&" && previous != "|" { begin(pipeline: newPipeline(), parent: segments[current].parent) }
            case "|":
                endWord()
                if previous == "|" {
                    // `||`: the segment `|` just began starts a new pipeline instead.
                    segments[current].pipeline = newPipeline()
                } else {
                    begin(pipeline: segments[current].pipeline, parent: segments[current].parent)
                }
            case "(", "{":
                endWord()
                descend()
            case ")", "}":
                endWord()
                ascend()
            case "`":
                endWord()
                if inBackticks { ascend() } else { descend() }
                inBackticks.toggle()
            default:
                word.append(character)
            }
        }
        endWord()
        return segments
    }
}
