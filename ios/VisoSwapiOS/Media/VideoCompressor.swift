import AVFoundation
import CoreMedia
import Foundation

/// Transcodes a video to an upload-friendly H.264/AAC mp4 at a fixed bitrate (docs/ios-app-plan.md 5.3).
///
/// Reader and writer are created and used inside one async function and never leave it, which keeps the
/// non-Sendable AVFoundation objects out of Swift 6's way. The video goes through a video composition
/// that applies the track's rotation, scales (never up) to the target short edge and tags BT.709, so
/// portrait clips come out upright and HDR/HLG sources come out as SDR.
enum VideoCompressor {
    enum Failure: Error, LocalizedError, Equatable {
        case noVideoTrack
        case readerFailed(String)
        case writerFailed(String)
        /// The finished file is still over the tunnel cap; offer Trim, 480p or a LAN backend.
        case overCap(actual: Int64, cap: Int64)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "The file has no video track."
            case .readerFailed(let m): "Could not read the video: \(m)"
            case .writerFailed(let m): "Could not write the compressed video: \(m)"
            case .overCap(let actual, let cap):
                "The compressed video is \(actual.formatted(.byteCount(style: .file))), over the \(cap.formatted(.byteCount(style: .file))) upload limit."
            }
        }
    }

    /// Transcode `source` into `destination` (an `.mp4` path; replaced if present).
    /// - Parameters:
    ///   - trim: seconds of the source to keep; nil keeps everything.
    ///   - cap: when set, the finished file is checked against it and `Failure.overCap` is thrown (file deleted).
    ///   - progress: 0...1, called from the transcoding task.
    @discardableResult
    static func compress(source: URL, quality: UploadQuality, trim: ClosedRange<Double>? = nil,
                         destination: URL, cap: Int64? = nil,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        guard let bitrate = quality.videoBitrate, let shortEdge = quality.shortEdge else {
            throw Failure.writerFailed("Original needs no transcode")
        }
        _ = shortEdge
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideoTrack }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let natural = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let nominalRate = try await videoTrack.load(.nominalFrameRate)
        let fullDuration = try await asset.load(.duration)

        let oriented = natural.applying(transform)
        let srcW = Int(abs(oriented.width).rounded()), srcH = Int(abs(oriented.height).rounded())
        let out = UploadEstimate.outputSize(width: srcW, height: srcH, quality: quality)

        let start = CMTime(seconds: trim?.lowerBound ?? 0, preferredTimescale: 600)
        let end = trim.map { CMTime(seconds: min($0.upperBound, fullDuration.seconds), preferredTimescale: 600) } ?? fullDuration
        let range = CMTimeRange(start: start, end: end)
        let span = max(range.duration.seconds, 0.001)

        // Video composition: rotate, scale to the output size, tag BT.709.
        let scaled = transform.concatenating(CGAffineTransform(scaleX: CGFloat(out.width) / CGFloat(max(srcW, 1)),
                                                               y: CGFloat(out.height) / CGFloat(max(srcH, 1))))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layer.setTransform(scaled, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: fullDuration)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: out.width, height: out.height)
        let fps = nominalRate > 0 ? min(Int32(nominalRate.rounded()), 30) : 30
        composition.frameDuration = CMTime(value: 1, timescale: max(fps, 1))
        composition.instructions = [instruction]
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let videoOut = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        videoOut.videoComposition = composition
        guard reader.canAdd(videoOut) else { throw Failure.readerFailed("video output refused") }
        reader.add(videoOut)

        var audioOut: AVAssetReaderTrackOutput?
        if let audioTrack {
            let o = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            ])
            if reader.canAdd(o) { reader.add(o); audioOut = o }
        }

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: out.width, AVVideoHeightKey: out.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else { throw Failure.writerFailed("video input refused") }
        writer.add(videoIn)

        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44_100, AVEncoderBitRateKey: UploadQuality.audioBitrate,
            ])
            a.expectsMediaDataInRealTime = false
            if writer.canAdd(a) { writer.add(a); audioIn = a }
        }

        guard reader.startReading() else { throw Failure.readerFailed(reader.error?.localizedDescription ?? "unknown") }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw Failure.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }
        writer.startSession(atSourceTime: start)

        func abort() {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
        }

        var videoDone = false
        var audioDone = audioOut == nil || audioIn == nil
        do {
            while !(videoDone && audioDone) {
                try Task.checkCancellation()
                var moved = false
                if !videoDone, videoIn.isReadyForMoreMediaData {
                    if let sample = videoOut.copyNextSampleBuffer() {
                        guard videoIn.append(sample) else { break }
                        progress(min(max((CMSampleBufferGetPresentationTimeStamp(sample) - start).seconds / span, 0), 1))
                    } else {
                        videoIn.markAsFinished(); videoDone = true
                    }
                    moved = true
                }
                if !audioDone, let audioIn, let audioOut, audioIn.isReadyForMoreMediaData {
                    if let sample = audioOut.copyNextSampleBuffer() {
                        guard audioIn.append(sample) else { break }
                    } else {
                        audioIn.markAsFinished(); audioDone = true
                    }
                    moved = true
                }
                if writer.status == .failed { break }
                if !moved { try await Task.sleep(for: .milliseconds(4)) }
            }
            let readerFailed = reader.status == AVAssetReader.Status.failed
            if writer.status == AVAssetWriter.Status.failed || readerFailed {
                throw Failure.writerFailed((writer.error ?? reader.error)?.localizedDescription ?? "unknown")
            }
            await writer.finishWriting()
            guard writer.status == .completed else { throw Failure.writerFailed(writer.error?.localizedDescription ?? "unknown") }
        } catch {
            abort()
            throw error
        }

        progress(1)
        let size = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if let cap, size > cap {
            try? FileManager.default.removeItem(at: destination)
            throw Failure.overCap(actual: size, cap: cap)
        }
        return size
    }
}
