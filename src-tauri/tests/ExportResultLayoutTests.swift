import AppKit
import Testing
@testable import Kap2Native

@MainActor
struct ExportResultLayoutTests {
    @Test func tallVideoOpensInAShortLandscapeWindow() {
        let size = preferredWindowSize(width: 1310, height: 1516)

        #expect((530...580).contains(size.width))
        #expect((370...410).contains(size.height))
        #expect(size.width >= size.height * 1.4)
    }

    @Test func largeLandscapeVideoKeepsAWideResultWindow() {
        let size = preferredWindowSize(width: 1920, height: 1080)

        #expect((530...680).contains(size.width))
        #expect(size.height <= 410)
        #expect(size.width >= size.height * 1.4)
    }

    @Test func smallVideoKeepsACompactResultWindow() {
        let size = preferredWindowSize(width: 320, height: 180)

        #expect(size.height <= 250)
    }

    @Test func resultFitsANarrowDisplayWithoutBecomingTall() {
        let available = CGSize(width: 500, height: 800)
        let size = preferredWindowSize(width: 1310, height: 1516, available: available)

        #expect(size.width <= available.width)
        #expect(size.width >= size.height * 1.4)
    }

    private func preferredWindowSize(width: CGFloat, height: CGFloat,
                                     available: CGSize = CGSize(width: 1040, height: 760)) -> CGSize {
        _ = NSApplication.shared
        let result = ExportResultView(frame: .zero)
        result.begin(format: .mp4, size: CGSize(width: width, height: height), filename: "result.mp4")
        defer { result.clearPreview() }
        return result.preferredWindowSize(in: available, at: 2, insets: CGSize(width: 32, height: 64))
    }
}
