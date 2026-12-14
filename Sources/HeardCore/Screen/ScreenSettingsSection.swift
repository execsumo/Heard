import AppKit
import SwiftUI

extension SettingsView {
    // MARK: Screen

    var screenSection: some View {
        paneScroll("Screen") {
            sectionGroup("Agent Access") {
                SettingsCard {
                    ToggleRow(
                        title: "Enable Screen",
                        subtitle: "Lets coding agents you connect capture your screen and read its text. An agent may send what it receives to its provider.",
                        isOn: Binding(
                            get: { model.screen.settingsStore.settings.enabled },
                            set: { model.screen.setEnabled($0) }
                        )
                    )
                    CardRow(isLast: true) {
                        HStack(spacing: HeardTheme.Spacing.md) {
                            StatusDot(color: screenStatusColor, pulsing: screenStatusPulsing)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(screenStatusText)
                                    .font(HeardFont.bodyMedium)
                                    .foregroundStyle(HeardTheme.Terminal.ink)
                                if !model.screen.sessions.isEmpty {
                                    Text("\(model.screen.sessions.count) active watch session\(model.screen.sessions.count == 1 ? "" : "s")")
                                        .font(HeardFont.caption)
                                        .foregroundStyle(HeardTheme.Terminal.mute)
                                }
                                if let error = model.screen.lastError {
                                    Text(error)
                                        .font(HeardFont.caption)
                                        .foregroundStyle(HeardTheme.Terminal.bad)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer()
                        }
                    }
                }
            }

            sectionGroup("Permissions") {
                SettingsCard {
                    if let permission = model.permissionCenter.statuses.first(where: { $0.id == "screenCapture" }) {
                        CardRow(isLast: true) {
                            PermissionRow(permission: permission, model: model)
                        }
                    } else {
                        CardRow(isLast: true) {
                            Text("Checking permissions…")
                                .font(HeardFont.body)
                                .foregroundStyle(HeardTheme.Terminal.mute)
                        }
                    }
                }
            }

            sectionGroup("Capture") {
                SettingsCard {
                    CardRow(isLast: false) {
                        HStack {
                            Text("Capture Hotkey")
                                .font(HeardFont.bodyMedium)
                                .foregroundStyle(HeardTheme.Terminal.ink)
                            Spacer()
                            Text(model.screen.settingsStore.settings.hotkey.displayString)
                                .font(HeardFont.mono(11, .medium))
                                .foregroundStyle(HeardTheme.Terminal.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Rectangle().fill(HeardTheme.Terminal.surfaceAlt))
                                .overlay(Rectangle().stroke(HeardTheme.Terminal.border, lineWidth: HeardTheme.Stroke.hairline))
                            Button("Set Hotkey") { hotkeyTarget = .screen }
                                .buttonStyle(TerminalButtonStyle(.secondary, size: .sm))
                        }
                    }
                    .disabled(!model.screen.settingsStore.settings.enabled)

                    CardRow(isLast: false) {
                        VStack(alignment: .leading, spacing: HeardTheme.Spacing.sm) {
                            Text("What to Copy")
                                .font(HeardFont.bodyMedium)
                                .foregroundStyle(HeardTheme.Terminal.ink)
                            Text("What the hotkey and menu put on your clipboard. Agents choose their own output per request.")
                                .font(HeardFont.caption)
                                .foregroundStyle(HeardTheme.Terminal.mute)
                                .fixedSize(horizontal: false, vertical: true)
                            TerminalSegmented(
                                options: [
                                    (label: "Image + Text", value: ScreenSettings.Output.both),
                                    (label: "Image Only", value: ScreenSettings.Output.image),
                                    (label: "Text Only", value: ScreenSettings.Output.text),
                                ],
                                selection: Binding(
                                    get: { model.screen.settingsStore.settings.output },
                                    set: { model.screen.updateOutput($0) }
                                )
                            )
                            .frame(maxWidth: 360, alignment: .leading)
                        }
                    }
                    .disabled(!model.screen.settingsStore.settings.enabled)

                    CardRow(isLast: true) {
                        HStack(spacing: HeardTheme.Spacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Screenshots Folder")
                                    .font(HeardFont.bodyMedium)
                                    .foregroundStyle(HeardTheme.Terminal.ink)
                                Text(model.screen.settingsStore.settings.saveDirectoryPath)
                                    .font(HeardFont.caption)
                                    .foregroundStyle(HeardTheme.Terminal.mute)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                            Button("Choose…") { chooseScreenSaveDirectory() }
                                .buttonStyle(TerminalButtonStyle(.secondary, size: .sm))
                        }
                    }
                    .disabled(!model.screen.settingsStore.settings.enabled)
                }
            }

            sectionGroup("Connect Your Agent") {
                SettingsCard {
                    CardRow(isLast: true) {
                        HStack(spacing: HeardTheme.Spacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Run this command in your terminal to connect your coding agent.")
                                    .font(HeardFont.caption)
                                    .foregroundStyle(HeardTheme.Terminal.mute)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("seen setup")
                                    .font(HeardFont.mono(11, .medium))
                                    .foregroundStyle(HeardTheme.Terminal.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Rectangle().fill(HeardTheme.Terminal.surfaceAlt))
                                    .overlay(Rectangle().stroke(HeardTheme.Terminal.border, lineWidth: HeardTheme.Stroke.hairline))
                            }
                            Spacer()
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                _ = NSPasteboard.general.setString("seen setup", forType: .string)
                            }
                            .buttonStyle(TerminalButtonStyle(.secondary, size: .sm))
                        }
                    }
                }
            }
        }
    }

    private var screenStatusText: String {
        switch model.screen.serverStatus {
        case .off: return "Off"
        case .starting: return "Starting…"
        case .running: return "Running — agents can capture your screen"
        case .conflict: return "Standalone Seen is running. Screen will start when it quits."
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private var screenStatusColor: Color {
        switch model.screen.serverStatus {
        case .off: return HeardTheme.Terminal.mute
        case .starting: return HeardTheme.Terminal.warn
        case .running: return HeardTheme.Terminal.good
        case .conflict: return HeardTheme.Terminal.warn
        case .failed: return HeardTheme.Terminal.bad
        }
    }

    private var screenStatusPulsing: Bool {
        if case .starting = model.screen.serverStatus { return true }
        return !model.screen.sessions.isEmpty
    }

    private func chooseScreenSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(
            fileURLWithPath: model.screen.settingsStore.settings.saveDirectoryPath,
            isDirectory: true
        )
        panel.prompt = "Choose"
        panel.message = "Select folder for screenshots"
        if panel.runModal() == .OK, let url = panel.url {
            model.screen.updateSaveDirectory(url.path)
        }
    }
}
