import AppKit
import Combine
import Foundation
import SeenKit

/// Liveness of the agent-facing socket server, including the two Heard-side
/// states SeenKit's `ServerStatus` does not model: Screen switched off, and
/// the standalone Seen app owning the socket instead.
public enum ScreenServerStatus: Equatable, Sendable {
    case off
    case starting
    case running
    case conflict
    case failed(String)
}

/// Composition root for Screen: builds the SeenKit services behind
/// `ScreenSettingsStore` (Seen's `Composition`, plus live enable/disable).
/// Nothing listens, captures, or watches for sessions until `start()` finds
/// Screen enabled and no standalone Seen holding the socket and hotkey.
@MainActor
public final class ScreenController: ObservableObject {
    @Published public private(set) var serverStatus: ScreenServerStatus = .off
    @Published public private(set) var sessions: [SessionInfo] = []
    @Published public private(set) var lastCaptureAt: Date?
    @Published public var lastError: String?

    public let settingsStore: ScreenSettingsStore

    private let configBox: CaptureConfigBox
    private let coordinator: any CaptureCoordinating
    private let capturer: any ScreenCapturing
    // Concrete type, not `SessionManaging`: suspend()/resume() are not on
    // the protocol (see the SeenKit contract).
    private let sessionManager: SessionManager
    private let pipeline = PushPipeline()
    private let server: UDSHTTPServer

    private var hotkeyManager: HotkeyManager?
    private var applyTask: Task<Void, Never>?
    private var workspaceObservation: NSKeyValueObservation?
    private var observerRegistrationTask: Task<Void, Never>?
    private var sessionsGeneration = 0
    private var didStart = false
    private var cancellables = Set<AnyCancellable>()

    /// Heard's Carbon hotkey slots: 1 dictation, 2 meeting note, 3 Screen.
    static let hotkeyID: UInt32 = 3

    public init(conflictingHotkeys: [HotkeyCombo] = []) {
        let settingsStore = ScreenSettingsStore(conflictingHotkeys: conflictingHotkeys)
        self.settingsStore = settingsStore

        let configBox = CaptureConfigBox(CaptureConfiguration(
            saveDirectoryPath: settingsStore.settings.saveDirectoryPath
        ))
        self.configBox = configBox
        let configurationProvider: @Sendable () -> CaptureConfiguration = { configBox.current() }

        let capturer = ScreenCaptureKitCapturer()
        self.capturer = capturer

        let coordinator = CaptureCoordinator(
            capturer: capturer,
            recognizer: VisionTextRecognizer(),
            encoder: ImageIOEncoder(),
            store: DirectoryCaptureStore(configurationProvider: configurationProvider),
            configurationProvider: configurationProvider
        )
        self.coordinator = coordinator

        // Session lifecycle events fan out through the coordinator's observers
        // so the menu/session UI reflects them alongside one-shot captures.
        let sessionManager = SessionManager(
            coordinator: coordinator,
            eventSink: { event in Task { await coordinator.emit(event) } }
        )
        self.sessionManager = sessionManager

        self.server = UDSHTTPServer(router: APIRouter(
            coordinator: coordinator,
            sessions: sessionManager,
            capturer: capturer,
            configurationProvider: configurationProvider
        ))

        // Views observing the controller must re-render on settings changes.
        settingsStore.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        observerRegistrationTask = Task { [coordinator, weak self] in
            await coordinator.observeEvents { [weak self] event in
                Task { @MainActor [weak self] in
                    await self?.handle(event)
                }
            }
        }
    }

    /// Brings Screen up if enabled — called once from `AppModel.bootstrap()`.
    public func start() {
        guard !didStart else { return }
        didStart = true
        registerWorkspaceObservers()
        scheduleApply()
    }

    /// Synchronous best-effort shutdown for app termination, when there is
    /// no time to await the server's actor `stop()`: deactivates the hotkey
    /// and unlinks our socket file if it is still ours.
    public func stopForTermination() {
        hotkeyManager?.deactivate()
        server.stopForTermination()
    }

    // MARK: - Settings

    public func setEnabled(_ enabled: Bool) {
        settingsStore.setEnabled(enabled)
        scheduleApply()
    }

    public func updateHotkey(_ hotkey: HotkeyCombo) {
        settingsStore.setHotkey(hotkey)
        let manager = ensureHotkeyManager()
        manager.updateHotkey(hotkey)
        // updateHotkey only re-registers when the old registration was
        // active; if that registration had failed, activate() here is what
        // registers the new combo while Screen is running.
        if serverStatus == .running {
            manager.activate()
        }
    }

    public func updateSaveDirectory(_ path: String) {
        settingsStore.setSaveDirectory(path)
        var configuration = configBox.current()
        configuration.saveDirectoryPath = path
        configBox.update(configuration)
    }

    public func updateOutput(_ output: ScreenSettings.Output) {
        settingsStore.setOutput(output)
    }

    // MARK: - Human captures

    /// Hotkey/menu capture: full human resolution, clipboard only.
    public func captureNow(target: CaptureRequest.Target? = nil) {
        Task { [weak self] in
            await self?.performHumanCapture(target: target)
        }
    }

    private func performHumanCapture(target: CaptureRequest.Target?) async {
        guard settingsStore.settings.enabled else { return }
        let request = HumanCapture.request(
            target: target,
            output: settingsStore.settings.output.requestOutput
        )
        do {
            let result = try await coordinator.perform(request)
            try await pipeline.push(result, to: .clipboard)
            lastCaptureAt = result.timestamp
        } catch {
            lastError = Self.message(for: error)
        }
    }

    public func applications() async -> [AppWindowInfo] {
        do {
            return try await capturer.applications()
        } catch {
            lastError = Self.message(for: error)
            return []
        }
    }

    public func openCapturesFolder() {
        let url = URL(fileURLWithPath: settingsStore.settings.saveDirectoryPath)
        // The directory is only created on the first capture otherwise.
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    public func stopSession(id: UUID) {
        Task { [weak self] in
            guard let self else { return }
            try? await sessionManager.stop(id: id)
            await refreshSessions()
        }
    }

    public func dismissError() {
        lastError = nil
    }

    // MARK: - Enable/disable state machine

    /// The pure half of the state decision, exposed for tests. `.starting`
    /// means "enabled and unblocked — bring the server up"; the async outcome
    /// (`.running` / `.failed`) replaces it in `applyDesiredState()`.
    public nonisolated static func resolveStatus(
        enabled: Bool,
        standaloneSeenRunning: Bool
    ) -> ScreenServerStatus {
        guard enabled else { return .off }
        return standaloneSeenRunning ? .conflict : .starting
    }

    /// Whether the standalone Seen app (bundle `com.execsumo.seen`) is running.
    /// It owns the socket and its own hotkey; Heard must yield to it.
    public nonisolated static func standaloneSeenIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.execsumo.seen")
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    /// Serializes enable/disable/conflict transitions onto one task chain so
    /// rapid toggles settle in the last state requested: each queued apply
    /// waits for the previous one, then re-reads the live settings.
    private func scheduleApply() {
        guard didStart else { return }
        let previous = applyTask
        applyTask = Task { [weak self] in
            if let previous { await previous.value }
            guard let self else { return }
            await self.applyDesiredState()
        }
    }

    private func applyDesiredState() async {
        let preliminary = Self.resolveStatus(
            enabled: settingsStore.settings.enabled,
            standaloneSeenRunning: settingsStore.settings.enabled && Self.standaloneSeenIsRunning()
        )

        switch preliminary {
        case .off, .conflict:
            serverStatus = preliminary
            clearSessions()
            hotkeyManager?.deactivate()
            // Suspend first so no session can start (or survive) while the
            // listener is being torn down. Resumed only after a later
            // successful start() below.
            await sessionManager.suspend()
            await server.stop()

        case .starting:
            if serverStatus == .running {
                ensureHotkeyManager().activate()
                return
            }
            serverStatus = .starting
            // Register before binding so early session events are not dropped.
            await observerRegistrationTask?.value
            // Keep the gate closed until the server is up and the desired
            // state has been re-checked after start().
            await sessionManager.suspend()
            // Recheck immediately before binding: Seen may have launched
            // while the previous transition was still draining.
            if Self.standaloneSeenIsRunning() {
                serverStatus = .conflict
                clearSessions()
                return
            }
            do {
                try await server.start()
            } catch {
                if Self.standaloneSeenIsRunning() {
                    serverStatus = .conflict
                    clearSessions()
                } else {
                    serverStatus = .failed(Self.message(for: error))
                }
                hotkeyManager?.deactivate()
                return
            }
            // Re-evaluate live state now that start() has returned: the
            // user may have disabled Screen, or Seen may have launched,
            // while it was suspending at the bind.
            let desired = Self.resolveStatus(
                enabled: settingsStore.settings.enabled,
                standaloneSeenRunning: settingsStore.settings.enabled && Self.standaloneSeenIsRunning()
            )
            guard desired == .starting else {
                clearSessions()
                serverStatus = desired
                hotkeyManager?.deactivate()
                await sessionManager.suspend()
                await server.stop()
                return
            }
            await sessionManager.resume()
            serverStatus = .running
            lastError = nil
            ensureHotkeyManager().activate()

        case .running, .failed:
            break
        }
    }

    /// Empties the published sessions and invalidates any in-flight
    /// `refreshSessions()` snapshot, so a stale one cannot resurrect them.
    private func clearSessions() {
        sessionsGeneration += 1
        sessions = []
    }

    private func ensureHotkeyManager() -> HotkeyManager {
        if let hotkeyManager { return hotkeyManager }
        let manager = HotkeyManager(
            id: Self.hotkeyID,
            hotkey: settingsStore.settings.hotkey,
            onPressed: { [weak self] in self?.captureNow(target: nil) }
        )
        hotkeyManager = manager
        return manager
    }

    private func registerWorkspaceObservers() {
        guard workspaceObservation == nil else { return }
        // Standalone Seen is LSUIElement, so NSWorkspace does not post
        // didLaunch/didTerminate for it; observe runningApplications instead.
        // KVO does not guarantee a main-thread callback, so hop explicitly.
        // The change only carries the inserted or removed apps, so re-query.
        workspaceObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // No cached liveness to desync: compare the live check with
                // the live status. scheduleApply() chains behind any apply
                // already in progress, which then re-reads live state, so a
                // change landing mid-apply is not lost.
                guard settingsStore.settings.enabled else { return }
                let seenIsRunning = Self.standaloneSeenIsRunning()
                let isConflict = serverStatus == .conflict
                guard seenIsRunning != isConflict else { return }
                scheduleApply()
            }
        }
    }

    // MARK: - Coordinator events

    private func handle(_ event: CaptureEvent) async {
        switch event {
        case .captureCompleted(let result):
            lastCaptureAt = result.timestamp
            await refreshSessions()
        case .captureFailed:
            // Agent-originated failures (e.g. an unknown app name) are reported
            // to the agent; human captures report their own failure in
            // performHumanCapture. Neither belongs in lastError here.
            break
        case .sessionStarted(let info):
            // A start_watch already in flight when Screen was turned off (or a
            // conflict began) can land after the manager was suspended; stop it here.
            if serverStatus != .running && serverStatus != .starting {
                try? await sessionManager.stop(id: info.id)
            }
            await refreshSessions()
        case .sessionEnded:
            await refreshSessions()
        }
    }

    private func refreshSessions() async {
        sessionsGeneration += 1
        let generation = sessionsGeneration
        let activeSessions = await sessionManager.activeSessions()
        guard generation == sessionsGeneration else { return }
        if serverStatus == .off || serverStatus == .conflict {
            sessions = []
            return
        }
        sessions = activeSessions
    }

    private nonisolated static func message(for error: Error) -> String {
        (error as? SeenError)?.message ?? error.localizedDescription
    }
}
