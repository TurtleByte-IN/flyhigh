import Foundation

/// The user's spoken yes or no, while FlyHigh waits for one: a safety pause before a step, or
/// the question before sending a message. Yes goes ahead; no declines (the step is skipped,
/// the draft stays unsent). One list for both, and for the loop's corrections ("No, …").
///
/// The words are Apple's own translations of the button titles "Yes", "OK" and "No", read on
/// 18 December 2026 from AppKit's `Localizable.loctable` in macOS 27.2, one per language macOS
/// is translated into; and in every language the English words below, as for "stop"
/// (`SpokenStop`). For Hindi as said every day and the thirteen Indian languages Hearing
/// transcribes and macOS is not translated into, see `indianYes`. Case, accents and
/// punctuation do not matter, and a word counts only on its own, not inside another
/// ("nobody", "sender").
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
    ].flatMap { SpokenStop.said(in: $0) }).union(indianYes.flatMap { SpokenStop.said(in: $0) })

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
    ].flatMap { SpokenStop.said(in: $0) }).union(indianNo.flatMap { SpokenStop.said(in: $0) })

    /// Yes words that are also common inside ordinary sentences: a yes only when the whole
    /// phrase is answer ("हो.", "Ho ho"), never inside a command. Marathi and Nepali हो (ho)
    /// is also "is" and "be" in both and in Hindi; Marathi "hoy" is Spanish "today";
    /// Kashmiri آ is Urdu "come". Sources as for `indianYes`.
    public static let yesAlone: Set<String> = Set(
        [
            "हो", "ho",  // mr, ne: glibc ne_NP, AOSP ne, Wiktionary हो (Marathi and Nepali)
            "hoy",  // mr: Wiktionary होय
            "آ",  // ks: glibc ks_IN, Wiktionary آ
        ].flatMap { SpokenStop.said(in: $0) })

    /// Yes in Hindi as said every day and in the thirteen Indian languages (FLY-82,
    /// 19 December 2026), in each script and in Latin letters, because Hearing writes these
    /// languages in Latin letters (`SpokenStop.indianWords` says how that was found). Sources:
    /// - glibc: `yesstr` and `nostr` of the language's locale in glibc's `localedata`
    ///   (bn_BD for Bengali; mai_IN takes hi_IN's).
    /// - AOSP: Android's own translations of the button titles "Yes" and "No" (Settings'
    ///   `yes` and `no`, the framework's `gpsVerifYes` and `gpsVerifNo`), read from
    ///   android.googlesource.com, main.
    /// - Wiktionary: the translations of "yes" and "no" at en.wiktionary.org, or the word's
    ///   own entry, with its romanization (accents fold away).
    /// - Hearing: what Hearing wrote for the word spoken by a macOS voice.
    ///
    /// Left out: Malayalam വേണം (AOSP's "Yes" once; "want", as in "I want X"); Nepali अँ
    /// (AOSP; also a hesitation, "um"); Hindi and Urdu जी, جی and Bengali জি (Wiktionary;
    /// the honorific after a name); Urdu نے (Wiktionary's "no"; the ergative postposition of
    /// nearly every past sentence); the romanizations "ha", "na", "han", "nai", "aa", "am",
    /// "ate", "alla" and "venta", which are words of English, Spanish, Portuguese, Italian,
    /// Swedish, Polish or Hindi ("nai" is Hindi "new"); and "haan" and "um", what Hearing
    /// wrote for हाँ and ஆம் being "Huh" and "Um".
    static let indianYes: [String] = [
        "हां",  // hi, AOSP (macOS writes हाँ)
        "hanji",  // hi, ur: Hearing's spelling of "haan ji" (Rishi)
        "হ্যাঁ",  // bn: glibc, AOSP, Wiktionary
        "હા",  // gu: glibc, AOSP, Wiktionary
        "ಹೌದು", "haudu",  // kn: glibc, AOSP, Wiktionary
        "ഉവ്വ്", "അതെ", "ശരി",  // ml: glibc and AOSP; AOSP and Wiktionary; Wiktionary
        "होय",  // mr: glibc, AOSP
        "ହଁ",  // or: glibc, AOSP, Wiktionary
        "ਹਾਂ",  // pa: glibc, AOSP, Wiktionary
        "ஆம்", "ஆமாம்", "amam",  // ta: glibc, AOSP, Wiktionary; Wiktionary
        "అవును", "ఔను", "avunu", "aunu",  // te: glibc, AOSP, Wiktionary; avunu also Hearing (Rishi)
        "ہاں",  // ur, glibc, AOSP, Wiktionary
    ]

    static let indianNo: [String] = [
        "nahi", "nahin",  // hi, ur, pa, gu, mai, ks, or: Wiktionary नहीं; nahin is Hearing's (Lekha, Rishi)
        "না",  // bn: glibc, AOSP, Wiktionary
        "ના", "નહીં", "નથી", "nathi",  // gu: Wiktionary; glibc and AOSP; Wiktionary
        "ಇಲ್ಲ", "ila",  // kn: glibc, AOSP, Wiktionary; ila is Hearing's (Soumya)
        "نع",  // ks: glibc
        "ഇല്ല", "അല്ല", "വേണ്ട", "illa",  // ml: AOSP, Wiktionary; glibc, Wiktionary; AOSP, Wiktionary; illa also Hearing
        "नाही", "नको", "nako",  // mr: glibc, AOSP, Wiktionary; Wiktionary, also Hearing (Rishi)
        "होइन", "नाई", "अहँ", "हुन्न", "hoina",  // ne: glibc, AOSP, Wiktionary; Wiktionary
        "ନା", "ନାହିଁ",  // or: glibc, AOSP
        "ਨਹੀਂ",  // pa: glibc, AOSP, Wiktionary
        "இல்லை", "வேண்டாம்", "அல்ல", "illai", "ventam",  // ta: glibc, AOSP, Wiktionary; Wiktionary
        "vendaam", "inley",  // ta: Hearing's spellings of வேண்டாம் and இல்லை (Vani)
        "కాదు", "లేదు", "వద్దు", "kadu", "ledu", "vaddu",  // te: AOSP, Wiktionary; glibc వద్దు
        "kadhu", "ledhu", "vadhu",  // te: Hearing's spellings of those three (Geeta, Rishi)
        "نہیں", "نہ", "نا",  // ur: glibc, AOSP, Wiktionary; Wiktionary
    ]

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
        return SpokenAnswer(text)
    }

    /// What was said, when it is all answer ("Yes.", "Ja ja", "はい"): such a phrase is never a
    /// command, also with nothing to answer. "Yes, and open Mail" is not all answer.
    public init?(_ text: String) {
        let words = SpokenStop.said(in: text)
        guard !words.isEmpty else { return nil }
        let joined = words.joined()
        if words.allSatisfy({ Self.yesWords.contains($0) || Self.yesAlone.contains($0) })
            || Self.yesUnspaced.contains(joined)
        {
            self = .yes
        } else if words.allSatisfy(Self.noWords.contains) || Self.noUnspaced.contains(joined) {
            self = .no
        } else {
            return nil
        }
    }
}
