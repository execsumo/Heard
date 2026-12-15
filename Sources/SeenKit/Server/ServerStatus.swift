import Foundation

/// Liveness of the agent-facing socket server. Drives the "Agent Access"
/// indicator so a green light never lies about a socket that failed to bind.
public enum ServerStatus: Equatable, Sendable {
    case starting
    case running
    case failed(String)
}
