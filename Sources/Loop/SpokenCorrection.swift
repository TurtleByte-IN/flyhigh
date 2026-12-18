import Safety

/// Tells a correction of the running task from a new command, for what the user says while a
/// task runs. A correction starts with the word for "no" ("No, open Mail instead"); anything
/// else is a new command and waits its turn. When in doubt, it is a new command: a command
/// queued by mistake runs after the task, where a correction taken by mistake would change it.
///
/// The words other than English are Apple's own translations of the button title "No", read on
/// 18 December 2026 from AppKit's `Localizable.loctable` in macOS 27.2, one per language macOS
/// is translated into. In the languages Hearing transcribes and macOS is not translated into
/// (Bengali, Gujarati, Kannada, Kashmiri, Maithili, Malayalam, Marathi, Nepali, Odia, Punjabi,
/// Tamil, Telugu, Urdu) only English "no" counts.
enum SpokenCorrection {
    /// Languages written with spaces: the first word.
    static let openings: Set<String> = Set([
        "no",  // en, es, it, ca
        "لا",  // ar
        "ne",  // cs, hr, sl
        "nej",  // da, sv
        "nein",  // de
        "όχι",  // el
        "ei",  // fi
        "non",  // fr
        "לא",  // he
        "नहीं",  // hi
        "nem",  // hu
        "tidak",  // id, ms
        "nee",  // nl
        "nei",  // nb
        "nie",  // pl, sk
        "não",  // pt
        "nu",  // ro
        "нет",  // ru
        "hayır",  // tr
        "ні",  // uk
        "không",  // vi
    ].flatMap { SpokenStop.said(in: $0) })

    /// Languages written without spaces: the start of what was said.
    static let unspacedOpenings = [
        "いいえ",  // ja
        "아니요",  // ko
        "否",  // zh-Hans, zh-Hant
        "ไม่",  // th
    ]

    /// Whether what was said corrects the running task.
    static func corrects(_ text: String) -> Bool {
        if let first = SpokenStop.said(in: text).first, openings.contains(first) { return true }
        let trimmed = text.drop { !$0.isLetter }
        return unspacedOpenings.contains { trimmed.hasPrefix($0) }
    }
}
