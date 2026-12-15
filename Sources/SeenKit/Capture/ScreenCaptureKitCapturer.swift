import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// ScreenCaptureKit-backed implementation of `ScreenCapturing`.
///
/// Enumerates on-screen, non-trivially-sized surfaces via `SCShareableContent`
/// and captures one-shot frames via `SCScreenshotManager` (no persistent stream,
/// so idle cost is zero). Captures are taken at native pixel resolution.
public final class ScreenCaptureKitCapturer: ScreenCapturing {

    /// Minimum on-screen window dimension (in points) worth capturing or listing.
    private static let minimumWindowDimension: CGFloat = 50

    /// `SCStreamErrorUserDeclined` — the user has not granted Screen Recording.
    private static let screenRecordingDeniedCode: Int = -3801

    /// Creates a capturer over the system's default ScreenCaptureKit session.
    public init() {}

    // MARK: - ScreenCapturing

    /// The connected displays, as reported by `SCShareableContent`.
    public func displays() async throws -> [DisplayInfo] {
        try requireScreenRecordingPermission()
        let content = try await shareableContent()
        // `NSScreen` is main-thread-only AppKit state, but this method runs
        // on the cooperative pool: snapshot the names on the main actor
        // first, then look them up by display ID off it.
        let namesByID = await Self.displayNamesByID()
        return content.displays.map { display in
            DisplayInfo(
                id: display.displayID,
                width: display.width,
                height: display.height,
                name: namesByID[display.displayID] ?? "Display \(display.displayID)"
            )
        }
    }

    /// On-screen, non-trivially-sized windows (≥50×50 pt) grouped by owning
    /// application, each carrying its app name, bundle ID, and optional title.
    public func applications() async throws -> [AppWindowInfo] {
        try requireScreenRecordingPermission()
        let content = try await shareableContent()
        return content.windows
            .filter(isCapturableWindow)
            .compactMap { window -> AppWindowInfo? in
                guard let app = window.owningApplication else { return nil }
                return AppWindowInfo(
                    id: window.windowID,
                    appName: app.applicationName,
                    bundleID: app.bundleIdentifier,
                    title: window.title
                )
            }
    }

    /// Resolves `target` and returns one full-resolution frame per captured
    /// surface. Throws `permissionRequired` without Screen Recording access and
    /// `targetNotFound` when the target doesn't resolve.
    public func capture(_ target: CaptureRequest.Target) async throws -> [CapturedFrame] {
        try requireScreenRecordingPermission()
        let content = try await shareableContent()

        switch target {
        case .allDisplays:
            var frames: [CapturedFrame] = []
            for display in content.displays {
                frames.append(try await captureDisplay(display))
            }
            return frames

        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw SeenError.targetNotFound("display \(id)")
            }
            return [try await captureDisplay(display)]

        case .app(let name):
            // An empty query is a substring of every name: it would capture all windows.
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SeenError.badRequest("app name must not be empty")
            }
            let matches = content.windows.filter { isCapturableWindow($0) && matchesApp($0, name) }
            guard !matches.isEmpty else {
                throw SeenError.targetNotFound(name)
            }
            var frames: [CapturedFrame] = []
            for window in matches {
                let label = window.owningApplication?.applicationName ?? name
                frames.append(try await captureWindow(window, label: label))
            }
            return frames

        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id && $0.isOnScreen }) else {
                throw SeenError.targetNotFound("window \(id)")
            }
            let label = window.owningApplication?.applicationName ?? "window-\(id)"
            return [try await captureWindow(window, label: label)]
        }
    }

    /// True when Screen Recording access is already granted. Never prompts.
    public func hasScreenRecordingPermission() async -> Bool {
        Self.hasScreenRecordingPermission()
    }

    /// `CGPreflightScreenCaptureAccess()`, falling back to the window-list
    /// probe when the preflight answer is `false`. On macOS 15+ the
    /// preflight result can stay cached `false` for the process lifetime
    /// after a mid-session grant (and can be stale `false` on fresh launch
    /// of some builds), while the window-list probe reads the live grant.
    /// Neither call prompts, so this is safe in any context.
    private static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess() || screenRecordingGrantedViaWindowList()
    }

    /// Non-prompting Screen Recording check mirroring
    /// `PermissionCenter.screenRecordingGrantedViaWindowList` in HeardCore
    /// Services: reading another process's window *title* requires Screen
    /// Recording on macOS 10.15+, so any readable foreign title proves the
    /// grant. Can transiently miss when no other app has a titled on-screen
    /// window; no prompt is ever shown either way.
    private static func screenRecordingGrantedViaWindowList() -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let ourPID = Int(ProcessInfo.processInfo.processIdentifier)
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int, pid != ourPID else { continue }
            if let name = window[kCGWindowName as String] as? String, !name.isEmpty {
                return true
            }
        }
        return false
    }

    // MARK: - Capture helpers

    /// Captures an entire display at native pixel resolution, labelled
    /// `display-<displayID>` (e.g. `display-1` for the built-in display).
    private func captureDisplay(_ display: SCDisplay) async throws -> CapturedFrame {
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let image = try await captureImage(
            filter: filter,
            pointSize: CGSize(width: display.width, height: display.height)
        )
        return CapturedFrame(image: image, sourceLabel: "display-\(display.displayID)")
    }

    /// Captures a single independent window at native pixel resolution. The label
    /// is the owning application's name (sanitized later by `CaptureFileNaming`).
    private func captureWindow(_ window: SCWindow, label: String) async throws -> CapturedFrame {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await captureImage(filter: filter, pointSize: window.frame.size)
        return CapturedFrame(image: image, sourceLabel: label)
    }

    /// One-shot screenshot of `filter`, sized to its native pixel dimensions.
    private func captureImage(filter: SCContentFilter, pointSize: CGSize) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let scale = max(CGFloat(filter.pointPixelScale), 1.0)
        configuration.width = max(1, Int((pointSize.width * scale).rounded()))
        configuration.height = max(1, Int((pointSize.height * scale).rounded()))
        configuration.captureResolution = .best
        configuration.showsCursor = false

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
        } catch {
            // Map SCK's authorization error to a structured `permission_required`;
            // everything else is a generic capture failure.
            if isPermissionError(error) {
                throw SeenError.permissionRequired("screen-recording")
            }
            throw SeenError.captureFailed(error.localizedDescription)
        }
    }

    // MARK: - Enumeration helpers

    private func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.current
        } catch {
            // Enumeration can be the first call to surface a denial (the
            // preflight/window-list probes can disagree with the live
            // TCC state): map SCK's user-declined error to the same
            // structured `permission_required` as captureImage does,
            // instead of leaking a generic 500 to agents.
            if isPermissionError(error) {
                throw SeenError.permissionRequired("screen-recording")
            }
            throw error
        }
    }

    /// Throws `permissionRequired` without prompting when Screen Recording has
    /// not been granted. Both probes (`CGPreflightScreenCaptureAccess` and
    /// the window-list fallback) are documented non-prompting, so this is
    /// safe to call in any context — including from an agent's request.
    private func requireScreenRecordingPermission() throws {
        guard Self.hasScreenRecordingPermission() else {
            throw SeenError.permissionRequired("screen-recording")
        }
    }

    /// On-screen windows at least 50×50 points in size.
    private func isCapturableWindow(_ window: SCWindow) -> Bool {
        guard window.isOnScreen else { return false }
        let size = window.frame.size
        return size.width >= Self.minimumWindowDimension
            && size.height >= Self.minimumWindowDimension
    }

    /// Case-insensitive substring match on the owning app's name or bundle ID.
    private func matchesApp(_ window: SCWindow, _ name: String) -> Bool {
        guard let app = window.owningApplication else { return false }
        let query = name.lowercased()
        if app.applicationName.lowercased().contains(query) { return true }
        if app.bundleIdentifier.lowercased().contains(query) { return true }
        return false
    }

    /// Snapshot of `NSScreen` names keyed by display ID, taken on the main
    /// actor because `NSScreen.screens` is main-thread-only AppKit state and
    /// `displays()` runs on the cooperative thread pool. Displays with no
    /// matching screen are simply absent; callers fall back to `Display <id>`.
    private static func displayNamesByID() async -> [CGDirectDisplayID: String] {
        await MainActor.run {
            let screenNumberKey = NSDeviceDescriptionKey(rawValue: "NSScreenNumber")
            var names: [CGDirectDisplayID: String] = [:]
            for screen in NSScreen.screens {
                if let id = (screen.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value {
                    names[id] = screen.localizedName
                }
            }
            return names
        }
    }

    /// True when `error` is ScreenCaptureKit's "user declined authorization" error.
    private func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == SCStreamErrorDomain && nsError.code == Self.screenRecordingDeniedCode
    }
}
