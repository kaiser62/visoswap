import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A video chosen in the Photos picker, copied into the app's temp directory. The copy must happen
/// inside the `FileRepresentation` import closure: the system deletes its file when that returns.
struct PickedMovie: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dir = URL.temporaryDirectory.appending(path: "picked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let copy = dir.appending(path: "\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }

    /// Copy a Files-app selection (security scoped) into temp, then release the scope.
    static func copyFromFiles(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dir = URL.temporaryDirectory.appending(path: "picked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let copy = dir.appending(path: "\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: source, to: copy)
        return copy
    }

    /// Remove every picked and compressed temp file (after a successful upload or on launch).
    static func purgeTemp() {
        for name in ["picked", "compressed"] {
            try? FileManager.default.removeItem(at: URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory))
        }
    }
}
