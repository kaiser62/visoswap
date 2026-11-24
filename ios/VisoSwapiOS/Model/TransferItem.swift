import Foundation

/// One tracked transfer: a transcode, an upload or a download, with progress.
struct TransferItem: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case compress = "Compressing", upload = "Uploading", download = "Downloading" }
    enum State: Equatable, Sendable {
        case running
        case done
        case failed(String)
        case cancelled
    }

    let id: UUID
    var kind: Kind
    var title: String
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var fraction: Double?
    var state: State = .running
    /// Set when the system asked the app to stop in the background while this transfer ran.
    var interrupted = false
    var startedAt: Date = .now

    var isRunning: Bool { state == .running }
}
