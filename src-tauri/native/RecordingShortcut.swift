import Carbon

@MainActor
private var shortcut: EventHotKeyRef?

@MainActor
private var shortcutHandler: EventHandlerRef?

@_cdecl("kap2_register_recording_shortcut")
@MainActor
func kap2RegisterRecordingShortcut() -> Bool {
    if shortcut != nil { return true }
    let target = GetApplicationEventTarget()
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let id = EventHotKeyID(signature: 0x4B415032, id: 1)
    let installed = InstallEventHandler(target, { _, event, _ in
        var received = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &received)
        guard status == noErr, received.signature == 0x4B415032, received.id == 1 else {
            return OSStatus(eventNotHandledErr)
        }
        Task { @MainActor in Recorder.shared.toggleMenuRecording(shortcut: true) }
        return noErr
    }, 1, &type, nil, &shortcutHandler)
    guard installed == noErr else { return false }

    let registered = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(optionKey | shiftKey),
                                        id, target, 0, &shortcut)
    if registered != noErr, let shortcutHandler {
        RemoveEventHandler(shortcutHandler)
    }
    return registered == noErr
}
