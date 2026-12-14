# AGENTS.md

## Project Overview

Heard is a macOS menu bar app that auto-detects Microsoft Teams meetings, records dual-track audio, and produces on-device transcripts with speaker diarization. It also contains **Screen** — the former standalone Seen app folded in as a feature that is on by default and serves screenshots + OCR to coding agents over a local Unix socket. See `spec.md` (Screen section) for the product specification.

## Build & Run

```bash
swift build                # compile
swift run Heard            # compile and launch (terminal — mic permission goes to terminal app)
./scripts/bundle.sh        # build, install to /Applications, and relaunch (ad-hoc signed)
swift package clean        # clean build artifacts
```

No Xcode project — this is a Swift Package Manager executable. macOS 15.0+ required.

## Key Files

- `spec.md` — Product spec (source of truth for features and architecture)
- `handoff.md` — Current implementation status and next steps
- `Sources/Heard/MTApp.swift` — App entry point
- `Sources/HeardCore/AppModel.swift` — Central state orchestration
- `Sources/HeardCore/Services.swift` — Detection, recording, pipeline, permissions
- `Sources/HeardCore/Screen/` — Screen integration: `ScreenController` (composition root), `ScreenSettingsStore` (incl. legacy Seen import), settings/menu UI
- `Sources/SeenKit/` — Screen engine (capture, OCR, imaging, storage, coordinator, sessions, server, push, setup). Separate module, no dependency on HeardCore; HeardCore depends on it
- `Sources/seen-cli/` — `seen` CLI + `seen mcp` stdio shim (product `seen`)
- `docs/screen/api.md` — Screen HTTP/MCP/CLI contract. **Normative**: server, CLI, and MCP shim conform to it; change the doc first
- UI: `Sources/HeardCore/MenuBarView.swift`, `SettingsView.swift`, `SettingsTabs.swift`, `SettingsComponents.swift`, `SpeakerNamingView.swift`, `TranscriptLibraryView.swift`, `DictationHUD.swift`, and `MeetingNoteComposer.swift` (all under `Sources/HeardCore/`)
- `Sources/HeardCore/CoreModels.swift` — Data types
- `Sources/HeardCore/Stores.swift` — Persistence layer
- `DESIGN.md` — Design system (source of truth for all visual styling)
- `Sources/HeardCore/DesignSystem.swift` — Design tokens and shared components implementing `DESIGN.md`
- `Resources/Fonts/` — Bundled JetBrains Mono (OFL), loaded via `ATSApplicationFontsPath`
- `Info.plist` — App bundle metadata
- `Heard.entitlements` — Entitlements (audio input only, no sandbox)
- `scripts/bundle.sh` — Build script for .app bundle
- `scripts/dmg.sh` — Distribution pipeline: release build → sign → notarize → staple → DMG → SHA256 (called by CI, not directly)
- `scripts/release.sh` — **Use this to ship a release.** Bumps `Info.plist` version and `Seen.version` (`Sources/SeenKit/Domain/Seen.swift`) together, commits, tags `v<version>`, and pushes — triggering the CI release pipeline. Usage: `./scripts/release.sh 0.3.0`. Requires being on `main` with a clean tree. Notarization in CI needs `APPLE_API_KEY`, `APPLE_API_KEY_ID`, and `APPLE_API_ISSUER_ID` secrets set in GitHub Actions (signing additionally needs `APPLE_CERTIFICATE`, `APPLE_CERTIFICATE_PASSWORD`, and `APPLE_DEVELOPER_ID`).
- `scripts/check-versions.sh` — Fails unless `Info.plist` `CFBundleShortVersionString` equals `Seen.version` (runs on Linux and macOS; CI enforces it)
- `.github/workflows/ci.yml` — CI: build + test on all pushes; release bundle + GitHub Release upload on tag push

## Working Rules

- Treat `spec.md` as the product source of truth unless the user explicitly changes scope.
- Read `handoff.md` before making changes to understand current state.
- Update `handoff.md` after substantial implementation work.
- Prefer the real macOS-native path (IOKit, CoreAudio, CoreML) over cross-platform abstractions.
- Keep the app as a single-process menu bar application.
- Do not introduce cloud APIs, LLM integrations, or non-English transcription. Heard never uploads audio, transcripts, or captures and uses no cloud or LLM API. Screen serves captures only over a local Unix socket to the user-connected agent, which may forward them to its provider — keep user-facing privacy wording accurate about that.
- Agent-facing Screen names are stable — do not rename them: CLI `seen`, `seen mcp`, MCP server `seen`, skill `seen`, socket `~/Library/Application Support/Seen/seen.sock`, default captures folder `~/Library/Application Support/Seen/Captures`, env `SEEN_SOCKET`, the `docs/screen/api.md` HTTP API, and all `SessionLimits` caps. The app is Heard; "Seen" survives only in those names and in the legacy-import domain `com.execsumo.seen`.
- Screen is on by default for everyone (new installs, existing Heard users on upgrade, and former Seen users — see spec.md). It runs a local socket only the current user can reach; captures need Screen Recording permission granted to Heard, so nothing can be captured until that is granted (if it was already granted for meeting titles, captures work immediately). Turning it off in Settings → Screen removes the socket, hotkey, sessions, and menu rows; a saved off setting persists. On first launch, legacy Seen preferences (`com.execsumo.seen`) are still imported once. Disabled means no socket, no hotkey, no sessions, no menu rows. A running standalone Seen owns the socket/hotkey; never take them over.
- Keep v1 focused on post-meeting transcription. Dictation is v2 placeholder scaffolding.
- Avoid broad refactors — make targeted changes that deliver the next integration step.
- The "Simulate Meeting" buttons are intentional for testing without a real Teams call. Keep them.
- Treat `DESIGN.md` as the visual source of truth. Never hardcode a color, font, or corner radius in a view — use `HeardTheme.Terminal.*`, `HeardFont.*`, and `HeardTheme.Spacing/Radius/Stroke`. If a token is missing, add it to `DesignSystem.swift` rather than inlining a literal.

## Design System

"Modern Terminal Brutalism" (see `DESIGN.md`). The implementation lives entirely in
`Sources/HeardCore/DesignSystem.swift`:

- **Palette** — `HeardTheme.Terminal.*`. Dark values are `DESIGN.md` verbatim; light values are a derived "paper terminal" counterpart so the `AppAppearance` preference (System/Light/Dark) keeps working.
- **Type** — `HeardFont.*`, JetBrains Mono throughout. The TTFs ship in `Resources/Fonts/` and resolve via `ATSApplicationFontsPath` **only inside the .app bundle**; under `swift run` `HeardFont` falls back to the system monospaced face.
- **Shape** — strictly sharp. `HeardTheme.Radius.{inline,card,hero}` are all `0`; use `Rectangle()`, never `RoundedRectangle` or `Capsule`, for containers.
- **Depth** — no shadows on cards, rows, or buttons. Depth is a 1px `border` stroke over a tonal fill. Drop shadows are reserved for floating OS-level panels (menu bar dropdown, dictation HUD, windows).
- **Components** — `SettingsCard`, `CardHeader`, `CardRow`, `ToggleRow`, `StatusPill`, `SectionLabel`, `StatusDot`, `TerminalRule`, plus `TerminalButtonStyle`, `TerminalTextFieldStyle`, `HeardToggleStyle`, `HeroButtonStyle`.

## Architecture Notes

- `MenuBarExtra` with `.window` style — renders SwiftUI views in a floating panel
- `Window` scene with id "settings" — opened via `@Environment(\.openWindow)`
- Library targets `HeardCore` + `SeenKit` (SeenKit must not depend on HeardCore); executables `Heard`, `seen` (from `seen-cli`), and test executables `HeardTests` + `SeenTests`
- Persistence is JSON files in `~/Library/Application Support/Heard/`, plus Screen settings as one JSON value under the `screenSettings` defaults key. Screen captures and the socket deliberately stay under `~/Library/Application Support/Seen/` (stable agent-facing paths)
- Screen runs in-process (on by default); the `seen` CLI ships in the bundle at `Contents/Resources/bin/seen` (the skill at `Contents/Resources/seen-skill/SKILL.md`) — never in `Contents/MacOS`
- Pipeline stages run sequentially on a background task, one job at a time
- Meeting detection polls every second via `IOPMCopyAssertionsByProcess()` (2 consecutive hits to start)
- Audio capture uses `CATapDescription` (app tap) + `AVAudioEngine` (mic)

## Testing

```bash
swift run HeardTests        # run the Heard test suite
swift run SeenTests         # run the SeenKit test suite (no Screen Recording permission needed)
```

Manual testing:
1. `./scripts/bundle.sh && open build/Heard.app`
2. Click menu bar icon → "Simulate Meeting Start" to exercise the full flow
3. Use the Settings button to open preferences

## Gotchas

- Running via `swift run` attributes mic permission to the terminal app, not Heard. Use the .app bundle for proper permissions.
- The `.window` MenuBarExtra panel has a max height — keep the dropdown content compact
- FluidAudio dependency is declared but models aren't available as CoreML yet
- A running standalone Seen (`com.execsumo.seen`) owns the Screen socket and hotkey; Heard reports a conflict and starts Screen when Seen quits. Screen Recording grants are per app — Seen's grant does not cover Heard
- The worktree is at `.claude/worktrees/` — run commands from the worktree dir, not the main repo

## Expectations For Future Sessions

- When replacing stubs with real implementations, keep the user-facing flow intact:
  - detect meeting
  - record app + mic audio
  - enqueue job
  - process sequentially
  - write markdown transcript

## Priority Order

1. Make the project build and run on macOS with Xcode/Swift installed.
2. Replace simulated meeting detection with the real Teams/power assertion implementation.
3. Replace simulated recording with real dual-track capture.
4. Integrate model download and pipeline stages.
5. Refine permissions, speaker naming, and transcript quality details.
