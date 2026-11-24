import Foundation

/// Progress callback for uploads: bytes sent so far, total bytes expected.
public typealias TransferProgress = @Sendable (_ sent: Int64, _ total: Int64) -> Void

/// multipart/form-data body writer. The body goes to a temp file, never memory:
/// source videos can be many GB.
public enum Multipart {
    public static func newBoundary() -> String { "visoswap-\(UUID().uuidString)" }

    public static func contentType(boundary: String) -> String { "multipart/form-data; boundary=\(boundary)" }

    static func preamble(boundary: String, field: String, filename: String, mimeType: String) -> Data {
        Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(sanitize(field))\"; filename=\"\(sanitize(filename))\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
    }

    static func epilogue(boundary: String) -> Data { Data("\r\n--\(boundary)--\r\n".utf8) }

    /// Remove characters that would break out of the quoted header value.
    static func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    /// Write the full multipart body for one file field to `destination` (created or truncated).
    /// Returns the body size in bytes.
    @discardableResult
    public static func writeBody(to destination: URL, boundary: String, field: String = "file",
                                 fileURL: URL, filename: String? = nil,
                                 mimeType: String = "application/octet-stream") throws -> Int64 {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        var total: Int64 = 0
        func write(_ d: Data) throws { try out.write(contentsOf: d); total += Int64(d.count) }
        try write(preamble(boundary: boundary, field: field, filename: filename ?? fileURL.lastPathComponent, mimeType: mimeType))
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try write(chunk) }
        try write(epilogue(boundary: boundary))
        return total
    }
}

/// Per-task delegate that forwards upload progress.
final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let handler: TransferProgress
    init(_ handler: @escaping TransferProgress) { self.handler = handler }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        handler(totalBytesSent, totalBytesExpectedToSend)
    }
}
