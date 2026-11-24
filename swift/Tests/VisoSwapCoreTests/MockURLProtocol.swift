import Foundation
@testable import VisoSwapCore

/// A canned HTTP answer.
struct MockResponse {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body: Data = Data()
    /// Throw this transport error instead of answering.
    var error: URLError?
    /// Hold the response for this long (lets tests observe concurrency).
    var delay: TimeInterval = 0

    static func json(_ s: String, status: Int = 200, headers: [String: String] = [:]) -> MockResponse {
        MockResponse(status: status, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a },
                     body: Data(s.utf8))
    }
    static func html(_ s: String, status: Int, headers: [String: String] = [:]) -> MockResponse {
        MockResponse(status: status, headers: headers.merging(["Content-Type": "text/html"]) { a, _ in a }, body: Data(s.utf8))
    }
    static func failure(_ code: URLError.Code) -> MockResponse { MockResponse(error: URLError(code)) }
}

/// What the mock saw.
struct RecordedRequest {
    var url: URL
    var method: String
    var headers: [String: String]
    var body: Data
}

/// URLProtocol that answers from a handler registered per host. Every test uses its own unique host
/// (`MockServer.make()`), so tests can run in parallel without sharing a global handler.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (RecordedRequest) -> MockResponse

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var recorded: [String: [RecordedRequest]] = [:]

    static func register(host: String, _ h: @escaping Handler) {
        lock.lock(); handlers[host] = h; recorded[host] = []; lock.unlock()
    }
    static func requests(host: String) -> [RecordedRequest] {
        lock.lock(); defer { lock.unlock() }; return recorded[host] ?? []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        let host = req.url?.host ?? ""
        var headers: [String: String] = [:]
        for (k, v) in req.allHTTPHeaderFields ?? [:] { headers[k] = v }
        let rec = RecordedRequest(url: req.url!, method: req.httpMethod ?? "GET", headers: headers, body: Self.readBody(req))
        Self.lock.lock()
        let handler = Self.handlers[host]
        Self.recorded[host, default: []].append(rec)
        Self.lock.unlock()
        guard let handler else { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return }
        let r = handler(rec)
        if r.delay > 0 { Thread.sleep(forTimeInterval: r.delay) }
        if let e = r.error { client?.urlProtocol(self, didFailWithError: e); return }
        let http = HTTPURLResponse(url: req.url!, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: r.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: r.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }
}

/// A client wired to the mock, on a host unique to the calling test.
struct MockServer {
    let host: String
    let baseURL: URL
    let session: URLSession

    static func make(scheme: String = "http", port: Int? = nil, _ handler: @escaping MockURLProtocol.Handler) -> MockServer {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        MockURLProtocol.register(host: host, handler)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockURLProtocol.self]
        let portPart = port.map { ":\($0)" } ?? ""
        return MockServer(host: host, baseURL: URL(string: "\(scheme)://\(host)\(portPart)")!, session: URLSession(configuration: cfg))
    }

    func client(apiKey: String? = nil) -> APIClient { APIClient(baseURL: baseURL, apiKey: apiKey, session: session) }
    var requests: [RecordedRequest] { MockURLProtocol.requests(host: host) }
}
