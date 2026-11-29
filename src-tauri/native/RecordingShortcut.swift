import AppKit
import Carbon

struct RecordingShortcut: Codable, Equatable {
    var code: String
    var control = false
    var option = false
    var shift = false
    var command = false

    static let standard = RecordingShortcut(code: "KeyR", option: true, shift: true)

    fileprivate var keyCode: UInt32? {
        Self.keyCodes[code].map(UInt32.init)
    }

    var isValid: Bool {
        keyCode != nil && (modifiers != 0 || code.hasPrefix("F"))
    }

    var modifiers: UInt32 {
        UInt32((control ? controlKey : 0) | (option ? optionKey : 0)
            | (shift ? shiftKey : 0) | (command ? cmdKey : 0))
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var mask = NSEvent.ModifierFlags()
        if control { mask.insert(.control) }
        if option { mask.insert(.option) }
        if shift { mask.insert(.shift) }
        if command { mask.insert(.command) }
        return mask
    }

    var menuKey: String {
        if code.hasPrefix("Key") { return String(code.dropFirst(3)).lowercased() }
        if code.hasPrefix("Digit") { return String(code.dropFirst(5)) }
        if let function = Int(code.dropFirst()), code.hasPrefix("F"),
           let character = UnicodeScalar(NSF1FunctionKey + function - 1) {
            return String(character)
        }
        return Self.menuKeys[code] ?? ""
    }

    private static let menuKeys = [
        "Space": " ", "Tab": "\t", "Enter": "\r", "Escape": "\u{1b}", "Backspace": "\u{8}",
        "ArrowLeft": "\u{f702}", "ArrowRight": "\u{f703}", "ArrowUp": "\u{f700}", "ArrowDown": "\u{f701}",
        "Home": "\u{f729}", "End": "\u{f72b}", "PageUp": "\u{f72c}", "PageDown": "\u{f72d}", "Delete": "\u{f728}",
        "Minus": "-", "Equal": "=", "BracketLeft": "[", "BracketRight": "]",
        "Semicolon": ";", "Quote": "'", "Comma": ",", "Period": ".", "Slash": "/",
        "Backslash": "\\", "Backquote": "\u{60}"
    ]

    private static let keyCodes: [String: Int] = [
        "KeyA": kVK_ANSI_A, "KeyB": kVK_ANSI_B, "KeyC": kVK_ANSI_C, "KeyD": kVK_ANSI_D,
        "KeyE": kVK_ANSI_E, "KeyF": kVK_ANSI_F, "KeyG": kVK_ANSI_G, "KeyH": kVK_ANSI_H,
        "KeyI": kVK_ANSI_I, "KeyJ": kVK_ANSI_J, "KeyK": kVK_ANSI_K, "KeyL": kVK_ANSI_L,
        "KeyM": kVK_ANSI_M, "KeyN": kVK_ANSI_N, "KeyO": kVK_ANSI_O, "KeyP": kVK_ANSI_P,
        "KeyQ": kVK_ANSI_Q, "KeyR": kVK_ANSI_R, "KeyS": kVK_ANSI_S, "KeyT": kVK_ANSI_T,
        "KeyU": kVK_ANSI_U, "KeyV": kVK_ANSI_V, "KeyW": kVK_ANSI_W, "KeyX": kVK_ANSI_X,
        "KeyY": kVK_ANSI_Y, "KeyZ": kVK_ANSI_Z,
        "Digit0": kVK_ANSI_0, "Digit1": kVK_ANSI_1, "Digit2": kVK_ANSI_2, "Digit3": kVK_ANSI_3,
        "Digit4": kVK_ANSI_4, "Digit5": kVK_ANSI_5, "Digit6": kVK_ANSI_6, "Digit7": kVK_ANSI_7,
        "Digit8": kVK_ANSI_8, "Digit9": kVK_ANSI_9,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5,
        "F6": kVK_F6, "F7": kVK_F7, "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10,
        "F11": kVK_F11, "F12": kVK_F12, "F13": kVK_F13, "F14": kVK_F14, "F15": kVK_F15,
        "F16": kVK_F16, "F17": kVK_F17, "F18": kVK_F18, "F19": kVK_F19, "F20": kVK_F20,
        "Space": kVK_Space, "Tab": kVK_Tab, "Enter": kVK_Return, "Escape": kVK_Escape,
        "Backspace": kVK_Delete, "Delete": kVK_ForwardDelete,
        "ArrowLeft": kVK_LeftArrow, "ArrowRight": kVK_RightArrow, "ArrowUp": kVK_UpArrow, "ArrowDown": kVK_DownArrow,
        "Home": kVK_Home, "End": kVK_End, "PageUp": kVK_PageUp, "PageDown": kVK_PageDown,
        "Minus": kVK_ANSI_Minus, "Equal": kVK_ANSI_Equal, "BracketLeft": kVK_ANSI_LeftBracket,
        "BracketRight": kVK_ANSI_RightBracket, "Semicolon": kVK_ANSI_Semicolon, "Quote": kVK_ANSI_Quote,
        "Comma": kVK_ANSI_Comma, "Period": kVK_ANSI_Period, "Slash": kVK_ANSI_Slash,
        "Backslash": kVK_ANSI_Backslash, "Backquote": kVK_ANSI_Grave
    ]
}

@MainActor
final class RecordingHotKey {
    static let shared = RecordingHotKey()

    private static let signature: OSType = 0x4B415032
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var identifier: UInt32 = 0
    private(set) var active: RecordingShortcut?

    func apply(_ shortcut: RecordingShortcut?) throws {
        guard shortcut != active else { return }
        guard let shortcut else {
            if let registration { UnregisterEventHotKey(registration) }
            registration = nil
            active = nil
            return
        }
        guard shortcut.isValid, let key = shortcut.keyCode else { throw ShortcutError.invalid }
        let target = GetApplicationEventTarget()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(target, { _, event, _ in
                var received = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &received)
                guard status == noErr, received.signature == RecordingHotKey.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = received.id
                Task { @MainActor in
                    let hotKey = RecordingHotKey.shared
                    if hotKey.active != nil, hotKey.identifier == id {
                        Recorder.shared.toggleMenuRecording(shortcut: true)
                    }
                }
                return noErr
            }, 1, &type, nil, &handler)
            guard status == noErr else { throw ShortcutError.registration }
        }
        let nextID = identifier &+ 1
        let id = EventHotKeyID(signature: Self.signature, id: nextID)
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(key, shortcut.modifiers, id, target, 0, &next)
        guard status == noErr, let next else { throw ShortcutError.registration }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        identifier = nextID
        active = shortcut
    }

    enum ShortcutError: LocalizedError {
        case invalid, registration

        var errorDescription: String? {
            switch self {
            case .invalid: "Use a shortcut with a modifier key or an F-key."
            case .registration: "macOS could not register that shortcut. Try a different combination."
            }
        }
    }
}
