import Foundation

/// Reconnecting WebSocket for /ws/projects/{id}. Port of frontend/src/lib/ws.ts:
/// exponential backoff 500ms..8s, `onOpen` fires on every (re)connect so the
/// caller can refetch the frame index, unknown events are discarded.
public final class ProjectSocket: @unchecked Sendable {
    private let url: URL
    private let session: URLSession
    private let onEvent: @Sendable (SocketEvent) -> Void
    private let onOpen: @Sendable () -> Void
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var stopped = false
    private var attempt = 0

    public init(url: URL, session: URLSession = .shared,
                onOpen: @escaping @Sendable () -> Void,
                onEvent: @escaping @Sendable (SocketEvent) -> Void) {
        self.url = url
        self.session = session
        self.onOpen = onOpen
        self.onEvent = onEvent
    }

    public func start() { connect() }

    public func stop() {
        lock.lock(); stopped = true; let t = task; task = nil; lock.unlock()
        t?.cancel(with: .goingAway, reason: nil)
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func connect() {
        guard !isStopped else { return }
        let t = session.webSocketTask(with: url)
        lock.lock(); task = t; lock.unlock()
        t.resume()
        onOpen()
        receive(t)
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self, !self.isStopped else { return }
            switch result {
            case .success(let message):
                self.attempt = 0
                var text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: break
                }
                if let text, let ev = SocketEvent.parse(text), ev != .ping { self.onEvent(ev) }
                self.receive(t)
            case .failure:
                self.scheduleReconnect()
            }
        }
    }

    private func scheduleReconnect() {
        guard !isStopped else { return }
        let delay = min(0.5 * pow(2, Double(attempt)), 8.0)
        attempt += 1
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }
}
