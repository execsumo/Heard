import Foundation

/// Lock-protected snapshot of the capture configuration.
///
/// The configuration providers handed to the coordinator, store, and API
/// router run on background actors. The box lets those providers read the
/// *current* configuration without a main-actor hop, so a save-directory
/// change made in Settings applies to in-flight captures instead of being
/// frozen at launch.
public final class CaptureConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: CaptureConfiguration

    public init(_ config: CaptureConfiguration) {
        self.config = config
    }

    public func update(_ newConfig: CaptureConfiguration) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    public func current() -> CaptureConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return config
    }
}
