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

/// Connects a raw POSIX stream socket to the Unix socket at `path`.
private func connectUnixSocket(atPath path: String) throws -> Int32 {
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
    let connected = withUnsafeBytes(of: &address) { raw in
        connect(
            fd,
            raw.baseAddress!.assumingMemoryBound(to: sockaddr.self),
            socklen_t(raw.count)
        )
    }
    if connected != 0 {
        let failure = errno
        _ = close(fd)
        throw ExpectationFailure(message: "connect() failed with errno \(failure)", file: #filePath, line: #line)
    }
    return fd
}

private func setReceiveTimeout(on fd: Int32, seconds: Int) throws {
    var timeout = timeval(tv_sec: seconds, tv_usec: 0)
    let result = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    try expect(result == 0, "setsockopt(SO_RCVTIMEO) failed")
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

    TestCase("UDSHTTPServer: stop() drops an open idle connection") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)

        let fd = try connectUnixSocket(atPath: socketPath)
        defer { _ = close(fd) }
        try setReceiveTimeout(on: fd, seconds: 3)

        // The client sends nothing; stop() must still close its side of
        // the accepted connection rather than leaving the client (and the
        // server's receive) hanging on an idle socket.
        await server.stop()

        var byte: UInt8 = 0
        let received = recv(fd, &byte, 1, 0)
        let recvErrno = errno
        if received < 0 {
            try expect(
                recvErrno != EAGAIN && recvErrno != EWOULDBLOCK,
                "recv timed out: stop() left the idle connection open"
            )
        }
    },

    TestCase("UDSHTTPServer: stop() during start() does not hang") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = UDSHTTPServer(router: makeRouter())
        enum StartOutcome: Equatable, Sendable {
            case succeeded
            case cancelled
            case timedOut
            case failed(String)
        }

        // Whichever order the actor admits start()/stop(), start() must
        // finish promptly: succeeding, or throwing CancellationError when
        // stop() cancelled the listener mid-bind — never hanging on a
        // continuation nobody resumes.
        let startTask = Task { try await server.start(socketPath: socketPath) }
        await server.stop()
        let outcome: StartOutcome = await withTaskGroup(of: StartOutcome.self) { group in
            group.addTask {
                do {
                    try await startTask.value
                    return .succeeded
                } catch let error as CancellationError {
                    return .cancelled
                } catch {
                    return .failed("\(error)")
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        switch outcome {
        case .succeeded, .cancelled:
            break
        case .timedOut:
            try expect(false, "start() hung when stop() raced it")
        case .failed(let message):
            try expect(false, "start() failed unexpectedly: \(message)")
        }

        // And the server is usable again afterwards regardless of ordering.
        await server.stop()
        try await server.start(socketPath: socketPath)
        let health = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(health.contains("status"), "server should serve on restart after a raced start/stop")
        await server.stop()
        try expect(!FileManager.default.fileExists(atPath: socketPath))
    },

    TestCase("UDSHTTPServer: stopForTermination unlinks own file but not a successor's") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Own file: the synchronous termination path unlinks it.
        let ownServer = UDSHTTPServer(router: makeRouter())
        try await ownServer.start(socketPath: socketPath)
        try expect(FileManager.default.fileExists(atPath: socketPath))
        ownServer.stopForTermination()
        try expect(
            !FileManager.default.fileExists(atPath: socketPath),
            "stopForTermination() should unlink its own socket file"
        )
        await ownServer.stop()

        // Successor's file (replaced underneath the first server, as when
        // standalone Seen binds the same path): identity mismatch must
        // leave the successor's socket in place and serving.
        let serverA = UDSHTTPServer(router: makeRouter())
        try await serverA.start(socketPath: socketPath)
        try FileManager.default.removeItem(atPath: socketPath)

        let serverB = UDSHTTPServer(router: makeRouter())
        try await serverB.start(socketPath: socketPath)

        serverA.stopForTermination()
        try expect(
            FileManager.default.fileExists(atPath: socketPath),
            "stopForTermination() must not unlink a successor's socket file"
        )
        let health = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(health.contains("status"), "successor should keep serving after A's stopForTermination()")

        serverB.stopForTermination()
        try expect(!FileManager.default.fileExists(atPath: socketPath))
        await serverB.stop()
        await serverA.stop()
    },

    TestCase("UDSHTTPServer: dangling symlink at socket path is replaced") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A dangling symlink: `fileExists` reports false for it, so only an
        // lstat-based probe sees it — and unlink removes the link itself.
        try FileManager.default.createSymbolicLink(
            atPath: socketPath,
            withDestinationPath: directory.appendingPathComponent("nonexistent-target").path
        )

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)
        let health = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(health.contains("status"), "server should serve after replacing a dangling symlink")

        await server.stop()
        try expect(!FileManager.default.fileExists(atPath: socketPath))
    },

    TestCase("UDSHTTPServer: directory at socket path is refused and preserved") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketDirectory = URL(fileURLWithPath: socketPath)
        try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
        let sentinel = socketDirectory.appendingPathComponent("keep-me.txt")
        try Data("keep me".utf8).write(to: sentinel)

        let server = UDSHTTPServer(router: makeRouter())
        _ = try await expectThrows { try await server.start(socketPath: socketPath) }

        // Cleanup must never recursively delete a directory standing at
        // the socket path.
        try expect(FileManager.default.fileExists(atPath: socketPath))
        let contents = try Data(contentsOf: sentinel)
        try expectEqual(String(data: contents, encoding: .utf8), "keep me")
        await server.stop()
        try expect(FileManager.default.fileExists(atPath: sentinel.path))
    },

    TestCase("UDSHTTPServer: missing socket directory is created owner-only") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }
        try expect(!FileManager.default.fileExists(atPath: directory.path), "precondition: directory missing")

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)

        let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
        let posix = attrs[.posixPermissions] as? NSNumber
        try expectEqual(posix?.int16Value, 0o700)

        let health = try await UDSAPIClient(socketPath: socketPath).health()
        try expect(health.contains("status"))
        await server.stop()
        try expect(!FileManager.default.fileExists(atPath: socketPath))
    },

    TestCase("UDSHTTPServer: negative Content-Length gets a 400, not a crash") {
        let (directory, socketPath) = makeTempSocketPath()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = UDSHTTPServer(router: makeRouter())
        try await server.start(socketPath: socketPath)

        let fd = try connectUnixSocket(atPath: socketPath)
        defer { _ = close(fd) }
        try setReceiveTimeout(on: fd, seconds: 3)

        let request = "POST /capture HTTP/1.1\r\nHost: seen\r\nContent-Length: -1\r\n\r\n"
        let requestBytes = Array(request.utf8)
        let sent = requestBytes.withUnsafeBufferPointer { buffer in
            send(fd, buffer.baseAddress, buffer.count, 0)
        }
        try expectEqual(sent, requestBytes.count)

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                recv(fd, pointer.baseAddress, pointer.count, 0)
            }
            if count > 0 {
                received.append(contentsOf: buffer[0..<count])
            } else {
                break
            }
        }
        let response = String(data: received, encoding: .utf8) ?? ""
        try expect(
            response.hasPrefix("HTTP/1.1 400"),
            "expected a 400 response to a negative Content-Length, got: \(response)"
        )

        await server.stop()
    },
]
