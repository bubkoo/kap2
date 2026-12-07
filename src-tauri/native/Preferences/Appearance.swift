import AppKit

extension Kap2Appearance {
    static var selected: Self { SettingsStore.shared.current.appearance }

    @MainActor
    func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        appearanceChanged?(bridgeValue)
    }
}

@MainActor private var appearanceChanged: (@convention(c) (Int32) -> Void)?

@_cdecl("kap2_appearance")
func kap2Appearance() -> Int32 { Kap2Appearance.selected.bridgeValue }

@_cdecl("kap2_set_appearance")
@MainActor
func kap2SetAppearance(_ rawValue: Int32) {
    let appearance = Kap2Appearance(bridgeValue: rawValue)
    do {
        if appearance != Kap2Appearance.selected {
            try SettingsStore.shared.update { $0.appearance = appearance }
        }
    } catch { AppOptions.shared.publish(issue: L10n.describe(error)) }
    Kap2Appearance.selected.apply()
}

@_cdecl("kap2_set_appearance_callback")
@MainActor
func kap2SetAppearanceCallback(_ callback: @escaping @convention(c) (Int32) -> Void) {
    appearanceChanged = callback
}

extension NSAppearance {
    var kap2IsDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

@MainActor
class Kap2SurfaceStack: NSStackView {
    private var floating = false

    func style(cornerRadius: CGFloat, floating: Bool = false, showsBorder: Bool = true) {
        self.floating = floating
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = showsBorder ? 1 : 0
        updateSurface()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }

    private func updateSurface() {
        let dark = effectiveAppearance.kap2IsDark
        let value: CGFloat = if floating { dark ? 0.16 : 0.99 } else { dark ? 0.16 : 0.96 }
        layer?.backgroundColor = NSColor(calibratedWhite: value, alpha: 1).cgColor
        layer?.borderColor = (dark ? NSColor.white : .black).withAlphaComponent(dark ? 0.10 : 0.07).cgColor
    }
}
