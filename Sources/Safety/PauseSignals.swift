/// What marks an action as one of the five that pause: the only place these signals are written.
///
/// A control's name is matched in English, Spanish, French, German, Italian, Portuguese, Dutch,
/// Hindi, Japanese, Chinese (simplified and traditional) and Korean. The words other than
/// English are Apple's own translations of the English ones, read on 17 December 2026 from the
/// `.loctable` files of macOS 27.2: AppKit, Finder, Mail, Messages and the system's other apps
/// and frameworks.
/// Accents and case do not matter. Words of a language written with spaces match as whole
/// words; Japanese, Chinese and Korean match anywhere in the name.
///
/// Key chords come from Apple's pages "Mac keyboard shortcuts"
/// (https://support.apple.com/en-us/102650) and "Keyboard shortcuts in Mail on Mac"
/// (https://support.apple.com/guide/mail/keyboard-shortcuts-mlhlb94f262b/mac), same date.
enum PauseSignals {
    // MARK: Sending a message or email

    static let sending = PhraseSet(
        spaced: [
            "send",
            "enviar",  // es, pt
            "envoyer",  // fr
            "senden",  // de
            "invia",  // it
            "verstuur", "stuur",  // nl
            "भेजें",  // hi
        ],
        unspaced: ["送信", "发送", "傳送", "보내기"]
    )

    /// Command-Return sends in Mail-like web apps, Outlook, Slack and many others.
    static let sendingChords: [Set<String>] = [["cmd", "enter"]]

    /// Apple Mail, where Shift-Command-D sends.
    static let mailApp = "com.apple.mail"
    static let mailSendingChord: Set<String> = ["cmd", "shift", "d"]

    /// Apps where Return alone sends what was typed. Lowercased bundle identifiers, read from
    /// the same places as the off-limits list (`OffLimitsApps`).
    static let messagingApps: Set<String> = [
        "com.apple.mobilesms",  // Messages. Mac
        "com.tinyspeck.slackmacgap",  // Slack. Store, cask
        "net.whatsapp.whatsapp",  // WhatsApp. Store, cask
        "ru.keepcoder.telegram",  // Telegram. Store, cask
        "com.tdesktop.telegram",  // Telegram Desktop. cask
        "org.telegram.desktop",  // Telegram Lite. Store
        "com.hnc.discord",  // Discord. cask
        "com.microsoft.teams2", "com.microsoft.teams",  // Microsoft Teams. cask
        "org.whispersystems.signal-desktop",  // Signal. cask
    ]

    // MARK: Deleting for good

    /// "Don't Save" and "Discard" are here: they throw unsaved work away for good.
    static let deleting = PhraseSet(
        spaced: [
            "delete", "erase", "empty trash", "empty bin", "don't save", "discard",
            "eliminar", "borrar", "vaciar papelera", "vaciar basurero", "no guardar", "descartar",  // es
            "supprimer", "effacer", "vider la corbeille", "ne pas enregistrer", "éliminer",  // fr
            "löschen", "papierkorb entleeren", "nicht sichern", "verwerfen",  // de
            "elimina", "cancella", "svuota il cestino", "non salvare",  // it
            "apagar", "esvaziar lixo", "esvaziar o lixo", "não salvar", "não guardar",  // pt
            "verwijder", "wis", "leeg prullenmand", "bewaar niet",  // nl
            "डिलीट करें", "मिटाएँ", "रद्दी ख़ाली करें", "न सहेजें",  // hi
        ],
        unspaced: [
            "削除", "消去", "ゴミ箱を空にする", "保存しない", "破棄",  // ja
            "删除", "擦除", "清倒废纸篓", "不保存", "放弃",  // zh-Hans
            "刪除", "清除", "清空垃圾桶", "不儲存", "捨棄",  // zh-Hant
            "삭제", "지우기", "휴지통 비우기", "저장하지 않음", "폐기",  // ko
        ]
    )

    /// Shift-Command-Delete empties the Trash, with Option without asking. Option-Command-Delete
    /// is Finder's "Delete Immediately" (its File menu while Option is held; not on Apple's page).
    static let deletingChords: [Set<String>] = [
        ["cmd", "shift", "delete"],
        ["cmd", "shift", "option", "delete"],
        ["cmd", "option", "delete"],
    ]

    // MARK: Paying

    static let paying = PhraseSet(
        spaced: [
            "pay", "buy", "purchase", "subscribe", "donate", "checkout", "check out",
            "place order", "place your order", "order now", "complete order", "confirm order",
            "confirm payment",
            "pagar", "comprar", "suscribirse", "realizar pedido", "donar",  // es, pt
            "assinar", "doar",  // pt
            "payer", "acheter", "s'abonner",  // fr
            "bezahlen", "kaufen", "abonnieren", "spenden",  // de
            "paga", "acquista", "abbonati",  // it
            "betaal", "koop", "abonneer", "doneer",  // nl
            "भुगतान करें", "ख़रीदें", "सब्सक्राइब करें",  // hi
        ],
        unspaced: [
            "支払う", "支払い", "購入",  // ja
            "付款", "支付", "购买", "结账", "订阅",  // zh-Hans
            "購買", "結帳", "訂閱",  // zh-Hant
            "결제", "구입", "구독", "송금",  // ko
        ]
    )

    // MARK: Quitting an app or closing a window

    /// Dutch names "Quit" as "Stop", which is left out: it would pause on every Stop button.
    static let closing = PhraseSet(
        spaced: [
            "close", "quit",
            "cerrar", "salir", "forzar salida",  // es
            "fermer", "quitter",  // fr
            "schließen", "beenden",  // de
            "chiudi", "esci", "uscita forzata",  // it
            "fechar", "encerrar", "sair", "forçar saída",  // pt
            "sluit", "forceer stop",  // nl
            "बंद करें",  // hi
        ],
        unspaced: [
            "閉じる", "終了",  // ja
            "关闭", "退出",  // zh-Hans
            "關閉", "結束",  // zh-Hant
            "닫기", "종료",  // ko
        ]
    )

    /// The role of a window's red close button.
    static let closeButtonRole = "closebutton"

    /// Quit, close the window, close all windows, close the window of a tabbed app, force quit.
    static let closingChords: [Set<String>] = [
        ["cmd", "q"],
        ["cmd", "w"],
        ["cmd", "option", "w"],
        ["cmd", "shift", "w"],
        ["cmd", "option", "escape"],
    ]
}
