import Foundation
#if os(macOS)
import Darwin
#endif
@testable import SeenKit

private func makeRouter() -> APIRouter {
    APIRouter(
        coordinator: MockCoordinator(),
        sessions: MockSessionManager(),
        capturer: APIMockCapturer(),
        configurationProvider: { CaptureConfiguration() }
    )
}

private func makeTempSocketPath() -> (directory: URL, socketPath: String) {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    return (directory, directory.appendingPathComponent("seen.sock").path)
}

/// Binds a Unix socket at `path` and closes it without unlinking or
/// listening, leaving a stale socket file nobody accepts connections on.
private func createStaleSocketFile(atPath path: String) throws {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let pathBytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        for (index, byte) in pathBytes.enumerated() {
            raw[index] = byte
        }
        raw[pathBytes.count] = 0
    }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    try expect(fd >= 0, "socket() failed")
    defer { _ = close(fd) }

    let bound = withUnsafeBytes(of: &address) { raw in
        bind(
            fd,
            raw.baseAddress!.assumingMemoryBound(to: sockaddr.self),
            socklen_t(raw.count)
        )
    }
    try expect(bound == 0, "bind() failed")
    // Close without unlink and without listen(): the file stays behind stale.
}

let udsHTTPServerTests: [TestCase] = [
    TestCase("UDSHTTPServer: live socket is refused and keeps serving") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)

        let client = UDSAPIClient(socketPath: socketPath)
        let before = try await client.health()
        try expect(before.contains("status"), "live server should answer before the refusal")

        let intruder = UDSHTTPServer(router: makeRouter())
        let error = try await expectThrows { try await intruder.start(socketPath: socketPath) }
        try expect(
            error.localizedDescription.contains("already in use"),
            "expected an already-in-use error, got \(error)"
        )

        // The refusal must not have unlinked the live socket...
        try expect(FileManager.default.fileExists(atPath: socketPath))
        // ...and the original server still answers afterwards.
        let after = try await client.health()
        try expect(after.contains("status"), "live server should keep serving after the refusal")

        // Stopping a server that never started must not unlink it either.
        await intruder.stop()
        try expect(FileManager.default.fileExists(atPath: socketPath))
        let stillServing = try await client.health()
        try expect(stillServing.contains("status"), "live server should keep serving after intruder.stop()")

        await server.stop()
        try expect(
            !FileManager.default.fileExists(atPath: socketPath),
            "owning server's stop() should unlink its socket"
        )
    },

    TestCase("UDSHTTPServer: stale socket file is replaced") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try createStaleSocketFile(atPath: socketPath)
        try expect(FileManager.default.fileExists(atPath: socketPath), "precondition: stale file exists")

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)

        let health = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(health.contains("status"), "server should serve on the replaced socket path")

        await server.stop()
        try expect(!FileManager.default.fileExists(atPath: socketPath))
    },

    TestCase("UDSHTTPServer: stop() on a never-started server leaves the file") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: socketPath))

        // The server captures its socket path from SEEN_SOCKET at init.
        let previous = getenv("SEEN_SOCKET").map { String(cString: $0) }
        _ = setenv("SEEN_SOCKET", socketPath, 1)
        let server = UDSHTTPServer(router: makeRouter())
        if let previous {
            _ = setenv("SEEN_SOCKET", previous, 1)
        } else {
            _ = unsetenv("SEEN_SOCKET")
        }

        await server.stop()

        try expect(FileManager.default.fileExists(atPath: socketPath), "never-started stop() must not unlink")
        let contents = try Data(contentsOf: URL(fileURLWithPath: socketPath))
        try expectEqual(String(data: contents, encoding: .utf8), "keep me")
    },

    TestCase("UDSHTTPServer: stop() after socket replaced leaves successor serving") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        let serverA = UDSHTTPServer(router: makeRouter())
        try await serverA.start(socketPath: socketPath)

        // The socket is replaced underneath A (as standalone Seen would):
        // A's file is deleted while its listener keeps running unnamed,
        // then B binds a new socket file at the same path.
        try FileManager.default.removeItem(atPath: socketPath)
        try expect(!FileManager.default.fileExists(atPath: socketPath))

        let serverB = UDSHTTPServer(router: makeRouter())
        try await serverB.start(socketPath: socketPath)
        let before = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(before.contains("status"), "server B should answer before A stops")

        // A's stop() must not unlink B's socket file...
        await serverA.stop()
        try expect(
            FileManager.default.fileExists(atPath: socketPath),
            "A's stop() must not unlink B's socket file"
        )
        // ...and B keeps serving afterwards.
        let after = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(after.contains("status"), "server B should keep serving after A stops")

        await serverB.stop()
        try expect(
            !FileManager.default.fileExists(atPath: socketPath),
            "B's stop() should unlink its own socket"
        )
    },
]
