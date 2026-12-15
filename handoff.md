# Handoff

## Current Status

**Screen: Seen folded into Heard, on by default (2026-12-14, branch `feat/screen-capture`; CI-verified only — not yet run on a Mac).** Seen now ships inside Heard instead of as a separate app. `SeenKit` (capture, OCR, imaging, storage, coordinator, sessions, UDS server, push, setup — still a separate module with no HeardCore dependency), the `seen` CLI/`seen mcp` shim, and `SeenTests` sit alongside Heard's targets in `Package.swift`; HeardCore's new `Sources/HeardCore/Screen/` integration (`ScreenController` composition root, `ScreenSettingsStore`, Screen settings pane, menu-bar section, icon badge) runs them in-process, in Heard's design system. Screen is **on by default** for new installs, existing Heard users on upgrade, and former Seen users — it runs a local socket only the current user can reach, and captures need Screen Recording permission granted to Heard, so nothing can be captured until that is granted (if it was already granted for meeting titles, captures work immediately). Turning it off in Settings → Screen removes the socket, hotkey, sessions, and menu rows, and a saved off persists (no socket, hotkey, sessions, or menu rows while disabled). On first launch, legacy standalone-Seen preferences (defaults domain `com.execsumo.seen`: `saveDirectoryPath`, `hotkeyCode`, `hotkeyModifiers`, `captureOutput`) are imported once; legacy data is never modified, and Carbon hotkey modifiers are converted. Agent-facing names are unchanged so existing setups keep working: CLI `seen`, `seen mcp`, MCP server and skill `seen`, socket `~/Library/Application Support/Seen/seen.sock`, default captures folder, `SEEN_SOCKET`, the HTTP API in `docs/screen/api.md` (normative), and all `SessionLimits` caps. The CLI ships at `Heard.app/Contents/Resources/bin/seen` (skill at `Contents/Resources/seen-skill/SKILL.md`), signed before the app. A running standalone Seen keeps the socket and hotkey; Heard reports a conflict and starts when Seen quits, and the server refuses a live socket instead of unlinking it. `Seen.version` is now `0.3.9`, matching `Info.plist`, kept in step by `scripts/release.sh` and enforced by `scripts/check-versions.sh` in CI. Docs updated to match: README Screen section (incl. "Moving from Seen"), spec.md Screen section, AGENTS.md, ROADMAP/DESIGN corrections. **Nothing in this entry has been run on a Mac** — the authoring host has no Swift toolchain, so verification goes only as far as macOS CI (build, `HeardTests`, `SeenTests`, bundle-staging checks) plus the manual checklist below.

Manual Mac checklist:
- [ ] Fresh install / upgrade check: Screen is on by default with no enabling step (socket, hotkey, and menu rows present). Grant Screen Recording to **Heard** (Seen's grant does not transfer; if it was already granted for meeting titles, captures work immediately); quit/reopen if macOS asks. Confirm `seen health` comes back ok.
- [ ] Turn-off persists: turn Screen off in Settings → Screen, relaunch, and confirm no socket, no hotkey, no sessions, and no menu rows — and that a later legacy import does not turn it back on.
- [ ] Mid-session Screen Recording grant: grant Screen Recording to Heard in System Settings **without relaunching Heard**, then capture (hotkey, menu, or `seen capture`) — the capture succeeds with no relaunch and no stale `permission_required`.
- [ ] Quit removes the socket: quit Heard with Screen on and confirm `~/Library/Application Support/Seen/seen.sock` is gone (no stale socket left on disk); relaunching recreates it.
- [ ] Press ⌃⌥⌘S: capture saves to the Captures folder and path + OCR text land on the clipboard, launching nothing else.
- [ ] Capture App from the menu bar dropdown (and `seen capture --app …` from a terminal) against a real app window.
- [ ] From a real agent: `seen setup`, then ask it "what's on my screen?" — MCP (`capture_screen`/`list_targets`) returns the image and OCR with no config edits to a pre-existing `seen mcp` registration.
- [ ] Start a watch session (`seen watch start` or the agent's `start_watch`): dropdown shows "Agent is capturing your screen" with a stop row, the menu bar icon shows its badge without hiding Heard's error/processing badges, and an over-limit request (e.g. interval < 5 s) is rejected, not clamped.
- [ ] Menu bar badges together with the dictation ones: while a watch runs, the blue badge shows even if an old dictation error was never dismissed.
- [ ] Launch standalone Seen while Screen is enabled: Heard reports a conflict, does not steal the socket/hotkey, and starts serving when Seen quits.
- [ ] Settings import: with legacy `com.execsumo.seen` defaults present (folder/hotkey/output variants, including only-one-of `hotkeyCode`/`hotkeyModifiers`, and a hotkey colliding with dictation), first launch imports them (Screen is already on by default), the import does not rerun on relaunch, and the legacy domain/folder are untouched.
- [ ] Brew path: `brew uninstall --cask seen` **without `--zap`** (zap deletes `~/Library/Application Support/Seen`, captures included), then `brew install --cask heard` (or `brew upgrade --cask heard`); `seen` is still on PATH from Heard.app, `seen setup` is a no-op for configured harnesses, and old captures are still where they were.

**Recording and signing safeguards (2026-11-09; signed validation pending).** Recording starts before meeting-metadata queries, ambiguous titles are not guessed, and indeterminate Accessibility checks are not reported as granted. WAV-header recovery preserves the original on failure, and recordings split before the RIFF size limit; failures and dropped frames are surfaced. Local installation refuses to replace a differently signed or running app without the appropriate explicit action. A dedicated signed-validation workflow can produce a Developer ID–signed, notarized test artifact without publishing a release. The Swift suite passes 287/287 and the release configuration compiles. A real signed upgrade, a live long-duration split, and recovery of historical oversized short-RIFF files remain unverified or unsupported.

> ⚠️ **The terminal design-system conversion (2026-09-01) is on
> `design/terminal-design-system`, not merged.** It compiles and passes tests on macOS
> (verified in CI), but **nobody has looked at it** — no screenshot, no run. See
> [Design System Conversion](#design-system-conversion-2026-09-01) for the visual
> checklist that still has to pass.

The app builds cleanly with `swift build` and runs as a menu bar app on macOS 15.0+. Core infrastructure is complete — meeting detection, dual-track audio capture, on-device transcription (Parakeet TDT V2/V3; English Unified (Beta) is the working-tree default for batch meetings, native-unverified), VAD (Silero), speaker diarization (LS-EEND + WeSpeaker), and speaker assignment are all functional via the FluidAudio framework. An `.app` bundle is available via `./scripts/bundle.sh`.

**Teams system audio silent + no meeting title after a macOS update (2026-10-14, CI-verified only — not yet run on a Mac).** User report: after updating macOS, Teams calls record the mic but the app track is silent and titles fall back to "Meeting", even after resetting and re-granting permissions. No health warning appeared, which means none of the tapped Teams processes reported output running — i.e. Heard was tapping the wrong processes, not being denied. Two targeted fixes in `MeetingProcesses.swift`:
- **Audio process discovery** now walks CoreAudio's own `kAudioHardwarePropertyProcessObjectList` and matches by the process's bundle ID, by PID (NSWorkspace family + detected PID), *or by the app macOS holds responsible for it* (`responsibility_get_pid_responsible_for_pid`, resolved via `dlsym`). This catches audio rendered by out-of-process services the old NSWorkspace/bundle-prefix filter missed (e.g. a `com.apple.WebKit.GPU` process playing Teams' web-view audio, or helpers LaunchServices doesn't list). The health monitor's output-running check uses the same set, so if it is still wrong the 60 s warning now fires. Falls back to the old translate-PID path if the HAL list is unavailable. Selection is pure and unit-tested (`runMeetingProcessSelectionTests`).
- **Title/roster target**: detection reports whichever PID holds the power assertion, which can be a windowless helper. `MeetingProcesses.mainAppPID` resolves it to the Teams main app (detected PID if main → its responsible app → any running main app) before the AX title/roster scrape.
- **Needs a real-Mac check (Developer Mode on, `dict-debug.log`):** `app audio tap process:` lines should list a process whose `responsible=` or bundle ID explains where Teams audio actually comes from; `meeting detection: assertion pid=… resolved to main app pid=…` shows when the title target changed. If nothing matched, the `none matched … audio processes=[…]` line lists every audio process for the next retune.

**System audio health + permission reset (2026-10-09, branch `fix/system-audio-health`, CI-verified only — not yet run on a Mac).** After a macOS update, a tap whose System Audio grant was denied or reset still returns `noErr` and delivers all-zero samples (also reported mid-session on 26.5), so the old checks were misleading:
- `AppAudioHealthMonitor` (`AppAudioHealth.swift`, pure + tested) replaces the one-shot T+2s self-test that flagged "mic only" whenever nobody spoke in the first ~4 s. It ticks every 2 s for the whole recording, counts silence only while a meeting-app process reports `kAudioProcessPropertyIsRunningOutput`, rebuilds the tap at 30 s of silence (appending to the same WAV, gap padded with zeros to keep mic alignment), warns at 60 s, and clears the warning when audio returns. A tap that can't be created at start is retried every 10 s instead of flagging immediately.
- System Audio status is no longer a bare cached flag. `SystemAudioProbe` plays a −80 dBFS tone and listens through a global tap; it runs at launch (when a previous result exists) and from the Grant/Verify button. New `PermissionState.unverified` = the tap heard only silence.
- Warning text and button point at System Audio (Screen & System Audio Recording page), not Screen Recording.
- Advanced → Permissions → **Reset All Permissions**: `tccutil reset All com.execsumo.heard`, clears cached flags, relaunches. Disabled while recording/processing/dictating and under `swift run`.
- **Needs a real-Mac check:** (1) the probe reports Verified on a granted machine and Unverified after `tccutil reset AudioCapture com.execsumo.heard`; (2) Reset works without sudo for Accessibility/Screen Recording; (3) a call where everyone is muted for >60 s shows the soft warning and it clears on speech.

**v0.1.0 is released** — notarized DMG published to [GitHub Releases](https://github.com/execsumo/Heard/releases/tag/v0.1.0) and installable via `brew tap execsumo/tap && brew install --cask heard`.

**Homebrew tap renamed (2026-07-08):** `homebrew-heard` → `homebrew-tap`, so the same tap can host formulas/casks for other projects (e.g. Dossier) alongside Heard's cask. `ci.yml`'s release job and `update-tap.yml` now clone/push to `homebrew-tap.git`; install/update commands are `brew tap execsumo/tap` and `brew upgrade --cask heard`.

**Dictation works on the v0.2.4 path** — speech recognition, text injection via clipboard paste (Cmd+V), and global hotkey (Ctrl+Shift+D). The 2026-11-22 delivery review found gaps in failure visibility and clipboard handling; the fixes build and pass the test suite in macOS CI but have not been tried by hand on a Mac (see the 2026-11-22 section). Requires a stable (non-ad-hoc) code signing identity so Accessibility permission persists across rebuilds; `./scripts/bundle.sh` auto-signs with the available `Developer ID Application` cert (else `Dev Cert`), so a bare `./scripts/bundle.sh` is sufficient.

**Dictation paste targets the field focused at start (not at paste time):** `AppModel.toggleDictation` snapshots the focused AX element + owning app pid (`TextInjector.captureFocusTarget`) synchronously at trigger time; `TextInjector.inject(_:restoringFocusTo:)` re-activates that app, raises the element's window, and re-sets `kAXFocused` before sending Cmd+V (with a 0.2 s settle delay when focus had to change). If the user never moved focus nothing changes; if the capture fails, focus was on Heard itself, or the target app has quit, injection falls back to the old paste-at-current-focus behavior. `DictationManager.onUtterance` is now typed `@MainActor` (its handler reads main-actor state).

**In-meeting notes are fully functional** — global hotkey (Ctrl+Shift+N by default) opens a focused composer panel during recording; notes interleave chronologically into the rendered transcript as italicized `**Note from <userName>:**` lines. See "In-Meeting Notes" below.

**FluidAudio upgraded to 0.15.5** (2026-07-11). Brings long-form chunk-merge fixes, Silero VAD v6.2.1, per-term custom-vocabulary thresholds, and the new `ModelHub` download layer. (The 0.15.5 fused decoder is streaming-only and does not apply to Heard's batch `AsrManager`.)
- **ModelHub migration:** `ModelDownloadManager` now uses `AsrModels.modelsExist` to verify Parakeet cache presence instead of manual directory peeking; the VAD/CTC/diarizer presence checks are unchanged (the upgrade was otherwise non-breaking, so a full ModelHub rewrite was deliberately skipped).
- **Custom Vocabulary Thresholding:** Added a length-based similarity threshold policy (`String.defaultVocabularySimilarityThreshold`) to reduce false positives on short custom terms. Dictation and batch rescoring now construct `CustomVocabularyTerm` with this dynamic `minSimilarity`.
- Note: Fused decoder and Compute Units features from 0.15.5 were evaluated but not adopted (fused decoder is streaming-only; compute units are automatic in `loadModels`).

**FluidAudio upgraded to 0.15.2** (from 0.14.7). Brings Parakeet v3 ASR throughput gains for free and exposes per-chunk speaker embeddings. Speaker assignment now builds a **duration-weighted, outlier-trimmed centroid per speaker** from `DiarizationResult.chunkEmbeddings` instead of the previous "first segment per speaker" embedding — more stable cross-meeting identity. The aggregation lives in pure, unit-tested code (`SpeakerEmbeddingAggregator` in `SpeakerAssignment.swift`); the diarizer is configured with `exposeChunkEmbeddings = true` in `runDiarization`, and `buildSpeakerEmbeddings(from:)` in `Services.swift` falls back to the legacy per-segment path when chunk embeddings are unavailable (very short audio / older model builds).

**Parakeet Unified / streaming dictation evaluated and rejected (2026-07-12; historical, superseded in part on 2026-11-21).** The 0.15.5 timing limit below no longer applies to batch meetings on 0.18.4, and dictation follows the selected TDT model, using TDT v2 only while English Unified is selected (see the 2026-11-21 status section). A delegated workstream migrated dictation to 0.15.5's Parakeet Unified backend far enough to hit two hard API walls, then was cancelled by explicit user decision — do not re-attempt without checking these:
- Explicitly superseded 2026-11-21: the rejection below applied to the 0.15.5 API only. In 0.18.4, `transcribeWithTimings` and `transcribeDetailed` both return `tokenTimings` (`UnifiedAsrManager.swift:259`, `:321` in the 0.18.4 source), so batch meetings can use Unified. The old `transcribe` `String`-only limit no longer applies.
- `StreamingUnifiedAsrManager` exposes only whole-partial-transcript callbacks (no confirmed/volatile split) and no vocabulary boosting.
- Superseded in part 2026-11-21: meetings now use Unified (timed output exists in 0.18.4). Dictation is unchanged: it follows the selected TDT model, and uses TDT v2 while Unified is selected. The original decision: dictation stays on the batch TDT burst-mode engine — one model family (Parakeet TDT) for both meetings and dictation, custom vocabulary working in both. Revisit if FluidAudio exposes timings from Unified batch. If live streaming is ever re-attempted, prefer `SlidingWindowAsrManager` (still present in 0.15.5, has `configureVocabularyBoosting` + confirmed/volatile split; its historical repetition artifacts are what 0.15.3/0.15.5's chunk-merge fixes targeted) and gate it with a real synthesized-speech quality test before it becomes a default.

**Speaker Pre-enrollment & User Self-Profile (2026-07-12):**
- **Offline pre-enrollment was evaluated and skipped:** FluidAudio 0.15.5's speaker pre-enrollment (`enrollSpeaker`) is restricted to the streaming diarizer (`SortformerDiarizer` / `LSEENDDiarizer`). The `OfflineDiarizerManager` used by Heard has no equivalent pre-enrollment API. Heard's existing post-hoc `SpeakerMatcher` already provides the equivalent outcome for the offline path (known voices resolve to names without the naming prompt when matched). This should be revisited if FluidAudio adds offline enrollment or if Heard ever adopts the streaming diarizer.
- **User self-profile shipped:** The user's mic track (which is the user by construction) is now diarized (strictly to extract chunk embeddings) in `runDiarization`. A single duration-weighted centroid representing the user's voice is extracted and fed into a new unit-tested `SpeakerMatcher.updateSelfProfile` method. This method automatically creates or case-insensitively merges this embedding into a profile named `settings.userName` (skipped if empty). This ensures the user's profile is automatically refreshed on every meeting without manual naming.

**Robustness/efficiency hardening pass (post-v0.2.3):**
- `DebugFileLog` is now gated behind Developer Mode (off by default), rotates at 5 MB, and never logs transcript content (lengths only) — previously it logged every dictated utterance to an unbounded plaintext file and ran a 1 Hz heartbeat in every install.
- Meeting-start title/roster AX scraping and the 15 s roster poll now run on detached background tasks with a 1 s `AXUIElementSetMessagingTimeout`, so a busy/hung Teams can no longer stall Heard's main thread. The meeting (and recording) starts when the scrape completes; if the meeting ends mid-scrape, the detection state machine prevents an orphaned start.
- **Teams accessibility-tree wake (fixes empty meeting titles → "Meeting" filename; unblocks — but does not yet verify — the Teams roster scrape).** Teams is an Electron/Chromium app whose accessibility tree is dormant until a client requests it; AX reads of its windows/titles/roster failed (logged `axErr=-25211`, `kAXErrorAPIDisabled`) even though Heard is trusted (stable Developer ID signing + live `AXIsProcessTrusted`). At meeting detection we now set `AXManualAccessibility=true` on the Teams app element (`MeetingDetector.enableMeetingAppAccessibility`) to wake the tree; the build is async and the join-time set can time out against a busy Teams, so the 15 s roster poll **re-nudges while the roster is still empty**, re-extracts the title until non-empty, and the late title is pushed into the live session via `RecordingManager.updateTitle` in `onMeetingEnded` (parallel to `updateRosterNames`) before the filename is built at transcript-write time. `RecordingSession.title` is now `var`.
  - **RESOLVED (see the dated entry near the top of this section for the full fix): the first real-meeting test came back `titleRefreshed=false` on every tick with `setErr=-25205` (`kAXErrorAttributeUnsupported`) — not `-25211`.** Root cause: `AXManualAccessibility` is a known-broken no-op on current Electron (electron/electron#37465 — Electron never advertises the attribute in `accessibilityAttributeNames`, so the set is rejected before it reaches Chromium's tree-builder). This is an upstream Electron bug, not a Heard AX-trust problem. Fixed by falling back to `AXEnhancedUserInterface` (the same attribute VoiceOver sets) when `AXManualAccessibility` fails — see `enableMeetingAppAccessibility`. **Still pending a second real-meeting confirmation** that the fallback actually wakes the tree end to end (title/roster populate).
  - **Roster — unblocked but unverified.** Waking the tree is *necessary* but not *sufficient*: `RosterReader`'s parser (hardcoded identifiers `roster-list`/`people-pane`/… and AXList/AXTable heuristics) has never run against real woken Teams output, so the roster may still return empty due to a parser/structure mismatch independent of the tree-wake. (Today participant names in transcripts come from voice matching, not this scrape.)
  - **Diagnostics for the next real meeting (Developer Mode on, tail `~/Library/Application Support/Heard/dict-debug.log`).** The flow is now self-diagnosing end to end:
    - `meeting start scrape: source=teams pid=… titleCaptured=<bool> rosterCount=N` — the anchor line at join.
    - `enableMeetingAppAccessibility: … setErr=<n>` — the wake result. `setErr=0` = nudge accepted (good); `setErr=-25211` = Heard itself untrusted (whole theory wrong, fix the grant); other non-zero = app busy/unsupported.
    - `roster poll tick=K: read=N total=M titleEmpty=<bool> titleRefreshed=<bool>` — one per 15 s poll; the timeline of title/roster recovery.
    - `roster poll tick=K: readRoster empty — AX tree dump (n/3): …` — emitted up to **3×** per meeting while the roster stays empty. A bounded (depth ≤ 9, ≤ 500 nodes) outline of Teams' real AX tree — role, identifier, description, truncated title/value per node. **This is the artifact to retune the parser from:** find the container holding participant names and update `RosterReader`'s `rosterIdentifiers` / list-role heuristics to match. The dump core is `RosterReader.diagnosticTreeDump(root:)` (unit-tested for structure/bounds/depth); live entry `diagnosticTreeDump(pid:)`.
    - Title extraction also logs its own `extractMeetingTitle: …` lines (windows-query error, window count, each raw→cleaned title) on every attempt.
  - **Screen-capture permission observer concurrency fix (unrelated cleanup found during this work):** the `NSWorkspace.didDeactivateApplicationNotification` observer block in `RecordingManager` accessed main-actor state from a `@Sendable` closure (4 warnings, would be Swift 6 errors). Now wrapped in `MainActor.assumeIsolated` (the block already runs on `queue: .main`). Build is warning-free for these.
- App-audio process collection is now per-app (`MeetingApp.isProcessFamilyMember`) instead of hard-coded to Teams — Zoom/Webex helper processes are tapped too. `RecordingManager.startRecording` takes a `source:` parameter.
- `skipNaming` uses `processingJob` (not `activeJob`) so a stale failed job can't pin the phase at `.processing` after "Skip All".
- Removed the dead `partialTranscript` plumbing (the batch dictation engine never produced partials) and its 10 Hz polling loop in `AppModel`.
- Dictation buffer is capped at 4 hours (matches the recording max); further audio is dropped with a one-shot log line.
- `PreprocessedTrack` stores its duration and supports `releasingSamples()`; the pipeline frees the mic track's sample buffer after transcription and the app track's after diarization, cutting late-stage peak memory.
- The cached System Audio grant (`audioCaptureTCCGranted`) is validated once per launch with a momentary tap, so a revoked permission no longer shows "Granted" forever. (Edge case: after `tccutil reset` with the flag still set, this validation tap triggers the TCC prompt at launch.)

- The pipeline is **generation-fenced** against the watchdog-abort race: `runGeneration` is bumped when a run starts and when `abortAndFailCurrentJob` fires; every post-await resumption point calls `ensureCurrent(generation)` (and the retry driver's `onUpdate` is guarded) before touching shared per-job state. A stuck FluidAudio call that ignores cancellation and returns minutes later now exits at its next checkpoint instead of corrupting the job that replaced it. The abort also re-kicks `runNextIfNeeded()`.
- `attemptAppAudioRebuild` recalibrates `micDelaySeconds` (`mic.start − app.start` against the post-rebuild `appStartTime`), so the ~2–4 s rebuild gap no longer skews `SegmentDeduplicator.dropMicBleed`.
- `PermissionCenter.refresh()` publishes only when the statuses actually changed, so the 3 s permission poll no longer re-renders every observing view on identical state. The 1 s meeting-detection poll is per spec (2 consecutive polls = ~2 s start latency); the stale "every 3 seconds" doc references were corrected.
- **Corrupt store files are quarantined, not wiped**: when `queue.json` / `speakers.json` exists but fails to decode, it is moved aside to `<name>.corrupt` (and logged) before starting fresh, so accumulated voice embeddings stay recoverable.
- **Batched speaker persistence**: per-meeting stat updates and retention archiving rewrite `speakers.json` once instead of once per profile (`SpeakerStore.updateStats(_:)` batch overload; `archiveInactiveSpeakers` single-pass).
- **Mic failure no longer loses the meeting**: `startRecording` treats the mic as best-effort, symmetric with the app tap. If the mic engine fails but the app tap comes up, recording continues app-audio-only with a `micCaptureFailed` flag — menu bar shows "Recording (no mic)" plus a warning banner. Only when *both* tracks fail does the start throw.
- **WAV write failures are surfaced**: disk-full/volume-gone errors in the mic tap and app IOProc are logged (once, plus counted into the periodic app-audio stats line) instead of being silently swallowed by `try?`.

- **Low Memory Mode is now automatic.** The old manual `lowMemoryMode: Bool` toggle is replaced by a tri-state `MemoryMode` enum (`.auto` / `.low` / `.normal`, default `.auto`) on `AppSettings`. `.auto` resolves via `SystemMemory.isLowMemoryMachine` — machines with **≤ 8 GB** physical RAM (`physicalMemory <= 8_589_934_592` bytes, via `ProcessInfo.processInfo.physicalMemory`) preprocess audio tracks sequentially; larger machines run concurrently. `AppSettings.effectiveLowMemory` is the computed resolution the pipeline consumes (`Services.runPreprocessing`). The settings UI (Advanced → Memory) is now a picker (Automatic / Force Low / Force Normal) whose subtitle reports the detected RAM and what Automatic resolved to. This also **fixes a persistence bug**: the old `lowMemoryMode` flag was never read or written in `SettingsStore`, so it silently reset every launch; `memoryMode` is now loaded and persisted by `rawValue`, with a one-time migration of the legacy boolean (`true → .low`, `false → .auto`). The threshold check is pure and unit-tested (`runSystemMemoryTests`).

**Dictation reliability fix (v0.2.4):** diagnosed an intermittent failure where dictation "started" (HUD shown) but nothing was transcribed/pasted, plus a perceived "hotkey won't stop it" lag. Root cause was an **AVAudioEngine input-tap stall** — `engine.start()` returned `running=true` while the input node delivered no buffers for 3–11 s (a CoreAudio HAL race), so the user spoke into a dead mic and `stop()` transcribed silence → empty result → no injection. Dev-mode correlation was a red herring (the debug log only writes when Developer Mode is on, so dev-mode-off sessions were simply invisible; failures occurred with dev mode on too). Four fixes:
- **Mic-stall detection + one rebuild** (`DictationManager.start`): after `startMicCapture`, `waitForFirstBuffer` polls up to 750 ms for the first tap buffer; if none arrives the engine is torn down and rebuilt once (clears most transient races), then `throw DictationError.micStalled` if it still stalls — converting a silent dead-mic into a visible error instead of an empty paste.
- **Empty-capture guard** (`DictationManager.stop` → `onNoAudioCaptured`): when a stop yields no usable text but the user listened ≥ 1.5 s, the UI surfaces "No speech captured — please try again" (`AppModel.dictationError`) rather than failing silently. Quick taps stay silent.
- **First-buffer latency logging**: `appendSamples` logs `latencyMs` from mic start to first buffer, so a recurrence is diagnosable at a glance (happy path ≈ 100 ms).
- **Hotkey debounce** (`HotkeyManager.handleHotkeyPressed`): a single physical press was delivered as 2+ `kEventHotKeyPressed` events within the same millisecond, causing a double-toggle; repeats within 250 ms are now dropped.

**Verifying the v0.2.4 dictation fix from logs (for the next agent).** The user runs the live test, then hands off; read the debug log and confirm the signatures below. The log only writes when **Developer Mode is on** — Settings → General → "Show Advanced Settings" ON, then Advanced tab → "Developer Mode" ON. Log path: `~/Library/Application Support/Heard/dict-debug.log`.

Pull the relevant lines:
```bash
grep -E "latencyMs|mic tap stalled|recovered after rebuild|throwing micStalled|onNoAudioCaptured|— debounced|firing onUtterance|TextInjector.inject" \
  ~/Library/Application\ Support/Heard/dict-debug.log | tail -80
```

What each fix should look like (and how to read pass/fail):
- **Healthy capture (fix #1/#4 baseline):** every start logs `appendSamples first buffer received — samples=… latencyMs=<N>`. On a healthy tap `N ≈ 50–200 ms`. Pre-fix failures showed multi-second gaps (e.g. `latencyMs=3527`, `11221`) with **no** recovery. A small `latencyMs` on every start = tap is delivering promptly.
- **Stall caught and recovered (fix #1 working):** if the tap stalls, you'll see `DictationManager.start mic tap stalled (<750ms no audio) — rebuilding engine once` immediately followed by `DictationManager.start mic tap recovered after rebuild`, and that session should then transcribe normally (`firing onUtterance` + `TextInjector.inject … axTrusted=true`). This is the success case — the bug self-healed instead of producing an empty paste.
- **Stall not recoverable (fix #1 degraded-but-visible):** `DictationManager.start mic tap still stalled after rebuild — throwing micStalled` means the mic is genuinely unavailable; the user sees the `micStalled` error (no silent dead-mic). If this recurs, suspect a device/HAL issue (input device, sample rate), not the app logic.
- **Empty result surfaced (fix #2 working):** `DictationManager firing onNoAudioCaptured — listenedFor=<N>s` (N ≥ 1.5) means a real session produced no text and the UI showed "No speech captured — please try again." Quick taps under 1.5 s intentionally stay silent and won't log this.
- **Hotkey debounce (fix #3 working):** duplicate presses now appear as `handleHotkeyPressed id=1 — debounced` instead of two `toggleDictation entered …` at the same timestamp (the second previously logged `toggleDictation dropped — inFlight=true`). Seeing `— debounced` lines = duplicates are being dropped earlier.

**Overall pass criteria:** across several start/stop cycles on real speech — small `latencyMs` every time, each session ends in `firing onUtterance` + a successful `TextInjector.inject … axTrusted=true`, text lands in the target app, and **zero** empty/silent results that aren't explained by a `recovered after rebuild`, `micStalled`, or `onNoAudioCaptured` line. Any unexplained empty transcript (no first buffer, no recovery line) means the stall guard isn't catching a case — capture the surrounding log window.

All items from the post-v0.2.2 robustness review are now resolved (see `ROADMAP.md` → Completed Technical Debt & Polish).

**Speaker labeling overhaul (post-v0.2.6, branch `claude/speaker-labeling-review-tgiikq`):**
- **Naming is now user-paced — countdown and auto-open removed.** The "Name Speakers" window no longer opens itself after a meeting and no longer auto-saves on a 120 s timer. Cues are the orange menu-bar badge, the "Name Speakers…" dropdown row, and a banner (with an open button) at the top of the Speakers settings tab. Closing the window means "later", not "skip" — candidates stay pending and the window can be reopened; "Skip All" is the only path that persists placeholders. `onNamingRequired` now *appends* candidates so a second meeting's batch can't clobber a pending one, and `onPipelineIdle` restores `.userAction` (not `.dormant`) while candidates are pending. Pending candidates and their surviving clip references persist across app restarts via `naming_candidates.json`; the stale-recordings sweep preserves those clips.
- **No more unidentifiable speakers with dead play buttons.** (a) Candidates with no extractable clip are dropped before the prompt (transcript keeps the `Speaker N` label; no profile is created). (b) `skipNaming` no longer persists a placeholder whose clips failed to persist. (c) `SpeakerStore.pruneUnidentifiablePlaceholders()` runs at launch and deletes placeholder-named profiles with no clip file on disk (they're excluded from matching, so nothing of value is lost). (d) Roster-auto-assigned profiles now get up to two voice clips extracted straight into `speaker_clips/` (`PipelineProcessor.extractProfileClips`).
- **Speakers table: "Time in Meetings" is now sortable** (the column was missing its `value:` key path; Name/Meetings/Last Seen already worked).
- **"Split voices" replaces discard-only handling of merged clusters.** The pipeline computes a per-clip embedding for every extracted sample (`PipelineProcessor.perClipEmbeddings`: diarizer chunk embeddings overlapping the clip's region, VAD-mapped to original time, aggregated via `SpeakerEmbeddingAggregator`; carried on `NamingCandidate.clipEmbeddings`). In the naming window, a candidate with ≥ 2 samples offers "Split voices": `AppModel.splitCandidate` replaces it with one sub-candidate per clip (named `<placeholder> · voice N`), each carrying its clip-local embedding — never the polluted cluster centroid (empty if unavailable). The transcript keeps the original placeholder (segment-level re-attribution is impossible post-merge). "Discard" remains for hopeless candidates.
- **Naming a speaker with an existing profile's name now merges instead of duplicating**: `saveSpeakerName` folds the new embedding (via `SpeakerMatcher.addEmbedding`, extracted from `updateDatabase` and unit-tested) and clips into the case-insensitively matching non-placeholder profile, bumping stats; clips are capped at 5 per profile (oldest deleted from disk).
- **Roster N:N ordered auto-assignment removed.** Pairing sorted roster names to diarizer cluster order was a coin flip that wrote wrong name↔voice pairs into transcripts and poisoned profiles. Only the unambiguous 1:1 case still auto-assigns; multiple unknowns become suggestions in the naming prompt.
- Dead code removed: `AppModel.namingDismissTask` (never scheduled), `showNamingPrompt` (auto-open plumbing), unused `NamingCandidateRow` view.
- First pass verified green on macOS CI (run 165: build + full test suite).

**Speaker labeling follow-up (same branch, second pass):**
- **Speaking Time metric.** `SpeakerProfile.totalSpeakingTime` (backward-compatible decode, defaults 0 for old files) accumulates the sum of each speaker's *pre-merge* transcript segment durations — `mergeConsecutive` extends blocks across intra-speaker silence, so merged segments would overcount. Flows through `UnmatchedSpeaker` → `NamingCandidate` → profile creation/merge, and `SpeakerStore.updateStats` gained an `addSpeaking` field. New sortable "Speaking Time" column in the Speakers table ("Time in Meetings" retained; both use a shared `durationText` formatter: "2h 05m" / "14m" / "38s").
- **Pending naming candidates survive restart.** `NamingCandidate` is now Codable; `NamingCandidateStore` (`naming_candidates.json`) mirrors every change to `AppModel.namingCandidates` via `didSet` and reloads at bootstrap — dropping clips whose files are gone and whole candidates left clipless (same "can't listen → can't identify" rule as the pipeline). Pending clips are added to the stale-recordings-cleanup preserve set so the 48 h sweep can't strand them. Restored candidates re-raise the `.userAction` badge; `startWatching`/`stopWatching` no longer clobber it.
- **Voice match strictness is user-tunable.** `AppSettings.speakerMatchThreshold` (default 0.30, range 0.15–0.45) feeds `SpeakerMatcher.matchSpeakers(matchThreshold:)`; new Advanced → Voice Matching card (slider "Stricter" ↔ "Looser" + reset), parallel to the Diarization card. The confidence margin (0.10) remains a constant.
- **Roster suggestions are now honest.** Instead of pairing the *i*-th sorted roster name to the *i*-th candidate (arbitrary), every candidate carries the full unmatched-roster list (`NamingCandidate.suggestedNames`) rendered as tappable chips ("maybe: Alice · Bob …", capped at 3 + overflow count) that fill the name field; the field is only pre-filled when exactly one roster name is unmatched (the unambiguous case). Split parts inherit the parent's suggestions.
- **N-way merge.** "Merge Selected" now accepts 2+ profiles. The survivor is picked by `SpeakerMatcher.mergePrimary` (human-given name beats placeholder, then most meetings, then oldest `firstSeen` — unit-tested); one consent dialog covers all explicitly-named profiles being folded in (placeholders rewrite without asking). `SpeakerStore.merge` now also caps merged embeddings at `maxEmbeddingsPerSpeaker` and clips at 5 (overflow clip files deleted) and sums `totalSpeakingTime`.
- Tuple cleanup: the 5-field unmatched-speaker tuple threaded through `TranscriptDocument`/`AudioClipExtractor` is now the `UnmatchedSpeaker` struct.
- New tests: updateStats speaking time, merge caps/speaking sum, NamingCandidateStore round-trip + missing-clip pruning, custom match threshold, mergePrimary ordering.

**UI file split (completed tech debt):** the ~1.9 kLOC `Views.swift` was split by view area into `DesignSystem.swift`, `MenuBarView.swift`, `SpeakerNamingView.swift`, `SettingsView.swift`, `SettingsTabs.swift`, and `SettingsComponents.swift` (all in `Sources/HeardCore/`). Pure move — no logic or symbol changes.

**Transcript library ("Meetings" settings tab) is implemented.** A searchable, sortable table of prior meeting transcripts; rows open the `.md` externally via `NSWorkspace.open` (no in-app rendering). Backend: `TranscriptLibrary` (`Sources/HeardCore/TranscriptLibrary.swift`) — `scan(directory:)` enumerates top-level `.md` files in the configured output folder (skipping hidden files and standalone `*_note.md`), `parseRecord` reads the first ~1 KB header (`# Title` / `**Date:**` / `**Duration:**` / `**Participants:**`) with filename-title + mtime fallback for malformed/pre-format files; newest-first sort; no index file or persistence. UI: `TranscriptLibraryView.swift`, wired as `SettingsTab.meetings` between Speakers and Advanced — search on title+participants, sortable columns, per-row Open + double-click, context menu (Open / Reveal in Finder / Move to Trash with confirmation), empty + missing-folder states, refresh on appear/output-dir change/manual button. The menu bar dropdown's old "Open Transcripts" (open folder) row was replaced by "Transcripts…" which deep-links to the tab.

**AX-tree-wake root cause found + fixed, plus the opt-in meeting-chat-scraping feature (post-v0.2.6).** A real Teams meeting confirmed the tree-wake nudge was failing with `setErr=-25205` (`kAXErrorAttributeUnsupported`), not the `-25211` the original fix assumed. Root cause (confirmed via electron/electron#37465, cross-checked with a second opinion from an independent Antigravity/agy investigation run through the `delegate` skill): `AXManualAccessibility` never actually works on current Electron builds — Electron doesn't advertise the attribute in `accessibilityAttributeNames`, so the set is rejected before Chromium's tree-builder ever sees it. This affects any Electron app, not just Teams, and isn't fixable from Heard's side.

- **Fix:** `enableMeetingAppAccessibility` now falls back to the private `AXEnhancedUserInterface` attribute (the same one VoiceOver sets) whenever `AXManualAccessibility` fails; it logs `setErr=<n> fallbackSetErr=<n>` so a future log capture shows which path actually woke the tree. `AXEnhancedUserInterface` is confirmed (both via the Electron issue thread and agy's independent research) as the standard, low-risk way third-party AX tools coexist with Electron on macOS — no realistic risk of Microsoft treating it as automation abuse. It does have side effects on the *target app* while set (reported: altered window positioning/sizing, interference with tools like Rectangle/Magnet, and possibly disabled UI animations) — so `disableMeetingAppAccessibility` unsets it again on every meeting-end path (`stopWatching`, disabled-mid-meeting, and normal `.endMeeting`). **Still needs a second real-meeting confirmation** that this actually resolves `titleRefreshed`/roster population end to end — the fallback logic itself is unit-untestable (it's a live AX side effect), so this can only be confirmed from `dict-debug.log` on a real call.
- **New: opt-in Teams-chat scraping, interleaved into the transcript.** `ChatReader.swift` mirrors `RosterReader`'s identifier-heuristic pattern (ships with only the identifier-search strategy — no generic "any list" fallback, to avoid a false-positive match against the roster panel) and is polled from the same 15 s roster-poll tick, gated behind a new `AppSettings.includeMeetingChat` toggle (**default OFF** — a considered call, not an oversight: unlike the roster (names only) or in-meeting notes (the user's own words), this passively captures other participants' written words without their per-message consent, which agy's review flagged as a real enterprise-IT/compliance risk if defaulted on). New `ChatMessage` model (offsetSeconds/sender/text) follows the exact `MeetingNote` carry-through pattern: `RecordingSession.chatMessages` → `RecordingManager.updateChatMessages` (dedups by exact sender+text against everything already captured, stamping `offsetSeconds` as "now" since Teams' AX tree doesn't reliably expose per-message send times) → `PipelineJob.chatMessages` → `TranscriptDocument.chatMessages` → `TranscriptWriter.renderBody` (rendered as `_**Chat — <Sender>:** ...text..._`, interleaved chronologically alongside segments and notes). Settings UI: new "Meeting Chat" section in the Recording tab.
  - **Known, documented limitations** (see `ChatReader`'s doc comment): Electron's chat list is virtualized/lazy-rendered, so only on-screen messages ever reach the AX tree — scrollback and messages sent while the panel is closed are unreachable, permanently. Dedup is exact (sender, text) match, so a genuinely repeated identical short message ("yes", "+1") from the same sender is only captured once. Message edits/deletes are not reflected. **Real AX identifiers for Teams' chat pane are still unknown** — `chatIdentifiers` in `ChatReader.swift` are best-guess placeholders; `ChatReader.diagnosticTreeDump` (reuses `RosterReader`'s dump core) is the tool to retune them from once a real meeting has the chat panel open during the same diagnostic session as the AX-wake retest above.
  - 7 new tests (`runChatReaderTests` + chat-interleaving cases in the transcript-writer tests); the current suite has 231 passing tests, `swift build` clean.
  - This workstream was validated mid-flight by an independent Antigravity CLI (`agy`) investigation, launched via the `delegate` skill for a second opinion on both the AX-fix root cause and the chat-scraping design (privacy default, dedup approach, virtualization gotchas) before implementation — see conversation history for the full report.

## Status of 2026-11-21 changes (working tree, not shipped)

Nothing below is shipped. The code is in the working tree on `main` at 1164a3c, uncommitted. **Native validation is not done.** This host is Linux with no Swift toolchain, so nothing was compiled, tested, or run on macOS. "Implemented" means the code exists in the working tree. "Native-unverified" means it has not been built or run on macOS.

- **Batch engine (implemented, native-unverified):** English Unified (Beta) (`TranscriptionModel.unified`, Parakeet Unified EN 0.6B through FluidAudio `UnifiedAsrManager`) is the default for new installs and for settings never saved. Saved English (Optimized) (TDT v2) and European Languages (Beta) (TDT v3) choices are kept. There is no launch-time or automatic rewrite of saved settings; changing the default does not change a saved choice. An older build that reads an unknown saved value falls back to TDT v2.
- **Dictation (implemented, native-unverified):** while Unified is selected, dictation uses English (Optimized) TDT v2, and Settings says so. The TDT v2 files download only when dictation is enabled and used. They are not part of the meeting readiness check.
- **Readiness and downloads (implemented, native-unverified):** the batch row reports only the selected engine's files. Unified needs four files: encoder_int8, decoder, joint_decision_single_step, and vocab.json. Weights download at runtime from FluidInference conversions. No model weights are bundled with the app.
- **FluidAudio (pin changed, not resolved):** `Package.swift` now pins `exact: "0.18.4"`. `Package.resolved` was edited by hand to revision `e0c6103bc87a88d25276cad491c86e757f58c865`, version 0.18.4. It has not been resolved, built, or run.
- **Silero VAD (unchanged):** keeps the Core ML artifact `silero-vad-unified-256ms-v6.2.1`. Upstream v6.2.3 changes Python packaging only (optional torchaudio). The model blobs are identical by git blob SHA across v6.2.1, v6.2.2, and v6.2.3: `silero_vad.onnx` 80c5592e, `silero_vad.jit` 5c6988d6, `silero_vad_16k_op15.onnx` 625ad890, `silero_vad_half.onnx` 97e39fb3, `silero_vad_op18_ifless.onnx` 4517e2f9. FluidInference publishes no 6.2.3 Core ML artifact. The audit does not prove that the Core ML conversion came from these blobs, so the name stays 6.2.1 and no provenance claim is made beyond that.
- **Licensing (documentation only):** Parakeet Unified EN is governed by the NVIDIA Open Model License. The FluidInference conversion card lists CC-BY-4.0, but that metadata does not govern the underlying model. The required notice and links are in README. No in-app license text or About entry was added.
- **Recording recovery (implemented, native-unverified):** active recordings are journaled to `active_recordings/`. At launch, journaled recordings and WAV pairs that no job references are queued before the 48 h cleanup runs. Quitting queues the active recording. Repeated handoffs are guarded. A non-dismissible banner reports journal or queue failures. The unbounded microphone `AsyncStream` was removed. Tests added, none run: 28 recovery tests, one partial-frame WAV test, and 13 model and settings tests. Not covered by unit tests: `willTerminate`, the bootstrap sequence, RecordingManager callbacks, and capture on a Mac.
- **Not done:** microphone device-change recovery, a bounded live handoff, and the AgentFeed runtime. AgentFeed is planned only, in [`plans/agent-feed.md`](./plans/agent-feed.md). No live ASR, feed files, toggles, or endpoints exist.
- **Next (macOS):** `swift package resolve`, `swift build`, `swift run HeardTests`, the settings-compatibility tests, and native recovery checks (quit mid-meeting, forced kill, relaunch). This entry will be updated with the results.

## Dictation Delivery Fixes (2026-11-22, PR #50, not released, not tried by hand on a Mac)

Implemented:
- Clipboard (`PasteboardLease.swift`, `TextInjector.swift`): the transcript paste snapshots every readable representation of every item (previously the first type only), restores an empty clipboard as empty, keeps a user copy made during the restore window, and handles overlapping pastes so the original clipboard is restored and no earlier transcript is. Restore is scheduled even when Cmd+V events cannot be created (previously the transcript stayed on the clipboard). Paste timing unchanged (0.2 s focus settle, 0.5 s restore).
- Hotkey (`HotkeyManager.swift`): `registrationStatus` (`inactive` / `registered` / `failed(OSStatus)`) and an `onRegistrationStatusChange` init parameter. `failed` persists until a later successful activation or deactivation. `updateHotkey` re-attempts after a failed registration (previously a failed manager ignored the new combo).

Settings > Dictation shows a "Dictation Model" readiness row (`DictationReadinessSection.swift`) bound to `ModelDownloadManager.dictationReadiness`. It is hidden when dictation is off, shows Not downloaded, Downloading, or Ready, and shows the failure message with a Retry that calls `prepareDictationEngine()`. The menu bar and Settings follow `DictationManager.state` (idle starts, loading shows Cancel, listening stops, transcribing is disabled). The menu bar banner (`DictationStatusBanner`) is instantiated whenever dictation is enabled and observes the download manager, so a failed engine shows Retry even when `dictationError` is nil. The readiness failure has no Dismiss; it persists until Retry succeeds or dictation is turned off. An explicit `dictationError` has Dismiss. A hotkey that is not registered (`dictationHotkeyStatus`) shows a warning in the menu bar and in Settings. The menu bar icon shows a grey dot while preparing and a red dot for an error. The HUD follows the existing preference, and no OS notifications are posted.
These views use AppModel's `retryDictationSetup()`, `cancelDictation()`, and `dictationHotkeyStatus`.

Tests: `runDictationDeliveryTests` in `Tests/HeardTests/DictationDeliveryTests.swift` (7 clipboard, 1 hotkey mapping), plus the lifecycle and readiness suites. All are registered in TestRunner and pass in macOS CI.

Still to check on a Mac: first start with no model downloaded, cancel while loading, push-to-talk release while loading, switching the transcription model while loading, a meeting starting while loading, a hotkey already taken by another app, and clipboard restore after a paste.

## Capture and Teams Metadata Fixes (2026-10-29)

- App audio now uses a **tap-only aggregate** rather than including the default output hardware's input streams, which can place a headset microphone ahead of the process-tap stream. The callback copies all float32 buffers (interleaved or planar) instead of assuming buffer zero is interleaved stereo.
- (Rebased onto main: rebuild/health handling is now main's `AppAudioHealthMonitor`; this PR only contributes the tap-only aggregate + `AudioCaptureSupport.copyInput`.) Quiet meetings no longer cause a destructive WAV rebuild or a false mic-only failure. The no-callback recovery preserves the existing WAV file and original start time; an incompatible sample-rate change fails explicitly rather than appending at the wrong rate. WAV write errors are logged instead of swallowed, and late non-zero audio can confirm capture.
- Teams metadata discovery includes the installed WebView and ModuleHost UI hosts, not just the power-assertion main process. Roster traversal handles deeper AX trees, and polling retries an initially missing title. The final title/roster is propagated to the transcript job without losing recording paths, timing, or notes.
- Runtime inspection confirmed modern Teams helper processes on this machine. The initial patch was installed to `/Applications/Heard.app` using the available local `Heard` signing identity (the original Developer ID key was unavailable), with rollback app/data copies under `/tmp/heard-install-rollback-20261029/`. Live recording resumed: app WAV contained strong non-zero audio while mic WAV was nearly silent. This supports independent capture but is not a listening/transcript validation. The later participant-parser fix was subsequently installed as described below.
- Local default SDK points to macOS 27 and fails on missing `SwiftUIMacros.StateMacro` with the installed Swift 6.4 CLT. Verified build/tests using `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift build` and the same prefix with `swift run HeardTests`. Final regression run after live roster fix: **171/171 passed**. Existing Combine/concurrency and CLT linker-path warnings remain.
- **Live roster follow-up:** current Teams exposes `Participants AXGroup → Attendees AXOutline → AXRow → AXStaticText`. Legacy extraction mistakenly accepted section headings and status-decorated row titles. A scoped name-leaf parser now strips `(You)` and excludes headings/status/avatar text. Independently recompiled current source extracted **14 names** during the live meeting; separate structural validation matched all 14 roster name leaves exactly. Added four observed-hierarchy regressions and bounded/cached AX reads. The renderer initially exposed an empty shell, then became readable; cause is unproven, so no unsupported accessibility setter was added. This follow-up was installed and relaunched after user approval; installed signed binary hash matched the staged build and signature verification passed. The user confirmed Zoom watching had been switched off, explaining the missing Zoom recording (not a detection bug). The earlier audio patch resumed recording with non-zero app audio.
- Next verification: verify the installed participant fix carries names into a finished transcript. Build/install with the stable signing identity when available, grant required permissions, and record a Teams call with remote speech plus the Participants panel visible. Check both WAV tracks independently and confirm the meeting title and names in the generated transcript. Do not reset TCC unnecessarily.

## What's Working

### Meeting Detection
- Polls `IOPMCopyAssertionsByProcess()` every second for meeting-app power assertions (2 consecutive hits = ~2 s start latency, per spec)
- Extracts meeting title from Teams window via Accessibility API (`AXUIElement`)
- Debounce/cooldown logic lives in the pure `MeetingDetectionState` value type — 2 consecutive detections to start, 5s cooldown after end — so the state machine is driven by tests without IOKit
- Simulation mode available for testing without a real Teams call (with `isSimulated` flag to prevent polling interference)

### Audio Capture
- **App audio**: `CATapDescription` process tap on all Teams-related PIDs (main + helpers), routed through a private aggregate device + `AudioDeviceCreateIOProcIDWithBlock`, recorded to WAV (32-bit float non-interleaved PCM)
- **Microphone**: Separate `AVAudioEngine` instance recording to WAV
- Both tracks saved to `~/Library/Application Support/Heard/recordings/`
- Mic delay calibration stored per session for alignment
- 4-hour max recording duration with automatic split and re-start
- Temp file cleanup on app launch (removes stale `.wav` files older than 48 hours)
- Orphan aggregate-device cleanup on app launch (destroys any `com.execsumo.heard.tap.*` private aggregate devices left behind by a crashed recording)
- **Tap UID**: `tapDesc.uuid = UUID()` is set on `CATapDescription` before calling `AudioHardwareCreateProcessTap`; `tapDesc.uuid.uuidString` is used directly in the aggregate device's tap list — avoids the silent failure path of querying `kAudioTapPropertyUID` via `AudioObjectGetPropertyData` after the fact
- **IOProc instead of AUHAL**: `AudioDeviceCreateIOProcIDWithBlock` is called directly on the aggregate device (dispatched to a serial queue so CoreAudio copies buffers before dispatch). The tap delivers interleaved stereo float32; the IOProc deinterleaves into `AVAudioPCMBuffer` matching `AVAudioFile.processingFormat` (non-interleaved float32) before writing
- **Diagnostic logging** (`log show --last 1m --predicate 'process == "Heard"' --info`): default output device + sample rate at start; default-output-change warnings; IOProc stats every 10s (cycles, frames, non-zero %, peak/RMS in dB); silence warnings distinguishing "no callbacks fired" vs "callbacks firing but all-zero samples"
- **Recording self-test + one-shot recovery**: at T+2s, non-zero samples confirm capture. Missing callbacks trigger one rebuild with fresh process enumeration while preserving the WAV. Valid silent buffers wait for meeting audio rather than rebuilding or reporting mic-only. Missing frames/write failures flag `appAudioTapFailed`; late successful samples clear the flag.
- **`stopWatching` ends the active meeting**: toggling watching off mid-meeting fires `onMeetingEnded` synchronously so the recording stops and the transcript pipeline runs. `AppModel.stopWatching` preserves the resulting `.processing` phase instead of overwriting it with `.dormant`.
- **TCC permissions**: Microphone is required for local capture; System Audio and Screen Recording enable the app-audio track; Accessibility enables meeting metadata/roster reads and dictation injection. Recording degrades when one capture track is unavailable and only fails to start when both tracks fail. Use `./scripts/bundle.sh --reset` to clear the grants and reinstall cleanly.
- **Screen Recording grant caching**: the grant persists in UserDefaults (`screenCaptureTCCGranted`) so it survives macOS 15's stale `CGPreflightScreenCaptureAccess()` on fresh launches. The cache is reconfirmed after launch via `ScreenCaptureGrantCache` (pure, tested state machine in `Services.swift`): a grant cached from a previous session is trusted for a ~30 s grace window (10 probes × 3 s poll) and cleared if probes keep failing — covering revocation while the app wasn't running. A grant confirmed live within a session is never downgraded (revocations only take effect after restart); an authoritative `SCShareableContent` false (post-"Grant…" check) clears the cache immediately.

### Pipeline (Fully Implemented)
- Sequential job queue with stages: queued → preprocessing → transcribing → diarizing → assigning → complete
- **Preprocessing**: Resample to 16kHz mono via `AudioConverter`, Silero VAD silence trimming, `VadSegmentMap` for timestamp remapping
- **Transcription**: English Unified (Beta) (default for new and never-saved settings; native-unverified) via `UnifiedAsrManager` with timed batch output, or Parakeet TDT V2/V3 (user-selectable) via `AsrManager` with 16k sample minimum guard. Each transcribe call uses a fresh `TdtDecoderState`, so no context bleeds between tracks or jobs. Always passes `language: .english` — required by FluidAudio 0.14.x to keep v3 from emitting Cyrillic for short Latin-script utterances; ignored by v2.
- **Diarization**: `OfflineDiarizerManager` on app track only (mic track is a single known speaker, diarization was unused). Clustering parameter is user-configurable via `AppSettings.diarizationClusteringSimilarity` (default 0.65, range 0.40–0.85 in 0.05 steps; FluidAudio's library default is 0.60). FluidAudio's `OfflineDiarizerConfig(clusteringThreshold:)` is actually a cosine *similarity* — AHC merges when cos_sim ≥ threshold, so higher = stricter separation, more clusters. The 0.65 default biases toward over-splitting because merging in the Speakers tab is easier than recovering a polluted embedding.
- **Speaker Assignment**: Cosine distance matching against `SpeakerStore`, confidence margin filtering, embedding diversity management
- Non-retryable errors (no audio, too short) fail immediately; transient errors retry 3x per session with backoff (5s, 30s, 5min) via `PipelineProcessor.executeWithRetry` (closure-driven, testable)
- `retryCount` is cumulative across sessions with a lifetime cap of 6 (`PipelineProcessor.lifetimeRetryLimit`). User-initiated retry (`retryFailedJob`) resets `retryCount = 0` for a fresh budget.
- Jobs persist to JSON and survive app restart. `PipelineQueueStore.prepareForResume()` runs at launch: failed/mid-stage jobs (orphaned by crash) are re-queued if `retryCount < lifetimeRetryLimit`; jobs at/above the cap stay `.failed` until the user explicitly retries.
- Pipeline fires `onPipelineIdle` callback so app phase returns to dormant
- Markdown transcript output with timestamped speaker-labeled segments

### Custom Vocabulary Boosting
- Batch meeting transcription and batch dictation both apply vocabulary via post-processing CTC rescoring in `PipelineProcessor.applyVocabularyBoosting` / `DictationManager.rescoreWithVocabulary`: the rescored text replaces the original when the CTC model is available.
- Best-effort: any failure (CTC model not downloaded, tokenizer load failure, missing tokenTimings) is logged and the original transcript is kept — vocab boosting never fails the pipeline
- Requires the user to download the CTC 110M model from Advanced → Models on Disk; without it, vocabulary terms are stored but not applied

### Model Management
- `ModelDownloadManager` pre-downloads the selected batch engine (Unified or TDT), VAD, the diarizer, and CTC 110M via FluidAudio. TDT v2 for dictation is fetched only when dictation is enabled with Unified selected.
- Dictation uses the selected batch Parakeet TDT model (v2 or v3). While English Unified is selected for meetings, dictation uses TDT v2 (English (Optimized)) and Settings says so. There is no separate streaming EOU model in the current model catalog
- Status detection checks FluidAudio's actual cache paths (`~/Library/Application Support/FluidAudio/Models/`)
- Progress tracking per model during download
- Models download at runtime on the first meeting if not pre-downloaded

### In-Meeting Notes
- During an active recording, the user can press a global hotkey (default Ctrl+Shift+N, configurable in Settings → General → Meeting Notes) to open a small floating composer panel.
- Composer is an `NSPanel` subclass overriding `canBecomeKey` so the text editor takes focus immediately; first keystroke goes into the field. Return saves, Cmd+Return inserts a newline, Esc cancels. The text field is a custom `NSViewRepresentable` (`NoteTextEditor`/`NoteNSTextView`) that intercepts key events at the AppKit level — SwiftUI's `onKeyPress` is not used because `TextEditor`'s underlying `NSTextView` consumes Return before SwiftUI sees it.
- The note's recording-relative timestamp is captured at panel-open time (not submit time), so a slow typer's note still anchors to when they reacted.
- Notes are stored on `RecordingSession.notes` while the meeting is in progress; carried into the `PipelineJob` when recording stops; persisted in `pipeline_queue.json` (with backwards-compat decoding for pre-feature queue files).
- If the user submits *after* the meeting has ended, `PipelineProcessor.attachNoteToFinishedJob(at:text:)` finds the matching enqueued/processing job by wall-clock time and attaches there instead.
- `TranscriptWriter.renderBody` interleaves notes with spoken segments by timestamp and renders them as `[mm:ss] _**Note from <userName>:** ...text..._` (italicized, distinct from `**Speaker:**` blocks). Empty `userName` falls back to `Me` — same convention as the mic-track speaker label.
- `HotkeyManager` was refactored to support multiple hotkeys: each manager owns a unique `id` (1 = dictation, 2 = notes), all sharing one Carbon event handler that dispatches by `EventHotKeyID`.
- Hotkey-pressed with no active recording: opens a standalone composer (no elapsed-time offset shown). On save, writes a Markdown file named `yyyy-MM-dd_HH-mm-ss_note.md` to the user's configured output folder. Write failures surface as `errorMessage` + a beep.

### Meeting Chat Scraping (opt-in, built but not yet verified against a real meeting)
- Off by default (`AppSettings.includeMeetingChat`, Settings → Recording → Meeting Chat). Deliberately not automatic like the roster/notes — see the dated status entry above for why.
- `ChatReader.readChatMessages(pid:)` walks the same woken Teams AX tree as `RosterReader`, polled from the existing 15 s roster-poll tick (`MeetingDetector.startRosterPolling`) only when the setting is on.
- `RecordingManager.updateChatMessages(_:)` dedups incoming (sender, text) pairs against everything already captured for the session and stamps `offsetSeconds` as "now" relative to the recording start.
- `TranscriptWriter.renderBody` interleaves chat chronologically alongside segments and notes: `[mm:ss] _**Chat — <Sender>:** ...text..._`.
- **Not yet validated against real Teams output** — `ChatReader`'s identifiers (`chat-pane-list`, `message-list`, etc.) are best-guess placeholders, same starting position `RosterReader` was in before its first real-meeting tree dump. Use `ChatReader.diagnosticTreeDump(pid:)` (reuses `RosterReader`'s dump core) on the next real meeting with the chat panel open to retune them.

### Dictation (Fully Working)

The dictation feature captures mic audio, transcribes the captured buffer on stop with batch Parakeet TDT, and injects the normalized result via clipboard paste. Requires Accessibility permission granted to a stable-signed build.

#### What's built:
- **`DictationManager.swift`**: Uses a standalone `AVAudioEngine` for mic capture and FluidAudio's batch Parakeet TDT manager for post-stop transcription. Model keep-alive defaults to 120 seconds. Custom vocabulary is applied by CTC rescoring when the model is downloaded, and custom formatting/ITN normalization runs before injection.
- **Auto-pause on meeting start**: `AppModel.stopDictationIfActive()` is called from `onMeetingStarted` before recording begins. This prevents the dictation mic engine from picking up remote participants' audio through speakers and injecting it as text into the focused app. Dictation does not auto-resume when the meeting ends — the user must restart it manually.
- **Push-to-talk race condition fixed**: `AppModel` tracks a `pushToTalkKeyHeld` flag (set on press, cleared on release). After `DictationManager.start()` completes (which can take several seconds on first use due to model loading), `toggleDictation()` checks whether the key is still held. If the key was released before loading finished, dictation is stopped immediately, preventing it from becoming stuck on.
- **`TextInjector.swift`**: Restores the field focused when dictation started when possible, then injects via clipboard paste and a CGEvent Cmd+V. Accessibility permission is required.
- **`HotkeyManager.swift`**: Carbon `RegisterEventHotKey` for global Ctrl+Shift+D hotkey. Does NOT require Accessibility permission. Supports configurable hotkey combos stored in `AppSettings`. Function keys (F1–F20) are allowed as hotkeys without a modifier key — the `HotkeyRecorderView` validator skips the modifier-required check for function key codes.
- **Global hotkey**: Working. Ctrl+Shift+D toggles dictation on/off from any app.
- **Mic capture**: Working. Tap installed at the bus's native format; one `AVAudioConverter` handles both stereo→mono downmix and any-rate→16 kHz resampling in the callback (proper polyphase filter, not linear interpolation).
- **Speech recognition**: Working perfectly. Tested transcriptions: "Alright, did Claude figure it out this time? Beep bop boop.", "Is this working now?", etc.
- **Text injection**: Working. The normalized post-stop utterance is pasted into the restored focus target when possible.
- **UI**: Dictation settings tab with enable toggle, hotkey display, model download card, Accessibility warning, live status. Menu bar shows dictation state.

### UI
- **Paper design system** — full visual reskin applied. 20-token warm "Paper" palette (`bg #F5EFE4`, `surface #FBF7EF`, `surfaceAlt #EFE7D7`, `sidebar #EBE2CE`, `accent #3F5C8C`, `good/warn/bad` soft tints, dark recording strip `recordingBg #2E3338`). All windows and sheets force light-only appearance via `preferredColorScheme(.light)`.
- **Custom sidebar** — `NavigationSplitView` replaced with a manual `HStack` (188 px sidebar + detail pane) for full color control. `HeardMark` squircle glyph (Canvas-drawn: warm gradient bg, dark bubble, three-dot motif) in sidebar header and About tab.
- **Card-based settings layout** — `SettingsCard`/`CardRow`/`ToggleRow` primitives replace `Form`/`.formStyle(.grouped)`. `HeardToggleStyle` (30×18 px pill, accent on / muteSoft off). `StatusDot` with 13 px glow-ring pulse animation.
- Menu bar dropdown (268 px wide) with status card (dark `#2E3338` bg while recording/dictating, Paper bg otherwise), recording timer, and quick actions
- Menu bar icons are SF Symbols with symbol effects (`recordingtape`, `record.circle` + `.breathe`, `waveform` + `.variableColor`, `exclamationmark.circle.fill`, `person.crop.circle.badge.exclamationmark`)
- **Menu bar reactivity fix**: `MenuBarView` holds direct `@ObservedObject` subscriptions to `queueStore`, `recordingManager`, `pipelineProcessor`, and `meetingDetector` — required because `MenuBarExtra(.window)` does not reliably re-render from forwarded child-store `objectWillChange` events. `MeetingDetector` is now an `ObservableObject` with `@Published isWatching`; `MenuBarIcon` subscribes directly so the paused/dimmed state reflects toggles immediately. `PipelineProcessor.runNextIfNeeded` also recovers orphaned non-terminal jobs (left in mid-stage when the processor is idle) by re-queuing them, charging a retry against the lifetime cap.
- Settings window (680×500, opened via `@Environment(\.openWindow)`) with **General**, **Recording**, **Dictation**, **Speakers**, **Meetings**, **Advanced**, and **About** tabs. Advanced is hidden until enabled from General; model management lives in Advanced → Models on Disk.
- Standalone "Name Speakers" window scene (id `speaker-naming`, 560×520) with per-candidate audio playback, roster suggestions, and per-candidate Split voices / Discard actions — user-paced, no countdown
- Keyboard input works in Settings — `WindowActivationCoordinator` reference-counts `.accessory`/`.regular` transitions across the Settings and Name Speakers windows so closing one while the other is still open never steals keyboard focus
- Output folder picker via `NSOpenPanel`
- Custom vocabulary management lives in the Recording tab (add/remove terms, 2-char min, 50-term cap) — terms applied to both transcription and dictation via CTC boosting
- Custom formatting commands live in the Dictation tab (map spoken phrases like "new paragraph" to written text like `\n\n`) — applied to both transcription and dictation via ITN rules
- Speaker table with inline rename, N-way merge, delete (context menu), search, and sort (Name / Meetings / Time in Meetings / Speaking Time / Last Seen); a leading **Voice** column has a play/stop button that replays the speaker's saved voice clip via a shared `SpeakerClipController` so only one clip plays at a time
- Model download status with progress bars and per-card download buttons, plus a "Download All Models" shortcut
- Permission status with grant buttons and System Settings deep-links (Microphone + Screen Recording + Accessibility), surfaced inside the General tab
- Launch at login via `SMAppService`
- Quit button in menu bar dropdown

### Accessibility Roster Scraping
- `RosterReader.swift` reads Teams participant names via macOS Accessibility APIs (`AXUIElement`)
- Three fallback strategies: identifier-based search → container search → window title parsing (all via AX API)
- Filters out UI control strings (mute, unmute, raise hand, etc.)
- Polled every 15 seconds during active meetings to accumulate participant names
- Used for automatic speaker name assignment when diarization detects unmatched speakers

### Speaker Naming Prompt (Fully Working)
- Dedicated "Name Speakers" window, **user-initiated** — opened from the menu bar dropdown ("Name Speakers…" row, orange badge) or the Speakers settings tab banner; it does not auto-open and there is no countdown. Candidates stay pending until the user saves, skips, splits, or discards them; closing the window keeps them pending, and pending candidates persist across app restarts (`naming_candidates.json`).
- Each unmatched speaker shows **playable audio clips** (up to 3 × ~10s of their clearest speech from diarization). Speakers with no extractable clip never reach the prompt — a voice the user can't hear can't be identified.
- Audio playback via `AVAudioPlayer` with play/stop toggle per speaker
- Suggested names from the Teams roster when available: every unmatched roster name is offered on every candidate as tappable chips that fill the name field (no arbitrary name↔voice pre-pairing); the field is pre-populated only when exactly one roster name is unmatched
- **"Save & Close"** commits all entered names and dismisses the window via `dismissWindow(id: "speaker-naming")`; **"Skip All"** saves remaining unnamed speakers with `Speaker N` labels and dismisses
- **"Split voices"**: when a candidate's samples are different people (diarization merged two voices into one cluster), a per-row button splits it into one sub-candidate per clip, each carrying a clip-local embedding, so each voice can be named separately. **"Discard"** drops a candidate without creating a `SpeakerProfile` (clips deleted immediately; transcript keeps the placeholder label).
- Speaker profiles created with voice embeddings from diarization, enabling future recognition. Naming a candidate with an existing profile's name merges into that profile instead of duplicating it.
- **No duplicate "Speaker N" profiles**: `SpeakerMatcher.updateDatabase` only refreshes already-matched profiles. Roster-auto-assigned new speakers get a profile with the resolved name in `runSpeakerAssignment`. Unresolved new speakers are persisted exactly once — by `saveSpeakerName` (real name) or `skipNaming` (`Speaker N`, only when a clip persisted).
- **Globally unique "Speaker N" numbering**: `SpeakerStore` previously used a monotonic counter, but now assigns unique `UUID`-based placeholders (e.g. `Speaker_1AB23C`). This avoids collisions entirely across installations and ensures renaming safely affects only the right transcripts.
- **Transcript files are rewritten with real names**: `NamingCandidate` carries the meeting's `transcriptPath`. `saveSpeakerName` calls `TranscriptWriter.renameSpeakerInDirectory(_:from:to:)` to scan every `.md` in the configured output directory and rewrite both `**Speaker N:**` body tags and the `**Participants:**` header line. With UUID-based placeholder numbers this safely catches and updates old transcripts.
- **Cumulative transcription stats**: Every time the pipeline successfully assigns speakers to speech segments, `SpeakerStore` accurately accumulates that speaker's `totalSpeechDuration` and `totalWordCount`, visible in the Settings tab.
- **Clips persist for replay**: clips are extracted to `recordings/` during the prompt, then moved to the persistent `speaker_clips/` directory by `AudioClipExtractor.persistClip` when the user saves (or skips) and stored on `SpeakerProfile.audioClipURLs`. They survive the 48-hour stale-recording cleanup and power the play button in the Speakers settings tab. Deleting a speaker also deletes its persisted clips.
- `AudioClipExtractor.swift` handles WAV segment extraction from original 48kHz recordings
- Menu bar shows "Name Speakers..." button and orange badge icon during `.userAction` phase
- Window also accessible from menu bar dropdown if dismissed

### App Bundle
- `Info.plist` with `LSUIElement` (menu bar app), `NSMicrophoneUsageDescription`, bundle ID `com.execsumo.heard`, `CFBundleIconFile = AppIcon`
- `Heard.entitlements` with audio-input only (no sandbox per spec)
- `Resources/AppIcon.iconset/` ships 16/32/128/256/512 PNG pairs; `bundle.sh` runs `iconutil -c icns` to compile `AppIcon.icns` into the bundle. Settings → About displays the real bundle icon via `NSApp.applicationIconImage`
- `scripts/bundle.sh` builds via SPM, creates `.app` bundle, auto-signs with the `Developer ID Application` cert if available, else `Dev Cert`, else ad-hoc. When the identity is a `Developer ID Application:` cert, automatically adds `--options runtime --timestamp` (required for notarization); self-signed local certs are left unchanged.
- Flags: `--release`, `--sign IDENTITY`, `--output DIR`, `--install` (quit running app, replace `/Applications/Heard.app`, relaunch — anchors TCC grants to a stable path), `--reset` (also `tccutil reset` Microphone/ScreenCapture/Accessibility before install — implies `--install`)
- `scripts/dmg.sh` — distribution pipeline: release build → zip → notarize `.app` via `xcrun notarytool` → staple → create DMG with `/Applications` symlink → sign DMG → notarize DMG → staple DMG → print SHA256. Uses `--keychain-profile heard-notary` (stored via `notarytool store-credentials`). Pass `--skip-notarize` for local testing.
- **v0.1.0 released**: `dist/Heard-0.1.0.dmg` (notarized, stapled). GitHub Release at `github.com/execsumo/Heard/releases/tag/v0.1.0`. Homebrew tap at `github.com/execsumo/homebrew-tap` (`brew tap execsumo/tap && brew install --cask heard`).

### Testing
- `HeardTests` executable target with 231 tests across: VadSegmentMap, cosine distance, SpeakerMatcher (incl. threshold/margin edge cases), SegmentMerger, AudioPreprocessor, TranscriptWriter (incl. chat/note interleaving), SpeakerStore, PipelineQueueStore, TranscriptStore/TranscriptLibrary, pipeline resume/recovery (`prepareForResume`), meeting detection state machine (`MeetingDetectionState`), retry executor (`PipelineProcessor.executeWithRetry`) incl. lifetime cap, Teams/Zoom/Webex identification, MeetingDetector lifecycle, RosterReader (window-title parser + filter + AX traversal), ChatReader (AX traversal), and permission/memory logic
- Custom lightweight test harness (no XCTest/Xcode dependency). `test(...)` for sync, `testAsync(...)` for async bodies
- Run with `swift run HeardTests`

### Persistence
- `SettingsStore`: UserDefaults-backed app settings (includes `dictationEnabled`, `dictationHotkey`, `speakerRetentionDays`)
- `SpeakerStore`: JSON file at `~/Library/Application Support/Heard/speakers.json` — `SpeakerProfile` now carries an optional `audioClipURL` pointing into `speaker_clips/`
- `PipelineQueueStore`: JSON file at `~/Library/Application Support/Heard/queue.json`
- `~/Library/Application Support/Heard/speaker_clips/`: persistent voice samples for replay (kept beyond the 48-hour `recordings/` cleanup)

### Speaker Archive
- `SpeakerStore.archiveInactiveSpeakers(retentionDays:)` deletes profiles whose `lastSeen` is older than N days (and their audio clips). Called at app launch via `AppModel.bootstrap()`.
- Default is 90 days; configurable via `AppSettings.speakerRetentionDays` (0 = never). UI in Advanced → Speaker Archive (Picker: Never / 30 / 60 / 90 / 180 / 365 days).
- Also fixed a pre-existing extraneous `}` in `Views.swift` that was causing the file to fail to compile (struct `SettingsView` was closing one brace too early, pushing pane-helper functions out of scope).

## Architecture

| Target | Purpose |
|--------|---------|
| `HeardCore` (library) | All models, services, views, stores |
| `Heard` (executable) | App entry point, imports HeardCore |
| `HeardTests` (executable) | Test runner, imports HeardCore |

| File | Purpose |
|------|---------|
| `Package.swift` | SPM config, macOS 15.0+, FluidAudio dependency |
| `Sources/Heard/MTApp.swift` | `@main` entry, MenuBarExtra + Window scenes |
| `Sources/HeardCore/AppModel.swift` | Central state, action handlers, lifecycle, dictation wiring |
| `Sources/HeardCore/CoreModels.swift` | AppPhase, PipelineJob, SpeakerProfile, AppSettings, HotkeyCombo, etc. |
| `Sources/HeardCore/Services.swift` | MeetingDetector, RecordingManager, PipelineProcessor, PermissionCenter, TranscriptWriter, TempFileCleanup, AudioDeviceCleanup, LaunchAtLogin, WindowActivationCoordinator |
| `Sources/HeardCore/Stores.swift` | SettingsStore, SpeakerStore, PipelineQueueStore, FileManager extensions |
| `Sources/HeardCore/DesignSystem.swift` | Paper palette tokens, `SettingsCard`/`CardRow`/`ToggleRow`/`StatusDot`/`HeardMark` and shared layout primitives |
| `Sources/HeardCore/MenuBarView.swift` | MenuBarView, dropdown rows/headers, menu-bar icon |
| `Sources/HeardCore/SpeakerNamingView.swift` | "Name Speakers" window + per-candidate audio playback cells |
| `Sources/HeardCore/TranscriptLibrary.swift` | On-demand transcript-folder scanning and metadata parsing |
| `Sources/HeardCore/TranscriptLibraryView.swift` | Meetings settings-tab UI |
| `Sources/HeardCore/TranscriptStore.swift` | Persisted transcript index and reconciliation |
| `Sources/HeardCore/SettingsView.swift` | Settings window shell + sidebar navigation |
| `Sources/HeardCore/SettingsTabs.swift` | General/Recording/Dictation/Speakers/Meetings/Advanced/About tab bodies |
| `Sources/HeardCore/SettingsComponents.swift` | Reusable settings rows (`MicrophonePickerRow`, `HotkeyRecorderView`, …) |
| `Sources/HeardCore/AudioProcessing.swift` | AudioPreprocessor, VadSegmentMap, PreprocessedTrack |
| `Sources/HeardCore/SpeakerAssignment.swift` | SpeakerMatcher, SegmentMerger, cosineDistance |
| `Sources/HeardCore/AudioClipExtractor.swift` | Extract speaker audio clips from WAV for naming prompt |
| `Sources/HeardCore/ChatReader.swift` | Opt-in AX scrape of the meeting app's chat panel (`ChatMessage`, interleaved into transcripts) |
| `Sources/HeardCore/ModelDownloadManager.swift` | Pre-download manager for FluidAudio models |
| `Sources/HeardCore/DictationManager.swift` | Batch TDT dictation capture and transcription |
| `Sources/HeardCore/TextInjector.swift` | Focus restoration and clipboard-paste text injection |
| `Sources/HeardCore/HotkeyManager.swift` | Global hotkey via Carbon RegisterEventHotKey (multi-hotkey registry, dispatched by `EventHotKeyID`) |
| `Sources/HeardCore/MeetingNoteComposer.swift` | Floating `NSPanel` composer for in-meeting notes |
| `Info.plist` | App bundle metadata |
| `Heard.entitlements` | Audio input entitlement |
| `scripts/bundle.sh` | Build + bundle script (auto-enables hardened runtime for Developer ID certs) |
| `scripts/dmg.sh` | Release DMG pipeline: build, sign, notarize, staple, package |

## Next Steps

See [`ROADMAP.md`](./ROADMAP.md) for the current technical-debt status, completed polish, and explicit non-goals. The highlights:

### 1. Distribution (done for v0.1.0)
- ✅ DMG packaging — `scripts/dmg.sh` (build, sign, notarize, staple, package)
- ✅ GitHub Release — `github.com/execsumo/Heard/releases/tag/v0.1.0`
- ✅ Homebrew Cask — `brew tap execsumo/tap && brew install --cask heard`
- ✅ CI pipeline — `.github/workflows/ci.yml` builds + tests on all pushes; on tag push, builds a release bundle, zips with `ditto`, and uploads to GitHub Releases via `softprops/action-gh-release`.
- ✅ Update checker — `UpdateChecker` polls `api.github.com/repos/execsumo/Heard/releases/latest` at startup (rate-limited to once per 24 hours). When a newer version is detected, a banner appears in the menu bar dropdown and in Settings → About with a link to the GitHub release. No new dependencies; no auto-install (user re-runs the DMG or `brew upgrade --cask heard`).

### 2. Known rough edges

**The terminal design-system conversion has not been compiled or seen.** See below.

## Design System Conversion (2026-09-01)

The UI was converted from the old "Paper" language (warm cream, rounded corners, SF Pro,
soft shadows) to the "Modern Terminal Brutalism" system in [`DESIGN.md`](./DESIGN.md):
ink-black surfaces, warm amber primary, JetBrains Mono throughout, 0px corner radius,
1px structural borders instead of shadows. The plan and full palette/type tables are in
[`plans/terminal-design-conversion.md`](./plans/terminal-design-conversion.md).

**What changed**

- `Sources/HeardCore/DesignSystem.swift` — rewritten. `HeardTheme.Paper` → `HeardTheme.Terminal`
  (same member names, new values, so most call sites needed no color edits). New `HeardFont`
  type scale, `HeardTheme.Stroke`, `TerminalButtonStyle`, `TerminalTextFieldStyle`,
  `CardHeader`, `TerminalRule`. `HeardTheme.Radius.*` all resolve to `0`.
- All seven view files converted: menu bar dropdown, settings window + sidebar, the settings
  tabs, shared setting rows, speaker naming, transcript library, dictation HUD, note composer.
- `Resources/Fonts/` — JetBrains Mono (OFL) Regular/Medium/SemiBold/Bold, ~1.05 MB.
- `Info.plist` gained `ATSApplicationFontsPath = Fonts`; `scripts/bundle.sh` copies the fonts
  into `Contents/Resources/Fonts`.
- Settings → General gained an **Appearance** picker. `AppSettings.appearance` already existed
  and was already applied in `MTApp.swift`; it simply had no UI control.

**Decisions worth knowing**

- `DESIGN.md` is a dark-only palette. Light-mode values are a *derived* counterpart, not spec,
  chosen so the existing System/Light/Dark preference keeps working. If light mode looks wrong,
  the light halves of `HeardTheme.Terminal` are the only thing to change.
- Fonts resolve via the bundle only. Under `swift run Heard` there is no bundle, so
  `HeardFont.isAvailable` is false and every role falls back to the system monospaced face.
  Judge typography from `./scripts/bundle.sh`, not `swift run`.
- SF Symbol glyphs keep `.font(.system(size:))` — `HeardFont` is a text-role scale, not an
  icon-sizing scale.

### ⚠️ Verification required

The conversion was written on a Linux machine, where `swift build` fails at FluidAudio's
`mach/mach.h`, so it was authored blind.

| Check | Result | Catches | Misses |
|---|---|---|---|
| `swiftc -parse` on every touched file | clean | syntax, brace/paren balance | all type errors |
| Every `HeardTheme.Terminal.*` / `HeardFont.*` reference resolves to a definition | clean | typo'd or invented tokens | wrong types, bad arg labels |
| No residual `RoundedRectangle`/`Capsule`/`cornerRadius`/`.shadow(`/`roundedBorder`/raw `Color.red` etc. | clean | missed conversions | whether it *looks* right |
| **CI on macOS** — `swift build` + `swift run HeardTests` | **✅ passed** | every type error, every test regression | anything visual |

#### ✅ Gate 1 — compile (passed)

CI builds and tests on macOS for a push to any branch, so the branch push covered this:
`swift build` clean, full test suite green, no new warnings from the converted files. None of
the compile failures anticipated below actually occurred — recorded because they're the fragile
spots if these components get edited again:

- `TerminalTextFieldStyle`'s `TextFieldStyle` conformance via the underscored
  `_body(configuration:)` requirement.
- `CardHeader`'s `trailing: AnyView?`, which relies on `Optional` conditionally conforming to
  `View`.
- `SettingsTabs.swift` view-body size vs. the type-checker's time limit.

#### ✅ Gate 2 — look at it (done, 2026-09-01)

```bash
./scripts/bundle.sh && open build/Heard.app
```

Use the `.app`, **not** `swift run` — fonts resolve via `ATSApplicationFontsPath`, which only
exists in the bundle. Under `swift run` `HeardFont.isAvailable` is false and everything falls
back to system monospaced, so typography can't be judged there.

JetBrains Mono confirmed rendering correctly in the bundle (not falling back to SF Mono).
Walked live via `seen` screenshots + `System Events` UI scripting (menu bar dropdown idle +
recording states, Settings → General/Recording/Advanced, Speakers, Meetings). No layout
clipping found in the menu bar dropdown.

**Verdict: implementation was faithful to the written spec but read flatter and busier than
`~/projects/seen`'s conversion of the same `DESIGN.md`**, despite both apps sharing the same
dark-mode hex values token-for-token. Root causes, fixed in `DesignSystem.swift` +
`SettingsView.swift` (dark-mode only — light mode untouched):

- **Elevation ladder was anchored too bright.** `DESIGN.md`'s own token block puts `background`
  and `surface-elevated` one hex step apart (`#131316` / `#121217`), which makes the "containers
  lift above the ground" relationship the spec's prose describes imperceptible. Re-anchored to
  the prose's near-black ground instead: `bg` dark → `#08080B`, `surface` → `#121217`,
  `surfaceAlt` → `#1B1B1F`, `surfaceHigh` → `#201F23`, `sidebar` → `#121217` (matches `seen`'s
  base/elevated/raised/high ladder). Light mode values are unchanged.
- **No line-height anywhere** — `HeardFont.*` returned bare `Font` with zero leading, so body
  copy and card rows read cramped. Added `HeardTheme.Leading.{body,caption}` and applied
  `.lineSpacing(...)` on `CardRow`'s content and `ToggleRow`'s subtitle (propagates to nested
  `Text` views via the environment, so this didn't require touching every call site).
- **Padding was tighter than the spec's own increments** — `Spacing.md` was `12` (not on the
  8/16/24/32/48/64 scale `DESIGN.md` calls for); bumped to `16`. `CardRow`/`CardHeader` padding
  now derives from `Spacing.md` instead of hardcoded `12`/`7`. `paneScroll`'s outer padding is
  now a uniform `Spacing.lg` (24) instead of `18`/`14`.
- **Settings panes had no page title** — every tab read at the same small all-caps
  `SectionLabel` weight with no hierarchy anchor. `paneScroll(_ title:subtitle:)` now renders a
  `HeardFont.headlineLG` title (the font role already existed, tagged "pane H1", but was never
  wired in) above the content; wired into General/Recording/Dictation/Advanced. Speakers and
  Meetings have their own top-level layout (not `paneScroll`-based, to keep the data table from
  losing vertical space) — each got a matching inline title instead.
- **Sidebar selection was a boxed border** — read like a debug focus ring. Replaced with a 2px
  leading amber rule + `surfaceAlt` fill, full-bleed (no per-row outer margin), matching `seen`'s
  `sidebarItem`.
- **The Apple-blue native segmented `Picker` for Appearance was the loudest off-system element**
  in the whole app — unstyled system-accent blue against an otherwise flat amber/ink palette.
  Replaced with a new `TerminalSegmented` control (sharp cells, solid amber fill on the selected
  cell, in `DesignSystem.swift`) — this **supersedes** the old "keep native chrome, out of
  scope" call below.
- **`HeardMark` used two gradients** — a real `DESIGN.md` violation ("backgrounds stay flat, no
  gradients"). Both are now flat single-color fills; the glyph shape is unchanged.

**Left alone, deliberately:** hover states on `TerminalButtonStyle`/menu rows (real polish gap
vs. `seen`, but invisible in a screenshot-based review — revisit if doing another pass);
`CardHeader`'s title-inside-the-border pattern vs. `SectionLabel` floating above the box (~25
call sites in `SettingsTabs.swift`, cosmetic, not attempted this pass); border color values
(`border`/`borderSoft`) — untouched, not flagged as part of the flatness problem.

- [x] Fonts are JetBrains Mono in the bundle.
- [x] Menu bar dropdown idle + recording states — no clipping, darker ground reads correctly.
- [x] Settings sidebar selection — now a left accent rule, not a boxed border.
- [x] Settings tabs — General, Recording, Advanced (hero card confirmed flat fill) reviewed
      directly; Dictation/Speakers/Meetings/About share the same primitives but weren't each
      individually screenshotted after this pass.
- [ ] Light mode legibility — not reviewed this pass (the elevation/spacing fixes only touched
      dark values; light mode is exactly as it was at the previous Gate 2 attempt).
- [ ] Speaker naming window, dictation HUD, meeting note composer — not reviewed this pass.
- [ ] Note composer text view following appearance switching — still unverified.

#### Known deliberate deviations — don't "fix" these

- SF Symbol glyphs keep `.font(.system(size:))`. `HeardFont` is a text-role scale; symbols
  aren't text.
- `HeardTheme.Radius.{inline,card,hero}` still exist but all resolve to `0`. Kept so call sites
  read intentionally; nothing currently references them.

## Attempted Approaches for Dictation (Historical)

These approaches were tried and failed, documented here to prevent re-attempting:

### Hotkey implementations (settled on Carbon)
1. **NSEvent global/local monitors**: Can observe but not suppress key events — causes macOS error sound on every hotkey press. Abandoned.
2. **CGEvent tap (`CGEvent.tapCreate`)**: Requires Accessibility permission which gets invalidated on every ad-hoc rebuild. Abandoned.
3. **Carbon `RegisterEventHotKey`**: No Accessibility permission needed. Working perfectly. This is the current implementation.

### Text injection attempts (all require Accessibility)
1. **CGEvent Cmd+V paste** (`post(tap: .cghidEventTap)`): Requires Accessibility
2. **CGEvent Cmd+V paste** (`post(tap: .cgSessionEventTap)`): Requires Accessibility
3. **AppleScript System Events**: Requires Automation permission, blocked for ad-hoc apps (error -1743)
4. **Clipboard paste via Cmd+V**: Requires Accessibility and is the current text-injection path; focus is restored to the field captured when dictation started when possible

## Known Issues

- ~~**Custom vocabulary is a no-op**~~: Resolved — batch dictation and meeting transcription use post-processing CTC rescoring when the CTC 110M model is downloaded.
- **TCC permissions on rebuild**: macOS ties Screen Recording / Accessibility grants to the code signature *and* the bundle path. Each rebuild changes the CDHash, and a copy in `build/` is treated as a different app from one in `/Applications/`. Use `./scripts/bundle.sh --install` to anchor to `/Applications/Heard.app`, or `--reset` to also wipe TCC grants first. After granting, **fully Quit Heard from the menu bar and relaunch** — Screen Recording grants do not propagate to a process that was already running.
- Running via `swift run` in a terminal causes macOS to attribute microphone permission to the terminal app (e.g., Ghostty) rather than Heard. Use `./scripts/bundle.sh && open build/Heard.app` instead.
- Simulated meetings produce very short recordings that fail in the pipeline (expected — they exist for UI testing, not audio testing).
