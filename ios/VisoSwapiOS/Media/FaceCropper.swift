import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Finds the main face in a photo and crops around it, as a JPEG ready for `POST /api/faces`.
/// HEIC and other formats are re-encoded because the backend only accepts jpg/png/webp/bmp.
enum FaceCropper {
    enum Failure: Error, LocalizedError, Equatable {
        case unreadable
        case encodeFailed
        var errorDescription: String? {
            switch self {
            case .unreadable: "The photo could not be read."
            case .encodeFailed: "The photo could not be converted to JPEG."
            }
        }
    }

    struct Result: Sendable {
        /// JPEG bytes of the crop (or of the whole photo when `faceFound` is false and `wholePhoto` was asked for).
        var jpeg: Data
        var faceFound: Bool
        /// Crop rectangle in upright image pixels, nil when the whole photo is used.
        var cropRect: CGRect?
        /// Vision itself failed (e.g. no inference engine in the Simulator), so the whole photo is used.
        var detectionUnavailable = false
    }

    /// Context kept around the detected face box, as a fraction of its size per side.
    static let margin: CGFloat = 0.6
    static let maxEdge = 1024

    /// Detect, crop and encode. Without a face and `wholePhotoIfNoFace`, the whole photo is returned
    /// (downscaled) with `faceFound == false`; otherwise it throws `NoFace`.
    static func crop(imageData: Data, wholePhotoIfNoFace: Bool) async throws -> Result {
        let upright = try uprightImage(from: imageData)
        let rect: CGRect?
        do {
            rect = try await largestFaceRect(in: upright)
        } catch {
            // Vision can fail outright (it has no inference context in the Simulator): fall back to the whole photo.
            guard wholePhotoIfNoFace else { throw error }
            AppLog.shared.log("Face detection unavailable: \(error.localizedDescription)", level: .warning)
            return Result(jpeg: try encode(upright), faceFound: false, cropRect: nil, detectionUnavailable: true)
        }
        if let rect {
            let box = expand(rect, margin: margin, within: CGSize(width: upright.width, height: upright.height))
            guard let cropped = upright.cropping(to: box) else { throw Failure.unreadable }
            return Result(jpeg: try encode(cropped), faceFound: true, cropRect: box)
        }
        guard wholePhotoIfNoFace else { throw NoFace() }
        return Result(jpeg: try encode(upright), faceFound: false, cropRect: nil)
    }

    struct NoFace: Error, LocalizedError {
        var errorDescription: String? { "No face found in this photo." }
    }

    // MARK: pieces (internal so tests can exercise them)

    /// Decode with EXIF orientation applied, so Vision and the crop both work on upright pixels.
    static func uprightImage(from data: Data) throws -> CGImage {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unreadable }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { throw Failure.unreadable }
        return image
    }

    /// Largest face by area, in image pixels with a top-left origin.
    static func largestFaceRect(in image: CGImage) async throws -> CGRect? {
        let request = DetectFaceRectanglesRequest()
        let faces = try await request.perform(on: image)
        let size = CGSize(width: image.width, height: image.height)
        return faces
            .map { $0.boundingBox.toImageCoordinates(size, origin: .upperLeft) }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// Grow `rect` by `margin` of its size on every side and clamp to the image.
    static func expand(_ rect: CGRect, margin: CGFloat, within size: CGSize) -> CGRect {
        let grown = rect.insetBy(dx: -rect.width * margin, dy: -rect.height * margin)
        return grown.intersection(CGRect(origin: .zero, size: size)).integral
    }

    static func encode(_ image: CGImage) throws -> Data {
        var image = image
        let longest = max(image.width, image.height)
        if longest > maxEdge, let scaled = downscale(image, to: maxEdge) { image = scaled }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure.encodeFailed
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.encodeFailed }
        return data as Data
    }

    private static func downscale(_ image: CGImage, to edge: Int) -> CGImage? {
        let scale = Double(edge) / Double(max(image.width, image.height))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Write JPEG bytes to a temp file named `.jpg` (the backend checks the extension).
    static func writeTemp(_ jpeg: Data, baseName: String) throws -> URL {
        let safe = baseName.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(safe.isEmpty ? "face" : safe)-\(UUID().uuidString.prefix(6)).jpg")
        try jpeg.write(to: url, options: .atomic)
        return url
    }
}
