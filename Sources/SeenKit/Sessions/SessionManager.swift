import Foundation

public actor SessionManager: SessionManaging {
    private var sessions: [UUID: SessionState] = [:]
    /// Set by `suspend()` while Screen is off: `start()` is refused and
    /// the capture loops of removed sessions must not begin another
    /// capture. New managers accept starts (`false` by default).
    private var isSuspended = false
    
    private struct SessionState {
        var info: SessionInfo
        var task: Task<Void, Never>?
    }
    
    public let coordinator: any CaptureCoordinating
    public let eventSink: @Sendable (CaptureEvent) -> Void
    public let sleepFn: @Sendable (TimeInterval) async throws -> Void
    
    public init(
        coordinator: any CaptureCoordinating,
        eventSink: @escaping @Sendable (CaptureEvent) -> Void = { _ in },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.coordinator = coordinator
        self.eventSink = eventSink
        self.sleepFn = sleep
    }
    
    public func start(_ request: SessionRequest) async throws -> SessionInfo {
        guard !isSuspended else {
            throw SeenError.captureFailed("Screen is off")
        }
        try SessionLimits.validate(request)
        
        let now = Date()
        
        // Reap sessions whose duration has already elapsed: a capture still
        // running past the end must not count against the concurrency cap.
        for (id, state) in sessions where state.info.endsAt <= now {
            state.task?.cancel()
            removeSession(id: id)
        }
        
        if sessions.count >= SessionLimits.maxConcurrentSessions {
            throw SeenError.sessionLimitExceeded("Maximum concurrent sessions (\(SessionLimits.maxConcurrentSessions)) reached")
        }
        
        let id = UUID()
        let info = SessionInfo(
            id: id,
            request: request,
            startedAt: now,
            endsAt: now.addingTimeInterval(request.duration),
            captureCount: 0
        )
        
        var state = SessionState(info: info)
        let task = Task<Void, Never> { [weak self] in
            await self?.runSession(id: id, request: request, endsAt: info.endsAt)
        }
        state.task = task
        sessions[id] = state
        
        eventSink(.sessionStarted(info))
        return info
    }
    
    public func stop(id: UUID) async throws {
        guard let state = sessions[id] else {
            throw SeenError.sessionNotFound(id)
        }
        state.task?.cancel()
        removeSession(id: id)
    }
    
    public func activeSessions() -> [SessionInfo] {
        return sessions.values.map { $0.info }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Refuses new sessions and cancels every active one (emitting
    /// `sessionEnded` for each), for use while Screen is off. Deliberately
    /// not part of `SessionManaging`: only `ScreenController` toggles this,
    /// on the concrete type. Pairs with `resume()`.
    public func suspend() {
        isSuspended = true
        let snapshot = sessions
        for state in snapshot.values {
            state.task?.cancel()
        }
        for id in snapshot.keys {
            removeSession(id: id)
        }
    }

    /// Accepts starts again after `suspend()`.
    public func resume() {
        isSuspended = false
    }
    
    private func runSession(id: UUID, request: SessionRequest, endsAt: Date) async {
        var failures = 0
        
        while !Task.isCancelled {
            // Check if duration elapsed
            if Date() >= endsAt {
                break
            }
            
            // Check cap
            guard let currentState = sessions[id] else { break }
            if currentState.info.captureCount >= SessionLimits.maxCapturesPerSession {
                break
            }

            // Last check before captures begin: a session cancelled while
            // its (possibly non-throwing) sleep ran must not start another.
            guard !Task.isCancelled else { break }
            
            do {
                let result = try await coordinator.perform(request.capture)
                failures = 0
                
                // Update count and emit completion event
                if var state = sessions[id] {
                    state.info.captureCount += 1
                    sessions[id] = state
                    eventSink(.captureCompleted(result))
                }
            } catch {
                // A failure that only surfaces because this session was
                // cancelled (suspend/stop) is not a capture failure to
                // report against a session that no longer exists.
                if Task.isCancelled { break }
                failures += 1
                eventSink(.captureFailed(error.localizedDescription))
                if failures >= 3 {
                    break
                }
            }
            
            // Never sleep past the end: the session would stay listed as
            // active, and the menu would keep saying an agent is capturing.
            let remaining = endsAt.timeIntervalSinceNow
            guard remaining > 0 else { break }
            do {
                try await sleepFn(min(request.interval, remaining))
            } catch {
                break // Cancelled
            }
            if request.interval >= remaining { break }
        }
        
        removeSession(id: id)
    }
    
    private func removeSession(id: UUID) {
        if sessions.removeValue(forKey: id) != nil {
            eventSink(.sessionEnded(id: id))
        }
    }
}
