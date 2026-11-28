import AppKit
import UniformTypeIdentifiers

@MainActor
private final class RecoveryList: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
final class RecoveryWindow: NSWindowController {
    private let recovery: RecordingRecovery
    private let onOpen: (URL) -> Void
    private let onStop: () -> Void
    private let onQuit: () -> Void
    private let list = RecoveryList(frame: CGRect(x: 0, y: 0, width: 680, height: 1))
    private let scroll = NSScrollView()
    private let footer = NSTextField(wrappingLabelWithString: "")
    private let quit = NSButton()
    private var localIssue: String?

    init(recovery: RecordingRecovery, onOpen: @escaping (URL) -> Void,
         onStop: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.recovery = recovery
        self.onOpen = onOpen
        self.onStop = onStop
        self.onQuit = onQuit
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Kap2 · Recording Recovery"
        window.minSize = NSSize(width: 600, height: 400)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1)
        window.isReleasedWhenClosed = false
        window.center()

        let title = NSTextField(labelWithString: "Recording Recovery")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: "Recover completed segments after an interruption. Unfinished files are kept unchanged.")
        hint.textColor = .secondaryLabelColor
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        list.autoresizingMask = [.width]
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        footer.textColor = .secondaryLabelColor
        footer.maximumNumberOfLines = 4
        quit.title = "Quit and Recover Later"
        quit.target = self
        quit.action = #selector(quitLater)
        let folder = NSButton(title: "Open Recovery Folder", target: self, action: #selector(openRoot))
        let actions = NSStackView(views: [folder, NSView(), quit])
        actions.spacing = 10
        let content = NSStackView(views: [title, hint, scroll, footer, actions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(content)
        window.contentView = root
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            hint.widthAnchor.constraint(equalTo: content.widthAnchor),
            footer.widthAnchor.constraint(equalTo: content.widthAnchor),
            actions.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
            name: RecordingRecovery.changed, object: recovery)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        reload()
    }

    @objc private func changed() { if window?.isVisible == true { reload() } }
    @objc private func quitLater() { onQuit() }
    @objc private func stopRecording() { onStop() }
    @objc private func openRoot() {
        do {
            try FileManager.default.createDirectory(at: recovery.directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard NSWorkspace.shared.open(recovery.directory) else { throw CocoaError(.fileReadUnknown) }
        } catch { localIssue = "Could not open the recovery folder. \(error.localizedDescription)"; reload() }
    }

    private func id(_ sender: NSButton) -> UUID? { sender.identifier.flatMap { UUID(uuidString: $0.rawValue) } }

    @objc private func recover(_ sender: NSButton) {
        guard let id = id(sender), let record = recovery.records[id] else { return }
        if let output = record.output { onOpen(output.url); return }
        localIssue = nil
        do { try recovery.save(id) } catch { localIssue = error.localizedDescription; reload() }
    }

    @objc private func saveAs(_ sender: NSButton) {
        guard let id = id(sender), let record = recovery.records[id], let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = record.destination.deletingPathExtension().lastPathComponent + "-recovered.mp4"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            // Publication is exclusive even if the save panel offers to replace a file.
            do { localIssue = nil; try recovery.save(id, to: url) }
            catch { localIssue = error.localizedDescription; reload() }
        }
    }

    @objc private func cancel(_ sender: NSButton) { if let id = id(sender) { recovery.cancel(id) } }
    @objc private func openFolder(_ sender: NSButton) {
        if let id = id(sender), !NSWorkspace.shared.open(recovery.folder(id)) {
            localIssue = "Could not open this recording's recovery folder. Check its location and permissions."
            reload()
        }
    }

    private func button(_ title: String, _ id: UUID, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        return button
    }

    private func reload() {
        let origin = scroll.contentView.bounds.origin
        for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
        let records = recovery.pending
        if records.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "No interrupted recordings. Your completed recordings are in Recording History.")
            empty.textColor = .secondaryLabelColor
            list.addArrangedSubview(empty)
            empty.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -16).isActive = true
        }
        for record in records {
            let active = recovery.activeCaptureID == record.id
            let saving = recovery.isSaving(record.id)
            let name = NSTextField(labelWithString: record.destination.lastPathComponent)
            name.lineBreakMode = .byTruncatingMiddle
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let state: String
            if saving {
                if recovery.cancelRequested.contains(record.id) { state = "Cancel requested · Waiting for the save to finish" }
                else if recovery.stalled.contains(record.id) { state = "Saving is taking longer than expected · Originals protected" }
                else if let value = recovery.progress[record.id] { state = "Saving · \(Int(value * 100))%" }
                else { state = "Preparing save…" }
            } else if record.output != nil { state = "Recovered" }
            else if active {
                state = switch record.phase {
                case .starting: "Starting recording"
                case .pausing: "Finishing the current segment"
                case .paused: "Recording paused"
                case .resuming: "Resuming recording"
                case .stopping, .failed: "Waiting for macOS · Completed segments protected"
                default: "Recording is still active"
                }
            } else { state = record.phase == .failed ? "Recovery needs attention" : "Interrupted recording" }
            let stateLabel = NSTextField(wrappingLabelWithString: state)
            stateLabel.font = .systemFont(ofSize: 12, weight: .medium)
            stateLabel.textColor = recovery.stalled.contains(record.id) || active ? .systemOrange : .secondaryLabelColor
            let counts = NSTextField(labelWithString: "\(record.completedCount) completed · \(record.unfinishedCount) unfinished")
            counts.font = .systemFont(ofSize: 11)
            counts.textColor = .secondaryLabelColor
            var issue = record.issue ?? ""
            if active && record.unfinishedCount > 0 && record.issue != nil {
                issue += "\nIf macOS is still recording, use its purple recording control to stop it."
            }
            let detail = NSTextField(wrappingLabelWithString: issue.trimmingCharacters(in: .whitespacesAndNewlines))
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            let labels = NSStackView(views: [name, stateLabel, counts, detail])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 7
            labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let primary = button(record.output != nil ? "Open Video" : (record.phase == .failed ? "Retry Save" : "Recover"), record.id, #selector(recover(_:)))
            primary.isEnabled = record.output != nil || (!recovery.isSaving && recovery.activeCaptureID == nil && record.completedCount > 0)
            let alternate = button("Save As…", record.id, #selector(saveAs(_:)))
            alternate.isHidden = record.output != nil || active || saving
            alternate.isEnabled = record.output == nil && primary.isEnabled
            primary.isHidden = active || saving
            let cancel = button(recovery.cancelRequested.contains(record.id) ? "Canceling…" : "Cancel Save", record.id, #selector(cancel(_:)))
            cancel.isHidden = !saving
            cancel.isEnabled = !recovery.cancelRequested.contains(record.id)
            let stop = NSButton(title: "Stop Recording", target: self, action: #selector(stopRecording))
            stop.isHidden = !active || record.phase == .stopping || record.phase == .failed
            let actions = NSStackView(views: [primary, alternate, cancel, stop, button("Open Folder", record.id, #selector(openFolder(_:)))])
            actions.orientation = .vertical
            actions.alignment = .leading
            actions.spacing = 6
            let row = NSStackView(views: [labels, actions])
            row.spacing = 14
            row.alignment = .top
            row.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            row.wantsLayer = true
            row.layer?.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 1).cgColor
            row.layer?.cornerRadius = 20
            list.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -16),
                actions.widthAnchor.constraint(equalToConstant: 110),
                labels.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -156),
                name.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
                stateLabel.widthAnchor.constraint(equalTo: labels.widthAnchor),
                detail.widthAnchor.constraint(equalTo: labels.widthAnchor)
            ])
        }
        footer.stringValue = ([localIssue].compactMap { $0 } + recovery.loadIssues).joined(separator: "\n")
        quit.isHidden = recovery.activeCaptureID == nil && !recovery.isSaving
        list.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(1, list.fittingSize.height)))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(origin.y, max(0, list.frame.height - scroll.contentSize.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
