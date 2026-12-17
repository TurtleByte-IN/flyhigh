import Foundation

/// How names, roles and keys are compared: the same folding on both sides, always.
enum Wording {
    /// Lowercased, without accents, full-width forms narrowed.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Whether UTF-8 text holds a word of lowercase ASCII, whatever the case of the text. For
    /// links and paths, which are ASCII; it copies nothing, so long typed text costs little.
    static func holds(_ text: UnsafeBufferPointer<UInt8>, lowercaseASCII word: String) -> Bool {
        let word = word.utf8
        guard let first = word.first, text.count >= word.count else { return false }
        let lowered = { (byte: UInt8) in byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
        for start in 0...(text.count - word.count) where lowered(text[start]) == first {
            var index = start
            if word.allSatisfy({ byte in
                defer { index += 1 }
                return lowered(text[index]) == byte
            }) { return true }
        }
        return false
    }

    /// The words of a folded text: runs of letters and digits.
    static func words(_ folded: String) -> [String] {
        folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// A role without its `AX` prefix, spaces or case: `AXTextField`, `text field` → `textfield`.
    static func role(_ role: String) -> String {
        var name = role.lowercased()
        name.removeAll { $0 == " " || $0 == "_" || $0 == "-" }
        if name.hasPrefix("ax") { name.removeFirst(2) }
        return name
    }

    /// Roles whose name is a label or the text in them, not what activating them does.
    static let textEntryRoles: Set<String> = ["textfield", "textarea", "securetextfield", "searchfield", "combobox"]

    /// A control's name longer than this is a paragraph, not a button.
    static let longestControlName = 60

    /// The name of an app as an action gives it, which may be a name, a path or an identifier:
    /// `/System/Applications/Utilities/Terminal.app` → `terminal`.
    static func appName(_ name: String) -> String {
        var last = name[...]
        while last.hasSuffix("/") { last = last.dropLast() }
        if let slash = last.lastIndex(of: "/") { last = last[last.index(after: slash)...] }
        var folded = Self.folded(String(last))
        if folded.hasSuffix(".app") { folded.removeLast(4) }
        return folded
    }
}

/// A control's name, prepared once for matching.
struct ControlName {
    let folded: String
    let words: [String]
    let hasNonASCII: Bool

    /// `nil` for a name too long to be a control's.
    init?(_ name: String) {
        guard name.utf8.count <= Wording.longestControlName * 4, name.count <= Wording.longestControlName else {
            return nil
        }
        folded = Wording.folded(name)
        words = Wording.words(folded)
        hasNonASCII = !folded.utf8.allSatisfy { $0 < 0x80 }
    }
}

/// Words and phrases that name one kind of action, in several languages.
struct PhraseSet: Sendable {
    /// First word → the phrases that start with it, each as its words.
    private let byFirstWord: [String: [[String]]]
    /// Phrases of languages written without spaces, matched anywhere in the name.
    private let unspaced: [String]

    /// - Parameters:
    ///   - spaced: phrases matched as whole words, in order, anywhere in the name.
    ///   - unspaced: phrases matched as a run of characters anywhere in the name.
    init(spaced: [String], unspaced: [String]) {
        var table: [String: [[String]]] = [:]
        for phrase in spaced {
            let words = Wording.words(Wording.folded(phrase))
            guard let first = words.first else { continue }
            table[first, default: []].append(words)
        }
        byFirstWord = table
        self.unspaced = unspaced.map(Wording.folded)
    }

    func matches(_ name: ControlName) -> Bool {
        for (index, word) in name.words.enumerated() {
            guard let phrases = byFirstWord[word] else { continue }
            for phrase in phrases where name.words[index...].starts(with: phrase) { return true }
        }
        if name.hasNonASCII {
            for phrase in unspaced where name.folded.contains(phrase) { return true }
        }
        return false
    }
}

/// Key names of the command grammar, made comparable.
enum Keys {
    private static let aliases: [String: String] = [
        "right_cmd": "cmd", "right_shift": "shift", "right_option": "option", "right_ctrl": "ctrl",
        "command": "cmd", "control": "ctrl", "alt": "option", "opt": "option",
        "return": "enter", "esc": "escape", "backspace": "delete",
    ]

    /// The chord as a set: lowercased, a right-hand modifier counted as its left-hand twin.
    static func chord(_ keys: [String]) -> Set<String> {
        var chord = Set<String>()
        for key in keys {
            let name = key.lowercased()
            chord.insert(aliases[name] ?? name)
        }
        return chord
    }
}
