import Carbon.HIToolbox
import Foundation
import Testing

@testable import AppShortcut

@Suite struct SystemShortcutsTests {
    static let space = UInt32(kVK_Space)
    let controlSpace = Shortcut(keyCode: space, modifiers: UInt32(controlKey))
    let commandSpace = Shortcut(keyCode: space, modifiers: UInt32(cmdKey))
    let commandOptionSpace = Shortcut(keyCode: space, modifiers: UInt32(cmdKey | optionKey))
    let optionSpace = Shortcut(keyCode: space, modifiers: UInt32(optionKey))

    /// One entry of `AppleSymbolicHotKeys`, in the shape System Settings saves.
    private func entry(enabled: Bool, keyCode: Int? = nil, appKitFlags: Int = 0) -> [String: Any] {
        guard let keyCode else { return ["enabled": enabled] }
        return [
            "enabled": enabled,
            "value": ["parameters": [32, keyCode, appKitFlags], "type": "standard"] as [String: Any],
        ]
    }

    @Test func aMacNobodyConfiguredHasTheStandardSpotlightShortcuts() {
        let system = SystemShortcuts(symbolicHotKeys: [:], enabled: [commandSpace, commandOptionSpace])
        #expect(system.conflicts(for: commandSpace) == [.spotlight])
        #expect(system.conflicts(for: commandOptionSpace) == [.spotlight])
        #expect(system.conflicts(for: optionSpace) == [])
    }

    @Test func controlSpaceCollidesWithTheInputSourceSwitchOnlyWhereTheSystemHasItOn() {
        // With one keyboard layout the switch has its standard keys but is not on.
        let oneLayout = SystemShortcuts(symbolicHotKeys: [:], enabled: [commandSpace])
        #expect(oneLayout.conflicts(for: controlSpace) == [])

        let twoLayouts = SystemShortcuts(
            symbolicHotKeys: ["60": entry(enabled: true, keyCode: 49, appKitFlags: 262_144)],
            enabled: [controlSpace, commandSpace]
        )
        #expect(twoLayouts.conflicts(for: controlSpace) == [.inputSourceSwitch])
    }

    /// As saved on the Mac this was written on: Spotlight's shortcut switched off with no keys
    /// recorded, the input-source switch switched off, the Finder search window never touched.
    @Test func switchedOffShortcutsDoNotCollide() {
        let system = SystemShortcuts(
            symbolicHotKeys: [
                "60": entry(enabled: false, keyCode: 49, appKitFlags: 262_144),
                "61": entry(enabled: false, keyCode: 49, appKitFlags: 786_432),
                "64": entry(enabled: false),
            ],
            // Control+Space is on here for something else, which is not ours to name.
            enabled: [controlSpace, commandOptionSpace]
        )
        #expect(system.conflicts(for: commandSpace) == [])
        #expect(system.conflicts(for: controlSpace) == [])
        #expect(system.conflicts(for: commandOptionSpace) == [.spotlight])
    }

    @Test func followsKeysTheUserChanged() {
        // Spotlight moved to Option+Space: 524288 is AppKit's Option flag.
        let system = SystemShortcuts(
            symbolicHotKeys: ["64": entry(enabled: true, keyCode: 49, appKitFlags: 524_288)],
            enabled: [optionSpace, commandOptionSpace]
        )
        #expect(system.conflicts(for: optionSpace) == [.spotlight])
        #expect(system.conflicts(for: commandSpace) == [])
    }

    @Test func oneShortcutCanCollideWithBoth() {
        let system = SystemShortcuts(
            symbolicHotKeys: [
                "60": entry(enabled: true, keyCode: 49, appKitFlags: 262_144),
                "64": entry(enabled: true, keyCode: 49, appKitFlags: 262_144),
            ],
            enabled: [controlSpace]
        )
        #expect(system.conflicts(for: controlSpace) == [.spotlight, .inputSourceSwitch])
    }

    @Test func turnsAppKitModifierFlagsIntoCarbonOnes() {
        #expect(SystemShortcuts.carbonModifiers(appKit: 262_144) == UInt32(controlKey))
        #expect(SystemShortcuts.carbonModifiers(appKit: 786_432) == UInt32(controlKey | optionKey))
        #expect(SystemShortcuts.carbonModifiers(appKit: 1_179_648) == UInt32(cmdKey | shiftKey))
        // The Fn flag (8388608) that arrow and function keys carry is not a modifier of ours.
        #expect(SystemShortcuts.carbonModifiers(appKit: 8_388_608 | 1_048_576) == UInt32(cmdKey))
    }

    @Test func readsThisMacsSettingsWithoutFailing() {
        let system = SystemShortcuts.read()
        // Whatever this Mac has, a key nobody binds collides with nothing.
        let unlikely = Shortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey))
        #expect(system.conflicts(for: unlikely) == [])
    }
}

@Suite struct ShortcutStoreTests {
    @Test func savesAndLoadsAndFallsBackToControlSpace() {
        let domain = "in.turtlebyte.flyhigh.tests.\(UUID().uuidString)"
        defer {
            CFPreferencesSetAppValue(ShortcutStore.key as CFString, nil, domain as CFString)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        #expect(ShortcutStore.load(domain: domain) == .default)
        #expect(Shortcut.default == Shortcut(keyCode: 49, modifiers: 4096))

        let chosen = Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | shiftKey))
        ShortcutStore.save(chosen, domain: domain)
        #expect(ShortcutStore.load(domain: domain) == chosen)
    }
}
