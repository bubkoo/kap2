import AppKit

@_cdecl("kap2_reopen")
@MainActor
func kap2Reopen(_ hasVisibleWindows: Bool) {
    // A background launch can also send a reopen event.
    guard NSApp.isActive else { return }
    let recorder = Recorder.shared
    if !reopenMinimizedWindow(), !hasVisibleWindows {
        recorder.chooseRegion()
    }
}

@_cdecl("kap2_present_dock_window")
@MainActor
func kap2PresentDockWindow(_ pointer: UnsafeMutableRawPointer) {
    presentDockWindow(Unmanaged<NSWindow>.fromOpaque(pointer).takeUnretainedValue())
}

@MainActor
func presentDockWindow(_ window: NSWindow) {
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    NSApp.activate(ignoringOtherApps: true)
    if window.isMiniaturized {
        // AppKit orders the window during restoration.
        window.deminiaturize(nil)
    } else {
        window.makeKeyAndOrderFront(nil)
    }
}

@_cdecl("kap2_restore_menu_bar_mode_if_idle")
@MainActor
func kap2RestoreMenuBarModeIfIdle() {
    guard NSApp.activationPolicy() == .regular else { return }
    // Wait for the window to leave the screen before checking for other open windows.
    DispatchQueue.main.async {
        guard NSApp.activationPolicy() == .regular, NSApp.modalWindow == nil else { return }
        let hasOpenWindow = NSApp.windows.contains { window in
            window.isMiniaturized || (window.isVisible && window.canBecomeMain)
        }
        if !hasOpenWindow { NSApp.setActivationPolicy(.accessory) }
    }
}

@MainActor
private func reopenMinimizedWindow() -> Bool {
    guard NSApp.activationPolicy() == .regular,
          !NSApp.orderedWindows.contains(where: { $0.canBecomeMain && $0.isVisible }),
          let window = NSApp.windows.first(where: \.isMiniaturized) else { return false }
    presentDockWindow(window)
    return true
}
