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

/// Identity of the socket file a `UDSHTTPServer` listener created, used
/// to unlink only our own file — never a successor's bound at the same
/// path (e.g. standalone Seen's) after ours was replaced.
private struct SocketFileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
}

/// Lock-protected owner record for the socket file, shared between the
/// actor's start/stop code and the synchronous termination path, which
/// cannot await actor-isolated state while the process is exiting.
private final class SocketFileBox: @unchecked Sendable {
    private let lock = NSLock()
    private var path: String
    private var identity: SocketFileIdentity?

    init(path: String) {
        self.path = path
    }

    func setPath(_ newPath: String) {
        lock.lock()
        defer { lock.unlock() }
        path = newPath
        identity = nil
    }

    func setIdentity(_ newIdentity: SocketFileIdentity?) {
        lock.lock()
        defer { lock.unlock() }
        identity = newIdentity
    }

    /// Records the identity of whatever file is currently at the recorded
    /// path (nil when there is none). Called from the listener's `.ready`
    /// handler, which runs off the actor.
    func recordCurrentIdentity() {
        var fileStat = stat()
        let current = lstat(path, &fileStat) == 0
            ? SocketFileIdentity(device: fileStat.st_dev, inode: fileStat.st_ino)
            : nil
        setIdentity(current)
    }

    /// Unlinks the recorded file only if the file at the recorded path is
    /// still the one whose device/inode were recorded. The recorded
    /// identity is consumed either way, so a second call is a no-op.
    func unlinkIfOwned() {
        lock.lock()
        defer { lock.unlock() }
        guard let identity else { return }
        self.identity = nil
        var fileStat = stat()
        guard lstat(path, &fileStat) == 0,
              fileStat.st_dev == identity.device,
              fileStat.st_ino == identity.inode else { return }
        _ = unlink(path)
    }
}

public actor UDSHTTPServer {
    private var listener: NWListener?
    private var socketPath: String = SeenPaths.socketPath
    private let socketFileBox: SocketFileBox
    /// Connections accepted from `nwListener` and not yet finished, so
    /// `stop()` can drop them instead of letting them route requests
    /// after the server was stopped.
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    /// False from `stop()` until a listener is created in `start()`;
    /// gates both connection registration and routing parsed requests.
    private var acceptingConnections = false
    private let router: APIRouter

    public init(router: APIRouter) {
        self.router = router
        self.socketFileBox = SocketFileBox(path: SeenPaths.socketPath)
    }

    /// Synchronous best-effort socket cleanup for process termination:
    /// unlinks the socket file only if its recorded device/inode still
    /// match, so a successor's socket at the same path is left alone.
    /// Does not touch the listener, which dies with the process anyway.
    public nonisolated func stopForTermination() {
        socketFileBox.unlinkIfOwned()
    }

    public func start(socketPath: String = SeenPaths.socketPath) async throws {
        stop()
        self.socketPath = socketPath
        socketFileBox.setPath(socketPath)
        try Self.validateSocketPath(socketPath)

        let url = URL(fileURLWithPath: socketPath)
        let directory = url.deletingLastPathComponent()
        try Self.ensureSocketDirectory(directory, socketPath: socketPath)

        var socketStat = stat()
        if lstat(socketPath, &socketStat) == 0 {
            // `lstat` (not `fileExists`, which follows symlinks and misses
            // dangling links): a directory at the socket path is never
            // removed — `unlink` refuses directories, unlike removeItem.
            if (socketStat.st_mode & S_IFMT) == S_IFDIR {
                throw Self.posixError(EISDIR, "Socket path is a directory: \(socketPath)")
            }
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
        acceptingConnections = true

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

        let socketFileBox = self.socketFileBox
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let stateHelper = StartState(continuation)
                nwListener.stateUpdateHandler = { (state: NWListener.State) in
                    switch state {
                    case .ready:
                        // chmod 0600 and record the file identity on this
                        // queue: both must hold before start() proceeds.
                        // A chmod failure is a startup error, not a server
                        // quietly running with a world-connectable socket.
                        do {
                            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: socketPath)
                            socketFileBox.recordCurrentIdentity()
                            stateHelper.resume()
                        } catch {
                            socketFileBox.recordCurrentIdentity()
                            stateHelper.resume(throwing: error)
                        }
                    case .failed(let error):
                        print("Heard Screen server failed with error: \(error)")
                        // No unlink here: this handler runs on a dispatch queue
                        // and cannot participate in actor state, and a listener
                        // that never reached `.ready` recorded no identity.
                        // Identity-checked cleanup happens on the actor in
                        // stop()/the catch below; a stale file left by a failed
                        // bind is replaced by the next start()'s probe.
                        stateHelper.resume(throwing: error)
                    case .cancelled:
                        // stop() re-enters the actor while start() is suspended
                        // here and cancels the listener. Without resuming, the
                        // continuation (and start()) would hang forever.
                        stateHelper.resume(throwing: CancellationError())
                    default:
                        break
                    }
                }

                nwListener.start(queue: DispatchQueue(label: "seen.server"))
            }
        } catch {
            if listener === nwListener {
                listener = nil
            }
            acceptingConnections = false
            nwListener.cancel()
            // Removes the socket only when `.ready` recorded its identity
            // (e.g. chmod failed after bind); never-ready listeners
            // recorded none and leave any stale file for the next probe.
            socketFileBox.unlinkIfOwned()
            throw error
        }

        // `.ready` resumes the continuation before this actor-isolated code
        // runs again, so stop() may have interleaved and cleared `listener`.
        // Cleanup below uses only the identity the `.ready` handler recorded
        // for the file this listener created — re-stat'ing here could claim
        // a successor's replacement file if ours was swapped in the window.
        guard listener === nwListener else {
            acceptingConnections = false
            nwListener.cancel()
            socketFileBox.unlinkIfOwned()
            throw CancellationError()
        }
    }

    public func stop() {
        acceptingConnections = false
        listener?.cancel()
        listener = nil
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
        removeSocketFileIfOwned()
    }

    /// Unlinks the socket file only if it is still the file this instance
    /// created at `.ready`. If another process (e.g. standalone Seen)
    /// replaced it at the same path, its file is left alone.
    private func removeSocketFileIfOwned() {
        socketFileBox.unlinkIfOwned()
    }

    // MARK: - Socket directory & file probing

    private static func posixError(_ code: Int32, _ description: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    /// True when `directoryPath` is the default Seen support directory and
    /// the socket there was not chosen through `SEEN_SOCKET`. Only that
    /// directory is ever tightened when it already exists; a directory
    /// chosen through the environment may be shared on purpose.
    private static func isDefaultSupportDirectory(_ directoryPath: String, socketPath: String) -> Bool {
        guard directoryPath == SeenPaths.applicationSupportDirectory.path else { return false }
        if let override = ProcessInfo.processInfo.environment["SEEN_SOCKET"],
           !override.isEmpty, override == socketPath {
            return false
        }
        return true
    }

    /// Creates a missing socket directory owner-only (0700). An existing
    /// default Seen support directory is tightened to 0700 as well;
    /// existing directories chosen through `SEEN_SOCKET` are left alone.
    private static func ensureSocketDirectory(_ directory: URL, socketPath: String) throws {
        var directoryStat = stat()
        if lstat(directory.path, &directoryStat) == 0 {
            guard (directoryStat.st_mode & S_IFMT) == S_IFDIR else {
                throw posixError(ENOTDIR, "Socket directory is not a directory: \(directory.path)")
            }
            if isDefaultSupportDirectory(directory.path, socketPath: socketPath) {
                guard directoryStat.st_uid == getuid() else {
                    throw posixError(EPERM, "Socket directory is not owned by the current user: \(directory.path)")
                }
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: directory.path
                )
            }
            return
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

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
    /// endpoint behind for clients to trip over. `unlink` removes the
    /// named entry itself (a symlink, not its target) and refuses
    /// directories, unlike `removeItem`, which would delete recursively.
    private static func removeSocket(_ path: String) {
        _ = unlink(path)
    }

    private func handleConnection(_ connection: NWConnection) async {
        guard acceptingConnections else {
            connection.cancel()
            return
        }
        activeConnections[ObjectIdentifier(connection)] = connection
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
                            // stop() may have run while this request was
                            // being received: never route a request that
                            // had not reached the router before the stop.
                            // Checked per connection, so a quick restart
                            // does not readmit one that stop() dropped.
                            guard activeConnections[ObjectIdentifier(connection)] != nil else {
                                isDone = true
                                break
                            }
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
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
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
