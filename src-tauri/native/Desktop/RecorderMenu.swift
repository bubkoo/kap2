import AppKit
import AVFoundation

enum RecorderStatus {
    case ready, selecting, countingDown, starting, recording, saving, paused, pausing, resuming, recovery,
         stopping, stopDelayed, saveDelayed, pauseDelayed, startDelayed
}

@_cdecl("kap2_initialize_recorder_menu")
@MainActor
func kap2InitializeRecorderMenu(_ showPreferences: @escaping @convention(c) () -> Void) {
    RecorderMenu.shared.showPreferences = showPreferences
    AppOptions.shared.initialize()
    RecorderMenu.shared.installApplicationMenu()
    DockQuit.install()
}

@MainActor
final class RecorderMenu: NSObject, NSMenuDelegate {
    static let shared = RecorderMenu()

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let applicationRecordingMenu = NSMenu(title: L10n.text("preferences.recording"))
    private var status = RecorderStatus.ready
    private var statusLabel = L10n.text("recording.ready")
    private var recordingAnimation: Timer?
    private var recordingFrame = 0
    private lazy var recordingFrames = (0..<18).map { frame -> NSImage in
        let pulse = (1 - cos(CGFloat(frame) * .pi / 9)) / 2
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.systemRed.setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 2.7, dy: 2.7))
            ring.lineWidth = 1.4
            ring.stroke()
            let inset = 6.3 - 1.4 * pulse
            NSColor.systemRed.withAlphaComponent(0.75 + 0.25 * pulse).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: inset, dy: inset)).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = L10n.text("preferences.recording")
        return image
    }
    var showPreferences: (() -> Void)?
    private enum Action: Int {
        case prepare, camera, device, pause, stop, discard, preferences, agentAccess, systemAudio, microphoneOff, microphoneDevice, openVideo,
             history, recovery, folder, plugins, toggleRecordPlugin, about, exportHistory, feedback, quit
    }

    private override init() {
        super.init()
        statusItem.autosaveName = "Kap2.Recorder"
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(activateStatusButton)
            let dropView = StatusItemDropView(frame: button.bounds)
            dropView.autoresizingMask = [.width, .height]
            dropView.setAccessibilityElement(false)
            dropView.onDrop = { urls in
                Recorder.shared.dismissPicker()
                Recorder.shared.importRecordings(urls)
            }
            dropView.onClick = { [weak self] event in self?.handleClick(event) }
            button.addSubview(dropView)
        }
        update(.ready)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateRecordingAnimation),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    func update(_ status: RecorderStatus) {
        let previous = self.status
        self.status = status
        let (symbol, label, help) = switch status {
        case .selecting: ("viewfinder", L10n.text("recording.choosingSource"), L10n.text("recording.showControls"))
        case .countingDown: ("timer", L10n.text("recording.countdown"), L10n.text("recording.countdown.clickCancel"))
        case .starting: ("ellipsis.circle", L10n.text("recording.startingShort"), L10n.text("recording.stop"))
        case .recording: ("stop.circle.fill", L10n.text("recording.active"), L10n.text("recording.statusHelp"))
        case .saving: ("ellipsis.circle", L10n.text("recording.saving"), L10n.text("recovery.view"))
        case .paused: ("pause.circle.fill", L10n.text("recording.pausedShort"), L10n.text("recording.resume"))
        case .pausing: ("ellipsis.circle", L10n.text("recording.pausing"), L10n.text("recording.stop"))
        case .resuming: ("ellipsis.circle", L10n.text("recording.resuming"), L10n.text("recording.stop"))
        case .recovery: ("exclamationmark.circle", L10n.text("recovery.available"), L10n.text("recording.showToolbar"))
        case .stopping: ("ellipsis.circle", L10n.text("recording.stopping"), L10n.text("recovery.view"))
        case .stopDelayed: ("exclamationmark.circle", L10n.text("recording.stopDelayed"), L10n.text("recovery.view"))
        case .saveDelayed: ("exclamationmark.circle", L10n.text("recording.saveDelayed"), L10n.text("recovery.view"))
        case .pauseDelayed: ("exclamationmark.circle", L10n.text("recording.pauseDelayed"), L10n.text("recording.stop"))
        case .startDelayed: ("exclamationmark.circle", L10n.text("recording.startDelayed"), L10n.text("recording.stop"))
        case .ready: ("record.circle", L10n.text("recording.ready"), L10n.text("recording.showToolbar"))
        }
        statusLabel = label
        if status != .recording {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
            image?.isTemplate = true
            statusItem.button?.image = image
        }
        statusItem.button?.setAccessibilityLabel("Kap2 · \(label)")
        statusItem.button?.setAccessibilityHelp(help)
        statusItem.button?.toolTip = "Kap2 · \(label)\n\(help)"
        if previous != status { updateRecordingAnimation() }
    }

    @objc private func updateRecordingAnimation() {
        recordingAnimation?.invalidate()
        recordingAnimation = nil
        guard status == .recording else { return }
        recordingFrame = 0
        advanceRecordingFrame()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let timer = Timer(timeInterval: 1.0 / 12, target: self,
                          selector: #selector(advanceRecordingFrame), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        recordingAnimation = timer
    }

    @objc private func advanceRecordingFrame() {
        statusItem.button?.image = recordingFrames[recordingFrame]
        recordingFrame = (recordingFrame + 1) % recordingFrames.count
    }

    @objc private func activateStatusButton() { handleClick(nil) }

    private func handleClick(_ event: NSEvent?) {
        let modifiers = event?.modifierFlags ?? []
        if event?.type == .rightMouseUp || modifiers.contains(.control) {
            guard let button = statusItem.button, statusItem.menu == nil else { return }
            statusItem.menu = makeMenu()
            button.performClick(nil)
            statusItem.menu = nil
        } else {
            let option = modifiers.contains(.option)
            Recorder.shared.afterMenuTracking { Recorder.shared.toggleMenuRecording(option: option) }
        }
    }

    func showOptions(from button: NSView) {
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    func installApplicationMenu() {
        guard let main = NSApp.mainMenu else { return }
        let fileMenu = localizeApplicationMenu(main)
        if let appMenu = main.item(at: 0)?.submenu {
            appMenu.insertItem(item(L10n.text("preferences.menu"), .preferences, key: DesktopShortcut.preferences.key), at: min(1, appMenu.numberOfItems))
            if let quit = appMenu.items.first(where: { $0.action == #selector(NSApplication.terminate(_:)) }) {
                // The application menu and the status menu use the same save-before-exit path.
                quit.target = self
                quit.action = #selector(performAction(_:))
                quit.tag = Action.quit.rawValue
            }
        }
        fileMenu?.insertItem(item(L10n.text("menu.openVideo"), .openVideo, key: DesktopShortcut.openVideo.key), at: 0)
        let recording = NSMenuItem(title: L10n.text("preferences.recording"), action: nil, keyEquivalent: "")
        recording.submenu = applicationRecordingMenu
        applicationRecordingMenu.delegate = self
        main.insertItem(recording, at: min(3, main.numberOfItems))
        menuNeedsUpdate(applicationRecordingMenu)
    }

    private func localizeApplicationMenu(_ menu: NSMenu) -> NSMenu? {
        let close = NSStringFromSelector(#selector(NSWindow.performClose(_:)))
        let menuTitles = [
            close: L10n.text("menu.file"),
            "undo:": L10n.text("menu.edit"),
            "toggleFullScreen:": L10n.text("menu.view"),
            "performMiniaturize:": L10n.text("menu.window")
        ]
        let itemTitles = [
            close: L10n.text("menu.closeWindow"),
            "undo:": L10n.text("menu.undo"),
            "redo:": L10n.text("menu.redo"),
            "cut:": L10n.text("menu.cut"),
            "copy:": L10n.text("menu.copy"),
            "paste:": L10n.text("menu.paste"),
            "selectAll:": L10n.text("menu.selectAll"),
            "toggleFullScreen:": L10n.text("menu.fullScreen"),
            "performMiniaturize:": L10n.text("menu.minimize"),
            "performZoom:": L10n.text("menu.zoom"),
            "hide:": L10n.text("menu.hide"),
            "hideOtherApplications:": L10n.text("menu.hideOthers"),
            "terminate:": L10n.text("menu.quit"),
            "customShowAboutPanel:": L10n.text("menu.about")
        ]
        var fileMenu: NSMenu?
        for item in menu.items {
            guard let submenu = item.submenu else { continue }
            // The File menu is identified by its native Close Window command.
            let firstAction = submenu.items.first?.action.map(NSStringFromSelector)
            if firstAction == close { fileMenu = submenu }
            let title = firstAction.flatMap { menuTitles[$0] }
                ?? (submenu === NSApp.helpMenu ? L10n.text("menu.help") : nil)
            if let title {
                item.title = title
                submenu.title = title
            }
            for command in submenu.items {
                if let action = command.action, let title = itemTitles[NSStringFromSelector(action)] {
                    command.title = title
                } else if let services = NSApp.servicesMenu, command.submenu === services {
                    command.title = L10n.text("menu.services")
                }
            }
        }
        return fileMenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populateMenu(menu, applicationMenu: true)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        populateMenu(menu)
        return menu
    }

    private func populateMenu(_ menu: NSMenu, applicationMenu: Bool = false) {
        menu.autoenablesItems = false
        switch status {
        case .recording, .paused:
            let duration = Recorder.shared.recordedTimecode
            let timing = NSMenuItem(title: status == .recording ? L10n.text("recording.state.elapsed", ["duration": duration]) : L10n.text("recording.state.pausedElapsed", ["duration": duration]),
                                    action: nil, keyEquivalent: "")
            timing.isEnabled = false
            menu.addItem(timing)
            menu.addItem(.separator())
            let shortcut = RecordingHotKey.shared.active(.pause)
            let pause = item(status == .recording ? L10n.text("recording.pause") : L10n.text("recording.resume"), .pause,
                             key: shortcut?.menuKey ?? "")
            if let shortcut { pause.keyEquivalentModifierMask = shortcut.menuModifiers }
            menu.addItem(pause)
            menu.addItem(item(L10n.text("recording.stop"), .stop))
            menu.addItem(.separator())
            menu.addItem(item(L10n.text("recording.discardMenu"), .discard, key: "d"))
        case .ready, .selecting, .recovery:
            if status == .selecting {
                menu.addItem(item(L10n.text("recording.cancelSelection"), .stop))
            } else {
                let shortcut = RecordingHotKey.shared.active(.record)
                let prepare = item(L10n.text("recording.start"), .prepare, key: shortcut?.menuKey ?? "")
                if let shortcut { prepare.keyEquivalentModifierMask = shortcut.menuModifiers }
                menu.addItem(prepare)
            }
            menu.addItem(item(L10n.text("recording.cameraMenu"), .camera))
            menu.addItem(item(L10n.text("recording.usbMenu"), .device))
            menu.addItem(.separator())
            addOptions(to: menu, applicationMenu: applicationMenu)
        case .countingDown:
            addStatusLabel(to: menu)
            menu.addItem(item(L10n.text("recording.cancel"), .stop))
        case .starting, .pausing, .resuming, .pauseDelayed, .startDelayed:
            addStatusLabel(to: menu)
            menu.addItem(item(L10n.text("recording.stop"), .stop))
            menu.addItem(item(L10n.text("recovery.viewMenu"), .recovery))
        case .stopping, .saving, .stopDelayed, .saveDelayed:
            addStatusLabel(to: menu)
            menu.addItem(item(L10n.text("recovery.viewMenu"), .recovery))
        }
        if !applicationMenu {
            menu.addItem(.separator())
            menu.addItem(item(L10n.text("menu.quit"), .quit, key: DesktopShortcut.quit.key))
        }
    }

    private func addOptions(to menu: NSMenu, applicationMenu: Bool) {
        let audio = kap2AudioPreferences()
        let system = item(L10n.text("audio.system"), .systemAudio)
        system.state = audio & 1 == 0 ? .off : .on
        menu.addItem(system)
        menu.addItem(microphoneMenu(enabled: audio & 2 != 0))

        menu.addItem(.separator())
        if !applicationMenu { menu.addItem(item(L10n.text("menu.openVideo"), .openVideo, key: DesktopShortcut.openVideo.key)) }
        let recordingHistory = item(L10n.text("history.recording.title"), .history)
        recordingHistory.isEnabled = RecordingLibrary.shared.hasVisibleEntries
        menu.addItem(recordingHistory)
        let exportHistory = item(L10n.text("history.export.title"), .exportHistory)
        exportHistory.isEnabled = ExportHistory.shared.hasVisibleEntries
        menu.addItem(exportHistory)
        Task { [weak recordingHistory] in
            let available = await RecordingLibrary.shared.refreshHistoryAvailability()
            recordingHistory?.isEnabled = available
        }
        Task { [weak exportHistory] in
            let available = await ExportHistory.shared.refreshHistoryAvailability()
            exportHistory?.isEnabled = available
        }
        let recovery = item(L10n.text("recovery.title"), .recovery)
        recovery.isEnabled = Recorder.shared.recordings.recovery.hasRecoverableRecordings
        menu.addItem(recovery)
        menu.addItem(item(L10n.text("history.recording.openFolder"), .folder))

        menu.addItem(.separator())
        if !applicationMenu {
            menu.addItem(item(L10n.text("preferences.menu"), .preferences, key: DesktopShortcut.preferences.key))
        }
        let agent = item(L10n.text("menu.agentAccess"), .agentAccess)
        agent.state = AgentControl.isEnabled ? .on : .off
        menu.addItem(agent)
        let plugins = KapPlugins.shared
        let services = plugins.services(.record)
        if services.isEmpty {
            menu.addItem(item(L10n.text("plugins.menu"), .plugins))
        } else {
            let pluginsItem = NSMenuItem(title: L10n.text("preferences.plugins"), action: nil, keyEquivalent: "")
            let choices = NSMenu()
            choices.autoenablesItems = false
            for service in services {
                let choice = item(service.title, .toggleRecordPlugin)
                choice.representedObject = service.id
                choice.state = plugins.isEnabled(service) ? .on : .off
                choices.addItem(choice)
            }
            choices.addItem(.separator())
            choices.addItem(item(L10n.text("plugins.manage"), .plugins))
            pluginsItem.submenu = choices
            menu.addItem(pluginsItem)
        }

        menu.addItem(.separator())
        if !applicationMenu { menu.addItem(item(L10n.text("menu.about"), .about)) }
        menu.addItem(item(L10n.text("menu.feedback"), .feedback))
    }

    private func microphoneMenu(enabled: Bool) -> NSMenuItem {
        let microphone = NSMenuItem(title: L10n.text("audio.microphone"), action: nil, keyEquivalent: "")
        let options = NSMenu()
        options.autoenablesItems = false
        let off = item(L10n.text("audio.off"), .microphoneOff)
        off.state = enabled ? .off : .on
        options.addItem(off)
        let devices = MediaInputs.microphones
        let preferred = AppOptions.shared.microphoneID
        let current = devices.contains(where: { $0.uniqueID == preferred }) ? preferred : nil
        let defaultDevice = AVCaptureDevice.default(for: .audio)?.localizedName
        let name = defaultDevice.map { L10n.text("audio.systemDefaultNamed", ["name": $0]) } ?? L10n.text("audio.systemDefault")
        let standard = item(name, .microphoneDevice)
        standard.state = enabled && current == nil ? .on : .off
        options.addItem(standard)
        for device in devices {
            let choice = item(device.localizedName, .microphoneDevice)
            choice.representedObject = device.uniqueID
            choice.state = enabled && current == device.uniqueID ? .on : .off
            options.addItem(choice)
        }
        microphone.submenu = options
        return microphone
    }

    private func addStatusLabel(to menu: NSMenu) {
        let label = NSMenuItem(title: statusLabel, action: nil, keyEquivalent: "")
        label.isEnabled = false
        menu.addItem(label)
        menu.addItem(.separator())
    }

    private func item(_ title: String, _ action: Action, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: key)
        item.target = self
        item.tag = action.rawValue
        return item
    }

    @objc private func performAction(_ item: NSMenuItem) {
        guard let action = Action(rawValue: item.tag) else { return }
        let value = item.representedObject as? String
        let recorder = Recorder.shared
        recorder.afterMenuTracking { [weak self] in
            switch action {
            case .prepare: recorder.chooseRegion()
            case .camera: recorder.chooseMedia(.camera)
            case .device: recorder.chooseMedia(.device)
            case .pause: recorder.togglePause()
            case .stop: recorder.stop()
            case .discard: recorder.discardRecording()
            case .systemAudio: changeAudioPreferences { $0 ^ 1 }
            case .microphoneOff: changeAudioPreferences { $0 & ~2 }
            case .microphoneDevice: AppOptions.shared.selectMicrophone(value, enable: true)
            case .preferences:
                recorder.dismissPicker()
                self?.showPreferences?()
            case .agentAccess: AgentControl.isEnabled.toggle()
            case .openVideo:
                recorder.dismissPicker()
                recorder.chooseVideo()
            case .history:
                recorder.dismissPicker()
                recorder.showHistory()
            case .recovery:
                recorder.dismissPicker()
                recorder.showRecovery()
            case .folder:
                recorder.dismissPicker()
                recorder.openRecordings()
            case .plugins:
                recorder.dismissPicker()
                KapPluginPreferences.shared.present()
            case .toggleRecordPlugin:
                guard let service = KapPlugins.shared.service(value, kind: .record) else { return }
                KapPluginPreferences.shared.toggleFromMenu(service)
            case .about:
                recorder.dismissPicker()
                NSApp.activate(ignoringOtherApps: true)
                NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Kap2"])
            case .exportHistory:
                recorder.dismissPicker()
                ExportHistoryWindow.shared.present()
            case .feedback:
                recorder.dismissPicker()
                if let url = URL(string: "https://github.com/bubkoo/kap2/issues/new") { NSWorkspace.shared.open(url) }
            case .quit: recorder.quit()
            }
        }
    }
}

@MainActor
private final class StatusItemDropView: FileDropView {
    var onClick: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { (superview as? NSButton)?.highlight(true) }

    override func mouseUp(with event: NSEvent) {
        (superview as? NSButton)?.highlight(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(event) }
    }

    override func rightMouseDown(with event: NSEvent) {}

    override func rightMouseUp(with event: NSEvent) { onClick?(event) }
}
