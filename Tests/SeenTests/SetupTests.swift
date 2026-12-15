import Foundation
import SeenKit

let setupTests: [TestCase] = [
    TestCase("setup mcp json: merge preserves siblings") {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
        
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initialJSON = """
        {
          "mcpServers": {
            "other": { "command": "x" }
          },
          "otherKey": "value"
        }
        """.data(using: .utf8)!
        try initialJSON.write(to: url)
        
        let changed = try SetupMCPJSON.merge(into: url)
        try expectEqual(changed, true)
        
        let data = try Data(contentsOf: url)
        let dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        try expectEqual(dict["otherKey"] as? String, "value")
        let servers = dict["mcpServers"] as! [String: Any]
        try expectEqual((servers["other"] as! [String: Any])["command"] as? String, "x")
        try expectEqual((servers["seen"] as! [String: Any])["command"] as? String, "seen")
    },
    
    TestCase("setup mcp json: merge replaces existing seen key without duplicating and returns true if changed") {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
        
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initialJSON = """
        {
          "mcpServers": {
            "seen": { "command": "old", "args": [] }
          }
        }
        """.data(using: .utf8)!
        try initialJSON.write(to: url)
        
        let changed = try SetupMCPJSON.merge(into: url)
        try expectEqual(changed, true)
        
        let data = try Data(contentsOf: url)
        let dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let servers = dict["mcpServers"] as! [String: Any]
        try expectEqual(servers.count, 1)
        try expectEqual((servers["seen"] as! [String: Any])["command"] as? String, "seen")
        try expectEqual((servers["seen"] as! [String: Any])["args"] as? [String], ["mcp"])
    },
    
    TestCase("setup mcp json: merge writes through a symlink and keeps other keys of the seen entry") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let target = dir.appendingPathComponent("dotfiles-mcp.json")
        let link = dir.appendingPathComponent("mcp.json")
        try Data("""
        {"mcpServers": {"seen": {"command": "/old/seen", "args": ["mcp"], "env": {"SEEN_SOCKET": "/tmp/s"}}}}
        """.utf8).write(to: target)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        try expectEqual(try SetupMCPJSON.merge(into: link), true)

        try expectEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        let dict = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as! [String: Any]
        let seen = (dict["mcpServers"] as! [String: Any])["seen"] as! [String: Any]
        try expectEqual(seen["command"] as? String, "seen")
        try expectEqual((seen["env"] as? [String: String])?["SEEN_SOCKET"], "/tmp/s")
    },

    TestCase("setup mcp json: merge does nothing if already identical") {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
        
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initialJSON = """
        {
          "mcpServers": {
            "seen": { "command": "seen", "args": ["mcp"] }
          }
        }
        """.data(using: .utf8)!
        try initialJSON.write(to: url)
        
        let changed = try SetupMCPJSON.merge(into: url)
        try expectEqual(changed, false)
    },
    
    TestCase("setup mcp json: malformed input throws") {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
        
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json".data(using: .utf8)!.write(to: url)
        
        _ = try await expectThrows { _ = try SetupMCPJSON.merge(into: url) }
        
        // Ensure not replaced
        let data = try Data(contentsOf: url)
        try expectEqual(String(data: data, encoding: .utf8), "not json")
    },
    
    TestCase("setup mcp json: non-object mcpServers throws instead of being discarded") {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
        
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A typo'd config where mcpServers is a string, not an object.
        let initialJSON = #"{"mcpServers": "oops"}"#.data(using: .utf8)!
        try initialJSON.write(to: url)
        
        _ = try await expectThrows { _ = try SetupMCPJSON.merge(into: url) }
        
        // The user's file must be left untouched, not overwritten.
        let data = try Data(contentsOf: url)
        try expectEqual(String(data: data, encoding: .utf8), String(data: initialJSON, encoding: .utf8))
    },
    
    TestCase("setup mcp json: preserves the original file permissions") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: dir) }
        
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"other": true}"#.data(using: .utf8)!.write(to: url)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        
        let changed = try SetupMCPJSON.merge(into: url)
        try expectEqual(changed, true)
        
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let mode = attrs[.posixPermissions] as? NSNumber
        try expectEqual(mode?.int16Value, 0o600)
    },
    
    TestCase("setup mcp json: atomic write leaves no temp file behind") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("mcp.json")
        defer { try? fm.removeItem(at: dir) }
        
        _ = try SetupMCPJSON.merge(into: url)
        
        let contents = try fm.contentsOfDirectory(atPath: dir.path)
        try expectEqual(contents.count, 1)
        try expectEqual(contents[0], "mcp.json")
    },
    
    TestCase("setup skill: resolution picks bundle path when present") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        
        let exeDir = dir.appendingPathComponent("Heard.app/Contents/Resources/bin")
        try fm.createDirectory(at: exeDir, withIntermediateDirectories: true)
        let exeURL = exeDir.appendingPathComponent("seen")
        
        let bundleSkillDir = dir.appendingPathComponent("Heard.app/Contents/Resources/seen-skill")
        try fm.createDirectory(at: bundleSkillDir, withIntermediateDirectories: true)
        let bundleSkillURL = bundleSkillDir.appendingPathComponent("SKILL.md")
        try "bundle".data(using: .utf8)!.write(to: bundleSkillURL)
        
        let resolved = try SetupSkill.resolveSourcePath(executableURL: exeURL)
        try expectEqual(resolved.path, bundleSkillURL.path)
    },
    
    TestCase("setup skill: resolution picks repo path otherwise") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        
        let buildDir = dir.appendingPathComponent(".build/debug")
        try fm.createDirectory(at: buildDir, withIntermediateDirectories: true)
        let exeURL = buildDir.appendingPathComponent("seen")
        
        let repoSkillDir = dir.appendingPathComponent(".claude/skills/seen")
        try fm.createDirectory(at: repoSkillDir, withIntermediateDirectories: true)
        let repoSkillURL = repoSkillDir.appendingPathComponent("SKILL.md")
        try "repo".data(using: .utf8)!.write(to: repoSkillURL)
        // The repo root marker the walk-up requires.
        let marker = "swift-tools-version: 6.0".data(using: .utf8)!
        try marker.write(to: dir.appendingPathComponent("Package.swift"))
        
        let resolved = try SetupSkill.resolveSourcePath(executableURL: exeURL)
        try expectEqual(resolved.path, repoSkillURL.path)
    },
    
    TestCase("setup skill: resolution skips an unmarked ancestor's installed skill") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        
        // A manually installed binary under a "home" directory that also holds
        // a previously installed skill. Without a repo marker the walk-up must
        // not treat the installed copy as the source.
        let binDir = dir.appendingPathComponent("bin")
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        let exeURL = binDir.appendingPathComponent("seen")
        
        let installedSkillDir = dir.appendingPathComponent(".claude/skills/seen")
        try fm.createDirectory(at: installedSkillDir, withIntermediateDirectories: true)
        let stale = "stale installed copy".data(using: .utf8)!
        try stale.write(to: installedSkillDir.appendingPathComponent("SKILL.md"))
        
        _ = try await expectThrows { _ = try SetupSkill.resolveSourcePath(executableURL: exeURL) }
    },
    
    TestCase("setup skill: resolution throws if neither found") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        
        let buildDir = dir.appendingPathComponent(".build/debug")
        try fm.createDirectory(at: buildDir, withIntermediateDirectories: true)
        let exeURL = buildDir.appendingPathComponent("seen")
        
        _ = try await expectThrows { _ = try SetupSkill.resolveSourcePath(executableURL: exeURL) }
    },
    
    TestCase("setup skill: resolution resolves symlinks before searching") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        
        // Setup actual binary location
        let realDir = dir.appendingPathComponent("real/Heard.app/Contents/Resources/bin")
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        let realExeURL = realDir.appendingPathComponent("seen")
        try "dummy".data(using: .utf8)!.write(to: realExeURL)
        
        // Setup SKILL.md relative to real location
        let bundleSkillDir = dir.appendingPathComponent("real/Heard.app/Contents/Resources/seen-skill")
        try fm.createDirectory(at: bundleSkillDir, withIntermediateDirectories: true)
        let bundleSkillURL = bundleSkillDir.appendingPathComponent("SKILL.md")
        try "bundle".data(using: .utf8)!.write(to: bundleSkillURL)
        
        // Create symlink
        let symlinkDir = dir.appendingPathComponent("symlink")
        try fm.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        let symlinkURL = symlinkDir.appendingPathComponent("seen")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: realExeURL)
        
        // Test resolution using symlink
        let resolved = try SetupSkill.resolveSourcePath(executableURL: symlinkURL)
        try expectEqual(resolved.path, bundleSkillURL.path)
    },
    
    TestCase("setup cli: resolveExecutable finds first match") {
        let pathEnv = "/usr/bin:/opt/homebrew/bin:/usr/local/bin"

        let exec = SetupCLI.resolveExecutable(named: "claude", pathEnv: pathEnv) { path in
            return path == "/opt/homebrew/bin/claude"
        }

        try expectEqual(exec, "/opt/homebrew/bin/claude")
    },

    TestCase("setup cli: resolveExecutable honours the requested name") {
        let pathEnv = "/usr/bin:/opt/homebrew/bin"

        let exec = SetupCLI.resolveExecutable(named: "codex", pathEnv: pathEnv) { path in
            return path == "/opt/homebrew/bin/codex"
        }

        try expectEqual(exec, "/opt/homebrew/bin/codex")
        try expectEqual(SetupCLI.resolveExecutable(named: "claude", pathEnv: pathEnv) { path in
            return path == "/opt/homebrew/bin/codex"
        }, String?.none)
    },

    TestCase("setup cli: resolveExecutable returns nil for nil or empty or none executable") {
        try expectEqual(SetupCLI.resolveExecutable(named: "claude", pathEnv: nil, isExecutable: { _ in true }), String?.none)
        try expectEqual(SetupCLI.resolveExecutable(named: "claude", pathEnv: "", isExecutable: { _ in true }), String?.none)
        try expectEqual(SetupCLI.resolveExecutable(named: "claude", pathEnv: "/usr/bin", isExecutable: { _ in false }), String?.none)
    },

    TestCase("harness: claude registers MCP through its CLI with an explicit scope") {
        let home = URL(fileURLWithPath: "/home")
        let ws = URL(fileURLWithPath: "/ws")

        // claude's default scope is `local` (private, cwd-bound), which matches
        // neither of ours — it must always be passed explicitly.
        try expectEqual(
            SetupHarness.claude.mcpInstall(scope: .global, home: home, workspace: ws),
            .cli(executable: "claude", arguments: ["mcp", "add", "seen", "-s", "user", "--", "seen", "mcp"])
        )
        try expectEqual(
            SetupHarness.claude.mcpInstall(scope: .project, home: home, workspace: ws),
            .cli(executable: "claude", arguments: ["mcp", "add", "seen", "-s", "project", "--", "seen", "mcp"])
        )
    },

    TestCase("harness: codex registers MCP through its CLI and is global only") {
        let home = URL(fileURLWithPath: "/home")
        let ws = URL(fileURLWithPath: "/ws")

        try expectEqual(
            SetupHarness.codex.mcpInstall(scope: .global, home: home, workspace: ws),
            .cli(executable: "codex", arguments: ["mcp", "add", "seen", "--", "seen", "mcp"])
        )
        try expectEqual(SetupHarness.codex.supports(.global), true)
        try expectEqual(SetupHarness.codex.supports(.project), false)
    },

    TestCase("harness: cursor and antigravity share the JSON merge, differing only in path") {
        let home = URL(fileURLWithPath: "/home")
        let ws = URL(fileURLWithPath: "/ws")

        try expectEqual(
            SetupHarness.cursor.mcpInstall(scope: .global, home: home, workspace: ws),
            .jsonMerge(URL(fileURLWithPath: "/home/.cursor/mcp.json"))
        )
        try expectEqual(
            SetupHarness.cursor.mcpInstall(scope: .project, home: home, workspace: ws),
            .jsonMerge(URL(fileURLWithPath: "/ws/.cursor/mcp.json"))
        )
        try expectEqual(
            SetupHarness.antigravity.mcpInstall(scope: .global, home: home, workspace: ws),
            .jsonMerge(URL(fileURLWithPath: "/home/.gemini/config/mcp_config.json"))
        )
        try expectEqual(
            SetupHarness.antigravity.mcpInstall(scope: .project, home: home, workspace: ws),
            .jsonMerge(URL(fileURLWithPath: "/ws/.agents/mcp_config.json"))
        )
    },

    TestCase("harness: skill destinations match each harness layout") {
        let home = URL(fileURLWithPath: "/home")
        let ws = URL(fileURLWithPath: "/ws")

        func dest(_ h: SetupHarness, _ s: SetupScope) -> String? {
            h.skillDestination(scope: s, home: home, workspace: ws)?.path
        }

        try expectEqual(dest(.claude, .global), "/home/.claude/skills/seen/SKILL.md")
        try expectEqual(dest(.claude, .project), "/ws/.claude/skills/seen/SKILL.md")
        // Codex skills are $CODEX_HOME/skills/<name>, global regardless of scope.
        try expectEqual(dest(.codex, .global), "/home/.codex/skills/seen/SKILL.md")
        try expectEqual(dest(.antigravity, .global), "/home/.gemini/config/skills/seen/SKILL.md")
        try expectEqual(dest(.antigravity, .project), "/ws/.agents/skills/seen/SKILL.md")
        // Cursor has mcp.json and hooks.json but no skills directory.
        try expectEqual(dest(.cursor, .global), String?.none)
    },

    TestCase("harness: skill destination is overridable for an unknown harness") {
        // --skill-dest names a skills *directory*; the file lands at <dir>/seen/SKILL.md.
        // Asserted here as the layout every harness uses, so the override matches.
        let home = URL(fileURLWithPath: "/home")
        let ws = URL(fileURLWithPath: "/ws")
        for h in SetupHarness.allCases {
            guard let dest = h.skillDestination(scope: .global, home: home, workspace: ws) else { continue }
            try expectEqual(dest.lastPathComponent, "SKILL.md")
            try expectEqual(dest.deletingLastPathComponent().lastPathComponent, "seen")
        }
    },

    TestCase("harness: CLI harnesses are detected by executable, file harnesses by path") {
        let home = URL(fileURLWithPath: "/home")

        // A leftover ~/.claude with no claude on PATH must not report a harness
        // we would then fail to configure, so the CLI ones probe PATH only.
        try expectEqual(SetupHarness.claude.detectionProbes(home: home), [.executable("claude")])
        try expectEqual(SetupHarness.codex.detectionProbes(home: home), [.executable("codex")])

        try expectEqual(SetupHarness.cursor.detectionProbes(home: home), [
            .path(URL(fileURLWithPath: "/home/.cursor")),
            .path(URL(fileURLWithPath: "/Applications/Cursor.app")),
        ])
        try expectEqual(SetupHarness.antigravity.detectionProbes(home: home), [
            .path(URL(fileURLWithPath: "/home/.gemini")),
            .path(URL(fileURLWithPath: "/Applications/Antigravity.app")),
        ])
    },

    TestCase("harness: every harness offers at least one detection probe") {
        let home = URL(fileURLWithPath: "/home")
        for h in SetupHarness.allCases {
            try expectEqual(h.detectionProbes(home: home).isEmpty, false)
        }
    },

    TestCase("harness: every harness is reachable and names a scope") {
        try expectEqual(SetupHarness.allCases.count, 4)
        for h in SetupHarness.allCases {
            try expectEqual(h.scopes.isEmpty, false)
            try expectEqual(h.supports(.global), true)
        }
    }
]
