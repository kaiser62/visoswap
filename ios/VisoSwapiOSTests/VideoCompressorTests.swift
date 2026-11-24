import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VisoSwapiOS

/// Builds a short synthetic H.264 clip, compresses it, and checks size against the estimate.
struct VideoCompressorTests {
    private func makeFixture(seconds: Int, width: Int = 1280, height: Int = 720) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "fixture-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let fps = 10
        for i in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pb = try #require(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                memset(base, Int32((i * 9) % 255), CVPixelBufferGetBytesPerRow(pb) * height)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }

    @Test func compressedSizeStaysUnderEstimateAndScalesDown() async throws {
        let source = try await makeFixture(seconds: 3)
        defer { try? FileManager.default.removeItem(at: source) }
        let dest = URL.temporaryDirectory.appending(path: "out-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: dest) }

        let bytes = try await VideoCompressor.compress(source: source, quality: .p480, destination: dest) { _ in }
        let estimate = UploadEstimate.bytes(quality: .p480, duration: 3, sourceBytes: 0)
        // Flat synthetic frames compress far below the fixed bitrate, so the estimate is an upper bound.
        #expect(bytes > 0)
        #expect(bytes <= estimate)

        let info = try await VideoInfo.inspect(dest)
        #expect(min(info.width, info.height) == 480)
        #expect(abs(info.duration - 3) < 0.5)
    }

    @Test func overCapThrowsAndRemovesFile() async throws {
        let source = try await makeFixture(seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        let dest = URL.temporaryDirectory.appending(path: "out-\(UUID().uuidString).mp4")
        await #expect(throws: VideoCompressor.Failure.self) {
            try await VideoCompressor.compress(source: source, quality: .p480, destination: dest, cap: 100) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }
}
