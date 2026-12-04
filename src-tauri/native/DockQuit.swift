import AppKit
import CoreServices

@MainActor
enum DockQuit {
    private static let eventClass = AEEventClass(kCoreEventClass)
    private static let eventID = AEEventID(kAEQuitApplication)
    private static var appKitHandler: AEEventHandlerUPP?
    private static var appKitContext: UnsafeMutableRawPointer?

    static func install() {
        guard appKitHandler == nil else { return }
        var handler: AEEventHandlerUPP?
        var context: UnsafeMutableRawPointer?
        // AppKit installs its quit handler before applicationDidFinishLaunching.
        guard AEGetEventHandler(eventClass, eventID, &handler, &context, false) == noErr,
              let handler,
              AEInstallEventHandler(eventClass, eventID, handleQuit, nil, false) == noErr else { return }
        appKitHandler = handler
        appKitContext = context
    }

    private static let handleQuit: AEEventHandlerUPP = { event, reply, _ in
        // AppKit dispatches these callbacks on the main thread. The descriptors
        // are borrowed from that callback and used synchronously.
        nonisolated(unsafe) let event = event
        nonisolated(unsafe) let reply = reply
        return MainActor.assumeIsolated {
            if let event, isDockQuit(event) {
                closeCurrentWindow()
                return OSErr(noErr)
            }
            return appKitHandler?(event, reply, appKitContext) ?? OSErr(errAEEventNotHandled)
        }
    }

    private static func isDockQuit(_ event: UnsafePointer<AppleEvent>) -> Bool {
        // A quit reason is used for system-wide actions such as logout and restart.
        guard AESizeOfParam(event, AEKeyword(kAEQuitReason), nil, nil) == errAEDescNotFound else { return false }
        var sender: pid_t = 0
        guard AEGetAttributePtr(event, AEKeyword(keySenderPIDAttr), DescType(typeSInt32), nil,
                                &sender, MemoryLayout<pid_t>.size, nil) == noErr, sender > 0 else { return false }
        return NSRunningApplication(processIdentifier: sender)?.bundleIdentifier == "com.apple.dock"
    }

    static func closeCurrentWindow() {
        if let modal = NSApp.modalWindow {
            if modal.styleMask.contains(.closable) { modal.performClose(nil) }
            return
        }

        func isClosable(_ window: NSWindow) -> Bool {
            window.styleMask.contains(.closable) && (window.isMiniaturized || (window.isVisible && window.canBecomeMain))
        }

        // Opening the Dock menu can leave Kap2 without a key or main window.
        let current = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.first(where: isClosable)
            ?? NSApp.orderedWindows.first(where: isClosable)
            ?? NSApp.windows.first { $0.isMiniaturized && isClosable($0) }
        current?.performClose(nil)
        kap2RestoreMenuBarModeIfIdle()
    }
}
