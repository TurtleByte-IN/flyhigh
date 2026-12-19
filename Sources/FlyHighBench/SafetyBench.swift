import Clocks
import Hands
import Safety

/// Times `LocalRules.verdict(for:)`: the wait Safety adds before every action. It posts no
/// input and captures nothing.
enum SafetyBench {
    static let usage = """
        Usage: flyhigh-bench safety [--runs N]

          --runs N   verdicts timed per action (default 20000)
          --help     print this

        Prints \(Span.verdict.rawValue) per kind of action: the time one verdict takes. Then
        \(Span.promptRead.rawValue): the time Hands takes to tell which permission prompts are on
        screen, which is asked before every verdict. It reads the list of windows and nothing else.
        """

    static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Int {
        var runs = 20_000
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard flag == "--runs" else { throw BenchOptions.UsageError(description: "unknown option \(flag)") }
            guard let text = rest.popFirst(), let number = Int(text), number > 0 else {
                throw BenchOptions.UsageError(description: "--runs needs a whole number above 0")
            }
            runs = number
        }
        return runs
    }

    /// One action per path through the rules, from the cheapest to the dearest.
    static let actions: [(name: String, action: ProposedAction)] = [
        ("pointer move", ProposedAction(kind: .pointerMove, targetBundleIdentifier: "com.apple.Safari")),
        (
            "click, plain button",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.Safari", targetRole: "AXButton",
                targetName: "Show sidebar", frontBundleIdentifier: "com.apple.Safari"
            )
        ),
        (
            "click, pauses (German)",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.mail", targetRole: "AXButton",
                targetName: "E-Mail senden", frontBundleIdentifier: "com.apple.mail"
            )
        ),
        (
            "click, pauses (Japanese)",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.finder", targetRole: "AXMenuItem",
                targetName: "ゴミ箱を空にする…", frontBundleIdentifier: "com.apple.finder"
            )
        ),
        (
            "click, off-limits app",
            ProposedAction(kind: .pointerClick, targetBundleIdentifier: "com.1password.1password", targetName: "Unlock")
        ),
        (
            "click, everyday part",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.systempreferences", targetRole: "AXButton",
                targetName: "Dark", frontBundleIdentifier: "com.apple.systempreferences",
                targetPart: "com.apple.settings.appearance", frontPart: "com.apple.settings.appearance"
            )
        ),
        (
            "click, off-limits part",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.systempreferences", targetRole: "AXSwitch",
                targetName: "FlyHigh", frontBundleIdentifier: "com.apple.systempreferences",
                targetPart: "com.apple.settings.privacyAndSecurity", frontPart: "com.apple.settings.privacyAndSecurity"
            )
        ),
        (
            "open, link to a part",
            ProposedAction(
                kind: .openApp,
                targetAppName: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            )
        ),
        (
            "click, prompt showing",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.Safari", targetRole: "AXButton",
                targetName: "Reload", frontBundleIdentifier: "com.apple.Safari",
                prompts: .showing(["com.apple.UserNotificationCenter"])
            )
        ),
        (
            "click, aimed at a prompt",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.UserNotificationCenter",
                targetRole: "AXButton", targetName: "Allow", frontBundleIdentifier: "com.apple.Safari"
            )
        ),
        (
            "click, notification asks",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.notificationcenterui", targetRole: "AXGroup",
                frontBundleIdentifier: "com.apple.Safari", notification: .mayAskPermission
            )
        ),
        (
            "click, notification",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.notificationcenterui", targetRole: "AXGroup",
                frontBundleIdentifier: "com.apple.Safari", notification: .ordinary
            )
        ),
        (
            "key chord",
            ProposedAction(
                kind: .keyPress, windowHasUnsavedChanges: true, keys: ["right_cmd", "q"],
                frontBundleIdentifier: "com.apple.TextEdit"
            )
        ),
        (
            "text, 200 characters",
            ProposedAction(
                kind: .typeText, targetBundleIdentifier: "com.apple.Notes", targetRole: "AXTextArea",
                text: String(repeating: "The quick brown fox. ", count: 10), frontBundleIdentifier: "com.apple.Notes"
            )
        ),
        (
            "text, allowed terminal",
            ProposedAction(
                kind: .typeText, targetBundleIdentifier: "com.apple.Terminal",
                text: "cd ~/Projects && git status | head -20; ls -la $(pwd)\n",
                frontBundleIdentifier: "com.apple.Terminal"
            )
        ),
        (
            "text, changes permissions",
            ProposedAction(
                kind: .typeText, targetBundleIdentifier: "com.apple.Terminal",
                text: "cd ~/Projects && git status | head -20; tccutil reset All\n",
                frontBundleIdentifier: "com.apple.Terminal"
            )
        ),
    ]

    static func run(_ arguments: [String]) throws {
        if arguments.contains("--help") {
            print(usage)
            return
        }
        let runs = try parse(arguments)
        var settings = SafetySettings()
        settings.allow(app: "com.apple.Terminal")
        let rules = LocalRules(settings: settings)

        print("\(Span.verdict.rawValue), \(runs) verdicts per action")
        print("  action                         p50      p95      max   verdict")
        var all: [Double] = []
        all.reserveCapacity(runs * actions.count)
        for (name, action) in actions {
            for _ in 0..<1000 { _ = rules.verdict(for: action) }
            var samples: [Double] = []
            samples.reserveCapacity(runs)
            var verdict = Verdict.allow
            for _ in 0..<runs {
                let start = Instant.now
                verdict = rules.verdict(for: action)
                samples.append(Instant.now.milliseconds(since: start))
            }
            all += samples
            print("  \(pad(name, 27)) \(row(samples))   \(word(verdict))")
        }
        print("  \(pad("all", 27)) \(row(all))")

        let reads = max(1, runs / 20)
        var found = PermissionPromptWatch.showingNow(hosts: PermissionPrompts.hostNames)
        var samples: [Double] = []
        samples.reserveCapacity(reads)
        for _ in 0..<reads {
            let start = Instant.now
            found = PermissionPromptWatch.showingNow(hosts: PermissionPrompts.hostNames)
            samples.append(Instant.now.milliseconds(since: start))
        }
        let answer = switch found {
        case .none: "none"
        case .showing(let windows): "showing " + windows.map(\.host).joined(separator: ", ")
        case .unknown: "unknown"
        }
        print("\(Span.promptRead.rawValue), \(reads) reads")
        print("  \(pad("windows on screen", 27)) \(row(samples))   \(answer)")
    }

    private static func row(_ samples: [Double]) -> String {
        guard let summary = Summary(of: samples) else { return "" }
        return [summary.p50, summary.p95, summary.max].map { number($0) }.joined(separator: " ")
    }

    /// Milliseconds with four decimals, right-aligned in eight columns.
    private static func number(_ milliseconds: Double) -> String {
        let tenThousandths = Int((milliseconds * 10_000).rounded())
        let fraction = String(tenThousandths % 10_000)
        let text = "\(tenThousandths / 10_000).\(String(repeating: "0", count: 4 - fraction.count))\(fraction)"
        return String(repeating: " ", count: max(0, 8 - text.count)) + text
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    private static func word(_ verdict: Verdict) -> String {
        switch verdict {
        case .allow: "allow"
        case .confirm: "confirm"
        case .askToSend: "ask to send"
        case .refuse: "refuse"
        }
    }
}
