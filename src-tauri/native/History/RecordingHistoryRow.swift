import AppKit

@MainActor
final class RecordingHistoryRow: HistoryRow {
    static let aspectRatio: CGFloat = 16 / 9

    private let poster = NSImageView()

    override init(_ id: UUID, views: [NSView] = []) {
        super.init(id, views: views)

        poster.imageScaling = .scaleProportionallyUpOrDown
        poster.wantsLayer = true
        poster.layer?.cornerRadius = 8
        poster.layer?.masksToBounds = true

        orientation = .vertical
        alignment = .leading
        addArrangedSubview(poster)
        poster.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        style(cornerRadius: 8)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = cursorHitRect
        if !rect.isEmpty { addCursorRect(rect, cursor: .pointingHand) }
    }

    func configure(id: UUID, name: String, image: NSImage?) {
        entryID = id
        poster.image = image
        setAccessibilityLabel(name)
    }
}
