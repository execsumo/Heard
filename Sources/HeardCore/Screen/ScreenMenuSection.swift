import SwiftUI

/// Screen rows for the menu bar dropdown. Observes the controller (and the
/// permission center) directly: `MenuBarExtra(.window)` does not reliably
/// forward child-store `objectWillChange` events through `AppModel`.
struct ScreenMenuSection: View {
    @ObservedObject var controller: ScreenController
    @ObservedObject var permissionCenter: PermissionCenter

    @State private var appNames: [String] = []

    private var hasScreenRecordingPermission: Bool {
        permissionCenter.statuses.first(where: { $0.id == "screenCapture" })?.state == .granted
    }

    var body: some View {
        Group {
            if controller.settingsStore.settings.enabled {
                VStack(spacing: 1) {
                    if !controller.sessions.isEmpty {
                        agentCapturingLine
                    }

                    if let error = controller.lastError {
                        screenErrorRow(error)
                    } else if case .failed(let message) = controller.serverStatus {
                        screenErrorRow(message, dismissible: false)
                    }

                    if hasScreenRecordingPermission {
                        MenuBarRow(
                            title: "Capture Screen",
                            icon: "camera.viewfinder",
                            hotkey: controller.settingsStore.settings.hotkey.displayString
                        ) {
                            controller.captureNow(target: nil)
                        }

                        captureAppMenu

                        MenuBarRow(title: "Open Screenshots", icon: "folder") {
                            controller.openCapturesFolder()
                        }
                    } else {
                        MenuBarRow(
                            title: "Grant Screen Recording…",
                            icon: "rectangle.dashed.badge.record",
                            accent: true
                        ) {
                            permissionCenter.openScreenCaptureSettings()
                        }
                    }

                    ForEach(controller.sessions) { session in
                        MenuBarRow(title: "Stop screen watch", icon: "stop.circle", accent: true) {
                            controller.stopSession(id: session.id)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .onAppear { loadApps() }
                .onChange(of: hasScreenRecordingPermission) { _, granted in
                    if granted { loadApps() }
                }
            }
        }
    }

    private var agentCapturingLine: some View {
        HStack(alignment: .center, spacing: 8) {
            StatusDot(color: HeardTheme.Terminal.bad, pulsing: true)
            Text("Agent is capturing your screen")
                .font(HeardFont.bodyMedium)
                .foregroundStyle(HeardTheme.Terminal.bad)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Rectangle().fill(HeardTheme.Terminal.badSoft))
        .overlay(Rectangle().stroke(HeardTheme.Terminal.bad.opacity(0.35), lineWidth: HeardTheme.Stroke.hairline))
    }

    private func screenErrorRow(_ message: String, dismissible: Bool = true) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HeardTheme.Terminal.bad)
                .font(HeardFont.caption)
            Text(message)
                .font(HeardFont.caption)
                .foregroundStyle(HeardTheme.Terminal.ink)
                .lineLimit(2)
            Spacer(minLength: 4)
            if dismissible {
                Button("Dismiss") { controller.dismissError() }
                    .buttonStyle(.plain)
                    .font(HeardFont.mono(11, .medium))
                    .foregroundStyle(HeardTheme.Terminal.accent)
            }
        }
        .padding(8)
        .background(Rectangle().fill(HeardTheme.Terminal.badSoft))
        .overlay(Rectangle().stroke(HeardTheme.Terminal.bad.opacity(0.35), lineWidth: HeardTheme.Stroke.hairline))
    }

    private var captureAppMenu: some View {
        Menu {
            if appNames.isEmpty {
                Text("No apps available")
            } else {
                ForEach(appNames, id: \.self) { name in
                    Button(name) { controller.captureNow(target: .app(name)) }
                }
            }
        } label: {
            ScreenMenuRowLabel(title: "Capture App", icon: "square.on.square")
        }
        .menuStyle(.button)
        .buttonStyle(MenuBarRowStyle())
        .menuIndicator(.hidden)
    }

    private func loadApps() {
        guard hasScreenRecordingPermission else { return }
        Task {
            let fetched = await controller.applications()
            var seen = Set<String>()
            appNames = fetched.compactMap { window in
                seen.insert(window.appName).inserted ? window.appName : nil
            }
        }
    }
}

/// `MenuBarRow`'s label without its button, for use as a `Menu` label.
private struct ScreenMenuRowLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(HeardFont.body)
                .foregroundStyle(HeardTheme.Terminal.ink2)
                .frame(width: 18, alignment: .center)
            Text(title)
                .font(HeardFont.bodyMedium)
                .foregroundStyle(HeardTheme.Terminal.ink)
            Spacer()
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }
}
