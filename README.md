<p align="center">
  <img src="Resources/AppIcon.iconset/icon_256x256@2x.png" alt="Heard app icon" width="160" />
</p>

<h1 align="center">Heard</h1>

<p align="center">
  <strong>Your meetings become usable notes. Heard never uploads your audio or transcripts.</strong><br/>
  Heard is a quiet macOS menu bar app that notices Teams, Zoom, and Webex calls, captures them automatically, and turns them into clean, speaker-labeled Markdown — <em>fully on-device</em>. It also has a <a href="#screen">Screen</a> feature that gives your coding agent screenshots and on-screen text on demand.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#why-heard">Why Heard</a> ·
  <a href="#a-look-inside">A look inside</a> ·
  <a href="#features">Features</a> ·
  <a href="#requirements">Requirements</a>
</p>

<p align="center">
  <img src="docs/screenshots/hero.png" alt="Heard recording a meeting from the macOS menu bar" width="720" />
</p>

---

## Why Heard?

Meeting transcription should feel like infrastructure, not another attendee.

Heard stays out of the call, does the work locally, and leaves you with files you can actually use. **No meeting bot. No cloud transcription service. No subscription.** Every byte of audio, every transcript, and every speaker embedding stays on your Mac and is processed on Apple Silicon.

- **Zero‑click recording** — As soon as a meeting starts in Teams, Zoom, or Webex, Heard starts. When the meeting ends, you have a transcript waiting in your Documents folder.
- **Speaker-labeled transcripts** — Diarization separates each voice; once you name a speaker, Heard remembers them across every future meeting.
- **Dual‑track audio** — Heard records the system audio (the people on the call) and your microphone as separate streams, then merges them after transcription. The result is dramatically cleaner than recording a single mixed track.
- **Custom vocabulary** — Add product names, acronyms, or jargon and they'll come through correctly in both meeting transcripts and dictation.
- **Dictation, anywhere** — Press a hotkey, speak, and Heard pastes the normalized utterance into whatever app is focused — Notes, Slack, your IDE, anywhere.
- **Screen** — Give a connected coding agent eyes: screenshots plus OCR text of your screen or one app, on request, over a local socket only your user can reach. On by default; turn it off in Settings → Screen.
- **In‑meeting notes** — A second hotkey opens a quick composer. Your typed note is timestamped to the moment you started writing it and merged into the transcript chronologically.
- **Built for macOS** — A native SwiftUI menu bar app with a calm "Paper" palette. No Electron. No tray icon misery.

### How it stacks up

|                              | Heard                       | Cloud meeting recorders         |
|------------------------------|-----------------------------|---------------------------------|
| Audio leaves your Mac        | Never                       | Always                          |
| Works offline                | Yes                         | No                              |
| Subscription                 | Free, open source           | $$$ / month                     |
| Needs a meeting bot to join  | No — runs on your machine   | Yes                             |
| Speaker memory across calls  | Yes, on-device              | Sometimes                       |
| Transcribes after you stop dictating | Yes               | Different product               |
| Custom vocabulary            | Yes                         | Sometimes                       |

---

## A look inside

### Quietly lives in your menu bar
Heard sits in the top bar and changes its icon to tell you what it's doing — pulsing while recording, a waveform while transcribing, a calm tape icon while it waits for your next call.

<p align="center">
  <img src="docs/screenshots/menubar-dropdown.png" alt="Heard menu bar dropdown in the Watching state" width="320" />
  &nbsp;
  <img src="docs/screenshots/recording.png" alt="Heard menu bar dropdown in the Recording state with elapsed timer" width="320" />
</p>

### Outputs a clean, speaker-labeled Markdown transcript
Timestamps, merged speaker blocks, and your own typed notes interleaved at the moment you wrote them.

<p align="center">
  <img src="docs/screenshots/transcript.png" alt="A finished Markdown transcript with speaker labels and timestamps" width="720" />
</p>

### Dictates into any app
Hold `⌃⇧D` (or rebind it), speak, and release it to transcribe and paste the captured utterance. Filler words and "uhs" are stripped automatically.

<p align="center">
  <img src="docs/screenshots/dictation-hud.png" alt="Floating dictation HUD while dictation is active" width="720" />
</p>

### A native settings panel built for macOS
Custom vocabulary, model management, speaker library, transcript history, and permission status all live in a single 680 × 500 settings window.

<p align="center">
  <img src="docs/screenshots/settings-general.png" alt="Settings window, General tab" width="720" />
</p>

<p align="center">
  <img src="docs/screenshots/settings-models.png" alt="Settings window, Models on Disk section" width="360" />
  &nbsp;
  <img src="docs/screenshots/settings-speakers.png" alt="Settings window, Speakers tab" width="360" />
</p>

### Names new speakers with one playable clip each
The first time Heard hears someone new, it surfaces a ~10-second sample of their clearest speech and asks you who they are. After that, it remembers them.

<p align="center">
  <img src="docs/screenshots/name-speakers.png" alt="Name Speakers window with playable audio clips per candidate" width="480" />
</p>

---

## Install

**Homebrew (recommended):**

```bash
brew tap execsumo/tap
brew install --cask heard
```

To update later, on any device: `brew upgrade --cask heard` (or just `brew upgrade`). The tap's cask is republished automatically on every release, so this always tracks latest.

**Direct download:** Grab the latest `Heard-x.x.x.dmg` from [GitHub Releases](https://github.com/execsumo/Heard/releases), open it, and drag Heard to `/Applications`.

The cask also puts the `seen` command on your PATH (it ships inside `Heard.app/Contents/Resources/bin/seen`) — that's the Screen CLI/MCP entry point (Screen is on by default; turn it off in Settings → Screen). If you installed from the DMG or a source build instead, put it on your PATH yourself — `seen setup` needs `seen` on PATH:

```bash
mkdir -p ~/.local/bin
ln -s /Applications/Heard.app/Contents/Resources/bin/seen ~/.local/bin/seen
```

`~/.local/bin` must be on your `PATH` — add it to your shell profile if `seen` isn't found there.

After launching, grant Microphone (always required) and Accessibility (required for dictation, recommended for richer meeting metadata). Screen Recording is required only for the Screen feature. Heard will guide you to the right System Settings pane from inside the app.

## Requirements

- macOS 15.0+
- Apple Silicon (on-device ASR and diarization models are ARM-only)

---

## Features

### Meeting Transcription
- **Meeting auto-detection** — Polls `IOPMCopyAssertionsByProcess()` every second for audio/video power assertions (`PreventUserIdleDisplaySleep` / `NoDisplaySleepAssertion` / "Call in progress"). Requires 2 consecutive hits before triggering; applies a 5-second cooldown on end. Recognises Microsoft Teams (bundle IDs `com.microsoft.teams` / `com.microsoft.teams2`, with localized-name fallbacks), Zoom (`us.zoom.xos`, localized-name fallbacks, and process-family matching), and Webex (`Cisco-Systems.Spark` / `com.cisco.webexmeetingsapp`). When Developer Mode is enabled, each poll records assertion and match diagnostics in `dict-debug.log`.
- **Meeting title extraction** — Reads meeting-app window titles via Accessibility and strips app-specific suffixes (e.g. ` | Microsoft Teams`). If usable titles disagree, Heard leaves the title blank rather than guessing; window-server titles are diagnostics only.
- **Dual-track recording** — The mic track is captured via `AVAudioEngine`; the app track is captured via `CATapDescription` + a private aggregate device + a raw AUHAL output unit. The tap collects **all supported meeting-app process-family** CoreAudio object IDs (main + renderer children) so audio from Electron/Chromium sub-processes isn't lost. Both tracks land on disk as 48 kHz WAVs and are never mixed during recording.
- **Recording reliability** — Heard monitors app-audio callbacks and sustained silence throughout the recording, retries the tap while preserving the existing audio, and warns if audio is not flowing. Turning watching off during an active meeting finalizes and queues that segment. File-write failures, delayed size-limit splits, and failed continuations are surfaced.
- **Roster scraping** — Reads Microsoft Teams participant names via Accessibility APIs every 15 s while a Teams meeting is active. Three strategies: known roster-panel identifiers → AXList/AXTable containers → window-title parsing. Filters out UI control strings (mute, raise hand, etc.).
- **On-device pipeline** — Sequential stages per job: preprocessing (48 kHz → 16 kHz mono via `AVAudioConverter`, in-memory Silero VAD trimming + `VadSegmentMap`) → batch transcription per track (English Unified (Beta) by default for new and never-saved settings; Parakeet TDT V2/V3 selectable; CTC vocabulary rescoring applied after transcription) → Inverse Text Normalization (punctuation formatting) → mic-bleed deduplication → LS-EEND + WeSpeaker diarization → speaker assignment and Markdown output.
- **Speaker identification** — Cosine-distance matching (default threshold 0.30, confidence margin 0.10) against a persistent speaker database, with embedding diversity management and auto-update on confident matches. The threshold is configurable in Advanced. Uses UUID-based placeholders (e.g. `Speaker_1AB23C`) to guarantee universally unique speaker profiles.
- **Cumulative transcription stats** — Every transcribed segment seamlessly increments the matched speaker's total transcribed hours and word count, which are visible in the Settings tab.
- **Roster-aware auto-naming** — When one speaker is unmatched and exactly one roster name is unclaimed, the roster name is assigned automatically without prompting.
- **Speaker naming window** — When unmatched speakers remain, a dedicated "Name Speakers" window is available from the menu bar or Speakers tab. It has a **playable audio clip** (~10 s of each speaker's clearest speech, extracted from the 48 kHz recording), a text field pre-populated with any roster suggestion, and user-paced save/skip/split/discard actions. Pending candidates persist across app restarts; there is no auto-open or countdown.
- **Custom vocabulary boosting** — CTC-based keyword boosting via `Parakeet CTC 110M` is applied to both meeting transcription and dictation. Terms are added from Settings → Recording (minimum 2 characters, max 50 terms). Falls back gracefully if the CTC model can't be loaded.
- **Persistent job queue** — `pipeline_queue.json` survives app restarts; failed jobs are re-queued on relaunch up to a lifetime cap of 6 retries. Non-retryable errors (no audio, too short) fail immediately; transient errors retry 3× per session with exponential backoff (5 s, 30 s, 5 min). User-initiated retry resets the count.
- **Recording recovery (implemented, native-unverified)** — Each in-progress recording is journaled to `active_recordings/`. On launch, recovery runs before the 48-hour cleanup: journaled recordings, and WAV pairs no job references at any age, are queued for transcription. Quitting the app queues the active recording. A forced kill keeps only the last journal write. A persistent warning reports journal or queue failures.
- **Long-meeting handling** — Segments split before the four-hour cap or the WAV size limit, whichever comes first. At 48 kHz stereo float32, that is roughly 3 h 5 m. A delayed split that drops audio or a failed restart is surfaced to the user.
- **Markdown output** — Timestamped, speaker-labeled transcripts written to a configurable output folder. Filename dates are configurable (`YYMMDD` or `YYYY-MM-DD`). Consecutive segments from the same speaker are merged into continuous blocks. When laptop mic + speakers cause remote audio to bleed into the mic track, overlapping mic segments are dropped when the app track already contains the same words.
- **Notes (in-meeting and standalone)** — Press the global hotkey (default ⌃⇧N, configurable in Settings → General) to open a floating composer. ⌘↩ saves, Esc cancels. During an active recording the note's timestamp is captured at panel-open time so a slow typer's note still anchors to the moment they reacted; notes are interleaved chronologically with spoken segments and rendered as `[mm:ss] _**Note from <Your Name>:** …_`. Survives crashes via the active-recording journal and `pipeline_queue.json`; if the meeting ends while the composer is still open, the note attaches to the just-finished job. **Outside a meeting** the same hotkey writes a standalone Markdown file (`yyyy-MM-dd_HH-mm-ss_note.md`) directly to the configured output folder — useful for capturing quick thoughts between meetings without opening a separate app.

### Dictation
- **Batch speech-to-text** — Dictation captures mic audio while active and transcribes the captured buffer on stop with FluidAudio's Parakeet TDT manager. While English Unified is selected for meetings, dictation uses English (Optimized), Parakeet TDT v2, and Settings says so. The TDT v2 files download only when dictation is enabled and used.
- **Text injection** — The normalized utterance is injected after transcription via the clipboard and a CGEvent Cmd+V paste. The field focused when dictation started is restored before paste when possible. Requires Accessibility permission.
- **Punctuation and formatting normalization** — FluidAudio's Inverse Text Normalization (ITN) and Heard's configurable formatting rules convert supported spoken forms such as "new line" and "new paragraph" before text injection.
- **Filler word stripping** — Standalone instances of "uh", "um", "er", "ah", "hmm", "hm", "uhh", "umm", "mhm" are automatically removed before injection; word boundaries and case-insensitivity apply. Keeps transcripts clean without user intervention.
- **Vocabulary boosting** — When the CTC model is downloaded, post-transcription CTC rescoring applies custom terms.
- **Global hotkey** — Default ⌃⇧D, registered via Carbon `RegisterEventHotKey`. No Accessibility permission needed for the hotkey itself, so it keeps working across ad-hoc rebuilds. Rebindable via a Record sheet in the Dictation tab. Hotkey input is validated to block forbidden system shortcuts and warn on weak combos. If the shortcut cannot be registered (another app may already use it), the menu bar and Settings show a warning until you choose another one.
- **Reliability safeguards** — Dictation checks for a first mic buffer, rebuilds a stalled input tap once, surfaces prolonged empty captures, and debounces duplicate hotkey events. Paste restores your previous clipboard, every readable format included, unless you copy something else in the meantime.
- **Accessibility revocation detection** — If the user revokes Accessibility permission mid-dictation, `AppModel.startAXPolling()` detects it every 2 seconds and gracefully stops, showing a banner with a "Check Access…" button.
- **Floating dictation indicator (HUD)** — An optional on-screen pill at the bottom-center shows "Dictating" with a waveform icon while active (opt-in via Settings → Dictation). Appears at full opacity, dims to 35% after 2.5 seconds, and fades out on stop.
- **Toggle and push-to-talk modes** — Tap to toggle, or hold the hotkey to dictate and release to stop.
- **Model keep-alive** — ASR models stay resident for a configurable period (0 – 10 min, default 120 s) after dictation stops to avoid reload latency between utterances.

### UI
- **Visual design** — "Paper" warm palette throughout: off-white background (`#F5EFE4`), card surfaces (`#FBF7EF`), warm sidebar (`#EBE2CE`), accent blue (`#3F5C8C`). Forced light-only appearance. Custom 188 px sidebar with a `HeardMark` squircle glyph header; settings panels use `SettingsCard`/`CardRow`/`ToggleRow` card primitives rather than system `Form` groups.
- **App icon** — Ships a full 16-512 px AppIcon asset set. `bundle.sh` compiles it into `AppIcon.icns`, `Info.plist` references it via `CFBundleIconFile`, and the About tab renders the real bundle icon.
- **Menu bar icon** — SF Symbols with symbol effects: static `recordingtape` when idle, pulsing/breathing `record.circle` while recording or dictating, iterative `waveform` while processing, `exclamationmark.circle.fill` on error, `person.crop.circle.badge.exclamationmark` when waiting for speaker naming. Icon uses **accent tint** (blue) when actively capturing audio (recording or dictating) and **primary tint** (white/dark gray) otherwise. **Opacity** is 100% when the app is watching or recording, and 50% when paused (phase is dormant, not dictating, and meeting detection is off).
- **Menu bar dropdown** — 268 px wide Paper-palette panel. Current status card (dark `#2E3338` background when recording/dictating, Paper background otherwise), **Recent Meetings** list (up to 3 completed/failed jobs with click-to-open and right-click to reveal/retry/dismiss), quick actions (start dictation, open transcripts, name speakers, settings, quit), and developer-mode simulate buttons.
- **Settings window** — 680×500 with **General**, **Recording**, **Dictation**, **Screen**, **Speakers**, **Meetings**, **Advanced**, and **About** tabs. Advanced is hidden until enabled in General; model management lives in Advanced's "Models on Disk" section. The Screen tab holds the enable toggle (on by default; turning it off removes the socket, hotkey, sessions, and menu rows), Screen Recording grant, hotkey, captures folder, what-to-copy, and the `seen setup` connect card; its rows appear in the menu bar dropdown only while enabled.
- **Name Speakers window** — 560×520 standalone scene with audio-clip playback per candidate, roster-suggestion hints, user-paced save/skip/split/discard actions, and no countdown.

## Screen

Screen gives your coding agent eyes. An MCP-capable agent (Claude Code, Codex, Cursor, Antigravity, others) can ask for a screenshot and the on-screen text, instead of getting stuck where the useful context is visible but not in the terminal. Screen is the former standalone Seen app, folded into Heard; the agent-facing names did not change — the command is still `seen`, the MCP server and skill are still `seen`, and the socket and captures folder are still under `Application Support/Seen`.

Screen is **on by default** for new installs, existing Heard users on upgrade, and former Seen users. It runs a local socket only your user can reach (`~/Library/Application Support/Seen/seen.sock`, mode 0600) — nothing listens on the network. Captures need the **Screen Recording** permission granted to Heard, so nothing can be captured until that is granted (if it was already granted for meeting titles, captures work immediately; a grant given to the standalone Seen app does not transfer). Turn it off in **Settings → Screen**, which removes the socket, hotkey, sessions, and menu rows; a saved off setting persists. On first launch, if Heard finds preferences from the standalone Seen app (defaults domain `com.execsumo.seen`: captures folder, hotkey, what to copy), it imports them once and never modifies the old Seen data.

### Connect your agent

```bash
seen health   # is Heard running with Screen on, and is the permission granted?
seen setup    # configure every agent harness found on this machine
```

`seen setup` registers the `seen` MCP server and installs the `seen` skill (it teaches the agent when to look at your screen) for each harness it finds. Cursor has no skills directory, so it gets the server only. Name one to do just that one — `seen setup claude`, `seen setup codex`, `seen setup cursor`, `seen setup antigravity` — and use `--project`, `--mcp-only`, `--skill-only`, `--yes`, or `--skill-dest <dir>` to narrow it. Re-running a completed setup is a no-op. Existing agent config that calls `seen mcp` keeps working unchanged. The full API contract is in [`docs/screen/api.md`](./docs/screen/api.md): server, CLI, and MCP shim all conform to it.

### Capture things yourself

```bash
seen capture                             # whole screen
seen capture --app "Google Chrome"       # just one app's windows
seen capture --ocr-only                  # text only, no image in the reply
seen targets                             # displays and apps you can capture
seen watch start --interval 10s --duration 5m   # capture on a schedule
seen open                                # open the captures folder
```

Add `--json` to any capture for machine-readable output. Or press **⌃⌥⌘S** (rebindable in Settings → Screen): the capture is saved and its path plus OCR text are copied to your clipboard — nothing else launches. While Screen is on, the menu bar dropdown also gains Capture Screen, a Capture App submenu, and Open Screenshots rows.

Captures go to `~/Library/Application Support/Seen/Captures/`, named like `capture_2026-07-03_13-50-22_display-1.png`; change the folder in Settings → Screen. The default deliberately avoids `~/Pictures` so Screen never triggers a Pictures-access prompt.

### How it works, and the safety caps

ScreenCaptureKit one-shots (almost no cost while idle) plus on-device Vision OCR, which runs on the full-resolution image before downscaling to 1568 px on the longest edge, PNG by default. The app serves HTTP over a Unix socket, `~/Library/Application Support/Seen/seen.sock` (mode 0600 — only your user can connect; `SEEN_SOCKET` overrides the path). Nothing listens on the network. The CLI, the MCP shim (`seen mcp`: `capture_screen`, `list_targets`, `start_watch`, `stop_watch`, `watch_status`), and raw `curl --unix-socket` all go through that socket.

Interval sessions are capped in the binary, and no agent can raise them: interval ≥ 5 s, duration ≤ 30 min, ≤ 2 concurrent sessions, ≤ 200 captures per session. Out-of-bounds requests are rejected with an error rather than silently clamped. While a watch session runs, the dropdown says "Agent is capturing your screen," the menu bar icon gets a badge, and each session gets a Stop row.

If the standalone Seen app (`com.execsumo.seen`) is running, it owns the socket and the hotkey. Heard reports the conflict and does not take them over; Screen starts when Seen quits.

### Privacy

Heard never uploads audio, transcripts, or captures and uses no cloud or LLM API: captures and OCR stay on your Mac and are served only over the local socket to clients you connect. But an agent you connect receives the captures it requests, and may send them to its provider. Connect only agents you trust, and keep in mind what is on screen when you do.

### Moving from Seen

```bash
brew uninstall --cask seen    # NOT --zap: zap deletes ~/Library/Application Support/Seen, including your captures
brew install --cask heard     # or: brew upgrade --cask heard
```

If both casks are already installed, uninstall `seen` first — before upgrading `heard` — otherwise the upgrade fails on the conflict between the two casks' `seen` binaries.

Then open Heard and grant **Screen Recording** to Heard — macOS grants are per app, so the grant you gave Seen does not carry over (macOS may ask you to quit and reopen Heard). Your Seen preferences (captures folder, hotkey, what to copy) carry over on first launch, and your captures stay where they are. Agent setup keeps working: the `seen` command (from the Heard cask's `binary` stanza), the MCP server name, the skill, the socket, and the captures folder are all unchanged.

---

## Build & Run

```bash
# Compile only
swift build

# Run from the terminal (⚠ mic permission is attributed to the terminal, not Heard)
swift run Heard

# Build and sign a bundle without touching the installed app or its permissions.
./scripts/bundle.sh --stage-only

# Install and launch: stop any recording and quit Heard first.
# If no explicit --sign identity is supplied, bundle.sh prefers an available
# Developer ID Application identity, then "Dev Cert", then ad-hoc signing.
./scripts/bundle.sh --sign "Dev Cert"

# To intentionally change the installed app's signing identity, acknowledge
# that macOS may require reauthorization:
./scripts/bundle.sh --sign "Dev Cert" --allow-signing-change

# Stage a release build without installing it.
./scripts/bundle.sh --release --stage-only
```

> **Accessibility:** macOS associates the grant with the app's signing identity. If the installed identity changes, inspect Heard's Accessibility entry in System Settings and, if necessary, remove and re-add the installed app. Don't reset unrelated permissions.

## Architecture

Single-process SwiftUI menu bar app. Three scenes: a `MenuBarExtra(.window)` dropdown, a Settings `Window`, and a Speaker Naming `Window`. `WindowActivationCoordinator` reference-counts `.regular` activation policy across the two windows so keyboard focus survives closing one while the other stays open. Settings use UserDefaults; queue, speaker, and naming-candidate data use JSON files under `~/Library/Application Support/Heard/`.

```
Heard/
├── Sources/
│   ├── Heard/
│   │   └── MTApp.swift               # @main, MenuBarExtra + two Window scenes
│   ├── SeenKit/                      # Screen engine: capture, OCR, imaging, storage,
│   │                                   # coordinator, sessions, UDS server, push, setup
│   │                                   # (no dependency on HeardCore)
│   ├── seen-cli/                     # `seen` CLI + `seen mcp` stdio shim
│   └── HeardCore/
│       ├── AppModel.swift            # Central state, action handlers, dictation wiring
│       ├── CoreModels.swift          # AppPhase, PipelineJob, SpeakerProfile,
│       │                             # AppSettings, HotkeyCombo, ModelKind, …
│       ├── Services.swift            # MeetingDetector, RecordingManager (AUHAL + tap),
│       │                             # PipelineProcessor, PermissionCenter,
│       │                             # TranscriptWriter, TempFileCleanup,
│       │                             # AudioDeviceCleanup, LaunchAtLogin,
│       │                             # WindowActivationCoordinator
│       ├── Stores.swift              # SettingsStore, SpeakerStore, PipelineQueueStore
│       ├── DesignSystem.swift        # Paper palette and shared view primitives
│       ├── Screen/                   # Screen integration: ScreenController (composition root),
│       │                               # ScreenSettingsStore (incl. legacy Seen import), settings + menu UI
│       ├── MenuBarView.swift         # Menu-bar dropdown and icon
│       ├── SettingsView.swift        # Settings window shell
│       ├── SettingsTabs.swift        # Settings tab bodies
│       ├── SettingsComponents.swift  # Reusable settings controls
│       ├── SpeakerNamingView.swift   # Speaker naming window
│       ├── TranscriptLibrary.swift   # Transcript file scanning and metadata
│       ├── TranscriptLibraryView.swift # Meetings tab UI
│       ├── TranscriptStore.swift     # Persisted transcript index
│       ├── AudioProcessing.swift     # AudioPreprocessor, VadSegmentMap
│       ├── AudioClipExtractor.swift  # Extract speaker audio clips for the naming prompt
│       ├── SpeakerAssignment.swift   # SpeakerMatcher, SegmentMerger, cosine distance
│       ├── ModelDownloadManager.swift # Pre-download & status for FluidAudio models
│       ├── DictationManager.swift    # Batch TDT dictation capture and transcription
│       ├── TextInjector.swift        # Focus restoration and clipboard paste
│       ├── HotkeyManager.swift       # Carbon RegisterEventHotKey wrapper (multi-hotkey registry)
│       ├── MeetingNoteComposer.swift # Floating panel for in-meeting notes
│       └── RosterReader.swift        # Meeting app roster via AXUIElement
├── Tests/
│   ├── HeardTests/
│   │   └── TestRunner.swift          # Lightweight harness — no XCTest / no Xcode
│   └── SeenTests/                    # SeenKit tests (incl. CaptureConfigBox, socket, setup)
├── docs/screen/                      # Screen API contract (normative) + harness formats
├── scripts/
│   ├── bundle.sh                     # Build + bundle + (optional) sign
│   ├── dmg.sh                        # Release pipeline: sign, notarize, staple, package DMG, print SHA256
│   └── diagnose.swift                # Print what Heard sees from meeting apps & power assertions
├── .github/
│   └── workflows/
│       ├── ci.yml                    # Build + test; publish signed releases on tag/dispatch
│       └── signed-validation.yml     # Owner branch / manual signed test artifact, no release
├── Info.plist                        # LSUIElement, NSMicrophoneUsageDescription
├── Heard.entitlements                # Audio input only (no sandbox)
├── Package.swift                     # SPM config, FluidAudio 0.18.4 (exact pin; Package.resolved hand-edited, not yet resolved or built)
├── spec.md                           # Product source of truth
├── handoff.md                        # Current implementation status
├── ROADMAP.md                        # Technical-debt status and non-goals
└── AGENTS.md                         # Working rules for AI assistants
```

### Targets

| Target | Kind | Purpose |
|---|---|---|
| `HeardCore` | library | All models, services, views, stores; depends on `SeenKit` |
| `SeenKit` | library | Screen engine (capture, OCR, sessions, server, setup); no dependency on `HeardCore` |
| `Heard` | executable | `@main` app entry, depends on `HeardCore` |
| `seen` | executable | The `seen` CLI + `seen mcp` shim, built from `seen-cli`; ships in the bundle at `Contents/Resources/bin/seen` |
| `HeardTests` | executable | Test runner with a lightweight in-house harness |
| `SeenTests` | executable | SeenKit test runner — no Screen Recording permission needed |

### Key Design Decisions

- **No sandbox.** Required for `CATapDescription` app-audio tapping and `CGEvent` text injection. The entitlements file grants `audio-input` and nothing else.
- **AUHAL + private aggregate device for the tap.** `AVAudioEngine.inputNode` silently re-binds to the system default input when `prepare()` runs after a `kAudioOutputUnitProperty_CurrentDevice` change, so a standalone `kAudioUnitSubType_HALOutput` configured *before* `AudioUnitInitialize` is the only reliable path to capture from the tap's aggregate device.
- **Multi-process Teams tap.** New Teams renders audio in renderer/GPU child processes, not in the process holding the power assertion. The recorder enumerates every Teams-related CoreAudio process object and taps them all.
- **Batch TDT for dictation.** Dictation captures audio through its own `AVAudioEngine`, transcribes the captured samples with FluidAudio's batch Parakeet TDT manager when stopped, applies vocabulary rescoring and text normalization, then injects the result.
- **Carbon for global hotkeys.** `RegisterEventHotKey` doesn't need Accessibility permission and survives ad-hoc rebuilds, unlike `CGEvent.tapCreate` or `NSEvent` monitors (which can't suppress events). `HotkeyManager` keeps a `[UInt32: HotkeyManager]` registry sharing one Carbon event handler so multiple shortcuts (dictation, meeting notes) coexist with no per-instance handler churn.
- **Per-track transcription.** The app and mic tracks are transcribed separately, then merged by timestamp. Avoids crosstalk artifacts from a pre-mixed source.
- **Local user is the mic track.** No diarization is needed to label the local user — the mic track is always "Me" (or the name set in Settings → General). A duration-weighted mic voice centroid is stored and updated silently each meeting.

## Models

All models are CoreML, loaded via [FluidAudio](https://github.com/FluidInference/FluidAudio) into `~/Library/Application Support/FluidAudio/Models/`. Weights are downloaded at runtime from FluidInference conversions, on first use or in advance from Advanced → Models on Disk. No model weights are bundled with the app.

| Kind | Model | Purpose |
|---|---|---|
| `batchVad` | Silero VAD v6.2.1 (Core ML artifact `silero-vad-unified-256ms-v6.2.1`, unchanged) | In-memory silence trimming during preprocessing |
| `batchParakeet` | English Unified (Beta): Parakeet Unified EN 0.6B (default for new and never-saved settings). English (Optimized): Parakeet TDT V2 0.6B. European Languages (Beta): Parakeet TDT V3. | Batch speech-to-text for meetings. Saved choices are kept. While Unified is selected, dictation uses TDT V2; otherwise dictation follows the selected TDT model. Selectable in Recording. |
| `diarization` | LS-EEND + WeSpeaker | Speaker segmentation + 256-d embedding extraction |
| `ctcVocabulary` | Parakeet CTC 110M | Optional CTC vocabulary boosting for custom terms |

Silero VAD's Core ML artifact was audited against upstream: the upstream model blobs are identical by git blob hash across v6.2.1, v6.2.2, and v6.2.3, and v6.2.3 changes Python packaging only. FluidInference publishes no v6.2.3 Core ML artifact, so the artifact name stays v6.2.1. The audit does not prove the Core ML conversion's origin.

Pipeline models stay unloaded during recording. Advanced → Models on Disk exposes **pipeline keep-alive** (how long meeting models stay resident after a job completes, 0 – 10 min) and a **force-unload** button. The Dictation tab has its own keep-alive slider for the dictation ASR.

## Permissions

| Permission | Purpose | When required |
|---|---|---|
| Microphone | Record the local user | Always |
| Screen Recording | Surface the Teams window title for nicer filenames; capture screens/windows for Screen | Required for Screen captures; recommended otherwise |
| Accessibility | Read meeting window title & roster, inject dictation text | Required for dictation; recommended for roster-based auto-naming |

Only Microphone is strictly required for the core meeting features; everything else degrades gracefully. Screen can be turned on without Screen Recording, but captures fail until the permission is granted. Permission status is shown inside the General tab (and the Screen tab for Screen Recording) with deep-links to the right System Settings pane.

## Data

```
~/Library/Application Support/Heard/
├── pipeline_queue.json   # Persistent job queue
├── active_recordings/    # Journal of in-progress recordings (recovered on launch)
├── speakers.json         # Speaker embeddings + metadata
└── recordings/           # 48 kHz WAVs; cleaned after 48 h when no job or journal entry references them

~/Library/Application Support/Seen/     # Screen (names kept from the standalone Seen app)
├── seen.sock                           # Unix socket; exists while Heard is running with Screen on
└── Captures/                           # Default capture folder (configurable in Settings → Screen)

~/Library/Application Support/FluidAudio/Models/
├── silero-vad-coreml/
├── parakeet-tdt-0.6b-v2-coreml/      # or parakeet-tdt-0.6b-v3-coreml/ if V3 selected
├── parakeet-unified-en-0.6b/         # English Unified (Beta), when selected
├── speaker-diarization-coreml/
└── parakeet-tdt-0.6b-v2-ctc-110m-coreml/

~/Documents/Heard/        # Default transcript output (configurable)
└── 260324_Sprint_Planning.md # Or 2026-03-24_Sprint_Planning.md based on settings
```

On launch, recovery runs before cleanup. Journaled recordings, and WAV pairs that no job references at any age, are queued for transcription. Only files still unreferenced after that are removed after 48 h. Private aggregate devices left behind by a crashed recording (`com.execsumo.heard.tap.*`) are destroyed at launch. Files referenced by a queued or in-flight pipeline job are always preserved. This path is native-unverified.

## Testing

```bash
swift run HeardTests
swift run SeenTests    # SeenKit suite — no Screen Recording permission needed
```

114 tests (before the 2026-11-21 working-tree changes) covering `VadSegmentMap`, cosine distance, `SpeakerMatcher`, `SegmentMerger`, `AudioPreprocessor`, `TranscriptWriter` (incl. note interleaving and rename safety), `SpeakerStore`, `PipelineQueueStore` (incl. `MeetingNote` round-trip and legacy queue decode), and `RosterReader` via a lightweight in-house harness — no XCTest or Xcode required. The working tree adds recording-recovery and model-regression tests (not run here). None has been run: the authoring host has no Swift toolchain.

**Manual smoke test:** `./scripts/bundle.sh && open build/Heard.app`, enable Show Advanced Settings in General and Developer Mode in Advanced, then use **Simulate Meeting** from the menu bar to exercise the full flow without a real Teams call.

**Diagnostics:** `swift scripts/diagnose.swift` prints what Heard sees from meeting app processes and power assertions — useful for debugging detection on a specific machine.

**Live debug log:** with Developer Mode on (Settings → Advanced), Heard writes detection, meeting-title, and system-audio capture diagnostics to a log file. Tail it during a real call:

```bash
tail -F ~/Library/Application\ Support/Heard/dict-debug.log
```

Look for `extractMeetingTitle` / `meeting start scrape` (title capture), `app audio tap process` (which processes are tapped), `App audio —` (levels every few seconds), and `app audio self-test` (pass/fail).

## Distribution

### Release pipeline

Official releases use the Developer ID identity configured in GitHub Actions. `scripts/release.sh` bumps the version on a clean `main`, commits and pushes a `v*` tag; the release workflow signs and notarizes the DMG, publishes it, and updates the Homebrew cask. A manual dispatch of the **CI** workflow also publishes a release, so do not use that dispatch for a test build.

For a **signed validation build without a release**, an owner push to `signed-validation/**` triggers `.github/workflows/signed-validation.yml`. It runs tests, signs and notarizes using the existing GitHub configuration, and uploads a short-lived Actions artifact; it does not create a release, tag, or cask update. Once that workflow is on the default branch, it can also be manually dispatched for a trusted ref. This repository is public: the branch is public, and the artifact is available to repository readers. Only run the workflow for reviewed, trusted code.

For local packaging on a machine with the Developer ID identity and notarization credentials:

```bash
./scripts/dmg.sh --sign "Developer ID Application: Your Name (TEAMID)"
```

The packaging script stages the app without replacing the installed copy, then signs and notarizes the app and DMG. `--skip-notarize` is for local testing only.

### CI (`.github/workflows/ci.yml`)

- **All branch pushes / PRs:** this workflow builds and runs the Swift and signing-safeguard tests without signing. A qualifying `signed-validation/**` push also triggers the separate validation workflow above.
- **Tag pushes (`v*`) / CI manual dispatch:** sign and notarize a release, publish it, and update the Homebrew cask.

## Acknowledgements

Heard is built on [FluidAudio](https://github.com/FluidInference/FluidAudio) by [Fluid Inference](https://github.com/FluidInference) — the on-device library that powers ASR, speaker diarization, and inverse text normalization via CoreML on Apple Silicon. FluidAudio is linked into Heard via Swift Package Manager; no separate installation is needed.

## Third-party notices

Parakeet Unified EN 0.6B is NVIDIA's model (nvidia/parakeet-unified-en-0.6b). Licensed by NVIDIA Corporation under the NVIDIA Open Model License: https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/. Heard downloads a CoreML conversion of this model from FluidInference (https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml). The conversion's card lists CC-BY-4.0; the NVIDIA terms govern the underlying model. Upstream model: https://huggingface.co/nvidia/parakeet-unified-en-0.6b.

Parakeet TDT v2 and v3 are NVIDIA models, CC-BY-4.0 (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3).

Silero VAD v6.2.1 (https://github.com/snakers4/silero-vad) is listed as MIT in the upstream repository. A discussion on that repository (https://github.com/snakers4/silero-vad/discussions/817) reports conflicting license metadata; confirm before any distribution beyond runtime download.

Heard does not bundle model weights. Models are downloaded at runtime from the sources above. No in-app license text was added with this change.

## References

- [`spec.md`](./spec.md) — Full product specification (source of truth)
- [`handoff.md`](./handoff.md) — Current implementation status and known issues
- [`ROADMAP.md`](./ROADMAP.md) — Technical-debt status, completed polish, and non-goals
- [`AGENTS.md`](./AGENTS.md) — Working rules for AI assistants
- [`docs/screenshots/`](./docs/screenshots) — Where the README screenshots live, and how to capture new ones
- [`docs/screen/api.md`](./docs/screen/api.md) — Screen HTTP/MCP/CLI contract (normative)
