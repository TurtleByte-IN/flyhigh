import Foundation

/// The spoken word that stops everything: "stop", heard anywhere in what the user says while a
/// task runs, whatever else is said around it, in English and in each language macOS is
/// translated into.
///
/// The words other than English are Apple's own translations of the button title "Stop", read
/// on 18 December 2026 from the `.loctable` files of macOS 27.2: 72 tables hold an English
/// "Stop" (Control Center, Music, AppKit's key names, Shortcuts' actions and others), and every
/// translation that at least 12 of them use is here. The English word counts in every language,
/// as it is said in many. Norwegian "avslutt" (11 tables) is left out: it also means "quit",
/// and "quit the app" is a task, not a stop.
///
/// Hearing transcribes more languages than macOS is translated into. For Bengali, Gujarati,
/// Kannada, Kashmiri, Maithili, Malayalam, Marathi, Nepali, Odia, Punjabi, Tamil, Telugu and
/// Urdu only "stop" written in Latin letters is heard; nobody checked a translation for them.
public enum SpokenStop {
    /// Languages written with spaces between words: matched as whole words.
    public static let words: Set<String> = Set([
        "stop",  // en, da, nl, pl
        "إيقاف",  // ar
        "atura",  // ca
        "zastavit",  // cs
        "stoppen", "stopp",  // de; stopp also nb
        "διακοπή",  // el
        "detener",  // es
        "lopeta",  // fi
        "arrêter",  // fr
        "עצירה",  // he
        "रोकें", "रुकें",  // hi
        "zaustavi",  // hr
        "leállítás",  // hu
        "hentikan", "berhenti",  // id
        "interrompi",  // it
        "henti",  // ms
        "zatrzymaj",  // pl
        "parar",  // pt
        "opriți", "oprire",  // ro
        "остановить", "стоп",  // ru; стоп also uk
        "zastaviť",  // sk
        "ustavi",  // sl
        "stoppa",  // sv
        "durdur",  // tr
        "зупинити",  // uk
        "dừng",  // vi
    ].map(fold))

    /// Languages written without spaces, or whose words take endings without one: matched
    /// anywhere in what was said.
    public static let unspacedWords: [String] = [
        "停止", "中止",  // ja; 停止 also zh-Hans, zh-Hant, yue
        "หยุด",  // th
        "중단",  // ko
    ]

    /// Whether the text holds the word on its own, not inside another word ("stopwatch").
    /// Case, accents and punctuation do not matter.
    public static func matches(_ text: String) -> Bool {
        said(in: text).contains { words.contains($0) } || unspacedWords.contains { text.contains($0) }
    }

    /// Whether the word is all there is: "Stop." said with no task to stop.
    public static func isOnly(_ text: String) -> Bool {
        let heard = said(in: text)
        guard !heard.isEmpty else { return false }
        return heard.allSatisfy { words.contains($0) } || unspacedWords.contains(heard.joined())
    }

    /// The words of what was said, folded, in order.
    public static func said(in text: String) -> [String] {
        fold(text).split(whereSeparator: { !$0.isLetter && !$0.isMark }).map(String.init)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// What was said after `earlier`, when the text carries an earlier request on: the words
    /// the user added after a pause. The whole text when it does not start with `earlier`.
    public static func added(to earlier: String, in text: String) -> String {
        text.hasPrefix(earlier) ? String(text.dropFirst(earlier.count)) : text
    }
}

extension Character {
    /// A combining mark, such as the vowel signs of Devanagari, which belong inside a word.
    fileprivate var isMark: Bool {
        unicodeScalars.allSatisfy { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }
    }
}
