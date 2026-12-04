import AppKit
import AVFoundation

@MainActor
final class MediaSourcePicker: NSWindowController, NSWindowDelegate {
    private static let panelWidth: CGFloat = 400
    let mode: MediaCaptureMode
    private let video = Kap2ActionPopUpButton()
    private let microphone = Kap2ActionPopUpButton()
    private let record = Kap2ActionButton()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var chosen: MediaCaptureTarget?
    private var observers: [NSObjectProtocol] = []
    private let complete: (MediaCaptureTarget?) -> Void

    init(mode: MediaCaptureMode, complete: @escaping (MediaCaptureTarget?) -> Void) {
        self.mode = mode
        self.complete = complete
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: Self.panelWidth, height: 152),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: panel)
        setCenteredWindowTitle(mode == .camera ? L10n.text("recording.camera") : L10n.text("recording.usb"), on: panel)
        panel.backgroundColor = .windowBackgroundColor
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let videoLabel = NSTextField(labelWithString: mode == .camera ? L10n.text("recording.cameraLabel") : L10n.text("recording.deviceLabel"))
        let microphoneLabel = NSTextField(labelWithString: L10n.text("audio.microphone"))
        let videoRow = row(videoLabel, video)
        let audioRow = row(microphoneLabel, microphone)
        notice.textColor = .secondaryLabelColor
        notice.isHidden = true
        let inputViews: [NSView] = mode == .camera ? [videoRow, audioRow] : [videoRow, notice]
        let source = Kap2SurfaceStack(views: inputViews)
        source.orientation = .vertical
        source.alignment = .leading
        source.spacing = 6
        source.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        source.style(cornerRadius: 16)

        let cancel = Kap2ActionButton(title: L10n.text("common.cancel"), target: self, action: #selector(cancelSelection))
        DesktopShortcut.escape.bind(cancel)
        record.title = L10n.text("recording.record")
        record.target = self
        record.action = #selector(selectInputs)
        DesktopShortcut.accept.bind(record)
        record.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let refreshButton = Kap2ActionButton(title: L10n.text("common.refresh"), target: self, action: #selector(refresh))
        if mode == .device { DesktopShortcut.refresh.bind(refreshButton) }
        let actions = NSStackView(views: mode == .camera ? [spacer, cancel, record] : [refreshButton, spacer, cancel, record])
        actions.spacing = 8
        actions.alignment = .centerY
        let content = NSStackView(views: [source, actions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        let inset: CGFloat = 16
        content.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        panel.contentView = content
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            source.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * inset),
            actions.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * inset)
        ] + inputViews.map { $0.widthAnchor.constraint(equalTo: source.widthAnchor, constant: -24) })
        if mode == .camera {
            videoLabel.widthAnchor.constraint(equalTo: microphoneLabel.widthAnchor).isActive = true
        }
        panel.initialFirstResponder = video

        let settings = SettingsStore.shared.current
        reload(videoID: mode == .camera ? settings.cameraOnlyVideoDevice : settings.usbScreenDevice,
               microphoneID: settings.cameraOnlyMicrophoneDevice)
        panel.center()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        complete(chosen)
    }

    private func row(_ label: NSTextField, _ control: NSPopUpButton) -> NSStackView {
        control.setAccessibilityLabel(label.stringValue)
        control.cell?.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, control])
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    @objc private func refresh() {
        guard window?.isVisible == true else { return }
        reload(videoID: selectedID(video), microphoneID: selectedID(microphone))
    }

    private func reload(videoID: String?, microphoneID: String?) {
        let usbAvailable = mode == .camera || MediaInputs.enableUSBDevices()
        let inputs = mode == .camera ? MediaInputs.cameras : usbAvailable ? MediaInputs.usbDevices : []
        let noSource = mode == .camera ? L10n.text("recording.noCamera") : L10n.text("recording.noUSB")
        fill(video, with: inputs, placeholder: inputs.isEmpty ? noSource : nil)
        let fallback = mode == .camera ? AVCaptureDevice.default(for: .video)?.uniqueID : nil
        video.select(item(for: videoID, in: video) ?? item(for: fallback, in: video) ?? video.itemArray.first)
        if mode == .camera {
            fill(microphone, with: MediaInputs.microphones, placeholder: "None")
            microphone.select(item(for: microphoneID, in: microphone) ?? microphone.itemArray.first)
        } else {
            notice.stringValue = usbAvailable
                ? L10n.text("recording.usbConnect")
                : L10n.text("recording.usbUnavailable")
            notice.isHidden = !inputs.isEmpty
        }
        video.isEnabled = !inputs.isEmpty
        record.isEnabled = selectedID(video) != nil
        if let window, let content = window.contentView {
            window.setContentSize(NSSize(width: Self.panelWidth, height: ceil(content.fittingSize.height)))
        }
    }

    private func item(for id: String?, in menu: NSPopUpButton) -> NSMenuItem? {
        guard let id else { return nil }
        return menu.itemArray.first { ($0.representedObject as? String) == id }
    }

    private func fill(_ menu: NSPopUpButton, with devices: [AVCaptureDevice], placeholder: String?) {
        menu.removeAllItems()
        if let placeholder { menu.addItem(withTitle: placeholder) }
        for device in devices.sorted(by: { $0.localizedName.localizedStandardCompare($1.localizedName) == .orderedAscending }) {
            // NSMenu can have equal titles. Add the item directly to retain distinct device IDs.
            let item = NSMenuItem(title: device.localizedName, action: nil, keyEquivalent: "")
            item.representedObject = device.uniqueID
            menu.menu?.addItem(item)
        }
    }

    private func selectedID(_ menu: NSPopUpButton) -> String? { menu.selectedItem?.representedObject as? String }

    @objc private func cancelSelection() { close() }

    @objc private func selectInputs() {
        guard let videoID = selectedID(video) else { return }
        let microphoneID = mode == .camera ? selectedID(microphone) : nil
        do {
            try SettingsStore.shared.update {
                if mode == .camera {
                    $0.cameraOnlyVideoDevice = videoID
                    $0.cameraOnlyMicrophoneDevice = microphoneID
                } else {
                    $0.usbScreenDevice = videoID
                }
            }
        } catch { AppOptions.shared.publish(issue: L10n.describe(error)) }
        chosen = MediaCaptureTarget(mode: mode, videoID: videoID, microphoneID: microphoneID)
        close()
    }
}
