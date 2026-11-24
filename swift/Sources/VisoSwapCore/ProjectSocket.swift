import Foundation

/// Reconnecting WebSocket for /ws/projects/{id}. Port of frontend/src/lib/ws.ts:
/// exponential backoff 500ms..8s, `onOpen` fires on every (re)connect so the
/// caller can refetch the frame index, unknown events are discarded.
///
/// Additions over the web version:
/// - The handshake is a `URLRequest`, so the access-key header rides along.
/// - "Open" means the first message of a connection arrived (the backend sends `hello` right after
///   accepting). `onOpen` and `.connected` fire then, not when the task is merely resumed.
/// - Liveness: the backend pings every 20 s; with no message for `livenessTimeout` (45 s) the
///   connection is dropped and re-established.
/// - A handshake rejected with 401/403 stops reconnecting and reports `.rejected`. The status is
///   ambiguous (wrong key, or the backend closes before accept for an unknown project), so the
///   caller classifies it with one `GET /api/projects/{id}`.
public final class ProjectSocket: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case connecting
        case connected
        /// Lost the connection; a reconnect is scheduled.
        case disconnected
        /// Handshake refused with this HTTP status; the socket stopped and will not retry.
        case rejected(status: Int)
    }

    /// What to do after a failed connection. Pure so it can be tested without a network.
    public enum Decision: Equatable, Sendable {
        case reconnect(after: TimeInterval)
        case stop(status: Int)
    }

    public static let livenessTimeout: TimeInterval = 45

    /// Handshake statuses that mean "do not retry blindly".
    public static func decision(failureStatus: Int?, attempt: Int) -> Decision {
        if let s = failureStatus, s == 401 || s == 403 { return .stop(status: s) }
        return .reconnect(after: backoff(attempt: attempt))
    }

    /// 0.5 s doubling to a cap of 8 s.
    public static func backoff(attempt: Int) -> TimeInterval { min(0.5 * pow(2, Double(max(attempt, 0))), 8.0) }

    private let request: URLRequest
    private let session: URLSession
    private let livenessTimeout: TimeInterval
    private let onEvent: @Sendable (SocketEvent) -> Void
    private let onOpen: @Sendable () -> Void
    private let onState: (@Sendable (State) -> Void)?

    private let lock = NSLock()
    // All below guarded by `lock`.
    private var task: URLSessionWebSocketTask?
    private var stopped = false
    private var attempt = 0
    private var generation = 0          // bumped per connection; stale callbacks compare and bail
    private var opened = false
    private var watchdog: DispatchWorkItem?

    public init(request: URLRequest, session: URLSession = .shared,
                livenessTimeout: TimeInterval = ProjectSocket.livenessTimeout,
                onOpen: @escaping @Sendable () -> Void,
                onEvent: @escaping @Sendable (SocketEvent) -> Void,
                onState: (@Sendable (State) -> Void)? = nil) {
        self.request = request
        self.session = session
        self.livenessTimeout = livenessTimeout
        self.onOpen = onOpen
        self.onEvent = onEvent
        self.onState = onState
    }

    /// Convenience for callers without a keyed request.
    public convenience init(url: URL, session: URLSession = .shared,
                            onOpen: @escaping @Sendable () -> Void,
                            onEvent: @escaping @Sendable (SocketEvent) -> Void) {
        self.init(request: URLRequest(url: url), session: session, onOpen: onOpen, onEvent: onEvent)
    }

    public func start() { connect() }

    public func stop() {
        lock.lock()
        stopped = true
        generation += 1
        let t = task; task = nil
        watchdog?.cancel(); watchdog = nil
        lock.unlock()
        t?.cancel(with: .goingAway, reason: nil)
    }

    // MARK: connection lifecycle

    private func connect() {
        lock.lock()
        if stopped { lock.unlock(); return }
        generation += 1
        let gen = generation
        let t = session.webSocketTask(with: request)
        task = t
        opened = false
        lock.unlock()
        onState?(.connecting)
        t.resume()
        armWatchdog(gen)
        receive(t, gen)
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !stopped && gen == generation
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            guard let self, self.isCurrent(gen) else { return }
            switch result {
            case .success(let message):
                self.lock.lock()
                self.attempt = 0
                let firstMessage = !self.opened
                self.opened = true
                self.lock.unlock()
                if firstMessage { self.onState?(.connected); self.onOpen() }
                self.armWatchdog(gen)
                var text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: break
                }
                if let text, let ev = SocketEvent.parse(text), ev != .ping { self.onEvent(ev) }
                self.receive(t, gen)
            case .failure:
                self.connectionLost(t, gen, status: (t.response as? HTTPURLResponse)?.statusCode)
            }
        }
    }

    /// (Re)start the no-message timer for this connection.
    private func armWatchdog(_ gen: Int) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrent(gen) else { return }
            self.lock.lock()
            let t = self.task
            self.lock.unlock()
            if let t { self.connectionLost(t, gen, status: nil, cancelTask: true) }
        }
        lock.lock()
        if stopped || gen != generation { lock.unlock(); return }
        watchdog?.cancel()
        watchdog = item
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + livenessTimeout, execute: item)
    }

    /// Single exit for every way a connection ends (error, handshake refusal, silence).
    private func connectionLost(_ t: URLSessionWebSocketTask, _ gen: Int, status: Int?, cancelTask: Bool = false) {
        lock.lock()
        guard !stopped, gen == generation else { lock.unlock(); return }
        generation += 1               // invalidates every other callback of this connection
        task = nil
        watchdog?.cancel(); watchdog = nil
        let decision = Self.decision(failureStatus: status, attempt: attempt)
        switch decision {
        case .stop: stopped = true
        case .reconnect: attempt += 1
        }
        lock.unlock()
        if cancelTask { t.cancel(with: .goingAway, reason: nil) }
        switch decision {
        case .stop(let s):
            onState?(.rejected(status: s))
        case .reconnect(let delay):
            onState?(.disconnected)
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
        }
    }
}
