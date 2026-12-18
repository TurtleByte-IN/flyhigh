import Foundation

/// The spoken word that stops everything: "stop", heard anywhere in what the user says while a
/// task runs, whatever else is said around it.
///
/// Only the English word is listened for. It is understood in many languages as it is, and
/// FlyHigh has no translation of it that somebody checked: adding one is a line here, with
/// where it comes from.
public enum SpokenStop {
    public static let words: Set<String> = ["stop"]

    /// Whether the text holds the word on its own, not inside another word ("stopwatch").
    /// Case, accents and punctuation do not matter.
    public static func matches(_ text: String) -> Bool {
        said(in: text).contains { words.contains($0) }
    }

    /// Whether the word is all there is: "Stop." said with no task to stop.
    public static func isOnly(_ text: String) -> Bool {
        let heard = said(in: text)
        return !heard.isEmpty && heard.allSatisfy { words.contains($0) }
    }

    private static func said(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    /// What was said after `earlier`, when the text carries an earlier request on: the words
    /// the user added after a pause. The whole text when it does not start with `earlier`.
    public static func added(to earlier: String, in text: String) -> String {
        text.hasPrefix(earlier) ? String(text.dropFirst(earlier.count)) : text
    }
}
