import AppKit
import Combine
import Foundation

@MainActor
public final class AppModel: ObservableObject {
    @Published public var phase: AppPhase = .dormant
    @Published public var errorMessage: String?
    @Published public var namingCandidates: [NamingCandidate] = [] {
        // Naming is user-paced and may be deferred across sessions — mirror every
        // change to disk so pending candidates survive an app restart.
        didSet { namingCandidateStore.save(namingCandidates) }
    }
    let namingCandidateStore = NamingCandidateStore()
    @Published public var selectedSettingsTab: SettingsTab = .general
    @Published public var speakerFilter = ""
    @Published public var vocabularyDraft = ""
    @Published public var mergeSelection = Set<UUID>()

    // Dictation state (separate from phase — can coexist with meeting recording)
    @Published public var isDictating = false
    @Published public var dictationError: String?
    /// Set when AX permission is revoked while dictation is active. Cleared on dismiss or next start.
    @Published public var dictationAXLost = false
    /// A stop request is running. Presses during it are ignored.
    private var dictationStopInFlight = false
    /// A start was requested and has not settled. Cleared by its completion, cancel, or stop.
    private var dictationStartPending = false
    /// Identifies the latest start attempt. A finished or cancelled attempt only changes UI state while its ID is current.
    private var dictationStartID: UInt64 = 0
    private var dictationStartTask: Task<Void, Never>?
    /// Registration status of the dictation hotkey. Changes only on a real (re)registration or deactivation.
    @Published public private(set) var dictationHotkeyStatus: HotkeyRegistrationStatus = .inactive
    /// Identifies the current hotkey manager. Status callbacks from older managers are ignored.
    private var hotkeyGeneration: UInt64 = 0
    // Tracks whether the push-to-talk key is currently held. Set on press, cleared on release.
    // Used to detect key-up events that arrive before model loading completes.
    private var pushToTalkKeyHeld = false
    // Where keyboard focus was when the current dictation session started.
    // The transcript is pasted back into this field, not wherever focus sits
    // once transcription finishes.
    var dictationFocusTarget: TextInjector.FocusTarget?

    public let settingsStore: SettingsStore
    public let speakerStore: SpeakerStore
    public let queueStore: PipelineQueueStore
    public let modelCatalog: ModelCatalog
    public let permissionCenter: PermissionCenter
    public let recordingManager: RecordingManager
    public let downloadManager: ModelDownloadManager
    public var pipelineProcessor: PipelineProcessor! = nil
    public var meetingDetector: MeetingDetector! = nil
    public let dictationManager: DictationManager
    public var hotkeyManager: HotkeyManager! = nil
    public var meetingNoteHotkeyManager: HotkeyManager! = nil
    public let screen: ScreenController
    public let updateChecker: UpdateChecker

    private var cancellables = Set<AnyCancellable>()
    private var stageWatchdogTimer: Timer?
    private var terminationObserver: NSObjectProtocol?
    /// Journal and queue problems that stay visible until resolved; starts never clear them.
    @Published public private(set) var recoveryWarning = RecoveryWarning()
    /// Handoffs whose journal entry could not be written this launch; only a relaunch queues them.
    private var unjournaledRecordingCount = 0
    // 90 minutes is generous for any realistic workload (4-hour meeting transcription
    // on slow hardware). A genuine FluidAudio hang shows up well within this window.
    private static let maxStageSeconds: TimeInterval = 90 * 60

    public static func bootstrap() -> AppModel {
        try? FileManager.default.ensureHeardDirectories()

        let settingsStore = SettingsStore()
        DebugFileLog.isEnabled = settingsStore.settings.developerMode

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        DebugFileLog.log("=== bootstrap — Heard v\(version) starting ===")
        DebugFileLog.startMainThreadHeartbeat()

        let speakerStore = SpeakerStore()
        let queueStore = PipelineQueueStore()
        let modelCatalog = ModelCatalog()
        let permissionCenter = PermissionCenter()
        let recordingManager = RecordingManager(journal: ActiveRecordingStore())

        let downloadManager = ModelDownloadManager(catalog: modelCatalog)
        let dictationManager = DictationManager(prepareEngine: { [downloadManager] _ in
            try await downloadManager.prepareDictationEngine()
        })
        let updateChecker = UpdateChecker()

        // Propagate persisted model version to managers before first use
        let savedVersion = settingsStore.settings.transcriptionModel
        downloadManager.transcriptionModel = savedVersion
        dictationManager.modelVersion = savedVersion
        downloadManager.dictationEnabled = settingsStore.settings.dictationEnabled
        downloadManager.onDictationEngineReady = { [weak dictationManager] in
            dictationManager?.preloadModelsInBackground()
        }
        downloadManager.refreshStatuses()

        // Propagate the user's selected mic to both managers
        let selectedMicUID = settingsStore.settings.selectedInputDeviceUID
        dictationManager.inputDeviceUID = selectedMicUID
        recordingManager.inputDeviceUID = selectedMicUID

        let model = AppModel(
            settingsStore: settingsStore,
            speakerStore: speakerStore,
            queueStore: queueStore,
            modelCatalog: modelCatalog,
            permissionCenter: permissionCenter,
            recordingManager: recordingManager,
            downloadManager: downloadManager,
            dictationManager: dictationManager,
            updateChecker: updateChecker
        )

        model.observeTermination()
        model.observeDictationState()

        // Archive speaker profiles inactive beyond the configured retention window
        speakerStore.archiveInactiveSpeakers(retentionDays: settingsStore.settings.speakerRetentionDays)

        // Drop placeholder profiles whose voice clips no longer exist on disk — with
        // neither a name nor audio they can never be identified, and they render as
        // dead play buttons in the Speakers list.
        speakerStore.pruneUnidentifiablePlaceholders()

        // Restore naming candidates deferred from a previous session — loaded before
        // the stale-recordings sweep so their clip files are preserved by it.
        let pendingCandidates = model.namingCandidateStore.load()

        // Queue recordings that were never stopped (quit, crash, failed handoff), then WAV pairs
        // that nothing references. Both run before the cleanup below, which keeps what is left.
        let journal = recordingManager.journal
        for outcome in journal.recover(into: queueStore) {
            NSLog("Heard: active recording recovery: \(outcome)")
        }
        let orphanScan = journal.adoptOrphans(
            in: AppPaths.recordingsDirectory,
            referenced: audioPathsInUse(queueStore: queueStore, journal: journal),
            into: queueStore
        )
        if !orphanScan.adopted.isEmpty {
            NSLog("Heard: queued \(orphanScan.adopted.count) orphaned recording(s) found on disk")
        }
        model.unjournaledRecordingCount = orphanScan.unjournaled.count
        model.refreshUnqueuedRecordings()
        if queueStore.movedAsideOnLoad {
            model.recoveryWarning.recordQueueMovedAside()
        }

        // Clean stale recordings (>48h), preserving files referenced by queued jobs, journal
        // entries, unjournaled orphans, and pending naming candidates.
        let activeJobPaths = Set(
            queueStore.jobs
                .filter { $0.stage != .complete }
                .flatMap { [$0.appAudioPath, $0.micAudioPath] }
        ).union(pendingCandidates.flatMap(\.audioClipURLs))
            .union(journal.retainedAudioPaths)
            .union(orphanScan.unjournaled.flatMap { $0.audioPaths })
        TempFileCleanup.cleanStaleRecordings(activeJobPaths: activeJobPaths)

        // Destroy orphaned private aggregate devices left behind by previous crashes
        AudioDeviceCleanup.cleanOrphanAggregateDevices()

        recordingManager.onAppAudioCaptureConfirmed = { [weak permissionCenter] in
            permissionCenter?.markAudioCaptureGranted()
        }
        recordingManager.onAppAudioLooksDenied = { [weak permissionCenter] in
            permissionCenter?.markAudioCaptureUnverified()
        }

        // Sync launch-at-login state with settings
        let currentlyEnabled = LaunchAtLogin.isEnabled
        if settingsStore.settings.launchAtLogin != currentlyEnabled {
            LaunchAtLogin.setEnabled(settingsStore.settings.launchAtLogin)
        }

        // Apply dock icon visibility
        WindowActivationCoordinator.persistentDockIcon = settingsStore.settings.showDockIcon
        WindowActivationCoordinator.syncPolicy()

        if settingsStore.settings.autoWatch {
            model.startWatching()
        }

        // Surface candidates deferred from a previous session: badge + menu row
        // come back exactly as they were when the app quit.
        if !pendingCandidates.isEmpty {
            let restoredMsg = "restored \(pendingCandidates.count) pending naming candidate(s) from disk: \(pendingCandidates.map(\.temporaryName).joined(separator: ", "))"
            NSLog("Heard: \(restoredMsg)")
            DebugFileLog.log(restoredMsg)
            model.namingCandidates = pendingCandidates
            model.phase = .userAction
        }

        // Retry failed jobs once on relaunch (handles transient failures from previous session)
        queueStore.prepareForResume()

        model.pipelineProcessor.runNextIfNeeded()

        // Wire dictation: text injection on finalized utterances, targeting the
        // field that was focused when the session started.
        dictationManager.onUtterance = { [weak model] text in
            guard let model else { return }
            if !TextInjector.inject(text, restoringFocusTo: model.dictationFocusTarget) {
                model.dictationAXLost = true
                model.dictationError = "Could not paste dictation: Accessibility access could not be verified."
            }
        }
        // Surface silent "no speech captured" stops so a dropped/stalled mic
        // isn't an invisible failure. Cleared on the next dictation start.
        dictationManager.onNoAudioCaptured = { [weak model] in
            model?.dictationError = "No speech captured — please try again."
        }
        // Transcription failures are shown, not just logged. Ignored once the feature is off.
        dictationManager.onFailure = { [weak model] message in
            guard let model, model.settingsStore.settings.dictationEnabled else { return }
            model.dictationError = message
        }

        // Activate hotkey if dictation is enabled
        if settingsStore.settings.dictationEnabled {
            model.setupHotkeyManager()
            // Preload the TDT model so the first hotkey press doesn't pay a
            // multi-second cold-start cost before the mic starts capturing —
            // otherwise the user speaks during the load window and loses the
            // first few words.
            downloadManager.downloadDictationEngineIfNeeded()
            dictationManager.preloadModelsInBackground()
        }

        // Note hotkey is always active — checks recording state when fired
        model.setupMeetingNoteHotkey()

        // Screen is on by default: start() brings it up unless the user
        // turned it off in Settings (a saved false persists).
        model.screen.start()

        // Defer update check so it doesn't block app startup
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            model.updateChecker.checkIfNeeded()
        }

        return model
    }

    public init(
        settingsStore: SettingsStore,
        speakerStore: SpeakerStore,
        queueStore: PipelineQueueStore,
        modelCatalog: ModelCatalog,
        permissionCenter: PermissionCenter,
        recordingManager: RecordingManager,
        downloadManager: ModelDownloadManager,
        dictationManager: DictationManager,
        updateChecker: UpdateChecker
    ) {
        self.settingsStore = settingsStore
        self.speakerStore = speakerStore
        self.queueStore = queueStore
        self.modelCatalog = modelCatalog
        self.permissionCenter = permissionCenter
        self.recordingManager = recordingManager
        self.downloadManager = downloadManager
        self.dictationManager = dictationManager
        self.updateChecker = updateChecker
        self.screen = ScreenController(conflictingHotkeys: [
            settingsStore.settings.dictationHotkey,
            settingsStore.settings.meetingNoteHotkey,
        ])
        queueStore.onPersistenceFailure = { [weak self] error in
            self?.errorMessage = "Could not save the processing queue: \(error.localizedDescription)"
            self?.phase = .error
            self?.recoveryWarning.recordQueueSave(succeeded: false)
        }

        self.pipelineProcessor = PipelineProcessor(
            queueStore: queueStore,
            speakerStore: speakerStore,
            settingsStore: settingsStore,
            modelCatalog: modelCatalog,
            onNamingRequired: { [weak self] candidates in
                let receivedMsg = "AppModel.onNamingRequired received \(candidates.count) candidate(s): \(candidates.map(\.temporaryName).joined(separator: ", "))"
                NSLog("Heard: \(receivedMsg)")
                DebugFileLog.log(receivedMsg)
                // Append, don't replace — naming is user-paced (no auto-open, no
                // countdown), so a batch from an earlier meeting may still be pending
                // when the next meeting's pipeline finishes.
                self?.namingCandidates.append(contentsOf: candidates)
                self?.phase = .userAction
            },
            onPipelineIdle: { [weak self] in
                guard let self else { return }
                if self.phase == .processing {
                    // Keep the "Name Speakers" badge alive when candidates are still
                    // pending from this (or an earlier) meeting — naming is user-paced.
                    self.phase = self.namingCandidates.isEmpty ? .dormant : .userAction
                }
            }
        )

        self.recordingManager.onMaxDurationReached = { [weak self] session in
            guard let self else { return }
            if self.enqueueFinished(session, endedAt: Date()) {
                self.phase = .processing
            }
        }
        self.recordingManager.onCaptureGapDetected = { [weak self] in
            self?.errorMessage = "Some audio may be missing: the recording reached its file-size limit before it could split."
        }
        self.recordingManager.onCaptureWriteFailure = { [weak self] track in
            self?.errorMessage = "\(track) could not be saved. Check available disk space; this recording may be incomplete."
        }
        self.recordingManager.onCaptureRestartFailed = { [weak self] in
            self?.phase = .error
            self?.errorMessage = "Recording stopped after a segment split and could not restart."
        }

        recordingManager.onJournalWrite = { [weak self] succeeded in
            self?.recoveryWarning.recordActiveJournalWrite(succeeded: succeeded)
        }

        // Forward child store changes so SwiftUI views observing `AppModel`
        // re-render when nested ObservableObjects update (queue progresses through
        // stages, recording session changes, etc.). Without this bridge, the menu
        // bar status header stays frozen on whatever it showed at the last
        // AppModel.objectWillChange event.
        queueStore.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        recordingManager.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        pipelineProcessor.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        settingsStore.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        updateChecker.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        screen.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        self.meetingDetector = MeetingDetector(
            enabledSources: { [weak self] in
                guard let self else { return Set(MeetingApp.allCases) }
                var enabled: Set<MeetingApp> = []
                let s = self.settingsStore.settings
                if s.enableTeamsDetection { enabled.insert(.teams) }
                if s.enableZoomDetection { enabled.insert(.zoom) }
                if s.enableWebexDetection { enabled.insert(.webex) }
                return enabled
            },
            chatScrapeEnabled: { [weak self] in
                self?.settingsStore.settings.includeMeetingChat ?? false
            },
            onMeetingStarted: { [weak self] snapshot in
                guard let self else { return }
                // Stop dictation before recording starts — mic should not transcribe
                // remote participants' audio (which the mic picks up from speakers).
                self.stopDictationIfActive()
                self.recordingManager.inputDeviceUID = self.settingsStore.settings.selectedInputDeviceUID
                do {
                    try self.recordingManager.startRecording(
                        title: snapshot.title,
                        meetingPID: snapshot.meetingPID,
                        source: snapshot.source,
                        rosterNames: snapshot.rosterNames
                    )
                    self.phase = .recording
                    self.errorMessage = nil
                } catch {
                    self.phase = .error
                    self.errorMessage = error.localizedDescription
                }
            },
            onMeetingEnded: { [weak self] snapshot in
                guard let self else { return }
                // Update the recording session with the final accumulated roster names
                // and the title (often captured late, after Teams' a11y tree built).
                self.recordingManager.updateRosterNames(snapshot.rosterNames)
                self.recordingManager.updateTitle(snapshot.title)
                guard let session = self.recordingManager.stopRecording() else { return }
                if self.enqueueFinished(snapshot.applyingMetadata(to: session), endedAt: Date()) {
                    self.phase = .processing
                }
            },
            onChatMessagesObserved: { [weak self] messages in
                self?.recordingManager.updateChatMessages(messages)
            },
            onMeetingTitleObserved: { [weak self] title in
                self?.recordingManager.updateTitle(title)
            }
        )

        meetingDetector.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        stageWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkForStuckPipelineStage()
            }
        }
    }

    /// Queues a finished session and drops its journal entry. The entry goes only after the
    /// queue accepted the job, so a failed write leaves the audio recoverable on relaunch.
    private func enqueueFinished(_ session: RecordingSession, endedAt: Date, startPipeline: Bool = true) -> Bool {
        recoveryWarning.activeRecordingEnded()
        let journal = recordingManager.journal
        guard journal.enqueue(PipelineJob(finishing: session, endedAt: endedAt), into: queueStore) else {
            // Journal writes may have failed for this session; re-journal it so relaunch finds the audio.
            if (try? journal.save(ActiveRecordingEntry(session: session, updatedAt: endedAt))) == nil {
                unjournaledRecordingCount += 1
            }
            refreshUnqueuedRecordings()
            return false
        }
        recoveryWarning.recordQueueSave(succeeded: true)
        // The queue works again, so earlier journaled recordings get another attempt.
        for outcome in journal.recover(into: queueStore, excluding: recordingManager.activeSession?.id) {
            NSLog("Heard: active recording recovery: \(outcome)")
        }
        refreshUnqueuedRecordings()
        if startPipeline { pipelineProcessor.runNextIfNeeded() }
        return true
    }

    /// Journaled recordings the queue has not taken, plus handoffs this launch could not journal.
    private func refreshUnqueuedRecordings() {
        let activeID = recordingManager.activeSession?.id
        let journaled = recordingManager.journal.pendingEntries().filter { $0.id != activeID }.count
        recoveryWarning.setUnqueuedRecordings(journaled + unjournaledRecordingCount)
    }

    /// Audio that any queued job (at any stage) or journal entry still refers to.
    private static func audioPathsInUse(queueStore: PipelineQueueStore, journal: ActiveRecordingStore) -> Set<URL> {
        Set(queueStore.jobs.flatMap { [$0.appAudioPath, $0.micAudioPath] }).union(journal.retainedAudioPaths)
    }

    /// Orderly quit: queue the active recording without starting the pipeline, so the job is
    /// persisted before the process exits.
    func observeTermination() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finalizeActiveRecordingForTermination()
                self?.screen.stopForTermination()
            }
        }
    }

    private func finalizeActiveRecordingForTermination() {
        guard let session = recordingManager.stopRecording() else { return }
        _ = enqueueFinished(session, endedAt: Date(), startPipeline: false)
    }

    private func checkForStuckPipelineStage() {
        guard pipelineProcessor.isProcessing,
              let job = queueStore.processingJob,
              let stageStart = job.stageStartTime,
              Date().timeIntervalSince(stageStart) > Self.maxStageSeconds else { return }
        NSLog("Heard: pipeline stage '\(job.stage)' stuck for >90 min — aborting job")
        pipelineProcessor.abortAndFailCurrentJob()
    }

public var filteredSpeakers: [SpeakerProfile] {
        speakerStore.speakers.filter {
            speakerFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(speakerFilter)
        }
    }

    public func startWatching() {
        meetingDetector.startWatching()
        // Don't clobber the "Name Speakers" badge — pending candidates outrank
        // the plain watching state until the user resolves them.
        if phase != .userAction { phase = .dormant }
    }

    public func stopWatching() {
        // stopWatching may synchronously fire onMeetingEnded (which sets phase = .processing).
        // Only fall back to .dormant when no meeting was active, and preserve a
        // pending "Name Speakers" badge.
        let phaseBefore = phase
        meetingDetector.stopWatching()
        if phase == phaseBefore && phase != .userAction {
            phase = .dormant
        }
    }

    public func toggleWatching() {
        setAutoWatch(!meetingDetector.isWatching)
    }

    public func setAutoWatch(_ enabled: Bool) {
        settingsStore.settings.autoWatch = enabled
        if enabled {
            if !meetingDetector.isWatching { startWatching() }
        } else {
            if meetingDetector.isWatching { stopWatching() }
        }
    }

    // MARK: - Dictation

    public func toggleDictation() {
        let action = dictationToggleAction(
            isDictating: isDictating,
            startPending: dictationStartPending,
            stopInFlight: dictationStopInFlight,
            managerTranscribing: dictationManager.state == .transcribing,
            meetingActive: recordingManager.activeSession != nil
        )
        DebugFileLog.log("toggleDictation — action=\(action) isDictating=\(isDictating) state=\(dictationManager.state.rawValue)")
        switch action {
        case .ignore:
            return
        case .cancelPendingStart:
            cancelPendingDictationStart()
        case .stop:
            dictationStopInFlight = true
            // Capture the listening session now, so a stop that runs later can only end this session.
            let owned = dictationManager.currentSession
            Task {
                await self.stopDictation(session: owned)
                self.dictationStopInFlight = false
            }
        case .start:
            startDictation()
        }
    }

    /// Menu Cancel. Offered only while the manager is loading. A listening session is ended with Stop, which transcribes it.
    public func cancelDictation() {
        guard dictationManager.state == .loading else { return }
        cancelPendingDictationStart()
    }

    /// Re-requests the dictation engine after a readiness failure. Pressing the hotkey again retries the start itself.
    public func retryDictationSetup() {
        dictationError = nil
        downloadManager.downloadDictationEngineIfNeeded()
        dictationManager.preloadModelsInBackground()
    }

    /// Re-publishes dictation state changes so views bound to AppModel refresh when the manager's state changes.
    private func observeDictationState() {
        dictationManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    private func startDictation() {
        // Snapshot the focused field synchronously at trigger time. Model loading can take seconds, and the
        // transcript must land where the user started.
        dictationFocusTarget = TextInjector.captureFocusTarget()
        dictationStartID &+= 1
        let id = dictationStartID
        dictationStartPending = true
        dictationError = nil
        dictationAXLost = false
        dictationStartTask = Task {
            await self.runDictationStart(id: id)
        }
    }

    /// One start attempt. Only the attempt whose ID is still current may change UI state. A superseded attempt
    /// never starts the manager, and never stops anything except the exact session it started.
    private func runDictationStart(id: UInt64) async {
        defer {
            if dictationStartID == id {
                dictationStartPending = false
                dictationStartTask = nil
            }
        }
        // Checked before any side effect: a cancel or stop can run before this task first executes.
        guard !Task.isCancelled, dictationStartID == id else {
            DebugFileLog.log("runDictationStart — cancelled before it ran, no side effects")
            return
        }
        let settings = settingsStore.settings
        dictationManager.customVocabulary = settings.customVocabulary
        dictationManager.formattingCommands = settings.formattingCommands
        dictationManager.modelVersion = settings.transcriptionModel
        dictationManager.modelKeepAliveSeconds = TimeInterval(settings.modelKeepAlive * 60)
        dictationManager.inputDeviceUID = settings.selectedInputDeviceUID
        let session: UInt64
        do {
            session = try await dictationManager.start()
        } catch DictationError.cancelled {
            DebugFileLog.log("runDictationStart — superseded, no UI change")
            return
        } catch {
            guard dictationStartID == id else { return }
            isDictating = false
            dictationError = error.localizedDescription
            NSLog("Heard: Dictation start failed: \(error)")
            DebugFileLog.log("runDictationStart threw: \(error)")
            return
        }
        // The manager is listening on `session`. Stop it only by that exact session ID.
        guard dictationStartID == id else {
            DebugFileLog.log("runDictationStart — superseded after listening, stopping only session \(session)")
            await dictationManager.requestStop(session: session)
            return
        }
        // The next main-actor turn may have run a meeting start or a push-to-talk release. Re-check before publishing.
        let releasedDuringLoad = settings.pushToTalk && !pushToTalkKeyHeld
        let mayPublish = dictationMayPublishListening(
            managerState: dictationManager.state,
            meetingActive: recordingManager.activeSession != nil,
            pushToTalkReleased: releasedDuringLoad,
            superseded: Task.isCancelled
        )
        guard mayPublish else {
            DebugFileLog.log("runDictationStart — not publishing listening; stopping session \(session)")
            await dictationManager.requestStop(session: session)
            return
        }
        isDictating = true
        dictationError = nil
        if settings.showDictationHUD { DictationHUD.shared.show() }
        // Watch for AX revocation while dictation is active.
        startAXPolling(session: session)
        DebugFileLog.log("START branch completed — isDictating=true")
    }
    /// Stop from the hotkey or menu. The old error is cleared before awaiting, so an error reported during
    /// transcription (through onFailure or onNoAudioCaptured) stays visible after the stop returns.
    private func stopDictation(session: UInt64) async {
        isDictating = false
        dictationError = nil
        if settingsStore.settings.showDictationHUD { DictationHUD.shared.hide() }
        dictationManager.modelKeepAliveSeconds = TimeInterval(settingsStore.settings.modelKeepAlive * 60)
        await dictationManager.requestStop(session: session)
        DebugFileLog.log("STOP branch completed (dictationManager.stop returned)")
    }

    /// Cancels the current start attempt. The ID bump makes its completion inert, so it cannot publish or show an error.
    private func cancelPendingDictationStart() {
        dictationStartID &+= 1
        dictationStartPending = false
        dictationStartTask?.cancel()
        dictationStartTask = nil
        isDictating = false
        dictationError = nil
        if dictationManager.state == .listening {
            // The attempt finished before this press arrived. Stop exactly that session, never a newer one.
            let owned = dictationManager.currentSession
            Task {
                await self.dictationManager.requestStop(session: owned)
            }
        } else {
            dictationManager.cancelPendingStart()
        }
        DebugFileLog.log("cancelPendingDictationStart — state=\(dictationManager.state.rawValue)")
    }

    /// Feature turned off: cancel a pending start, or stop a listening session.
    private func disableDictationSession() {
        if dictationStartPending || dictationManager.state == .loading {
            cancelPendingDictationStart()
        }
        if isDictating {
            let owned = dictationManager.currentSession
            Task {
                await self.stopDictation(session: owned)
            }
        }
    }

    public func setDictationEnabled(_ enabled: Bool) {
        settingsStore.settings.dictationEnabled = enabled
        downloadManager.dictationEnabled = enabled
        downloadManager.downloadDictationEngineIfNeeded()
        downloadManager.refreshStatuses()
        objectWillChange.send()
        if enabled {
            // Prompt for Accessibility permission (needed for text injection)
            TextInjector.ensureAccessibility()
            setupHotkeyManager()
            dictationManager.preloadModelsInBackground()
        } else {
            hotkeyManager?.deactivate()
            disableDictationSession()
        }
    }

    public func setPushToTalk(_ enabled: Bool) {
        settingsStore.settings.pushToTalk = enabled
        objectWillChange.send()
        // Stop dictation if currently active, so the mode switch is clean
        if isDictating || dictationStartPending {
            toggleDictation()
        }
        // Re-wire hotkey callbacks for the new mode
        if settingsStore.settings.dictationEnabled {
            hotkeyManager?.deactivate()
            setupHotkeyManager()
        }
    }

    public func updateDictationHotkey(_ hotkey: HotkeyCombo) {
        settingsStore.settings.dictationHotkey = hotkey
        hotkeyManager?.updateHotkey(hotkey)
    }

    // MARK: - In-Meeting Notes

    public func updateMeetingNoteHotkey(_ hotkey: HotkeyCombo) {
        settingsStore.settings.meetingNoteHotkey = hotkey
        meetingNoteHotkeyManager?.updateHotkey(hotkey)
    }

    private func setupMeetingNoteHotkey() {
        meetingNoteHotkeyManager = HotkeyManager(
            id: 2,
            hotkey: settingsStore.settings.meetingNoteHotkey,
            onPressed: { [weak self] in self?.presentMeetingNoteComposer() }
        )
        meetingNoteHotkeyManager.activate()
    }

    /// Open the note composer. During an active recording the note is attached to
    /// that session and interleaved into the final transcript. Outside of a meeting
    /// it writes a standalone Markdown file to the user's output folder.
    public func presentMeetingNoteComposer() {
        if let session = recordingManager.activeSession {
            MeetingNoteComposer.shared.present(
                meetingTitle: session.title,
                recordingStart: session.startTime,
                onSubmit: { [weak self] openedAt, text in
                    self?.commitMeetingNote(openedAt: openedAt, text: text)
                }
            )
        } else {
            MeetingNoteComposer.shared.present(
                meetingTitle: "",
                recordingStart: nil,
                onSubmit: { [weak self] openedAt, text in
                    self?.commitStandaloneNote(at: openedAt, text: text)
                }
            )
        }
    }

    private func commitMeetingNote(openedAt: Date, text: String) {
        // Common path: still recording — append directly to the active session
        // and the note rides into the PipelineJob when recording stops.
        if recordingManager.activeSession != nil {
            recordingManager.addNote(at: openedAt, text: text)
            return
        }
        // Fallback: composer was open when the meeting ended. Find the
        // matching just-enqueued job and attach there instead.
        let attached = pipelineProcessor.attachNoteToFinishedJob(at: openedAt, text: text)
        if !attached {
            NSLog("Heard: Discarded meeting note — no active session and no matching job found.")
        }
    }

    private func commitStandaloneNote(at date: Date, text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = formatter.string(from: date)
        let outputDir = URL(fileURLWithPath: settingsStore.settings.outputDirectory, isDirectory: true)

        var candidate = outputDir.appendingPathComponent("\(timestamp)_note.md")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = outputDir.appendingPathComponent("\(timestamp)_note_\(suffix).md")
            suffix += 1
        }

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let content = "# Note\n\n**Date:** \(displayFormatter.string(from: date))\n\n---\n\n\(text)\n"

        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            try content.write(to: candidate, atomically: true, encoding: .utf8)
            NSLog("Heard: Standalone note saved to \(candidate.path)")
        } catch {
            NSSound.beep()
            errorMessage = "Could not save note: \(error.localizedDescription)"
            NSLog("Heard: Failed to save standalone note: \(error)")
        }
    }

    public func setTranscriptionModel(_ version: TranscriptionModel) {
        let previousEngine = settingsStore.settings.transcriptionModel.dictationEngine
        settingsStore.settings.transcriptionModel = version
        // A start still waiting on the old engine cannot finish. Cancel it here too, so the next press
        // starts dictation instead of clearing the stale attempt.
        if dictationStartPending, previousEngine != version.dictationEngine {
            cancelPendingDictationStart()
        }
        // Propagate to managers so the next start/download uses the right version
        dictationManager.modelVersion = version
        downloadManager.transcriptionModel = version
        downloadManager.downloadDictationEngineIfNeeded()
        downloadManager.refreshStatuses()
        objectWillChange.send()
    }

    /// Set the input device used for dictation and meeting mic capture.
    /// Passing nil reverts to the system default input. The change takes
    /// effect on the next dictation start / recording start — already-running
    /// sessions keep their current device until restarted.
    public func setInputDeviceUID(_ uid: String?) {
        settingsStore.settings.selectedInputDeviceUID = uid
        dictationManager.inputDeviceUID = uid
        recordingManager.inputDeviceUID = uid
        objectWillChange.send()
    }

    private func setupHotkeyManager() {
        let pushToTalk = settingsStore.settings.pushToTalk
        // Deactivate the old manager first, so its .inactive status is accepted before the generation changes.
        hotkeyManager?.deactivate()
        hotkeyGeneration &+= 1
        let generation = hotkeyGeneration
        hotkeyManager = HotkeyManager(
            id: 1,
            hotkey: settingsStore.settings.dictationHotkey,
            onPressed: { [weak self] in
                guard let self else { return }
                if pushToTalk {
                    self.pushToTalkKeyHeld = true
                    // A press while a start is pending is not a new session. The release guard in runDictationStart decides.
                    if !self.isDictating && !self.dictationStartPending { self.toggleDictation() }
                } else {
                    self.toggleDictation()
                }
            },
            onReleased: { [weak self] in
                guard let self else { return }
                if pushToTalk {
                    self.pushToTalkKeyHeld = false
                    // Normal case: key released after dictation started.
                    // The race case (released during load) is handled in runDictationStart().
                    if self.isDictating { self.toggleDictation() }
                }
            },
            onRegistrationStatusChange: { [weak self] status in
                guard let self, generation == self.hotkeyGeneration else { return }
                self.dictationHotkeyStatus = status
            }
        )
        hotkeyManager.activate()
    }
    /// Polls verified Accessibility access while dictation is active. If access
    /// cannot be verified, stop and surface the state instead of silently losing text.
    private func startAXPolling(session: UInt64) {
        Task { [weak self] in
            // Ends when the session it watches is no longer the manager's current session, so a stale poller
            // can never stop a newer session.
            while self?.isDictating == true, self?.dictationManager.currentSession == session {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.isDictating, self.dictationManager.currentSession == session else { break }
                if !TextInjector.accessibilityAccessVerified(restoringFocusTo: self.dictationFocusTarget) {
                    self.dictationAXLost = true
                    self.isDictating = false
                    if self.settingsStore.settings.showDictationHUD { DictationHUD.shared.hide() }
                    await self.dictationManager.requestStop(session: session)
                    NSLog("Heard: Dictation stopped — Accessibility access could not be verified")
                    break
                }
            }
        }
    }
    public func acknowledgeAXLost() {
        dictationAXLost = false
    }

    /// Ends dictation for a meeting or manual recording. A pending start is cancelled synchronously, before the
    /// recording begins. A listening session is stopped and transcribed as usual.
    private func stopDictationIfActive() {
        guard isDictating || dictationStartPending || dictationManager.state != .idle else { return }
        // Only a listening session can be stopped; capture its ID before anything else changes.
        let owned: UInt64? = dictationManager.state == .listening ? dictationManager.currentSession : nil
        DebugFileLog.log("stopDictationIfActive — isDictating=\(isDictating) state=\(dictationManager.state.rawValue)")
        dictationStartID &+= 1
        dictationStartPending = false
        dictationStartTask?.cancel()
        dictationStartTask = nil
        dictationManager.cancelPendingStart()
        isDictating = false
        dictationError = nil
        if settingsStore.settings.showDictationHUD { DictationHUD.shared.hide() }
        dictationManager.modelKeepAliveSeconds = TimeInterval(settingsStore.settings.modelKeepAlive * 60)
        Task {
            if let owned {
                await self.dictationManager.requestStop(session: owned)
            }
            NSLog("Heard: Dictation stopped — meeting recording started")
        }
    }
    public func simulateMeeting() {
        meetingDetector.simulateMeetingStart(title: "Sprint Planning")
    }

    public func endSimulatedMeeting() {
        meetingDetector.simulateMeetingEnd()
    }

    public func startManualRecording() {
        guard recordingManager.activeSession == nil else { return }
        stopDictationIfActive()
        recordingManager.inputDeviceUID = settingsStore.settings.selectedInputDeviceUID
        do {
            try recordingManager.startRecording(title: "Manual Recording", meetingPID: nil, rosterNames: [])
            phase = .recording
            errorMessage = nil
        } catch {
            phase = .error
            errorMessage = error.localizedDescription
        }
    }

    public func stopManualRecording() {
        guard let session = recordingManager.stopRecording() else { return }
        if enqueueFinished(session, endedAt: Date()) {
            phase = .processing
        }
    }

    public func acknowledgeError() {
        errorMessage = nil
        phase = .dormant
    }

    public func addVocabularyTerm() {
        let term = vocabularyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return }
        guard settingsStore.settings.customVocabulary.count < 50 else { return }
        guard !settingsStore.settings.customVocabulary.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        settingsStore.settings.customVocabulary.append(term)
        settingsStore.settings.customVocabulary.sort()
        vocabularyDraft = ""
    }

    public func removeVocabularyTerm(_ term: String) {
        settingsStore.settings.customVocabulary.removeAll { $0 == term }
        objectWillChange.send()
    }

    public func addFormattingCommand(spoken: String, written: String) {
        let cleanSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanWritten = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSpoken.isEmpty && !cleanWritten.isEmpty else { return }
        // Don't add if spoken phrase already exists
        guard !settingsStore.settings.formattingCommands.contains(where: { $0.spoken == cleanSpoken }) else { return }
        
        let newCommand = FormattingCommand(spoken: cleanSpoken, written: cleanWritten)
        settingsStore.settings.formattingCommands.append(newCommand)
        objectWillChange.send()
    }

    public func removeFormattingCommand(id: UUID) {
        settingsStore.settings.formattingCommands.removeAll { $0.id == id }
        objectWillChange.send()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        settingsStore.settings.launchAtLogin = enabled
        LaunchAtLogin.setEnabled(enabled)
    }

    public func setDockIconVisible(_ visible: Bool) {
        settingsStore.settings.showDockIcon = visible
        WindowActivationCoordinator.persistentDockIcon = visible
        WindowActivationCoordinator.syncPolicy()
        objectWillChange.send()
    }

    public func openSettings(tab: SettingsTab?) {
        if let tab { selectedSettingsTab = tab }
        // Open the Settings window reliably from MenuBarExtra
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: settingsStore.settings.outputDirectory, isDirectory: true)
        panel.prompt = "Choose"
        panel.message = "Select output folder for meeting transcripts"
        if panel.runModal() == .OK, let url = panel.url {
            settingsStore.settings.outputDirectory = url.path
        }
    }

    public func chooseDefaultOutputDirectory() {
        settingsStore.settings.outputDirectory = FileManager.default.heardOutputDirectory.path
    }

    public func openOutputDirectory() {
        NSWorkspace.shared.open(URL(fileURLWithPath: settingsStore.settings.outputDirectory, isDirectory: true))
    }

    public func openTranscript(_ job: PipelineJob) {
        guard let transcriptPath = job.transcriptPath else { return }
        NSWorkspace.shared.open(transcriptPath)
    }

    public func retry(_ job: PipelineJob) {
        pipelineProcessor.retryFailedJob(job)
        phase = .processing
    }

    public func dismissJob(_ job: PipelineJob) {
        guard queueStore.remove(job) else { return }
        // Keep source audio if the queue entry could not be durably removed.
        if job.stage == .complete || job.stage == .failed {
            let fm = FileManager.default
            try? fm.removeItem(at: job.appAudioPath)
            try? fm.removeItem(at: job.micAudioPath)
        }
    }

    /// Cap on persisted voice clips per profile. Meetings keep contributing clips as
    /// names are re-confirmed or profiles merged; beyond this, the oldest are deleted.
    private static let maxStoredClipsPerSpeaker = 5

    public func saveSpeakerName(candidate: NamingCandidate, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Move the audio clips to their persistent home so they survive the 48-hour
        // recordings cleanup and can be replayed from the Speakers settings tab.
        let persistedClips = candidate.audioClipURLs.compactMap { AudioClipExtractor.persistClip($0) }

        if var existing = speakerStore.speakers.first(where: {
            !SpeakerMatcher.isPlaceholderName($0.name)
                && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            // The name already belongs to a known profile — this meeting's voice just
            // didn't match it confidently (new headset, room echo, …). Fold the new
            // embedding and clips into that profile instead of creating a duplicate
            // row that would compete with it in future matching.
            SpeakerMatcher.addEmbedding(candidate.embedding, to: &existing.embeddings)
            let combinedClips = persistedClips + existing.audioClipURLs
            existing.audioClipURLs = Array(combinedClips.prefix(Self.maxStoredClipsPerSpeaker))
            for dropped in combinedClips.dropFirst(Self.maxStoredClipsPerSpeaker) {
                try? FileManager.default.removeItem(at: dropped)
            }
            existing.lastSeen = Date()
            existing.meetingCount += 1
            existing.totalMeetingDuration += candidate.totalMeetingDuration
            existing.totalWordCount += candidate.totalWordCount
            existing.totalSpeakingTime += candidate.totalSpeakingTime
            speakerStore.upsert(existing)
        } else {
            speakerStore.upsert(
                SpeakerProfile(
                    id: UUID(),
                    name: trimmed,
                    embeddings: candidate.embedding.isEmpty ? [] : [candidate.embedding],
                    firstSeen: Date(),
                    lastSeen: Date(),
                    meetingCount: 1,
                    totalMeetingDuration: candidate.totalMeetingDuration,
                    totalWordCount: candidate.totalWordCount,
                    totalSpeakingTime: candidate.totalSpeakingTime,
                    audioClipURLs: persistedClips
                )
            )
        }
        // Rewrite every transcript that references the placeholder. Speaker
        // numbers are globally unique, so this normally only touches the one
        // transcript in `candidate.transcriptPath`, but the helper also scans
        // every queued transcript so the rename lands even when the output
        // directory was changed or a path-comparison quirk would otherwise
        // have made the directory scan skip the file.
        rewriteSpeakerAcrossTranscripts(from: candidate.temporaryName, to: trimmed)
        if let transcriptPath = candidate.transcriptPath {
            TranscriptWriter.renameSpeaker(in: transcriptPath, from: candidate.temporaryName, to: trimmed)
        }
        namingCandidates.removeAll { $0.id == candidate.id }
        if namingCandidates.isEmpty {
            phase = queueStore.processingJob == nil ? .dormant : .processing
        }
    }

    /// Split a candidate whose samples reveal multiple distinct voices into one
    /// sub-candidate per clip, each carrying its clip-local embedding, so the user can
    /// name (or discard) each voice separately. The transcript keeps the original
    /// placeholder label — once diarization has merged the voices into one cluster,
    /// segment-level re-attribution is no longer possible.
    public func splitCandidate(_ candidate: NamingCandidate) {
        guard let index = namingCandidates.firstIndex(where: { $0.id == candidate.id }),
              candidate.audioClipURLs.count >= 2 else { return }
        let parts = candidate.audioClipURLs.indices.map { i in
            NamingCandidate(
                id: UUID(),
                temporaryName: "\(candidate.temporaryName) · voice \(i + 1)",
                // Any of the cluster's roster suggestions could belong to any part.
                suggestedNames: candidate.suggestedNames,
                audioClipURLs: [candidate.audioClipURLs[i]],
                // Prefer the clip-local embedding; the cluster centroid is exactly the
                // polluted mixture the user is splitting away from, so never fall back
                // to it — an empty embedding (profile without voice matching) is the
                // honest alternative.
                embedding: i < candidate.clipEmbeddings.count ? candidate.clipEmbeddings[i] : [],
                clipEmbeddings: i < candidate.clipEmbeddings.count ? [candidate.clipEmbeddings[i]] : [],
                transcriptPath: nil,
                totalMeetingDuration: candidate.totalMeetingDuration,
                // Words and speaking time measured the merged cluster — attributing
                // them to any single part would double-count.
                totalWordCount: 0,
                totalSpeakingTime: 0
            )
        }
        namingCandidates.replaceSubrange(index...index, with: parts)
    }

    /// Drop a candidate without creating a SpeakerProfile. Used when the user
    /// decides a candidate isn't worth keeping (crosstalk, music, a merged
    /// cluster they don't want to split) — saving would clutter or poison the
    /// speaker database. The transcript keeps the placeholder ("Speaker N").
    /// The temporary clip files are deleted since they aren't going anywhere.
    public func discardCandidate(_ candidate: NamingCandidate) {
        for url in candidate.audioClipURLs {
            try? FileManager.default.removeItem(at: url)
        }
        namingCandidates.removeAll { $0.id == candidate.id }
        if namingCandidates.isEmpty {
            phase = queueStore.processingJob == nil ? .dormant : .processing
        }
    }

    public func skipNaming() {
        // Store remaining unnamed candidates with generic names (preserving embeddings + clips).
        for candidate in namingCandidates {
            let persistedClips = candidate.audioClipURLs.compactMap { AudioClipExtractor.persistClip($0) }
            // A placeholder profile with no playable clip can never be identified —
            // placeholders are excluded from voice matching, so without audio there is
            // no path to a name, by voice or by ear. Persisting it would only clutter
            // the Speakers list.
            guard !persistedClips.isEmpty else { continue }
            speakerStore.upsert(
                SpeakerProfile(
                    id: UUID(),
                    name: candidate.temporaryName,
                    embeddings: candidate.embedding.isEmpty ? [] : [candidate.embedding],
                    firstSeen: Date(),
                    lastSeen: Date(),
                    meetingCount: 1,
                    totalMeetingDuration: candidate.totalMeetingDuration,
                    totalWordCount: candidate.totalWordCount,
                    totalSpeakingTime: candidate.totalSpeakingTime,
                    audioClipURLs: persistedClips
                )
            )
        }
        namingCandidates.removeAll()
        // processingJob (not activeJob) — a stale .failed job in the queue must
        // not pin the phase at .processing after the prompt closes.
        phase = queueStore.processingJob == nil ? .dormant : .processing
    }

    public func renameSpeaker(id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let oldProfile = speakerStore.speakers.first(where: { $0.id == id }) else { return }
        let oldName = oldProfile.name
        guard oldName != trimmed else { return }

        speakerStore.rename(id: id, to: trimmed)

        // Prompt the user before retroactively renaming
        if askUserToUpdateTranscripts(oldNames: [oldName], newName: trimmed) {
            rewriteSpeakerAcrossTranscripts(from: oldName, to: trimmed)
        }
    }

    /// Merge every selected profile (2 or more) into one. The survivor is chosen by
    /// `SpeakerMatcher.mergePrimary`: a human-given name beats a placeholder, then
    /// most meetings, then oldest profile.
    public func mergeSelectedSpeakers() {
        let selected = speakerStore.speakers.filter { mergeSelection.contains($0.id) }
        guard selected.count >= 2, let primary = SpeakerMatcher.mergePrimary(of: selected) else { return }
        let secondaries = selected.filter { $0.id != primary.id }

        // One prompt covers every explicitly-named profile being folded in;
        // placeholder names are rewritten without asking (nothing user-authored
        // is being replaced).
        let namedSecondaries = secondaries.map(\.name).filter { !SpeakerMatcher.isPlaceholderName($0) }
        let rewriteNamed = namedSecondaries.isEmpty
            || askUserToUpdateTranscripts(oldNames: namedSecondaries, newName: primary.name)

        for secondary in secondaries {
            if SpeakerMatcher.isPlaceholderName(secondary.name) || rewriteNamed {
                rewriteSpeakerAcrossTranscripts(from: secondary.name, to: primary.name)
            }
            speakerStore.merge(primaryID: primary.id, secondaryID: secondary.id)
        }
        mergeSelection.removeAll()
    }

    /// Rewrite `oldName` → `newName` in every transcript we can reasonably locate:
    /// the configured output directory, every path tracked by the pipeline queue,
    /// and any audit-level fallbacks. `renameSpeaker` is a literal string-replace
    /// pass that's idempotent for a given file, so the redundant scans are safe
    /// and just guarantee the rename actually lands even if the user moved the
    /// output directory between meetings, or a URL-comparison quirk would have
    /// caused the directory scan to skip the file.
    private func rewriteSpeakerAcrossTranscripts(from oldName: String, to newName: String) {
        let outputDir = URL(fileURLWithPath: settingsStore.settings.outputDirectory, isDirectory: true)
        TranscriptWriter.renameSpeakerInDirectory(outputDir, from: oldName, to: newName)
        for job in queueStore.jobs {
            if let path = job.transcriptPath {
                TranscriptWriter.renameSpeaker(in: path, from: oldName, to: newName)
            }
        }
    }

    /// True while resetting permissions would cut off a recording or a pipeline job.
    public var isBusyForPermissionReset: Bool {
        recordingManager.activeSession != nil || pipelineProcessor.isProcessing || isDictating
    }

    /// Confirm, then wipe all of Heard's macOS privacy grants and relaunch. Recovery
    /// for grants left in a bad state (e.g. by a macOS update) that toggling in
    /// System Settings doesn't fix.
    public func confirmAndResetPermissions() {
        guard !isBusyForPermissionReset else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all permissions?"
        alert.informativeText = "Heard will remove its Microphone, System Audio, Screen Recording, and Accessibility permissions from macOS and relaunch. You'll then grant each one again in Settings → General → Permissions."
        alert.addButton(withTitle: "Reset and Relaunch")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if let error = permissionCenter.resetAllPermissionsAndRelaunch() {
            let failure = NSAlert()
            failure.messageText = "Couldn't reset permissions"
            failure.informativeText = error
            failure.alertStyle = .warning
            failure.runModal()
        }
    }

    private func askUserToUpdateTranscripts(oldNames: [String], newName: String) -> Bool {
        // Generated placeholders don't need consent — nothing user-authored is
        // being replaced. Only ask when an explicitly named speaker is affected.
        let named = oldNames.filter { !SpeakerMatcher.isPlaceholderName($0) }
        if named.isEmpty {
            return true
        }

        let list = named.map { "'\($0)'" }.joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = "Update past transcripts?"
        alert.informativeText = "Would you like to retroactively replace \(list) with '\(newName)' in all previously saved transcripts?"
        alert.addButton(withTitle: "Update Transcripts")
        alert.addButton(withTitle: "Skip")
        alert.alertStyle = .informational

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return response == .alertFirstButtonReturn
    }



}
