import Foundation
import Testing
@testable import Kap2Native

struct TimelineEditingTests {
    @Test func seekingOutsideTheSelectionLeavesTheTrimUnchanged() {
        var timeline = TimelineSelection(duration: 15.041, frameDuration: 1.0 / 24, start: 1, end: 9)
        timeline.set(.playhead, to: 5.083333492279053)
        timeline.step(.playhead, direction: 1)
        #expect(timeline.position == 5.125)
        timeline.set(.playhead, to: timeline.duration)
        #expect(timeline.position == 15.041)
        #expect(timeline.start == 1)
        #expect(timeline.end == 9)
    }

    @Test func frameStepUsesTheCaptureRateForSparseRecordingsAndKeepsFractionalSourceRates() {
        #expect(TimelineSelection.sourceFrameDuration(estimatedRate: 12, savedRate: 30, minimumDuration: 0)
                == 1.0 / 30)
        let imported = TimelineSelection.sourceFrameDuration(estimatedRate: 30000.0 / 1001,
                                                              savedRate: 30, minimumDuration: 0)
        #expect(abs(imported - 1001.0 / 30000) < 0.000_000_01)
    }

    @Test func trimCannotInvertOrRemoveTheFinalFrame() {
        var timeline = TimelineSelection(duration: 3, frameDuration: 0.125)
        timeline.set(.start, to: 3)
        #expect(timeline.start == 2.875)
        timeline.set(.end, to: 1)
        #expect(timeline.end == 3)
        #expect(timeline.end - timeline.start == 0.125)

        var short = TimelineSelection(duration: 0.015, frameDuration: 1.0 / 30)
        short.set(.start, to: 0.015)
        short.set(.end, to: 0)
        #expect(short.start == 0)
        #expect(short.end == 0.015)
    }

    @Test func movingTrimBoundsKeepsThePlayheadDuringEditing() {
        var timeline = TimelineSelection(duration: 10, start: 1, end: 9)
        timeline.updatePlayback(5)
        timeline.set(.start, to: 3)
        #expect(timeline.trimRange == 3...9)
        #expect(timeline.position == 5)

        timeline.set(.end, to: 4)
        #expect(timeline.trimRange == 3...4)
        #expect(timeline.position == 5)

        timeline.translate(by: 3)
        #expect(timeline.trimRange == 6...7)
        #expect(timeline.position == 5)
    }

    @Test func trimmingAtPlayheadRequiresAFrameOnEachSide() {
        let frameDuration = 1.0 / 30
        var timeline = TimelineSelection(duration: 10, frameDuration: frameDuration, start: 2, end: 8)
        for position in [1, 2, 2 + frameDuration / 4, 8 - frameDuration / 4, 8, 9] {
            timeline.updatePlayback(position)
            #expect(timeline.trimmingAtPlayhead(.start) == nil)
            #expect(timeline.trimmingAtPlayhead(.end) == nil)
        }
        timeline.updatePlayback(2 + frameDuration)
        #expect(timeline.trimmingAtPlayhead(.start) != nil)
        timeline.updatePlayback(5)
        #expect(timeline.trimmingAtPlayhead(.start)?.trimRange == 5...8)
        #expect(timeline.trimmingAtPlayhead(.end)?.trimRange == 2...5)
    }

    @Test func savedEditsKeepTheirExactSecondsAndMoveAsOneRange() {
        var timeline = TimelineSelection(duration: 12, frameDuration: 1.0 / 24, start: 1.731, end: 4.009)
        let length = timeline.end - timeline.start
        #expect(timeline.start == 1.731)
        #expect(timeline.end == 4.009)
        timeline.translate(by: 40)
        #expect(timeline.end == 12)
        #expect(abs(timeline.end - timeline.start - length) < 0.000_001)
        timeline.translate(by: -40)
        #expect(timeline.start == 0)
        #expect(abs(timeline.end - length) < 0.000_001)
    }

    @Test func zoomStaysAnchoredAndCanReturnToTheWholeClip() {
        var projection = TimelineProjection(duration: 1800)
        projection.resize(to: 800)
        let anchor = 520.0
        let initial = projection.time(at: anchor)
        projection.setZoom(6, anchoredAt: anchor)
        #expect(abs(projection.time(at: anchor) - initial) < 0.000_001)
        projection.scroll(to: .greatestFiniteMagnitude)
        #expect(projection.time(at: 788) == 1800)
        projection.setZoom(1, anchoredAt: anchor)
        #expect(projection.offset == 0)
        #expect(projection.x(for: 0) == 12)
    }

    @Test func zoomedLongRecordingRequestsOnlyVisibleTiles() {
        var projection = TimelineProjection(duration: 3600)
        projection.resize(to: 1040)
        projection.setZoom(64, anchoredAt: 400)
        projection.scroll(to: 30000)
        let tiles = projection.visibleTiles()
        #expect(!tiles.isEmpty && tiles.count <= 20)
        #expect(tiles.allSatisfy { (0..<3600).contains($0.time) })
        let startingOffset = projection.offset
        projection.follow(3500)
        #expect(projection.offset > startingOffset)
        #expect((12...1028).contains(projection.x(for: 3500)))
    }
}
