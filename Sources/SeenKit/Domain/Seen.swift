import Foundation

/// Global constants for the Seen package.
public enum Seen {
    /// Reported by `GET /health` and MCP `initialize` (`serverInfo.version`).
    /// Kept equal to the bundle's CFBundleShortVersionString; release.sh
    /// bumps both together.
    public static let version = "0.3.9"
}

/// Well-known filesystem locations shared by the app, the CLI, and the MCP shim.
public enum SeenPaths {
    /// `~/Library/Application Support/Seen`
    public static var applicationSupportDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Seen", isDirectory: true)
    }

    /// Path of the Unix domain socket the daemon listens on.
    /// Override with the `SEEN_SOCKET` environment variable (used by tests).
    public static var socketPath: String {
        if let override = ProcessInfo.processInfo.environment["SEEN_SOCKET"], !override.isEmpty {
            return override
        }
        return applicationSupportDirectory.appendingPathComponent("seen.sock").path
    }

    /// Default directory captures are saved to when the user hasn't chosen one.
    /// Kept under Application Support (not `~/Pictures`) so writing captures
    /// never triggers the TCC "Pictures folder" prompt — Seen should only ever
    /// need Screen Recording. Users can still point this at ~/Pictures in
    /// Settings if they want.
    public static var defaultSaveDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("Captures", isDirectory: true)
    }
}
