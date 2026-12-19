import Foundation

/// The spoken word that stops everything: "stop", heard anywhere in what the user says while a
/// task runs, whatever else is said around it, in English, in each language macOS is translated
/// into, and in the Indian languages Hearing transcribes.
///
/// The words other than English are Apple's own translations of the button title "Stop", read
/// on 18 December 2026 from the `.loctable` files of macOS 27.2: 72 tables hold an English
/// "Stop" (Control Center, Music, AppKit's key names, Shortcuts' actions and others), and every
/// translation that at least 12 of them use is here. The English word counts in every language,
/// as it is said in many. Norwegian "avslutt" (11 tables) is left out: it also means "quit",
/// and "quit the app" is a task, not a stop.
///
/// Hearing transcribes thirteen Indian languages macOS is not translated into (`indianWords`).
public enum SpokenStop {
    /// Languages written with spaces between words: matched as whole words.
    public static let words: Set<String> = Set(
        [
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
        ].map(fold)
    ).union(indianWords.map(fold))

    /// "Stop" in Hindi as said every day, and in the thirteen Indian languages Hearing
    /// transcribes and macOS is not translated into (FLY-82, 19 December 2026). Each word names
    /// its source:
    /// - AOSP: Android's own translations of the button title "Stop" (the Clock app's
    ///   `timer_stop`; SystemUI's `screenrecord_stop_label` and others; the framework's
    ///   `lockscreen_transport_stop_description`), read from android.googlesource.com, main.
    /// - Wiktionary: the imperative in the verb's conjugation, or the verb's headword, at
    ///   en.wiktionary.org (read through kaikki.org's extract), with its romanization.
    /// - Hearing: what Hearing wrote for the word spoken by a macOS voice (below).
    ///
    /// Hearing writes these languages, Hindi too, in Latin letters: Apple's speech model for
    /// them (`mul-IN`, macOS 27.2.1) gave "Kripaya mail kholiye aur aaj ka sandesh …" for a
    /// Hindi sentence and "onugraho kore meyer khulun …" for a Bengali one. So each word is
    /// here in its own script and in the Latin spellings Wiktionary romanizes it as (accents
    /// fold away) and Hearing wrote. Recorded with macOS's voices Piya (Bengali), Soumya
    /// (Kannada), Vani (Tamil), Geeta (Telugu), Lekha (Hindi, also played to the Kashmiri,
    /// Maithili, Marathi, Nepali, Odia, Punjabi, Gujarati and Urdu models, which have no
    /// voice) and Rishi (Indian English), `make bench-hearing ARGS='--language …'`.
    ///
    /// Left out, as they also occur in ordinary commands: AOSP's "Stop" that means "turn off"
    /// or "close" (বন্ধ করুন, ਬੰਦ ਕਰੋ, ବନ୍ଦ କରନ୍ତୁ, بند کریں, बंद करें: "close the window");
    /// Wiktionary's "enough!" (बस, ব্যাস, போதும்: "bus", and "that's enough, now …"); the
    /// romanizations "nil" (Tamil நில், English "nil"), "apu" (Telugu ఆపు, Hungarian "dad"),
    /// "rok" (Nepali रोक, Czech and Polish "year"), "tamo" and "rocco" (Hearing's spellings of
    /// "thaamo" and "roko", a Croatian word and a name). Kashmiri and Maithili have no
    /// imperative of "stop" in any source read; their speakers' Hindustani "ruko" and "roko"
    /// count, as Hearing writes them alike for every one of these languages.
    static let indianWords: [String] = [
        "रुको", "रोको", "रुकिये", "रोकिये",  // hi, Wiktionary रुकना and रोकना
        "ruko", "roko", "rukiye", "rokiye",  // hi, ur, pa, mai, ks: Wiktionary; ruko and roko also Hearing
        "rugo",  // Hearing's spelling of रुको (Lekha, under hi, ks, mai, pa and ur alike)
        "থামান",  // bn, AOSP
        "থামো", "thamo",  // bn, Wiktionary থামা
        "thaamu",  // bn, Hearing's spelling of থামো (Piya)
        "રોકો",  // gu, AOSP
        "અટકો", "અટક", "atako",  // gu, Wiktionary અટકવું
        "ನಿಲ್ಲಿಸಿ",  // kn, AOSP
        "ನಿಲ್ಲು", "nillu",  // kn, Wiktionary; nillu also Hearing (Soumya)
        "നിർത്തുക", "നിര്‍ത്തുക", "nirttuka",  // ml, AOSP in both spellings of its ർ; Wiktionary
        "थांबा", "थांबवा",  // mr, AOSP
        "tamba", "thambava",  // mr, Hearing's spellings of थांबा and थांबवा (Lekha)
        "रोक्नुहोस्", "रोक",  // ne, AOSP and Wiktionary रोक्नु; रोक is also Hindi's (Wiktionary रोकना)
        "ରୋକନ୍ତୁ",  // or, AOSP
        "ਰੋਕੋ",  // pa, AOSP
        "ਰੁਕੋ", "ਰੁਕ", "ruk",  // pa, Wiktionary ਰੁਕਣਾ
        "நிறுத்து", "நிறுத்துங்கள்", "niruttu", "niruttunkal",  // ta, AOSP and Wiktionary
        "nirutthi", "niruththungal",  // ta, Hearing's spellings of those two (Vani)
        "ஸ்டாப்",  // ta, AOSP: the English word in Tamil letters
        "நில்",  // ta, Wiktionary
        "ఆపు", "ఆపండి", "ఆపివేయి", "ఆపివేయండి",  // te, AOSP
        "روکیں",  // ur, AOSP
    ]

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
