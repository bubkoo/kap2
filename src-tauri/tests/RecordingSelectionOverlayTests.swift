import AppKit
import Testing
@testable import Kap2Native

@MainActor
struct RecordingSelectionOverlayTests {
    @Test func fullScreenSelectionProvidesStopControls() throws {
        _ = NSApplication.shared
        let display = CGMainDisplayID()
        var recordingOverlay: RecordingSelectionOverlay?
        let picker = RegionPicker(initial: nil, recentAreas: []) { _, overlay in recordingOverlay = overlay }
        picker.finish(.display(display, nil))
        defer { recordingOverlay?.close() }
        _ = try #require(recordingOverlay)
    }

    @Test func stopButtonStaysInsideTheVisiblePartOfSelection() throws {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visibleScreen = CGRect(x: 0, y: 54, width: 1728, height: 1030)
        let selection = CGRect(x: 100, y: 0, width: 460, height: 320)

        let button = try #require(RecordingSelectionOverlay.stopButtonFrame(for: selection, display: screen,
            screen: screen, visibleScreen: visibleScreen))
        #expect(visibleScreen.contains(button))
        #expect(visibleScreen.maxY - button.maxY == 6)
        #expect(selection.maxX - button.maxX == 6)
    }

    @Test func smallAndClippedSelectionsPlaceTheButtonBesideTheSelection() throws {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visibleScreen = CGRect(x: 0, y: 54, width: 1728, height: 1030)
        let clippedSelection = CGRect(x: 0, y: 0, width: 1728, height: 43)
        let tinySelection = CGRect(x: 1721, y: 300, width: 7, height: 18)

        let below = try #require(RecordingSelectionOverlay.stopButtonFrame(for: clippedSelection, display: screen,
            screen: screen, visibleScreen: visibleScreen))
        #expect(visibleScreen.contains(below))
        #expect(below.maxY < screen.maxY - clippedSelection.maxY)

        let beside = try #require(RecordingSelectionOverlay.stopButtonFrame(for: tinySelection, display: screen,
            screen: screen, visibleScreen: visibleScreen))
        #expect(visibleScreen.contains(beside))
        #expect(beside.maxX < tinySelection.minX)
    }

    @Test func stopButtonUsesTheUsableAreaOnAnOffsetDisplay() throws {
        let display = CGRect(x: -1440, y: 200, width: 1440, height: 900)
        let screen = CGRect(x: -1440, y: 17, width: 1440, height: 900)
        let visibleScreen = CGRect(x: -1440, y: 17, width: 1380, height: 880)
        let selection = CGRect(x: -440, y: 210, width: 440, height: 180)

        let button = try #require(RecordingSelectionOverlay.stopButtonFrame(for: selection, display: display,
            screen: screen, visibleScreen: visibleScreen))
        #expect(button.maxX == visibleScreen.maxX - 6)
        #expect(button.maxY == visibleScreen.maxY - 6)
    }
}
