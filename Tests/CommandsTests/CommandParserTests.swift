import Testing

@testable import Commands

private func parsed(_ line: String) -> Command? {
    if case .command(let command) = CommandParser.parse(line) { command } else { nil }
}

private func rejection(_ line: String) -> Rejection.Kind? {
    if case .rejected(let rejection) = CommandParser.parse(line) { rejection.kind } else { nil }
}

private func pixel(_ x: Int, _ y: Int) -> Target {
    .pixel(PixelPoint(x: x, y: y))
}

private func element(_ id: UInt32) -> Target {
    .element(ElementID(rawValue: id))
}

@Suite struct ActionLineTests {
    @Test func readsEveryActionLineOfTheGrammar() {
        #expect(parsed("move 120,340") == .move(to: pixel(120, 340), speed: nil))
        #expect(parsed("move 120,340 900") == .move(to: pixel(120, 340), speed: 900))
        #expect(parsed("move #7") == .move(to: element(7), speed: nil))
        #expect(parsed("click 10,20") == .click(at: pixel(10, 20), button: .left, count: 1))
        #expect(parsed("click 10,20 right") == .click(at: pixel(10, 20), button: .right, count: 1))
        #expect(parsed("click 10,20 middle 2") == .click(at: pixel(10, 20), button: .middle, count: 2))
        #expect(parsed("click #12 2") == .click(at: element(12), button: .left, count: 2))
        #expect(parsed("hold shift") == .holdKey(.shift))
        #expect(parsed("hold mouse") == .holdMouse(.left))
        #expect(parsed("hold mouse right") == .holdMouse(.right))
        #expect(parsed("release") == .release)
        #expect(parsed("press enter") == .press(KeyChord(key: .enter)))
        #expect(parsed("press cmd+shift+t") == .press(KeyChord(modifiers: [.command, .shift], key: .character("t"))))
        #expect(parsed("hotkey spotlight") == .hotkey("spotlight"))
        #expect(parsed("text hello there") == .text("hello there"))
        #expect(parsed("scroll -120") == .scroll(dy: -120, dx: 0))
        #expect(parsed("scroll 40,-8") == .scroll(dy: 40, dx: -8))
        #expect(parsed("sleep") == .sleep(milliseconds: nil))
        #expect(parsed("sleep 250") == .sleep(milliseconds: 250))
        #expect(parsed("wait 5123.25") == .wait(until: 5123.25))
        #expect(parsed("confirm 3000 400,300") == .confirm(milliseconds: 3000, at: pixel(400, 300)))
        #expect(parsed("confirm 3000 #4") == .confirm(milliseconds: 3000, at: element(4)))
        #expect(parsed("confirm cancel") == .confirmCancel)
        #expect(parsed("open Safari") == .open("Safari"))
        #expect(parsed("open /System/Applications/Text Edit.app") == .open("/System/Applications/Text Edit.app"))
        #expect(parsed("say Done, the file is saved.") == .say("Done, the file is saved."))
        #expect(parsed("done") == .done(summary: nil))
        #expect(parsed("done Sent the email") == .done(summary: "Sent the email"))
    }

    @Test func writesBackWhatItReads() {
        let commands: [Command] = [
            .move(to: pixel(1, 2), speed: nil), .move(to: element(3), speed: 1200.5),
            .click(at: pixel(1, 2), button: .left, count: 1), .click(at: element(9), button: .right, count: 2),
            .click(at: pixel(1, 2), button: .left, count: 3),
            .holdKey(.rightOption), .holdMouse(.middle), .release,
            .press(KeyChord(modifiers: [.control, .option], key: .function(5))),
            .press(KeyChord(modifiers: [.command], key: .character(","))),
            .press(KeyChord(modifiers: [.command], key: .character("+"))),
            .hotkey("mission_control"), .text("a\\b\nc  "), .scroll(dy: 3, dx: 0), .scroll(dy: -3, dx: 9),
            .sleep(milliseconds: nil), .sleep(milliseconds: 12.5), .wait(until: 99.125),
            .confirm(milliseconds: 3000, at: pixel(5, 6)), .confirmCancel, .open("com.apple.Safari"),
            .say("hi there"), .done(summary: nil), .done(summary: "all set"),
        ]
        for command in commands {
            #expect(parsed(command.line) == command, "\(command.line)")
        }
    }

    @Test func namesEveryKeyOfTheGrammar() {
        let names = [
            "cmd", "shift", "option", "ctrl", "right_cmd", "right_shift", "right_option", "right_ctrl",
            "enter", "tab", "space", "escape", "delete", "home", "end", "pageup", "pagedown",
            "left", "right", "up", "down", "f1", "f12", "a", "7",
            "equal", "minus", "left_bracket", "right_bracket", "apostrophe", "semicolon", "backslash",
            "comma", "slash", "period", "grave",
        ]
        for name in names {
            #expect(Key(name: name)?.name == name, "\(name)")
        }
        #expect(Key(name: "comma") == .character(","))
        #expect(Key(name: "f13") == nil)
        #expect(Key(name: "f01") == nil)
        #expect(Key(name: "banana") == nil)
    }

    @Test func textKeepsItsSpacesAndResolvesItsTwoEscapes() {
        #expect(parsed("text  two spaces before, one after ") == .text(" two spaces before, one after "))
        #expect(parsed(#"text line one\nline two"#) == .text("line one\nline two"))
        #expect(parsed(#"text C:\\Users\\me"#) == .text(#"C:\Users\me"#))
        // Any other backslash stands for itself.
        #expect(parsed(#"text a\tb \"#) == .text(#"a\tb \"#))
        #expect(parsed("text click 10,20") == .text("click 10,20"))
    }
}

@Suite struct ForgivenSlipTests {
    @Test(arguments: [
        "  click 10,20", "- click 10,20", "* click 10,20", "• click 10,20", "1. click 10,20", "12) click 10,20",
        "`click 10,20`", "- `click 10,20`", "Click 10,20", "CLICK 10,20 LEFT", "click 10, 20", "click (10,20)",
        "click (10, 20)", "click 10.2,19.7", "click 10,20\r", "click 10,20  ",
    ])
    func readsAClickDespiteTheSlip(line: String) {
        #expect(parsed(line) == .click(at: pixel(10, 20), button: .left, count: 1), "\(line)")
    }

    @Test func readsKeyNamesModelsUseForTheSameKey() {
        #expect(parsed("press Command+Return") == .press(KeyChord(modifiers: [.command], key: .enter)))
        #expect(parsed("press control+alt+esc") == .press(KeyChord(modifiers: [.control, .option], key: .escape)))
        #expect(parsed("press cmd+A") == .press(KeyChord(modifiers: [.command], key: .character("a"))))
        #expect(parsed("press t+cmd") == .press(KeyChord(modifiers: [.command], key: .character("t"))))
    }

    @Test(arguments: ["", "   ", "```", "```text", "\r\n"])
    func treatsAsBlank(line: String) {
        #expect(CommandParser.parse(line) == .blank)
    }

    @Test func aBulletInsideTextIsText() {
        #expect(parsed("text - item one") == .text("- item one"))
        #expect(parsed("text `code`") == .text("`code`"))
    }
}

@Suite struct RejectionTests {
    @Test(arguments: [
        ("line 1,2,3,4", Rejection.Kind.unknownVerb),
        ("I will click the button", .unknownVerb),
        ("clicking 10,20", .unknownVerb),
        ("move", .missingArgument),
        ("move 1", .badTarget),
        ("move 1,2,3", .badTarget),
        ("move a,b", .badTarget),
        ("move +10,-5", .badTarget),
        ("move -1,5", .badTarget),
        ("move #", .badTarget),
        ("move #abc", .badTarget),
        ("move 1,2 0", .badNumber),
        ("move 1,2 fast", .badNumber),
        ("move 1,2 300 400", .extraArgument),
        ("click", .missingArgument),
        ("click 1,2 centre", .badButton),
        ("click 1,2 4", .badNumber),
        ("click 1,2 left right", .badButton),
        ("hold", .missingArgument),
        ("hold banana", .badKey),
        ("hold mouse top", .badButton),
        ("hold shift cmd", .extraArgument),
        ("release shift", .extraArgument),
        ("press", .missingArgument),
        ("press cmd+banana", .badKey),
        ("press a+b", .badKey),
        ("press cmd+cmd+a", .badKey),
        ("press cmd + a", .extraArgument),
        ("hotkey", .missingArgument),
        ("hotkey cmd+space", .badName),
        ("text", .missingArgument),
        ("text ", .missingArgument),
        ("scroll", .missingArgument),
        ("scroll down", .badNumber),
        ("scroll 1,2,3", .badNumber),
        ("sleep -5", .badNumber),
        ("sleep soon", .badNumber),
        ("sleep 90000", .badNumber),
        ("wait", .missingArgument),
        ("wait -1", .badNumber),
        ("wait later", .badNumber),
        ("confirm", .missingArgument),
        ("confirm 3000", .missingArgument),
        ("confirm 0 1,2", .badNumber),
        ("confirm 3000 1,2 now", .extraArgument),
        ("open", .missingArgument),
        ("say", .missingArgument),
    ])
    func rejectsByName(line: String, kind: Rejection.Kind) {
        #expect(rejection(line) == kind, "\(line)")
    }

    @Test func tellsTheModelTheFormToUse() throws {
        guard case .rejected(let rejection) = CommandParser.parse("scroll down") else {
            Issue.record("not rejected")
            return
        }
        #expect(rejection.line == "scroll down")
        #expect(rejection.message == "Use scroll DY or scroll DY,DX with integer pixels.")
    }

    @Test func rejectsOversizedText() {
        let long = String(repeating: "x", count: CommandParser.longestText + 1)
        #expect(rejection("text " + long) == .tooLong)
        #expect(parsed("text " + String(long.dropLast())) != nil)
    }

    @Test func tellsActionVerbsFromOtherLines() {
        #expect(CommandParser.verb(of: "- `Click 1,2`") == "click")
        #expect(CommandParser.verb(of: "circle 5,5,10 red id ring") == "circle")
        #expect(CommandParser.verb(of: "  ") == nil)
        #expect(Command.Kind(rawValue: "circle") == nil)
    }
}

@Suite struct CommandLineStreamTests {
    @Test func yieldsEachLineAsSoonAsItIsComplete() {
        var stream = CommandLineStream()
        #expect(stream.push("cli").isEmpty)
        #expect(stream.push("ck 10,2").isEmpty)
        let first = stream.push("0\ntext he")
        #expect(first.map(\.text) == ["click 10,20"])
        #expect(first.map(\.parsed) == [.command(.click(at: pixel(10, 20), button: .left, count: 1))])
        #expect(stream.push("llo\r\n\n```\nbogus 1\n").map(\.text) == ["text hello", "bogus 1"])
        #expect(stream.finish().isEmpty)
    }

    @Test func theLastLineNeedsNoLineBreak() {
        var stream = CommandLineStream()
        #expect(stream.push("press enter\ndone all good").map(\.text) == ["press enter"])
        #expect(stream.finish().map(\.parsed) == [.command(.done(summary: "all good"))])
        #expect(stream.finish().isEmpty)
    }

    @Test func aLineBreakSplitAcrossChunksIsOneBreak() {
        var stream = CommandLineStream()
        #expect(stream.push("release\r").map(\.text) == ["release"])
        #expect(stream.push("\nrelease\n").map(\.text) == ["release"])
    }
}
