import Foundation
import Network
#if os(macOS)
import Darwin
#endif

/// Failures from binding the Unix socket that are not listener errors.
public enum UDSHTTPServerError: Error, Equatable, Sendable {
    /// Something is already accepting connections at the socket path.
    case socketAlreadyInUse(path: String)
    /// The socket path does not fit in `sockaddr_un.sun_path`.
    case socketPathTooLong(path: String)
}

extension UDSHTTPServerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .socketAlreadyInUse(let path):
            return "Socket \(path) is already in use by a listening server."
        case .socketPathTooLong(let path):
            return "Socket path is too long for a Unix socket: \(path)"
        }
    }
}

public actor UDSHTTPServer {
    private var listener: NWListener?
    private var socketPath: String = SeenPaths.socketPath
    /// True only once this instance has created its listener, so `stop()`
    /// unlinks the socket file only when this instance put it there.
    private var ownsSocketFile = false
    private let router: APIRouter

    public init(router: APIRouter) {
        self.router = router
    }

    public func start(socketPath: String = SeenPaths.socketPath) async throws {
        stop()
        self.socketPath = socketPath
        try Self.validateSocketPath(socketPath)

        let url = URL(fileURLWithPath: socketPath)
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        }

        if FileManager.default.fileExists(atPath: socketPath) {
            // A live listener there owns the socket (e.g. standalone Seen):
            // refuse rather than unlinking its endpoint. A stale file that
            // accepts no connections is safe to replace.
            if try Self.isAcceptingConnections(atPath: socketPath) {
                throw UDSHTTPServerError.socketAlreadyInUse(path: socketPath)
            }
            Self.removeSocket(socketPath)
        }

        let endpoint = NWEndpoint.unix(path: socketPath)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = endpoint

        let nwListener = try NWListener(using: parameters)
        self.listener = nwListener
        ownsSocketFile = true

        nwListener.newConnectionHandler = { [weak self] (connection: NWConnection) in
            guard let self = self else { return }
            Task {
                await self.handleConnection(connection)
            }
        }

        final class StartState: @unchecked Sendable {
            var continuation: CheckedContinuation<Void, Error>?
            let lock = NSLock()

            init(_ continuation: CheckedContinuation<Void, Error>) {
                self.continuation = continuation
            }

            func resume() {
                lock.lock()
                let c = continuation
                continuation = nil
                lock.unlock()
                c?.resume()
            }

            func resume(throwing error: Error) {
                lock.lock()
                let c = continuation
                continuation = nil
                lock.unlock()
                c?.resume(throwing: error)
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let stateHelper = StartState(continuation)
            nwListener.stateUpdateHandler = { (state: NWListener.State) in
                switch state {
                case .ready:
                    // Try setting chmod 0600 on the socket
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: socketPath)
                    stateHelper.resume()
                case .failed(let error):
                    print("Heard Screen server failed with error: \(error)")
                    // Only clear the file if nothing is accepting there now;
                    // a failed bind must not unlink a live server's socket.
                    let accepting = (try? Self.isAcceptingConnections(atPath: socketPath)) ?? false
                    if !accepting {
                        Self.removeSocket(socketPath)
                    }
                    stateHelper.resume(throwing: error)
                default:
                    break
                }
            }

            nwListener.start(queue: DispatchQueue(label: "seen.server"))
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        if ownsSocketFile {
            Self.removeSocket(socketPath)
            ownsSocketFile = false
        }
    }

    // MARK: - Socket file probing

    /// Bytes available for the path in `sockaddr_un.sun_path` (104 on macOS:
    /// the struct is `sin_len`, `sin_family`, then the fixed-size path).
    private static let sunPathCapacity = MemoryLayout<sockaddr_un>.size -
        MemoryLayout<sa_family_t>.size -
        MemoryLayout<UInt8>.size

    private static func validateSocketPath(_ path: String) throws {
        guard path.utf8.count < sunPathCapacity else {
            throw UDSHTTPServerError.socketPathTooLong(path: path)
        }
    }

    /// True when a plain `connect()` to the Unix socket succeeds, i.e.
    /// something is listening there. Stale files and regular files refuse.
    private static func isAcceptingConnections(atPath path: String) throws -> Bool {
        try validateSocketPath(path)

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
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }

        // `connect` takes a `sockaddr`; a `sockaddr_un` is passed by
        // rebinding the same bytes with the `sockaddr_un` length.
        let connected = withUnsafeBytes(of: &address) { raw in
            connect(
                fd,
                raw.baseAddress!.assumingMemoryBound(to: sockaddr.self),
                socklen_t(raw.count)
            )
        }
        return connected == 0
    }

    /// Unlinks the socket file so a stopped server doesn't leave a stale
    /// endpoint behind for clients to trip over.
    private static func removeSocket(_ path: String) {
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func handleConnection(_ connection: NWConnection) async {
        connection.start(queue: DispatchQueue(label: "seen.server.conn"))

        var parser = HTTPParser()
        var isDone = false

        while !isDone {
            do {
                let (data, _, isComplete, error) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, NWConnection.ContentContext?, Bool, NWError?), Error>) in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, context, isComplete, error in
                        continuation.resume(returning: (data, context, isComplete, error))
                    }
                }

                if error != nil {
                    isDone = true
                    break
                }

                if let data = data {
                    parser.append(data)
                    do {
                        if let request = try parser.parse() {
                            let response = await router.handle(request)
                            let responseData = response.serialize()

                            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                                connection.send(content: responseData, isComplete: true, completion: .contentProcessed { error in
                                    if let error = error {
                                        continuation.resume(throwing: error)
                                    } else {
                                        continuation.resume()
                                    }
                                })
                            }
                            isDone = true // Connection: close semantics
                        }
                    } catch {
                        // Malformed request: answer 400 and close rather than
                        // buffering garbage until the client hangs up.
                        let response = HTTPResponse(
                            status: 400,
                            json: ["error": ["code": "bad_request", "message": "Malformed HTTP request"]]
                        )
                        try? await connection.sendAndWaitForCompletion(response.serialize())
                        isDone = true
                    }
                }

                if isComplete {
                    isDone = true
                }
            } catch {
                isDone = true
            }
        }
        connection.cancel()
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
}

private extension NWConnection {
    /// Sends `data` and waits for the content to be processed.
    func sendAndWaitForCompletion(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, isComplete: true, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}
