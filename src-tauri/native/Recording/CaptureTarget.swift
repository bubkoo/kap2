import AppKit
import ColorSync
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct DisplayCaptureTarget: Codable, Equatable {
    let uuid: String
    let size: CGSize
    let area: CGRect?

    static func id(for display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func matches(uuid currentID: String?, size currentSize: CGSize) -> Bool {
        guard !uuid.isEmpty, uuid == currentID, currentSize.width > 0, currentSize.height > 0 else { return false }
        guard let area else { return true }
        return size == currentSize && [area.minX, area.minY, area.width, area.height].allSatisfy(\.isFinite)
            && AreaGeometry.isRecordable(area)
            && CGRect(origin: .zero, size: currentSize).contains(area)
    }

    func displayID(in displays: [CGDirectDisplayID]) -> CGDirectDisplayID? {
        displays.first { matches(uuid: Self.id(for: $0), size: CGDisplayBounds($0).size) }
    }
}

extension NSScreen {
    var captureDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

struct WindowCaptureTarget: Hashable {
    let id: CGWindowID
    let owner: pid_t
    let title: String?

    @MainActor
    static func isRecordable(_ window: SCWindow) -> Bool {
        guard window.windowLayer == 0, window.frame.width >= 80, window.frame.height >= 60,
              let application = window.owningApplication, application.processID != ProcessInfo.processInfo.processIdentifier,
              let running = NSRunningApplication(processIdentifier: application.processID) else { return false }
        return running.activationPolicy != .prohibited
            && (running.activationPolicy == .regular || !(window.title ?? "").isEmpty)
    }

    func matches(_ window: SCWindow, requireSameTitle: Bool) -> Bool {
        window.windowID == id && window.owningApplication?.processID == owner
            && (!requireSameTitle || window.title == title)
    }
}

enum CaptureTarget {
    case display(DisplayCaptureTarget)
    case window(WindowCaptureTarget)

    enum Source {
        case display(SCDisplay, CGRect?)
        case window(SCWindow)
    }

    init?(selection: CaptureRegion) {
        switch selection {
        case let .display(id, area):
            guard CGDisplayIsActive(id) != 0, let uuid = DisplayCaptureTarget.id(for: id) else { return nil }
            let size = CGDisplayBounds(id).size
            let target = DisplayCaptureTarget(uuid: uuid, size: size, area: area)
            guard target.matches(uuid: uuid, size: size) else { return nil }
            self = .display(target)
        case let .window(window):
            guard let owner = window.owningApplication?.processID else { return nil }
            self = .window(WindowCaptureTarget(id: window.windowID, owner: owner, title: window.title))
        }
    }

    func resolve(in content: SCShareableContent, requireSameTitle: Bool = false) -> Source? {
        switch self {
        case let .display(target):
            guard let display = content.displays.first(where: {
                target.matches(uuid: DisplayCaptureTarget.id(for: $0.displayID), size: $0.frame.size)
            }) else { return nil }
            return .display(display, target.area)
        case let .window(target):
            guard let window = content.windows.first(where: { target.matches($0, requireSameTitle: requireSameTitle) }) else {
                return nil
            }
            return .window(window)
        }
    }
}

@MainActor
final class RecentCaptureTarget {
    private let defaults: UserDefaults
    private let key = "lastRecordingDisplay"
    private let areasKey = "recentRecordingAreas"
    private(set) var target: CaptureTarget?
    private var areas: [DisplayCaptureTarget] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: areasKey),
           let stored = try? JSONDecoder().decode([DisplayCaptureTarget].self, from: data) {
            areas = Array(stored.prefix(5))
        }
        if let data = defaults.data(forKey: key), let display = try? JSONDecoder().decode(DisplayCaptureTarget.self, from: data) {
            target = .display(display)
            if areas.isEmpty, display.area != nil {
                areas = [display]
                defaults.set(try? JSONEncoder().encode(areas), forKey: areasKey)
            }
        }
    }

    func availableAreas(in displays: [CGDirectDisplayID]) -> [(display: CGDirectDisplayID, rect: CGRect)] {
        areas.compactMap { target in
            guard let area = target.area, let display = target.displayID(in: displays) else { return nil }
            return (display, area)
        }
    }

    func remember(_ target: CaptureTarget) {
        self.target = target
        switch target {
        case .display(let display):
            defaults.set(try? JSONEncoder().encode(display), forKey: key)
            if display.area != nil {
                areas.removeAll { $0 == display }
                areas.insert(display, at: 0)
                if areas.count > 5 { areas.removeLast(areas.count - 5) }
                defaults.set(try? JSONEncoder().encode(areas), forKey: areasKey)
            }
        case .window:
            // Window IDs are temporary. Selecting a window replaces the old display target,
            // so a restart can't unexpectedly capture a previously selected whole screen.
            defaults.removeObject(forKey: key)
        }
    }
}
