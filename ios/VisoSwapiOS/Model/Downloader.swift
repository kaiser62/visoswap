import Foundation
import VisoSwapCore

/// Foreground file download with progress and resume data (docs/ios-app-plan.md 5.4).
/// The server supports Range, so a failed download can be continued from `resumeData`.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// A failed download, carrying what is needed to continue it later.
    struct Failure: Error, Sendable {
        let underlying: APIError
        let resumeData: Data?
    }

    private struct Pending {
        var continuation: CheckedContinuation<URL, Error>
        var destination: URL
        var progress: TransferProgress?
        var moveError: Error?
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// Download `request` (or continue from `resumeData`) and move the result to `destination`.
    /// `expectedBytes` is used for progress when the server sends no Content-Length.
    func download(_ request: URLRequest, to destination: URL, resumeData: Data?,
                  expectedBytes: Int64 = 0, progress: TransferProgress?) async throws -> URL {
        let task: URLSessionDownloadTask
        if let resumeData { task = session.downloadTask(withResumeData: resumeData) } else { task = session.downloadTask(with: request) }
        var wrapped: TransferProgress?
        if let progress {
            wrapped = { done, total in progress(done, total > 0 ? total : expectedBytes) }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
                lock.withLock { pending[task.taskIdentifier] = Pending(continuation: c, destination: destination, progress: wrapped) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress = lock.withLock { pending[downloadTask.taskIdentifier]?.progress }
        progress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    /// The temporary file is deleted when this returns, so move it right here.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let destination = lock.withLock { pending[downloadTask.taskIdentifier]?.destination }
        guard let destination else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = (try? Data(contentsOf: location)) ?? Data()
            let error = APIError.http(status: http.statusCode, data: body, headers: http.allHeaderFields)
            lock.withLock { pending[downloadTask.taskIdentifier]?.moveError = Failure(underlying: error, resumeData: nil) }
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: location, to: destination)
        } catch {
            lock.withLock { pending[downloadTask.taskIdentifier]?.moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let moveError = entry.moveError { entry.continuation.resume(throwing: moveError); return }
        if let error {
            let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            if (error as? URLError)?.code == .cancelled && resume == nil {
                entry.continuation.resume(throwing: CancellationError())
            } else {
                entry.continuation.resume(throwing: Failure(underlying: APIError.wrap(error), resumeData: resume))
            }
            return
        }
        entry.continuation.resume(returning: entry.destination)
    }
}

extension APIError {
    /// Classify a non-2xx answer to a download. Core's classifier is internal, so mirror the cases that matter.
    static func http(status: Int, data: Data, headers: [AnyHashable: Any]) -> APIError {
        let viaCloudflare = headers.keys.contains { "\($0)".lowercased() == "cf-ray" }
        let isJSON = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) != nil
        switch status {
        case 401: return APIError(status: status, message: "Wrong or missing access key", kind: .unauthorized)
        case 524: return APIError(status: status, message: "The tunnel timed out", kind: .timeout)
        case 530: return APIError(status: status, message: "Backend offline (HTTP 530)", kind: .offline(cloudflare: true))
        case 500...: if viaCloudflare && !isJSON { return APIError(status: status, message: "Backend offline (HTTP \(status))", kind: .offline(cloudflare: true)) }
        default: break
        }
        return APIError(status: status, message: HTTPURLResponse.localizedString(forStatusCode: status))
    }
}
