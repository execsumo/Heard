import Foundation
@testable import SeenKit

final actor APIMockCapturer: ScreenCapturing {
    var hasPermission = true
    
    func displays() async throws -> [DisplayInfo] {
        return [DisplayInfo(id: 1, width: 800, height: 600, name: "Mock Display")]
    }
    
    func applications() async throws -> [AppWindowInfo] {
        return [AppWindowInfo(id: 1, appName: "Mock App", bundleID: nil, title: nil)]
    }
    
    func capture(_ target: CaptureRequest.Target) async throws -> [CapturedFrame] {
        if !hasPermission { throw SeenError.permissionRequired("screen recording") }
        return []
    }
    
    func hasScreenRecordingPermission() async -> Bool { return hasPermission }
}

final actor MockCoordinator: CaptureCoordinating {
    var nextError: Error?
    
    func perform(_ request: CaptureRequest) async throws -> CaptureResult {
        if let err = nextError { throw err }
        return CaptureResult(items: [], timestamp: Date())
    }
    
    func observeEvents(_ handler: @escaping @Sendable (CaptureEvent) -> Void) async {}
    func setNextError(_ err: Error?) { nextError = err }
}

final actor MockSessionManager: SessionManaging {
    var active: [SessionInfo] = []
    
    func start(_ request: SessionRequest) async throws -> SessionInfo {
        let info = SessionInfo(id: UUID(), request: request, startedAt: Date(), endsAt: Date().addingTimeInterval(request.duration), captureCount: 0)
        active.append(info)
        return info
    }
    
    func stop(id: UUID) async throws {
        if !active.contains(where: { $0.id == id }) {
            throw SeenError.sessionNotFound(id)
        }
        active.removeAll { $0.id == id }
    }
    
    func activeSessions() async -> [SessionInfo] { return active }
}

/// Capture coordinator that counts performs, for asserting a cancelled
/// session never begins another capture.
final actor CountingCoordinator: CaptureCoordinating {
    private(set) var performCount = 0

    func perform(_ request: CaptureRequest) async throws -> CaptureResult {
        performCount += 1
        return CaptureResult(items: [], timestamp: Date())
    }

    func observeEvents(_ handler: @escaping @Sendable (CaptureEvent) -> Void) async {}
    func count() -> Int { performCount }
}

final actor MockAPIClient: SeenAPIClient {
    func health() async throws -> String { return "{}" }
    func config() async throws -> String { return "{}" }
    func displays() async throws -> String { return "{}" }
    func apps() async throws -> String { return "{}" }
    func capture(_ request: CaptureRequest) async throws -> CaptureResult {
        return CaptureResult(items: [CaptureResult.Item(path: "/tmp/mock.jpg", sourceLabel: "mock", width: 100, height: 100, byteSize: 100, text: "mock text")], timestamp: Date())
    }
    func startSession(_ request: SessionRequest) async throws -> SessionInfo {
        return SessionInfo(id: UUID(), request: request, startedAt: Date(), endsAt: Date(), captureCount: 0)
    }
    func listSessions() async throws -> String { return "{}" }
    func stopSession(id: UUID) async throws {}
}

let apiTests: [TestCase] = [
    TestCase("HTTPMessage codec - parse request", {
        var parser = HTTPParser()
        let reqData = "POST /capture HTTP/1.1\r\nContent-Length: 16\r\n\r\n{\"target\":\"all\"}".data(using: .utf8)!
        parser.append(reqData)
        let parsed = try parser.parse()
        try expect(parsed != nil)
        try expectEqual(parsed?.method, "POST")
        try expectEqual(parsed?.path, "/capture")
        try expectEqual(parsed?.body, "{\"target\":\"all\"}".data(using: .utf8)!)
    }),
    
    TestCase("HTTPMessage codec - hostile Content-Length and headers are rejected", {
        /// True when parsing `raw` throws `invalidHeader` (the server maps
        /// any parser throw to a 400; a trap here would kill the process).
        func rejectedAsInvalidHeader(_ raw: String) -> Bool {
            var parser = HTTPParser()
            parser.append(Data(raw.utf8))
            do {
                _ = try parser.parse()
                return false
            } catch let error as HTTPParserError {
                if case .invalidHeader = error { return true }
                return false
            } catch {
                return false
            }
        }

        // Negative length used to form an inverted range and crash.
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: -1\r\n\r\n"))
        // Non-numeric lengths are not silently treated as zero.
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: abc\r\n\r\n"))
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: 12x\r\n\r\n"))
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: +5\r\n\r\n"))
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length:\r\n\r\n"))
        // Over the 1 MiB body cap, and far past Int range (no overflow).
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: 1048577\r\n\r\n"))
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: 999999999999999999999999999999\r\n\r\n"))
        // Ambiguous framing: duplicate Content-Length, chunked encoding.
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello!"))
        try expect(rejectedAsInvalidHeader("POST /capture HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"))
        // Header line without a colon.
        try expect(rejectedAsInvalidHeader("GET /health HTTP/1.1\r\nGarbageLine\r\n\r\n"))
        // Header section over the 64 KiB cap, with and without terminator.
        let padding = String(repeating: "a", count: 70_000)
        try expect(rejectedAsInvalidHeader("GET /health HTTP/1.1\r\nX-Pad: \(padding)\r\n\r\n"))
        try expect(rejectedAsInvalidHeader("GET /health HTTP/1.1\r\nX-Pad: \(padding)"))

        // Boundary values that are merely incomplete must not throw:
        // exactly at the body cap with no body yet, and a partial body.
        func parsesAsIncomplete(_ raw: String) throws -> Bool {
            var parser = HTTPParser()
            parser.append(Data(raw.utf8))
            return try parser.parse() == nil
        }
        try expect(try parsesAsIncomplete("POST /capture HTTP/1.1\r\nContent-Length: 1048576\r\n\r\n"))
        try expect(try parsesAsIncomplete("POST /capture HTTP/1.1\r\nContent-Length: 16\r\n\r\n{\"tar"))
        try expect(try parsesAsIncomplete("GET /health HTTP/1.1\r\nHost: seen\r\n"))
    }),
    
    TestCase("HTTPMessage codec - serialize response", {
        let resp = HTTPResponse(status: 200, json: ["status": "ok"])
        let data = resp.serialize()
        let str = String(data: data, encoding: .utf8)!
        try expect(str.hasPrefix("HTTP/1.1 200 OK\r\n"))
        try expect(str.contains("Content-Length: 15"))
        try expect(str.contains("Connection: close"))
        try expect(str.hasSuffix("\r\n{\"status\":\"ok\"}"))
    }),
    
    TestCase("APIRouter - happy path", {
        let coordinator = MockCoordinator()
        let sessions = MockSessionManager()
        let capturer = APIMockCapturer()
        let router = APIRouter(coordinator: coordinator, sessions: sessions, capturer: capturer, configurationProvider: { CaptureConfiguration() })
        
        let req = HTTPRequest(method: "GET", path: "/health")
        let res = await router.handle(req)
        try expectEqual(res.status, 200)
    }),
    
    TestCase("APIRouter - error mapping", {
        let coordinator = MockCoordinator()
        await coordinator.setNextError(SeenError.permissionRequired("screen recording"))
        let sessions = MockSessionManager()
        let capturer = APIMockCapturer()
        let router = APIRouter(coordinator: coordinator, sessions: sessions, capturer: capturer, configurationProvider: { CaptureConfiguration() })
        
        let captureReq = HTTPRequest(method: "POST", path: "/capture", body: "{}".data(using: .utf8)!)
        let captureRes = await router.handle(captureReq)
        try expectEqual(captureRes.status, 403)
        
        let stopReq = HTTPRequest(method: "DELETE", path: "/sessions/\(UUID().uuidString)")
        let stopRes = await router.handle(stopReq)
        try expectEqual(stopRes.status, 404)
        
        let badReq = HTTPRequest(method: "POST", path: "/capture", body: "{invalid}".data(using: .utf8)!)
        let badRes = await router.handle(badReq)
        try expectEqual(badRes.status, 400)
    }),
    
    TestCase("SessionManager - capture loop and caps", {
        actor EventStore {
            var events: [CaptureEvent] = []
            func add(_ event: CaptureEvent) { events.append(event) }
            func get() -> [CaptureEvent] { return events }
        }
        let store = EventStore()
        
        let coordinator = MockCoordinator()
        let sessions = SessionManager(coordinator: coordinator, eventSink: { e in Task { await store.add(e) } }, sleep: { _ in })
        
        let req = SessionRequest(interval: 5, duration: 15) // ~4 captures
        let info = try await sessions.start(req)
        try expectEqual(info.request.interval, 5)
        
        try await Task.sleep(nanoseconds: 100_000_000) // allow loop to finish
        
        let active = await sessions.activeSessions()
        try expectEqual(active.count, 0)
        
        let events = await store.get()
        var completed = 0
        for event in events {
            if case .captureCompleted = event { completed += 1 }
        }
        try expect(completed > 0)
    }),
    
    TestCase("SessionManager - expired sessions don't count against the cap", {
        let coordinator = MockCoordinator()
        let sessions = SessionManager(coordinator: coordinator, eventSink: { _ in })
        
        _ = try await sessions.start(SessionRequest(interval: 5, duration: 0.05))
        _ = try await sessions.start(SessionRequest(interval: 5, duration: 0.05))
        try await Task.sleep(nanoseconds: 200_000_000) // both durations elapsed
        
        // The cap is 2; a third start must succeed because the expired pair
        // has ended or is reaped, rather than counted.
        let info = try await sessions.start(SessionRequest(interval: 5, duration: 0.05))
        try expect(info.id.uuidString.count > 0)
    }),
    
    TestCase("SessionManager - a session ends at its duration, not at the next interval", {
        let sessions = SessionManager(coordinator: MockCoordinator(), eventSink: { _ in })
        _ = try await sessions.start(SessionRequest(interval: 1800, duration: 0.05))
        // Poll: well under the interval, generous for a loaded CI machine.
        for _ in 0..<50 {
            if await sessions.activeSessions().isEmpty { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ExpectationFailure(message: "session outlived its duration", file: #filePath, line: #line)
    }),

    TestCase("SessionManager - suspend rejects and ends sessions, resume accepts again", {
        actor EventStore {
            var events: [CaptureEvent] = []
            func add(_ event: CaptureEvent) { events.append(event) }
            func hasSessionEnded(id: UUID) -> Bool {
                events.contains { event in
                    if case .sessionEnded(let endedID) = event { return endedID == id }
                    return false
                }
            }
        }
        let store = EventStore()
        
        // Default sleep: the session stays active (sleeping between
        // captures) until suspended.
        let sessions = SessionManager(coordinator: MockCoordinator(), eventSink: { e in Task { await store.add(e) } })
        let info = try await sessions.start(SessionRequest(interval: 5, duration: 60))
        
        await sessions.suspend()
        
        let activeAfterSuspend = await sessions.activeSessions()
        try expectEqual(activeAfterSuspend.count, 0)
        
        // sessionEnded is emitted for the cancelled session.
        var ended = false
        for _ in 0..<50 {
            if await store.hasSessionEnded(id: info.id) { ended = true; break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try expect(ended, "suspend() should emit sessionEnded for active sessions")
        
        // Starts are refused while suspended, with the Screen-is-off error.
        let error = try await expectThrows { _ = try await sessions.start(SessionRequest(interval: 5, duration: 60)) }
        try expectEqual(error as? SeenError, SeenError.captureFailed("Screen is off"))
        
        // Resume accepts starts again.
        await sessions.resume()
        let resumed = try await sessions.start(SessionRequest(interval: 5, duration: 60))
        let activeAfterResume = await sessions.activeSessions()
        try expect(activeAfterResume.contains { $0.id == resumed.id })
        await sessions.suspend()
    }),
    
    TestCase("SessionManager - suspended session begins no further captures", {
        let coordinator = CountingCoordinator()
        // A sleep that swallows cancellation and returns normally: the loop
        // can only stop at its own Task.isCancelled checks, so this proves
        // a cancelled session does not begin another capture.
        let sessions = SessionManager(
            coordinator: coordinator,
            eventSink: { _ in },
            sleep: { _ in
                do {
                    try await Task.sleep(nanoseconds: 20_000_000)
                } catch {
                    // Swallow cancellation on purpose (see above).
                }
            }
        )
        _ = try await sessions.start(SessionRequest(interval: 5, duration: 30))
        
        // Let a few captures happen, then suspend.
        try await Task.sleep(nanoseconds: 150_000_000)
        await sessions.suspend()
        
        // Allow any capture already in flight at suspend time to land,
        // then the count must be stable: no new capture may begin.
        try await Task.sleep(nanoseconds: 100_000_000)
        let settled = await coordinator.count()
        try expect(settled > 0, "precondition: captures ran before suspend")
        try await Task.sleep(nanoseconds: 250_000_000)
        try expectEqual(await coordinator.count(), settled)
    }),
    
    TestCase("UDSHTTPServer - end to end", {
        let coordinator = MockCoordinator()
        let sessions = MockSessionManager()
        let capturer = APIMockCapturer()
        let router = APIRouter(coordinator: coordinator, sessions: sessions, capturer: capturer, configurationProvider: { CaptureConfiguration() })
        let server = UDSHTTPServer(router: router)
        
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let socketPath = tempDir.appendingPathComponent("seen.sock").path
        
        try await server.start(socketPath: socketPath)
        
        let client = UDSAPIClient(socketPath: socketPath)
        let health = try await client.health()
        try expect(health.contains("status"))
        
        let req = CaptureRequest()
        let res = try await client.capture(req)
        try expect(res.items.isEmpty)
        
        // The socket must be owner-only while the server is live.
        let attrs = try FileManager.default.attributesOfItem(atPath: socketPath)
        let posix = attrs[.posixPermissions] as? NSNumber
        try expectEqual(posix?.int16Value, 0o600)
        
        await server.stop()
        
        // Stopping must not leave a stale socket endpoint behind.
        try expect(
            !FileManager.default.fileExists(atPath: socketPath),
            "socket file should be removed on stop"
        )
    }),
    
    TestCase("MCPHandler - initialize and tools/list", {
        let client = MockAPIClient()
        let handler = MCPHandler(client: client)
        
        let initReq = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}".data(using: .utf8)!
        let initResData = await handler.handle(initReq)
        let initRes = String(data: initResData!, encoding: .utf8)!
        try expect(initRes.contains("2025-06-18"))
        
        let listReq = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}".data(using: .utf8)!
        let listResData = await handler.handle(listReq)
        let listRes = String(data: listResData!, encoding: .utf8)!
        try expect(listRes.contains("capture_screen"))
        try expect(listRes.contains("start_watch"))
    }),
    
    TestCase("MCPHandler - initialize echoes a supported protocol version", {
        let handler = MCPHandler(client: MockAPIClient())
        // The client asked for an older spec revision we do support; the MCP
        // spec requires echoing it back rather than answering with our latest.
        for version in MCPHandler.supportedProtocolVersions {
            let req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"\(version)\"}}".data(using: .utf8)!
            let res = String(data: await handler.handle(req)!, encoding: .utf8)!
            try expect(res.contains("\"protocolVersion\":\"\(version)\""))
        }
    }),

    TestCase("MCPHandler - initialize falls back to latest for unknown or missing version", {
        let handler = MCPHandler(client: MockAPIClient())
        let latest = MCPHandler.latestProtocolVersion

        let unknown = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}".data(using: .utf8)!
        let unknownRes = String(data: await handler.handle(unknown)!, encoding: .utf8)!
        try expect(unknownRes.contains("\"protocolVersion\":\"\(latest)\""))

        // No params at all — the shape the CLI's own smoke test sends.
        let missing = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}".data(using: .utf8)!
        let missingRes = String(data: await handler.handle(missing)!, encoding: .utf8)!
        try expect(missingRes.contains("\"protocolVersion\":\"\(latest)\""))

        try expectEqual(MCPHandler.negotiateProtocolVersion(requested: nil), latest)
        try expectEqual(MCPHandler.negotiateProtocolVersion(requested: "2024-11-05"), "2024-11-05")
    }),

    TestCase("MCPHandler - capture_screen", {
        let client = MockAPIClient()
        let handler = MCPHandler(client: client)
        
        let data = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try data.write(to: URL(fileURLWithPath: "/tmp/mock.jpg"))
        
        let callReq = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"capture_screen\",\"arguments\":{}}}".data(using: .utf8)!
        let callResData = await handler.handle(callReq)
        let callRes = String(data: callResData!, encoding: .utf8)!
        try expect(callRes.contains("image\\/jpeg"))
        try expect(callRes.contains("mock text"))
    })
]
