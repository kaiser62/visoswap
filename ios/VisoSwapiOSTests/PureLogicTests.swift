import Foundation
import Testing
import VisoSwapCore
@testable import VisoSwapiOS

struct BackendProbeTests {
    private func health(auth: String? = nil) -> Result<Health, APIErrorBox> {
        let json = auth.map { #"{"status":"ok","auth":"\#($0)"}"# } ?? #"{"status":"ok"}"#
        return .success(try! JSONDecoder().decode(Health.self, from: Data(json.utf8)))
    }

    @Test func authRequiredWithoutKey() {
        let s = BackendProbe.classify(health: health(auth: "required"), auth: nil, hasKey: false, latencyMs: 5)
        #expect(s == .keyRequired(latencyMs: 5))
    }

    @Test func wrongKeyIs401WithKey() {
        let box = APIErrorBox(APIError(status: 401, message: "no", kind: .unauthorized))
        let s = BackendProbe.classify(health: health(auth: "required"), auth: .failure(box), hasKey: true, latencyMs: 9)
        #expect(s == .wrongKey(latencyMs: 9))
    }

    @Test func goodKeyIsOnline() {
        let s = BackendProbe.classify(health: health(auth: "required"), auth: .success(()), hasKey: true, latencyMs: 9)
        #expect(s.isOnline)
    }

    @Test func cloudflareErrorMeansKernelStopped() {
        let box = APIErrorBox(APIError(status: 530, message: "x", kind: .offline(cloudflare: true)))
        let s = BackendProbe.classify(health: .failure(box), auth: nil, hasKey: false, latencyMs: 1)
        guard case .offline(_, let cloudflare) = s else { Issue.record("expected offline"); return }
        #expect(cloudflare)
    }

    @Test func unreachableIsOfflineNotCloudflare() {
        let box = APIErrorBox(APIError(status: 0, message: "x", kind: .offline(cloudflare: false)))
        let s = BackendProbe.classify(health: .failure(box), auth: nil, hasKey: false, latencyMs: 1)
        #expect(s == .offline(reason: "Cannot reach the backend", cloudflare: false))
    }
}

struct UploadEstimateTests {
    @Test func originalUsesSourceSize() {
        #expect(UploadEstimate.bytes(quality: .original, duration: 60, sourceBytes: 123) == 123)
    }

    @Test func p720EstimateMatchesFormula() {
        let expected = Int64((60.0 * Double(4_000_000 + 128_000) / 8 * 1.02).rounded())
        #expect(UploadEstimate.bytes(quality: .p720, duration: 60, sourceBytes: 1) == expected)
    }

    @Test func maxDurationFitsCap() throws {
        let d = try #require(UploadEstimate.maxDuration(quality: .p480, cap: UploadEstimate.tunnelCapBytes))
        #expect(UploadEstimate.bytes(quality: .p480, duration: d, sourceBytes: 0) <= UploadEstimate.tunnelCapBytes + 1)
        #expect(UploadEstimate.maxDuration(quality: .original, cap: 1) == nil)
    }

    @Test func neverUpscalesAndStaysEven() {
        let small = UploadEstimate.outputSize(width: 640, height: 360, quality: .p720)
        #expect(small.width == 640 && small.height == 360)
        let big = UploadEstimate.outputSize(width: 1920, height: 1080, quality: .p720)
        #expect(big.height == 720 && big.width % 2 == 0)
        let portrait = UploadEstimate.outputSize(width: 1080, height: 1920, quality: .p480)
        #expect(portrait.width == 480)
    }
}

struct FramePrefetchPlannerTests {
    @Test func countCoversLookaheadWithinBounds() {
        let p = FramePrefetchPlanner()
        #expect(p.count(frameStep: 0.5) == 8)
        #expect(p.count(frameStep: 1.0 / 60) <= p.maxFrames)
        #expect(p.count(frameStep: 100) >= 3)
    }

    @Test func memoryBudgetCapsCount() {
        var p = FramePrefetchPlanner()
        p.budgetBytes = p.frameBytes * 5
        #expect(p.count(frameStep: 0.01) == 5)
    }

    @Test func planTakesNextCompletedFramesAfterPlayhead() {
        var index = FrameIndex()
        for i in 0..<20 { index.upsert(FrameIndexEntry(timestamp: Double(i) * 0.5, url: "/f\(i)")) }
        let planned = FramePrefetchPlanner().plan(index: index, playhead: 2.0, frameStep: 0.5)
        #expect(planned.count == 8)
        #expect(planned.allSatisfy { $0.timestamp > 2.0 })
    }

    @Test func decodedBytesDownsamples() {
        #expect(FramePrefetchPlanner.decodedBytes(width: 3840, height: 2160) == 960 * 540 * 4)
        #expect(FramePrefetchPlanner.decodedBytes(width: 320, height: 240) == 320 * 240 * 4)
    }
}

struct FrameIndexCoverageTests {
    private func index(_ times: [Double]) -> FrameIndex {
        var i = FrameIndex()
        for t in times { i.upsert(FrameIndexEntry(timestamp: t, url: "/\(t)")) }
        return i
    }

    @Test func bufferAheadStopsAtGap() {
        let i = index([0, 0.5, 1.0, 1.5, 5.0])
        #expect(i.bufferAhead(from: 0, maxGap: 1.25) == 1.5)
    }

    @Test func coverageRangesSplitOnGaps() {
        let r = index([0, 0.5, 1.0, 5.0, 5.5]).coverageRanges(maxGap: 1.25)
        #expect(r.count == 2)
        #expect(r[0] == 0...1.0)
        #expect(r[1] == 5.0...5.5)
    }
}

struct ResultsFileNameTests {
    @Test func sanitizesAndMarksPartial() {
        #expect(ResultsModel.fileName(base: "My/Clip:1", partial: false) == "MyClip1.mp4")
        #expect(ResultsModel.fileName(base: "x", partial: true) == "x.partial.mp4")
        #expect(ResultsModel.fileName(base: "///", partial: false) == "VisoSwap.mp4")
    }
}

@MainActor
struct JobLineCollapseTests {
    @Test func aRunOfIdenticalLinesBecomesOneWithACount() {
        // A retry loop prints the same two lines twenty times; showing the last eight read as eight failures.
        let lines = Array(repeating: "attempt 9: Colab refused the assignment", count: 6)
        #expect(JobRows.collapse(lines[...]) == "attempt 9: Colab refused the assignment  (x6)")
    }

    @Test func distinctLinesAreLeftAlone() {
        let lines = ["a", "b", "c"]
        #expect(JobRows.collapse(lines[...]) == "a\nb\nc")
    }

    @Test func repeatedRunsCollapseIndependently() {
        let lines = ["try 1", "try 1", "try 2", "try 2", "try 2", "done"]
        #expect(JobRows.collapse(lines[...]) == "try 1  (x2)\ntry 2  (x3)\ndone")
    }
}
