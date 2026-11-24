import Foundation
import VisoSwapCore

/// What `StudioModel` needs from a WebSocket, so tests can drive events without a network.
protocol ProjectSocketing: AnyObject, Sendable {
    func start()
    func stop()
}

extension ProjectSocket: ProjectSocketing {}

/// Callbacks a socket delivers; all may fire on any thread.
struct SocketHandlers: Sendable {
    var onOpen: @Sendable () -> Void
    var onEvent: @Sendable (SocketEvent) -> Void
    var onState: @Sendable (ProjectSocket.State) -> Void
}

typealias SocketFactory = @MainActor @Sendable (_ request: URLRequest, _ handlers: SocketHandlers) -> any ProjectSocketing

enum SocketFactories {
    static let live: SocketFactory = { request, handlers in
        ProjectSocket(request: request, onOpen: handlers.onOpen, onEvent: handlers.onEvent, onState: handlers.onState)
    }
}
