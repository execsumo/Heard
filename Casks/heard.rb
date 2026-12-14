cask "heard" do
  version "0.3.9"
  # Run scripts/dmg.sh to build the release DMG, then fill in the SHA256 it prints.
  sha256 "572d76bb42e03a72ef38aed784545adc238edfa4ce06e8b57b3e0251e42374e9"

  url "https://github.com/execsumo/heard/releases/download/v#{version}/Heard-#{version}.dmg"
  name "Heard"
  desc "On-device meeting transcription and screen context for coding agents"
  homepage "https://github.com/execsumo/heard"

  conflicts_with cask: "execsumo/tap/seen"

  # The app bundle declares macOS 15.0 as LSMinimumSystemVersion.
  # Keep the cask free of the deprecated macOS dependency stanza.
  app "Heard.app"

  # `seen mcp` is the MCP transport, so the CLI has to be on PATH for any agent
  # integration to work — shipping the app alone leaves `claude mcp add seen --
  # seen mcp` as command-not-found.
  binary "#{appdir}/Heard.app/Contents/Resources/bin/seen"

  # Quit the running menu bar app before uninstalling so the bundle isn't replaced
  # under a live process (stale TCC/permission state otherwise survives the swap).
  uninstall quit: "com.execsumo.heard"

  # `brew uninstall --zap heard` removes all app data. Note: a plain `brew uninstall`
  # intentionally keeps these so settings/speaker profiles survive an upgrade.
  # Deliberately do not zap ~/Library/Application Support/Seen: it may hold
  # captures made by the standalone Seen app.
  zap trash: [
    "~/Library/Application Support/FluidAudio", # on-device ML model cache (can be several GB)
    "~/Library/Application Support/Heard",
    "~/Library/Caches/com.execsumo.heard",
    "~/Library/HTTPStorages/com.execsumo.heard",
    "~/Library/Preferences/com.execsumo.heard.plist", # UserDefaults incl. cached TCC-granted flags
    "~/Library/Saved Application State/com.execsumo.heard.savedState",
  ]

  caveats do
    <<~EOS
      Screen (in Heard) replaces the standalone Seen app. If Seen is installed,
      run `brew uninstall --cask seen` WITHOUT --zap first — zap deletes
      ~/Library/Application Support/Seen, including your saved screenshots.
    EOS
  end
end
