import AppKit

struct DesktopShortcut {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        self.key = key
        self.modifiers = modifiers
    }

    static let openVideo = Self("o", .command)
    static let preferences = Self(",", .command)
    static let close = Self("w", .command)
    static let quit = Self("q", .command)
    static let area = Self("1")
    static let window = Self("2")
    static let fullScreen = Self("3")
    static let accept = Self("\r")
    static let escape = Self("\u{1b}")
    static let space = Self(" ")
    static let refresh = Self("r", .command)
    static let convert = Self("\r", .command)
    static let saveAs = Self("\r", [.shift, .command])
    static let copy = Self("c", .command)
    static let undo = Self("z", .command)
    static let redo = Self("z", [.shift, .command])
    static let trimLeft = Self("[")
    static let trimRight = Self("]")
    static let setIn = Self("i")
    static let setOut = Self("o")
    static let zoomIn = Self("=")
    static let plus = Self("+", .shift)
    static let zoomOut = Self("-")
    static let fit = Self("0")
    static let up = Self("\u{f700}")
    static let down = Self("\u{f701}")
    static let left = Self("\u{f702}")
    static let right = Self("\u{f703}")
    static let home = Self("\u{f729}")
    static let end = Self("\u{f72b}")

    private static let shortcutModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    func matches(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(Self.shortcutModifiers) == modifiers else { return false }
        let character = event.charactersIgnoringModifiers?.lowercased()
        return character == key || (key == "\r" && character == "\u{3}")
    }

    var display: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let prefix = symbols.compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined()
        if let scalar = key.unicodeScalars.first, (NSF1FunctionKey...NSF20FunctionKey).contains(Int(scalar.value)) {
            return prefix + "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        }
        let names = [" ": L10n.text("shortcut.space"), "\t": "Tab", "\r": "↩", "\u{1b}": "Esc",
                     "\u{8}": L10n.text("shortcut.backspace"), "\u{f728}": L10n.text("shortcut.deleteForward"),
                     "\u{f72c}": L10n.text("shortcut.pageUp"), "\u{f72d}": L10n.text("shortcut.pageDown"),
                     Self.up.key: "↑", Self.down.key: "↓", Self.left.key: "←", Self.right.key: "→",
                     Self.home.key: "Home", Self.end.key: "End"]
        return prefix + (names[key] ?? key.uppercased())
    }

    func tooltip(_ title: String) -> String { "\(title)  \(display)" }

    @MainActor
    func bind(_ button: NSButton) {
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = modifiers
        button.toolTip = tooltip(button.toolTip ?? button.title)
    }

    static func conflicts(with shortcut: RecordingShortcut) -> Bool {
        let reserved: [Self] = [.openVideo, .preferences, .close, .quit, .refresh, .convert, .saveAs, .copy, .undo, .redo,
                                .init("a", .command), .init("x", .command), .init("v", .command)]
        return reserved.contains { $0.modifiers == shortcut.menuModifiers && $0.key == shortcut.menuKey }
    }

    struct ReferenceGroup: Encodable {
        let title: String
        let commands: [ReferenceCommand]
    }

    struct ReferenceCommand: Encodable {
        let title: String
        let keys: String
    }

    static var reference: [ReferenceGroup] {
        let rows: [Self] = [.up, .down]
        let groups: [(String, [(String, [Self])])] = [
            ("shortcut.scope.application", [("menu.openVideo", [.openVideo]), ("preferences.title", [.preferences]),
                                             ("menu.closeWindow", [.close]), ("menu.quit", [.quit])]),
            ("recording.toolbar", [("shortcut.area", [.area]), ("window.select", [.window]),
                                   ("recording.fullScreen", [.fullScreen]), ("recording.record", [.accept]),
                                   ("shortcut.cancelSelection", [.escape])]),
            ("window.choose", [("shortcut.navigate", [.up, .down, .left, .right]),
                               ("shortcut.confirmWindow", [.accept, .space]), ("common.back", [.escape])]),
            ("recording.usb", [("common.refresh", [.refresh]), ("recording.record", [.accept]), ("common.cancel", [.escape])]),
            ("editor.title", [("shortcut.playPause", [.space]), ("editor.timeline.trimLeft", [.trimLeft]),
                              ("editor.timeline.trimRight", [.trimRight]), ("export.convert", [.convert]), ("common.saveAs", [.saveAs])]),
            ("shortcut.scope.timeline", [("shortcut.stepFrame", [.left, .right]), ("shortcut.setInOut", [.setIn, .setOut]),
                                      ("menu.undo", [.undo]), ("menu.redo", [.redo]),
                                      ("shortcut.timelineZoom", [.zoomIn, .zoomOut, .fit])]),
            ("shortcut.scope.result", [("shortcut.playPause", [.space]), ("common.copyFile", [.copy]),
                                       ("common.open", [.accept]), ("shortcut.cancelOrBack", [.escape])]),
            ("history.recording.title", [("shortcut.selectRow", rows), ("shortcut.playPause", [.space]), ("common.edit", [.accept])]),
            ("history.export.title", [("shortcut.selectRow", rows), ("common.open", [.accept]),
                                     ("common.copyFile", [.copy]), ("common.revealInFinder", [.refresh])]),
            ("recovery.title", [("shortcut.selectRow", rows), ("common.openVideo", [.accept])]),
            ("preferences.title", [("shortcut.navigate", rows + [.init("\u{f729}"), .init("\u{f72b}")])])
        ]
        return groups.map { title, commands in
            ReferenceGroup(title: L10n.text(title), commands: commands.map { action, chords in
                ReferenceCommand(title: L10n.text(action), keys: chords.map(\.display).joined(separator: " / "))
            })
        }
    }
}

@MainActor
extension NSWindow {
    var hasShortcutTextInput: Bool {
        if let text = firstResponder as? NSTextView { return text.isFieldEditor || text.isEditable || text.hasMarkedText() }
        return (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }
}

@MainActor
class ShortcutWindow: NSWindow {
    var onShortcut: ((NSEvent) -> Bool)?

    func handleShortcut(_ event: NSEvent) -> Bool { onShortcut?(event) == true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), canHandleShortcut, handleShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.modifierFlags.contains(.command), canHandleShortcut, handleShortcut(event) { return }
        super.sendEvent(event)
    }

    private var canHandleShortcut: Bool {
        isKeyWindow && attachedSheet == nil && NSApp.modalWindow == nil && !hasShortcutTextInput
    }
}
