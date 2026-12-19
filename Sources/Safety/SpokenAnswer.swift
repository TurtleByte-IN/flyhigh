import Foundation

/// The user's spoken answer while FlyHigh asks before sending a message: yes sends, no leaves
/// the draft unsent.
///
/// Only English words are listened for, as for "stop" (`SpokenStop`): FlyHigh has no
/// translation of them that somebody checked; adding one is a word here, with where it comes
/// from. A no wins over a yes in the same words, so "no, don't send it" is a no and nothing is
/// sent on a doubtful answer. Words that are neither, or nothing heard, answer nothing: the
/// question stays.
public enum SpokenAnswer {
    public enum Answer: Sendable, Equatable { case yes, no }

    public static let yesWords: Set<String> = ["yes", "yeah", "yep", "yup", "send", "sure", "okay", "ok", "confirm"]
    /// "don" is "don't" cut at its apostrophe.
    public static let noWords: Set<String> = ["no", "nope", "cancel", "don", "dont", "not", "wait"]

    /// The answer the text gives, or `nil`. Case, accents and punctuation do not matter, and a
    /// word counts only on its own, not inside another word ("nobody", "sender").
    public static func answer(in text: String) -> Answer? {
        let said = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter }).map(String.init)
        if said.contains(where: noWords.contains) { return .no }
        if said.contains(where: yesWords.contains) { return .yes }
        return nil
    }
}
