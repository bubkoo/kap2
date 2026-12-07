import Carbon

@MainActor
final class RecordingHotKey {
    static let shared = RecordingHotKey()

    enum Action: CaseIterable { case record, pause }

    private struct Registration {
        let shortcut: RecordingShortcut
        let reference: EventHotKeyRef
        let identifier: UInt32
    }

    private static let signature: OSType = 0x4B415032
    private var handler: EventHandlerRef?
    private var registrations: [Action: Registration] = [:]
    private var identifier: UInt32 = 0

    func active(_ action: Action) -> RecordingShortcut? { registrations[action]?.shortcut }

    func apply(record: RecordingShortcut?, pause: RecordingShortcut?) throws {
        if let record, record == pause { throw ShortcutError.conflict }
        let target = GetApplicationEventTarget()
        var next: [Action: Registration] = [:]
        var added: [Registration] = []
        do {
            for (action, shortcut) in [(Action.record, record), (.pause, pause)] {
                guard let shortcut else { continue }
                if let existing = registrations.values.first(where: { $0.shortcut == shortcut }) {
                    next[action] = existing
                } else {
                    let registration = try register(shortcut, on: target)
                    added.append(registration)
                    next[action] = registration
                }
            }
        } catch {
            for registration in added { UnregisterEventHotKey(registration.reference) }
            throw error
        }
        for registration in registrations.values where !next.values.contains(where: { $0.identifier == registration.identifier }) {
            UnregisterEventHotKey(registration.reference)
        }
        registrations = next
    }

    private func register(_ shortcut: RecordingShortcut, on target: EventTargetRef?) throws -> Registration {
        guard shortcut.isValid, let key = shortcut.keyCode else { throw ShortcutError.invalid }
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
                Task { @MainActor in RecordingHotKey.shared.perform(id) }
                return noErr
            }, 1, &type, nil, &handler)
            guard status == noErr else { throw ShortcutError.registration }
        }
        identifier &+= 1
        let id = EventHotKeyID(signature: Self.signature, id: identifier)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(key, shortcut.modifiers, id, target, 0, &reference)
        guard status == noErr, let reference else { throw ShortcutError.registration }
        return Registration(shortcut: shortcut, reference: reference, identifier: identifier)
    }

    private func perform(_ id: UInt32) {
        switch registrations.first(where: { $0.value.identifier == id })?.key {
        case .record: Recorder.shared.toggleMenuRecording(shortcut: true)
        case .pause: Recorder.shared.togglePause()
        case nil: break
        }
    }

    enum ShortcutError: Kap2DisplayError {
        case invalid, conflict, registration

        var localizationKey: String {
            switch self {
            case .invalid: "preferences.shortcut.invalid"
            case .conflict: "preferences.shortcut.conflict"
            case .registration: "preferences.shortcut.registration"
            }
        }
    }
}
