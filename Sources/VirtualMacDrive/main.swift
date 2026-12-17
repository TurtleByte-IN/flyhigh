// `flyhigh-vm-drive`: what the virtual Mac's checks use to work an app the way FlyHigh's loop
// will: it maps an app with `Hands.LiveMap`, asks `Safety.LocalRules` about each command line,
// and carries the lines out with `Hands.CommandRunner`. Test tooling only.
//
// It posts real input, so it runs only inside the virtual Mac (`make vm-test`, AGENTS.md,
// "Checks that really click and type").

import Clocks
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
    usage: flyhigh-vm-drive <command> [options]

      reply [--app <bundle id|name|front>] [--as-person] [--takeover] [--allow-part <id>]
            [--settle <ms>] <line>...
          Runs command lines of the grammar as one reply against an app, as FlyHigh's loop will:
          each line is judged by Safety first, and a refused line is not run and fails the
          reply. Prints what happened as JSON. --as-person runs refused lines all the same, as
          a person at the Mac could, and still records the verdict. In a line, {role:name}
          becomes the #ID of that element of the app's live map, {@role:name} the pixel at its
          middle, {opens:part} and {@opens:part} the element that opens that part of the app,
          and {@pt:X,Y} the pixel of a screen point. The role * matches every role. A line
          that is the word then starts the next turn: the lines after it are run as a new reply, against
          the map as the same live map shows it then (a menu the last turn opened is in it).

      map [--app <bundle id|name|front>]
          Prints the app's live map and the part of it that is showing, as JSON.

      hotkey-listen [--seconds <n>]
          Registers Control+Option+Command+Shift+F12 as a global shortcut and prints "fired"
          each time the system delivers it.

      icons --app <FlyHigh.app> --out <directory>
          Writes the app's icon, as Finder draws it, at each size, and says how each differs
          from the icon of an app that has none. Prints JSON.
    """

struct DriveError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Command-line options: `--name value` pairs, flags, and what is left.
struct Arguments {
    private(set) var values: [String: [String]] = [:]
    private(set) var flags: Set<String> = []
    private(set) var rest: [String] = []

    init(_ arguments: [String], flags known: Set<String>) throws {
        var list = arguments[...]
        while let argument = list.popFirst() {
            if argument == "--" {
                rest += list
                break
            } else if known.contains(argument) {
                flags.insert(argument)
            } else if argument.hasPrefix("--"), rest.isEmpty {
                guard let value = list.popFirst() else { throw DriveError("\(argument) needs a value") }
                values[argument, default: []].append(value)
            } else {
                rest.append(argument)
            }
        }
    }

    func value(_ name: String) -> String? { values[name]?.last }
}

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.isEmpty ? "--help" : arguments.removeFirst()
do {
    switch command {
    case "reply": try await Drive.reply(arguments)
    case "map": try await Drive.map(arguments)
    case "pointer": Drive.pointer()
    // The uptime clock in seconds, as the grammar's `wait` takes it.
    case "uptime": print(Double(Instant.now.nanoseconds) / 1e9)
    case "hotkey-listen": try HotKeyListener.run(arguments)
    case "icons": try Icons.run(arguments)
    case "--help", "-h", "help": print(usage)
    default:
        FileHandle.standardError.write(Data("flyhigh-vm-drive: unknown command \(command)\n\n\(usage)\n".utf8))
        exit(64)
    }
} catch {
    FileHandle.standardError.write(Data("flyhigh-vm-drive: \(error)\n".utf8))
    exit(2)
}
