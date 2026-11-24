import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VisoSwapiOS

/// Builds a short synthetic H.264 clip, compresses it, and checks size against the estimate.
struct VideoCompressorTests {
    private func makeFixture(seconds: Int, width: Int = 1280, height: Int = 720, portrait: Bool = false, audio: Bool = false) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "fixture-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        if portrait { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        writer.add(input)
        var audioInput: AVAssetWriterInput?
        if audio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 44100, AVEncoderBitRateKey: 64000])
            writer.add(a)
            audioInput = a
        }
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
        if let audioInput {
            let rate = 44100
            for second in 0..<seconds {
                while !audioInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                audioInput.append(try Self.silence(frames: rate, at: CMTime(value: CMTimeValue(second * rate), timescale: CMTimeScale(rate))))
            }
            audioInput.markAsFinished()
        }
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }

    private static func silence(frames: Int, at time: CMTime) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1,
            mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        let bytes = frames * 2
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
            sampleCount: frames, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return try #require(sample)
    }

    @Test func trimKeepsRequestedLength() async throws {
        let source = try await makeFixture(seconds: 3, audio: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let dest = URL.temporaryDirectory.appending(path: "out-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: dest) }
        try await VideoCompressor.compress(source: source, quality: .p480, trim: 0...1, destination: dest) { _ in }
        let info = try await VideoInfo.inspect(dest)
        #expect(abs(info.duration - 1) < 0.4)
        #expect(info.hasAudio)
    }

    @Test func portraitSourceComesOutUpright() async throws {
        let source = try await makeFixture(seconds: 2, width: 1280, height: 720, portrait: true, audio: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let srcInfo = try await VideoInfo.inspect(source)
        #expect(srcInfo.height > srcInfo.width)
        let dest = URL.temporaryDirectory.appending(path: "out-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: dest) }
        try await VideoCompressor.compress(source: source, quality: .p480, destination: dest) { _ in }
        let info = try await VideoInfo.inspect(dest)
        #expect(info.height > info.width)
        #expect(info.width == 480)
        #expect(info.hasAudio)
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
