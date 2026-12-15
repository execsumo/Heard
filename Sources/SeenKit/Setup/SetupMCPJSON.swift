import Foundation
#if os(macOS)
import Darwin
#endif

public enum SetupError: Error, LocalizedError {
    case malformedJSON(URL)
    case notJSONDictionary(URL)
    case malformedMCPServers(URL)
    
    public var errorDescription: String? {
        switch self {
        case .malformedJSON(let url):
            return "File exists but is not valid JSON: \(url.path)"
        case .notJSONDictionary(let url):
            return "File exists but is not a JSON dictionary: \(url.path)"
        case .malformedMCPServers(let url):
            return "File exists but its \"mcpServers\" value is not a JSON object: \(url.path)"
        }
    }
}

/// Merges the seen server into an `mcpServers` JSON config. Cursor's
/// `mcp.json` and Antigravity's `mcp_config.json` use the identical schema, so
/// one merge covers both — only the path differs.
public struct SetupMCPJSON {
    public static func merge(into path: URL) throws -> Bool {
        // Write through a symlink (a config kept in a dotfiles repo): the rename
        // below would otherwise replace the link and leave its target stale.
        let configPath = path.resolvingSymlinksInPath()
        let fm = FileManager.default
        let dir = configPath.deletingLastPathComponent()
        
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        
        var jsonDict: [String: Any] = [:]
        
        if fm.fileExists(atPath: configPath.path) {
            let data = try Data(contentsOf: configPath)
            if !data.isEmpty {
                do {
                    let parsed = try JSONSerialization.jsonObject(with: data, options: [])
                    guard let dict = parsed as? [String: Any] else {
                        throw SetupError.notJSONDictionary(configPath)
                    }
                    jsonDict = dict
                } catch {
                    if error is SetupError { throw error }
                    throw SetupError.malformedJSON(configPath)
                }
            }
        }
        
        // A present-but-wrong `mcpServers` (e.g. a string from a typo) must
        // not be silently discarded and overwritten — refuse instead.
        var mcpServers: [String: Any]
        if let existing = jsonDict["mcpServers"] {
            guard let dict = existing as? [String: Any] else {
                throw SetupError.malformedMCPServers(configPath)
            }
            mcpServers = dict
        } else {
            mcpServers = [:]
        }
        
        if let existingSeen = mcpServers["seen"] as? [String: Any],
           let existingCommand = existingSeen["command"] as? String,
           let existingArgs = existingSeen["args"] as? [String],
           existingCommand == "seen" && existingArgs == ["mcp"] {
            // No change needed
            return false
        }
        
        // Keep other keys of an existing entry, such as `env` with SEEN_SOCKET.
        var seenConfig = mcpServers["seen"] as? [String: Any] ?? [:]
        seenConfig["command"] = "seen"
        seenConfig["args"] = ["mcp"]
        mcpServers["seen"] = seenConfig
        jsonDict["mcpServers"] = mcpServers
        
        let outputData = try JSONSerialization.data(withJSONObject: jsonDict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        
        let tempURL = dir.appendingPathComponent(".\(configPath.lastPathComponent).tmp.\(UUID().uuidString)")
        try outputData.write(to: tempURL, options: .atomic)
        
        // Preserve the original file's permissions across the rename: a
        // config the user kept at 0600 must not become world-readable.
        if let attrs = try? fm.attributesOfItem(atPath: configPath.path),
           let mode = attrs[.posixPermissions] as? NSNumber {
            try? fm.setAttributes([.posixPermissions: mode.int16Value], ofItemAtPath: tempURL.path)
        }
        
        let status = tempURL.withUnsafeFileSystemRepresentation { tempPath in
            configPath.withUnsafeFileSystemRepresentation { destPath in
                rename(tempPath!, destPath!)
            }
        }
        
        if status != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
        }
        
        return true
    }
}
