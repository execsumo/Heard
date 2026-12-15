import AppKit
import Combine
import Foundation
import SeenKit

/// User-editable Screen preferences. Persisted as one JSON value so the
/// standalone Seen import below runs at most once.
public struct ScreenSettings: Codable, Equatable {
    /// What human-triggered captures (hotkey, menu) put on the clipboard.
    /// String-backed so the JSON stays the same spellings Seen used.
    public enum Output: String, Codable, CaseIterable, Hashable, Sendable {
        case both, image, text

        public var requestOutput: CaptureRequest.Output {
            switch self {
            case .both: return .both
            case .image: return .image
            case .text: return .text
            }
        }

        public init(requestOutput: CaptureRequest.Output) {
            switch requestOutput {
            case .both: self = .both
            case .image: self = .image
            case .text: self = .text
            }
        }
    }

    public var enabled: Bool
    public var hotkey: HotkeyCombo
    public var saveDirectoryPath: String
    public var output: Output

    /// ⌃⌥⌘S — standalone Seen's default capture shortcut.
    public static let defaultHotkey = HotkeyCombo(
        keyCode: 1,
        modifiers: [.control, .option, .command]
    )

    /// Fallbacks for `defaultHotkey`, in order, when it collides with one of
    /// Heard's other hotkeys: ⌃⌥⇧S, then ⌃⌥⇧⌘S.
    public static let fallbackHotkeys: [HotkeyCombo] = [
        HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift]),
        HotkeyCombo(keyCode: 1, modifiers: [.control, .option, .shift, .command]),
    ]

    public init(
        enabled: Bool = true,
        hotkey: HotkeyCombo = ScreenSettings.defaultHotkey,
        saveDirectoryPath: String = SeenPaths.defaultSaveDirectory.path,
        output: Output = .both
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.saveDirectoryPath = saveDirectoryPath
        self.output = output
    }

    // Tolerant decoding: settings written by an older build may omit keys
    // added later, and each missing key falls back to its default instead of
    // discarding the whole value.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hotkey = try container.decodeIfPresent(HotkeyCombo.self, forKey: .hotkey) ?? Self.defaultHotkey
        saveDirectoryPath = try container.decodeIfPresent(String.self, forKey: .saveDirectoryPath)
            ?? SeenPaths.defaultSaveDirectory.path
        if let raw = try? container.decode(String.self, forKey: .output),
           let decoded = Output(rawValue: raw) {
            output = decoded
        } else {
            output = .both
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(hotkey, forKey: .hotkey)
        try container.encode(saveDirectoryPath, forKey: .saveDirectoryPath)
        try container.encode(output.rawValue, forKey: .output)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hotkey, saveDirectoryPath, output
    }
}

/// Screen preferences store. On first launch (no saved value) it imports the
/// standalone Seen app's preferences — read-only — and saves the result at
/// once, so the import happens exactly once and Heard's own value wins
/// afterwards.
@MainActor
public final class ScreenSettingsStore: ObservableObject {
    @Published public private(set) var settings: ScreenSettings {
        didSet { persist() }
    }

    private let defaults: UserDefaults

    public nonisolated static let screenSettingsKey = "screenSettings"
    public nonisolated static let legacySuiteName = "com.execsumo.seen"
    /// Carbon modifier flags Seen stored when only one hotkey key was ever set:
    /// controlKey | optionKey | cmdKey = ⌃⌥⌘ (6400).
    static let defaultLegacyCarbonModifiers = 6400

    /// - Parameters:
    ///   - defaults: Heard's defaults, where the JSON value lives.
    ///   - legacyDefaults: standalone Seen's defaults suite (`com.execsumo.seen`),
    ///     read once for the first-launch import. Never written to.
    ///   - conflictingHotkeys: Heard's other hotkeys (dictation, meeting note);
    ///     a Screen hotkey matching one falls back to the first free entry of
    ///     `ScreenSettings.defaultHotkey` + `ScreenSettings.fallbackHotkeys`.
    public init(
        defaults: UserDefaults = .standard,
        legacyDefaults: UserDefaults? = UserDefaults(suiteName: ScreenSettingsStore.legacySuiteName),
        conflictingHotkeys: [HotkeyCombo] = []
    ) {
        self.defaults = defaults

        if let data = defaults.data(forKey: Self.screenSettingsKey),
           let decoded = try? JSONDecoder().decode(ScreenSettings.self, from: data) {
            settings = decoded
            return
        }

        var imported = ScreenSettings()

        let legacyKeys = ["saveDirectoryPath", "hotkeyCode", "hotkeyModifiers", "captureOutput"]
        let hasLegacyPreferences = legacyKeys.contains { legacyDefaults?.object(forKey: $0) != nil }

        if hasLegacyPreferences {
            if let legacyDefaults {
                if let path = legacyDefaults.string(forKey: "saveDirectoryPath"), !path.isEmpty {
                    imported.saveDirectoryPath = path
                }

                // Legacy hotkey values default independently: if only one of
                // code/modifiers was ever stored, the other takes Seen's default
                // (S, ⌃⌥⌘) rather than the 0 UserDefaults returns for missing keys.
                let codePresent = legacyDefaults.object(forKey: "hotkeyCode") != nil
                let modifiersPresent = legacyDefaults.object(forKey: "hotkeyModifiers") != nil
                if codePresent || modifiersPresent {
                    let rawCode = codePresent ? legacyDefaults.integer(forKey: "hotkeyCode") : 1
                    let carbonModifiers = modifiersPresent
                        ? legacyDefaults.integer(forKey: "hotkeyModifiers")
                        : Self.defaultLegacyCarbonModifiers
                    let keyCode = UInt16(max(0, min(rawCode, Int(UInt16.max))))
                    imported.hotkey = HotkeyCombo(
                        keyCode: keyCode,
                        modifiers: Self.nseventModifiers(fromCarbon: carbonModifiers)
                    )
                }

                if let outputString = legacyDefaults.string(forKey: "captureOutput") {
                    switch outputString {
                    case "image": imported.output = .image
                    case "text": imported.output = .text
                    default: imported.output = .both
                    }
                }
            }
        }

        // Runs even without legacy preferences: an existing Heard user may
        // already have bound the Screen default to another shortcut.
        if conflictingHotkeys.contains(imported.hotkey) {
            let candidates = [ScreenSettings.defaultHotkey] + ScreenSettings.fallbackHotkeys
            imported.hotkey = candidates.first { !conflictingHotkeys.contains($0) }
                ?? ScreenSettings.defaultHotkey
        }

        settings = imported
        // Save at once (didSet does not fire for initialization) so the
        // legacy import can never run a second time.
        persist()
    }

    public func setEnabled(_ enabled: Bool) {
        settings.enabled = enabled
    }

    public func setHotkey(_ hotkey: HotkeyCombo) {
        settings.hotkey = hotkey
    }

    public func setSaveDirectory(_ path: String) {
        settings.saveDirectoryPath = path
    }

    public func setOutput(_ output: ScreenSettings.Output) {
        settings.output = output
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.screenSettingsKey)
    }

    /// Converts Carbon modifier flags (what `RegisterEventHotKey` consumes and
    /// Seen persisted) to `NSEvent.ModifierFlags`: control 0x1000, option 0x800,
    /// shift 0x200, command 0x100.
    public nonisolated static func nseventModifiers(fromCarbon carbon: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & 0x1000 != 0 { flags.formUnion(.control) }
        if carbon & 0x0800 != 0 { flags.formUnion(.option) }
        if carbon & 0x0200 != 0 { flags.formUnion(.shift) }
        if carbon & 0x0100 != 0 { flags.formUnion(.command) }
        return flags
    }
}
