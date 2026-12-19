import Foundation

/// The user's spoken yes or no, while FlyHigh waits for one: a safety pause before a step, or
/// the question before sending a message. Yes goes ahead; no declines (the step is skipped,
/// the draft stays unsent). One list for both, and for the loop's corrections ("No, …").
///
/// The words are Apple's own translations of the button titles "Yes", "OK" and "No", read on
/// 18 December 2026 from AppKit's `Localizable.loctable` in macOS 27.2, one per language macOS
/// is translated into; and in every language the English words below, as for "stop"
/// (`SpokenStop`). In the languages Hearing transcribes and macOS is not translated into
/// (Bengali, Gujarati, Kannada, Kashmiri, Maithili, Malayalam, Marathi, Nepali, Odia, Punjabi,
/// Tamil, Telugu, Urdu) only the English words count. Case, accents and punctuation do not
/// matter, and a word counts only on its own, not inside another ("nobody", "sender").
public enum SpokenAnswer: Sendable, Equatable {
    case yes
    case no

    /// Languages written with spaces.
    public static let yesWords: Set<String> = Set([
        "yes", "yeah", "yep", "yup", "send", "sure", "okay", "ok", "confirm",  // en, and every language
        "نعم", "موافق",  // ar
        "sí", "d’acord", "aceptar",  // ca, es
        "ano",  // cs
        "ja",  // da, de, nl, nb, sv
        "ναι",  // el
        "kyllä",  // fi
        "oui",  // fr
        "כן", "אישור",  // he
        "हाँ", "ठीक",  // hi
        "da",  // hr, ro, sl ("U redu" and "V redu", OK, are left out: their one-letter words answer nothing alone)
        "igen",  // hu
        "ya", "oke",  // id, ms
        "sì",  // it
        "tak",  // pl, uk
        "sim",  // pt
        "да", "ок",  // ru
        "áno", "potvrdiť",  // sk
        "evet", "tamam",  // tr
        "так",  // uk
        "có",  // vi
    ].flatMap { SpokenStop.said(in: $0) })

    public static let noWords: Set<String> = Set([
        "no", "nope", "cancel", "don", "dont", "not", "wait",  // en, and every language; "don" is "don't" cut at its apostrophe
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

    /// Languages written without spaces: matched at the start of what was said.
    public static let yesUnspaced: Set<String> = ["はい", "예", "확인", "ใช่", "ตกลง", "是", "好"]
    public static let noUnspaced: Set<String> = ["いいえ", "아니요", "아니오", "ไม่", "否", "不"]

    /// The answer the text gives while one is waited for, or `nil`: any answer word counts, and
    /// a no wins over a yes in the same words ("yes, wait" is a no), so nothing goes ahead on a
    /// doubtful answer.
    public static func answer(in text: String) -> SpokenAnswer? {
        let words = SpokenStop.said(in: text)
        let start = String(text.drop { !$0.isLetter })
        if words.contains(where: noWords.contains) || noUnspaced.contains(where: start.hasPrefix) { return .no }
        if words.contains(where: yesWords.contains) || yesUnspaced.contains(where: start.hasPrefix) { return .yes }
        return nil
    }

    /// What was said, when it is all answer ("Yes.", "Ja ja", "はい"): such a phrase is never a
    /// command, also with nothing to answer. "Yes, and open Mail" is not all answer.
    public init?(_ text: String) {
        let words = SpokenStop.said(in: text)
        guard !words.isEmpty else { return nil }
        let joined = words.joined()
        if words.allSatisfy(Self.yesWords.contains) || Self.yesUnspaced.contains(joined) {
            self = .yes
        } else if words.allSatisfy(Self.noWords.contains) || Self.noUnspaced.contains(joined) {
            self = .no
        } else {
            return nil
        }
    }
}
