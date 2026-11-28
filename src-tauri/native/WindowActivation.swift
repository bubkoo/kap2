import AppKit
@preconcurrency import ApplicationServices
import ScreenCaptureKit

enum WindowActivation {
    enum Result { case raised, needsAccessibility, unavailable }

    @MainActor
    static func bringForward(_ window: SCWindow, requestAccess: Bool) async -> Result {
        guard let pid = window.owningApplication?.processID,
              let owner = NSRunningApplication(processIdentifier: pid) else { return .unavailable }
        let id = window.windowID
        let title = window.title
        let raise = Task.detached(priority: .userInitiated) {
            raiseWindow(id, owner: pid, title: title)
        }
        let result = await withTaskCancellationHandler {
            await raise.value
        } onCancel: {
            raise.cancel()
        }
        guard !Task.isCancelled else { return .unavailable }
        if result == .needsAccessibility, requestAccess {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        guard result == .raised, !owner.isActive else { return result }
        guard NSApp.isActive else { return .unavailable }
        NSApp.yieldActivation(to: owner)
        return owner.activate(from: .current, options: []) ? .raised : .unavailable
    }

    private static func raiseWindow(_ id: CGWindowID, owner: pid_t, title: String?) -> Result {
        guard let descriptions = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return .unavailable
        }
        let siblings = descriptions.filter {
            $0[kCGWindowOwnerPID as String] as? Int32 == owner && $0[kCGWindowLayer as String] as? Int == 0
        }
        guard let target = siblings.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }) else {
            return .unavailable
        }
        // When this is already the app's front window, app activation is enough.
        if siblings.first?[kCGWindowNumber as String] as? CGWindowID == id { return .raised }
        guard AXIsProcessTrusted() else { return .needsAccessibility }
        guard let bounds = target[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return .unavailable }
        let name = target[kCGWindowName as String] as? String ?? title

        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return .unavailable }

        let attributes = [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute] as CFArray
        var matchingFrames: [AXUIElement] = []
        var matchingTitles: [AXUIElement] = []
        for window in windows {
            guard !Task.isCancelled else { return .unavailable }
            AXUIElementSetMessagingTimeout(window, 0.25)
            var values: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(window, attributes, [], &values)
            if status == .cannotComplete { return .unavailable }
            guard status == .success, let fields = values as? [Any], fields.count == 4,
                  fields[3] as? Bool != true, matchesFrame(frame, position: fields[1], size: fields[2]) else { continue }
            matchingFrames.append(window)
            if let name, !name.isEmpty, fields[0] as? String == name { matchingTitles.append(window) }
        }

        // Public Accessibility attributes do not expose the capture window ID.
        let matches = matchingTitles.isEmpty ? matchingFrames : matchingTitles
        guard matches.count == 1, let match = matches.first, !Task.isCancelled else { return .unavailable }
        guard AXUIElementPerformAction(match, kAXRaiseAction as CFString) == .success else { return .unavailable }
        AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
        return .raised
    }

    private static func matchesFrame(_ frame: CGRect, position: Any, size: Any) -> Bool {
        guard CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID() else { return false }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return false }
        let tolerance: CGFloat = 2
        return abs(frame.minX - origin.x) <= tolerance && abs(frame.minY - origin.y) <= tolerance
            && abs(frame.width - extent.width) <= tolerance && abs(frame.height - extent.height) <= tolerance
    }
}
