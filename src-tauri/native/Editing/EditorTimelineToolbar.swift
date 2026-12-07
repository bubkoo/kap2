import AppKit

@MainActor
enum EditorTimelinePalette {
    static let tools = color(light: 0xf2f3f6, dark: 0x303137)
    static let lane = color(light: 0xe9ebf0, dark: 0x232429)
    static let rulerLabels = color(light: 0x575d6c, dark: 0xbbbdc8)
    static let rulerTicks = color(light: 0x9098a8, dark: 0x656873)

    private static func color(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.kap2IsDark ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                           green: CGFloat((rgb >> 8) & 0xff) / 255,
                           blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
        }
    }
}

@MainActor
class EditorTimelineBand: NSStackView {
    private let fill: NSColor

    init(views: [NSView], fill: NSColor) {
        self.fill = fill
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        wantsLayer = true
        for view in views { addArrangedSubview(view) }
        updateBackground()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = fill.cgColor }
    }
}

@MainActor
final class EditorTimelineToolbar: EditorTimelineBand {
    private let playback: NSStackView
    private let editing: NSStackView
    private let navigation: NSStackView
    private let trailing: NSStackView
    private let primaryRow: NSStackView
    private let secondaryRow: NSStackView
    private var compact = false

    init(playback: NSStackView, editing: NSStackView, navigation: NSStackView, inset: CGFloat) {
        self.playback = playback
        self.editing = editing
        self.navigation = navigation
        let leading = NSStackView(views: [playback, NSView()])
        trailing = NSStackView(views: [NSView(), navigation])
        primaryRow = NSStackView(views: [leading, editing, trailing])
        secondaryRow = NSStackView(views: [NSView()])
        super.init(views: [primaryRow, secondaryRow], fill: EditorTimelinePalette.tools)
        edgeInsets = NSEdgeInsets(top: 15, left: inset, bottom: 15, right: inset)
        spacing = 8
        primaryRow.spacing = 12
        secondaryRow.isHidden = true
        for row in [leading, trailing, primaryRow, secondaryRow] { row.alignment = .centerY }
        let balance = leading.widthAnchor.constraint(equalTo: trailing.widthAnchor)
        balance.priority = NSLayoutConstraint.Priority(rawValue: 749)
        NSLayoutConstraint.activate([
            balance,
            primaryRow.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * inset),
            secondaryRow.widthAnchor.constraint(equalTo: primaryRow.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        let contentWidth = playback.fittingSize.width + editing.fittingSize.width + navigation.fittingSize.width
        let expandedWidth = contentWidth + edgeInsets.left + edgeInsets.right + 2 * primaryRow.spacing
        let needsSecondRow = bounds.width > 0 && bounds.width < expandedWidth
        if needsSecondRow != compact {
            compact = needsSecondRow
            let previous = compact ? trailing : secondaryRow
            let target = compact ? secondaryRow : trailing
            previous.removeArrangedSubview(navigation)
            navigation.removeFromSuperview()
            target.addArrangedSubview(navigation)
            secondaryRow.isHidden = !compact
        }
        super.layout()
    }
}
