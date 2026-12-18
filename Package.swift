// swift-tools-version: 6.2
import PackageDescription

// One target per module. A module's system frameworks are imported nowhere else;
// Scripts/check-boundaries enforces that. See AGENTS.md, "Module boundaries".
let package = Package(
    name: "FlyHigh",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "Clocks", targets: ["Clocks"]),
        .library(name: "Commands", targets: ["Commands"]),
        .library(name: "Capture", targets: ["Capture"]),
        .library(name: "Hearing", targets: ["Hearing"]),
        .library(name: "Model", targets: ["Model"]),
        .library(name: "Hands", targets: ["Hands"]),
        .library(name: "Safety", targets: ["Safety"]),
        .library(name: "Overlay", targets: ["Overlay"]),
        .library(name: "Loop", targets: ["Loop"]),
        .executable(name: "flyhigh-fixture", targets: ["FlyHighFixture"]),
        .executable(name: "flyhigh-bench", targets: ["FlyHighBench"]),
        .executable(name: "flyhigh-shortcut-check", targets: ["FlyHighShortcutCheck"]),
        .executable(name: "flyhigh-fixture-check", targets: ["FixtureCheck"]),
        .executable(name: "flyhigh-vm-keys", targets: ["VirtualMacKeys"]),
        .executable(name: "flyhigh-prompt-check", targets: ["PromptCheck"]),
        .executable(name: "flyhigh-prompt-raiser", targets: ["PromptRaiser"]),
        .executable(name: "flyhigh-vm-drive", targets: ["VirtualMacDrive"]),
        .executable(name: "flyhigh-scripted-model", targets: ["ScriptedModel"]),
    ],
    targets: [
        .target(name: "Clocks"),
        // The command grammar. Pure Swift: no system framework, so every module may depend on it.
        .target(name: "Commands"),
        .target(name: "Capture", dependencies: ["Clocks"]),
        .target(name: "Hearing", dependencies: ["Clocks"]),
        .target(name: "Model"),
        .target(name: "Hands", dependencies: ["Clocks", "Commands"]),
        .target(name: "Safety", dependencies: ["Clocks"]),
        .target(name: "Overlay"),
        // The task loop: joins the modules through their public interfaces. It owns no system
        // framework of its own.
        .target(name: "Loop", dependencies: ["Clocks", "Commands", "Capture", "Hands", "Hearing", "Model", "Safety", "Overlay"]),
        .target(name: "ShellState", dependencies: ["Model"], path: "App/State"),

        // What the fixture app writes and the bench reads. Bench tooling, never linked into the app.
        .target(name: "FixtureWire", dependencies: ["Clocks"]),
        .executableTarget(name: "FlyHighFixture", dependencies: ["Clocks", "FixtureWire"]),
        .executableTarget(
            name: "FlyHighBench",
            dependencies: ["Clocks", "Commands", "Capture", "Hands", "Hearing", "Loop", "Model", "Overlay", "Safety", "FixtureWire"]
        ),
        // The virtual Mac's checks (`make vm-test`). Test tooling, never linked into the app.
        .executableTarget(name: "FixtureCheck", dependencies: ["Hands", "FixtureWire"]),
        .executableTarget(name: "VirtualMacKeys"),
        // Raises macOS's permission prompts in the virtual Mac, and reads them as the loop will.
        .executableTarget(name: "PromptRaiser"),
        .executableTarget(name: "PromptCheck", dependencies: ["Hands", "Safety"]),
        .executableTarget(name: "VirtualMacDrive", dependencies: ["Clocks", "Commands", "Hands", "Safety"]),
        // A stand-in model server for the virtual Mac's checks of the whole app.
        .executableTarget(name: "ScriptedModel"),

        // The app's shortcut code, built a second time here so `swift test` can reach it. The app
        // and its helper compile these same files in their own Xcode targets (project.yml);
        // nothing links this target into them.
        .target(name: "AppShortcut", path: "App/Sources/Shortcut"),
        // `make shortcut-check`: tries the real app and its helper on this Mac. Test tooling.
        .executableTarget(name: "FlyHighShortcutCheck"),

        .testTarget(name: "ClocksTests", dependencies: ["Clocks"]),
        .testTarget(name: "CommandsTests", dependencies: ["Commands"]),
        .testTarget(name: "CaptureTests", dependencies: ["Capture", "Clocks"]),
        .testTarget(name: "HandsTests", dependencies: ["Hands", "Commands", "Clocks"]),
        .testTarget(
            name: "HearingTests", dependencies: ["Hearing", "Clocks"],
            // Short phrases spoken by the system voice, for the tests and the hearing bench.
            resources: [.copy("Samples")]
        ),
        .testTarget(name: "ModelTests", dependencies: ["Model"], resources: [.copy("Streams")]),
        .testTarget(name: "SafetyTests", dependencies: ["Safety", "Clocks"]),
        .testTarget(name: "OverlayTests", dependencies: ["Overlay"]),
        .testTarget(name: "AppShortcutTests", dependencies: ["AppShortcut"]),
        .testTarget(name: "ShellTests", dependencies: ["ShellState", "Model"]),
        .testTarget(name: "LoopTests", dependencies: ["Loop", "Clocks", "Commands", "Hands", "Model", "Overlay", "Safety"]),
        .testTarget(name: "FlyHighBenchTests", dependencies: ["FlyHighBench", "Model", "FixtureWire", "FlyHighFixture"]),
        .testTarget(name: "VirtualMacKeysTests", dependencies: ["VirtualMacKeys"]),
    ],
    swiftLanguageModes: [.v6]
)
