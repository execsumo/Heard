import AppKit
import Foundation
import HeardCore
import SeenKit

// MARK: - Screen Settings Tests

private func ssFreshDefaults(prefix: String) -> (defaults: UserDefaults, suite: String) {
    let suite = "heard.tests.\(prefix).\(UUID().uuidString)"
    return (UserDefaults(suiteName: suite)!, suite)
}

@MainActor func runScreenSettingsTests() {
    print("\n🖥️ Screen Settings Tests")

    test("Screen is on by default with Seen's defaults") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenDefaults")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyEmpty")
        defer { legacy.removePersistentDomain(forName: legacySuite) }

        let store = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expectEqual(store.settings, ScreenSettings())
        try expect(store.settings.enabled)
        try expectEqual(store.settings.hotkey, ScreenSettings.defaultHotkey)
        try expectEqual(store.settings.saveDirectoryPath, SeenPaths.defaultSaveDirectory.path)
        try expectEqual(store.settings.output, .both)
        // Saved at once, so a later legacy import can never re-run.
        try expect(defaults.data(forKey: "screenSettings") != nil)
    }

    test("Imports legacy save directory") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenImportPath")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyPath")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set("/tmp/legacy-captures", forKey: "saveDirectoryPath")

        let store = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expect(store.settings.enabled)
        try expectEqual(store.settings.saveDirectoryPath, "/tmp/legacy-captures")
    }

    test("Imports each legacy captureOutput value") {
        for (raw, expected) in [("image", ScreenSettings.Output.image),
                                ("text", ScreenSettings.Output.text),
                                ("both", ScreenSettings.Output.both)] {
            let (defaults, suite) = ssFreshDefaults(prefix: "screenImportOutput")
            defer { defaults.removePersistentDomain(forName: suite) }
            let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyOutput")
            defer { legacy.removePersistentDomain(forName: legacySuite) }
            legacy.set(raw, forKey: "captureOutput")

            let store = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
            try expect(store.settings.enabled)
            try expectEqual(store.settings.output, expected)
        }
    }

    test("Legacy Carbon modifiers convert to NSEvent flags") {
        // 6400 = control 0x1000 | option 0x800 | command 0x100.
        try expectEqual(
            ScreenSettingsStore.nseventModifiers(fromCarbon: 6400),
            NSEvent.ModifierFlags([.control, .option, .command])
        )
        try expectEqual(
            ScreenSettingsStore.nseventModifiers(fromCarbon: 0x200 | 0x100),
            NSEvent.ModifierFlags([.shift, .command])
        )
        try expectEqual(ScreenSettingsStore.nseventModifiers(fromCarbon: 0), NSEvent.ModifierFlags([]))
    }

    test("Imports legacy hotkey code and Carbon modifiers") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenImportHotkey")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyHotkey")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set(2, forKey: "hotkeyCode") // D
        legacy.set(6400, forKey: "hotkeyModifiers")

        let store = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expect(store.settings.enabled)
        try expectEqual(
            store.settings.hotkey,
            HotkeyCombo(keyCode: 2, modifiers: [.control, .option, .command])
        )
    }

    test("A lone legacy hotkey key takes Seen's default for the other half") {
        // Only the code was stored: modifiers default to ⌃⌥⌘ (6400).
        let (defaultsA, suiteA) = ssFreshDefaults(prefix: "screenImportCodeOnly")
        defer { defaultsA.removePersistentDomain(forName: suiteA) }
        let (legacyA, legacySuiteA) = ssFreshDefaults(prefix: "screenLegacyCodeOnly")
        defer { legacyA.removePersistentDomain(forName: legacySuiteA) }
        legacyA.set(5, forKey: "hotkeyCode")
        let storeA = ScreenSettingsStore(defaults: defaultsA, legacyDefaults: legacyA)
        try expectEqual(
            storeA.settings.hotkey,
            HotkeyCombo(keyCode: 5, modifiers: [.control, .option, .command])
        )

        // Only the modifiers were stored: code defaults to S (1).
        let (defaultsB, suiteB) = ssFreshDefaults(prefix: "screenImportModsOnly")
        defer { defaultsB.removePersistentDomain(forName: suiteB) }
        let (legacyB, legacySuiteB) = ssFreshDefaults(prefix: "screenLegacyModsOnly")
        defer { legacyB.removePersistentDomain(forName: legacySuiteB) }
        legacyB.set(0x200, forKey: "hotkeyModifiers") // shift only
        let storeB = ScreenSettingsStore(defaults: defaultsB, legacyDefaults: legacyB)
        try expectEqual(
            storeB.settings.hotkey,
            HotkeyCombo(keyCode: 1, modifiers: [.shift])
        )
    }

    test("Saved false survives a reload and is not overwritten by a later import") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenSavedOff")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacySavedOff")
        defer { legacy.removePersistentDomain(forName: legacySuite) }

        let first = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        first.setEnabled(false)
        try expect(!first.settings.enabled)

        // A legacy preference appearing afterwards must not re-enable Screen
        // or overwrite the saved value: the import already ran on first launch.
        legacy.set("/tmp/should-not-import", forKey: "saveDirectoryPath")
        let second = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expect(!second.settings.enabled)
        try expectEqual(second.settings.saveDirectoryPath, SeenPaths.defaultSaveDirectory.path)
    }

    test("Import runs only once") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenImportOnce")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyOnce")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set("/tmp/first", forKey: "saveDirectoryPath")

        let first = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expectEqual(first.settings.saveDirectoryPath, "/tmp/first")

        // Changing the legacy suite afterwards must not re-import.
        legacy.set("/tmp/second", forKey: "saveDirectoryPath")
        let second = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expectEqual(second.settings.saveDirectoryPath, "/tmp/first")
    }

    test("Legacy Seen defaults are never modified") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenImportReadOnly")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyReadOnly")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set("/tmp/legacy", forKey: "saveDirectoryPath")
        legacy.set(6400, forKey: "hotkeyModifiers")

        _ = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expectEqual(legacy.string(forKey: "saveDirectoryPath"), "/tmp/legacy")
        try expectEqual(legacy.integer(forKey: "hotkeyModifiers"), 6400)
        try expect(legacy.data(forKey: "screenSettings") == nil)
    }

    test("Imported hotkey colliding with a Heard hotkey falls back to Screen's default") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenImportCollision")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyCollision")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        // Legacy ⌃⇧D — the same combo Heard uses for dictation.
        legacy.set(2, forKey: "hotkeyCode")
        legacy.set(0x1000 | 0x200, forKey: "hotkeyModifiers")

        let store = ScreenSettingsStore(
            defaults: defaults,
            legacyDefaults: legacy,
            conflictingHotkeys: [HotkeyCombo.default]
        )
        try expectEqual(store.settings.hotkey, ScreenSettings.defaultHotkey)
        try expect(store.settings.enabled)
    }

    test("A taken Screen default falls back without any legacy preferences") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenDefaultTakenNoLegacy")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyDefaultTaken")
        defer { legacy.removePersistentDomain(forName: legacySuite) }

        // No legacy preferences at all: the collision check must still run,
        // because Heard's own dictation/meeting-note hotkey may already be ⌃⌥⌘S.
        let store = ScreenSettingsStore(
            defaults: defaults,
            legacyDefaults: legacy,
            conflictingHotkeys: [ScreenSettings.defaultHotkey]
        )
        try expectEqual(
            store.settings.hotkey,
            HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift])
        )
    }

    test("A legacy collision falls past a taken default to the next fallback") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenLegacyFallback")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyFallbackPrefs")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        // Legacy ⌃⇧D — dictation's combo.
        legacy.set(2, forKey: "hotkeyCode")
        legacy.set(0x1000 | 0x200, forKey: "hotkeyModifiers")

        let store = ScreenSettingsStore(
            defaults: defaults,
            legacyDefaults: legacy,
            conflictingHotkeys: [HotkeyCombo.default, ScreenSettings.defaultHotkey]
        )
        try expectEqual(
            store.settings.hotkey,
            HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift])
        )
    }

    test("Taken default and first fallback give the second fallback") {
        let (defaults, suite) = ssFreshDefaults(prefix: "screenSecondFallback")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacySecondFallback")
        defer { legacy.removePersistentDomain(forName: legacySuite) }

        let store = ScreenSettingsStore(
            defaults: defaults,
            legacyDefaults: legacy,
            conflictingHotkeys: [
                ScreenSettings.defaultHotkey,
                HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift]),
            ]
        )
        try expectEqual(
            store.settings.hotkey,
            HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift, .command])
        )
    }

    test("Settings survive a JSON round trip and reload") {
        let original = ScreenSettings(
            enabled: true,
            hotkey: HotkeyCombo(keyCode: 45, modifiers: [.control, .shift]),
            saveDirectoryPath: "/tmp/screen-captures",
            output: .image
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ScreenSettings.self, from: data)
        try expectEqual(decoded, original)

        let (defaults, suite) = ssFreshDefaults(prefix: "screenRoundTrip")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (legacy, legacySuite) = ssFreshDefaults(prefix: "screenLegacyRoundTrip")
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        let first = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        first.setEnabled(true)
        first.setHotkey(original.hotkey)
        first.setSaveDirectory(original.saveDirectoryPath)
        first.setOutput(.text)

        let second = ScreenSettingsStore(defaults: defaults, legacyDefaults: legacy)
        try expectEqual(second.settings.enabled, true)
        try expectEqual(second.settings.hotkey, original.hotkey)
        try expectEqual(second.settings.saveDirectoryPath, original.saveDirectoryPath)
        try expectEqual(second.settings.output, .text)
    }

    test("Missing JSON keys fall back to defaults") {
        let onlyEnabled = try JSONDecoder().decode(
            ScreenSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        try expect(onlyEnabled.enabled)
        try expectEqual(onlyEnabled.hotkey, ScreenSettings.defaultHotkey)
        try expectEqual(onlyEnabled.saveDirectoryPath, SeenPaths.defaultSaveDirectory.path)
        try expectEqual(onlyEnabled.output, .both)

        let empty = try JSONDecoder().decode(ScreenSettings.self, from: Data("{}".utf8))
        try expectEqual(empty, ScreenSettings())
        try expect(empty.enabled)

        let onlyOutput = try JSONDecoder().decode(
            ScreenSettings.self, from: Data(#"{"output":"text"}"#.utf8))
        try expectEqual(onlyOutput.output, .text)
        // A missing enabled key decodes to true (on by default); only a
        // saved false stays false.
        try expect(onlyOutput.enabled)

        // An unrecognised output string also falls back instead of failing.
        let unknown = try JSONDecoder().decode(
            ScreenSettings.self, from: Data(#"{"output":"everything"}"#.utf8))
        try expectEqual(unknown.output, .both)
    }

    test("Status decision covers enabled × conflict") {
        try expectEqual(ScreenController.resolveStatus(enabled: false, standaloneSeenRunning: false), .off)
        try expectEqual(ScreenController.resolveStatus(enabled: false, standaloneSeenRunning: true), .off)
        try expectEqual(ScreenController.resolveStatus(enabled: true, standaloneSeenRunning: true), .conflict)
        try expectEqual(ScreenController.resolveStatus(enabled: true, standaloneSeenRunning: false), .starting)
    }
}
