import Foundation
import VisoSwapCore

/// Lets an `APIError` ride in a `Result` while keeping the type (Result needs an `Error` failure).
struct APIErrorBox: Error, Sendable {
    let error: APIError

    init(_ error: Error) { self.error = APIError.wrap(error) }
}
