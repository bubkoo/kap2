import AppKit

@MainActor
final class KapPluginConfigSheet: NSWindowController {
    private typealias Field = KapPluginConfiguration.Field

    private struct Binding {
        let name: String
        let read: () throws -> Any?
    }

    private let groups: [KapPluginConfiguration.Group]
    private var values: [String: Any]
    private let save: (String) async throws -> Void
    private let tabs = NSSegmentedControl()
    private let form = NSStackView()
    private let formScroll = NSScrollView()
    private let jsonScroll = NSTextView.scrollableTextView()
    private let switchMode = NSButton()
    private let saveButton = NSButton()
    private let cancelButton = NSButton()
    private let issue = NSTextField(wrappingLabelWithString: "")
    private var bindings: [Binding] = []
    private var groupIndex = 0
    private var jsonMode = false
    private var saving = false

    private var jsonEditor: NSTextView? { jsonScroll.documentView as? NSTextView }

    init(name: String, configuration: KapPluginConfiguration, save: @escaping (String) async throws -> Void) {
        groups = configuration.groups
        values = configuration.values
        self.save = save
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 470, height: 390),
            styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: panel)
        setCenteredWindowTitle("Configure \(name)", on: panel)
        panel.isReleasedWhenClosed = false

        tabs.segmentCount = groups.count
        for (index, group) in groups.enumerated() { tabs.setLabel(group.title, forSegment: index) }
        if !groups.isEmpty { tabs.selectedSegment = groupIndex }
        tabs.trackingMode = .selectOne
        tabs.segmentStyle = .rounded
        tabs.setAccessibilityLabel("Plugin services")
        tabs.target = self
        tabs.action = #selector(changeGroup)

        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        form.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedConfigView()
        document.addSubview(form)
        formScroll.documentView = document
        formScroll.drawsBackground = false
        formScroll.hasVerticalScroller = true
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: formScroll.contentView.widthAnchor),
            form.topAnchor.constraint(equalTo: document.topAnchor),
            form.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            form.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        jsonEditor?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        jsonEditor?.isAutomaticQuoteSubstitutionEnabled = false
        jsonEditor?.isAutomaticDashSubstitutionEnabled = false
        jsonEditor?.setAccessibilityLabel("Plugin configuration JSON")

        let body = Kap2SurfaceStack(frame: .zero)
        body.style(cornerRadius: 14)
        body.layer?.masksToBounds = true
        for view in [formScroll, jsonScroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                view.topAnchor.constraint(equalTo: body.topAnchor),
                view.bottomAnchor.constraint(equalTo: body.bottomAnchor)
            ])
        }

        issue.textColor = .systemRed
        issue.maximumNumberOfLines = 3
        issue.isHidden = true
        switchMode.target = self
        switchMode.action = #selector(switchEditingMode)
        saveButton.title = "Save"
        saveButton.keyEquivalent = "\r"
        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(commit)
        cancelButton.title = "Cancel"
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [switchMode, spacer, cancelButton, saveButton])
        buttons.alignment = .centerY
        buttons.spacing = 8

        let content = NSStackView(views: [tabs, body, issue, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(content)
        panel.contentView = root
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            buttons.widthAnchor.constraint(equalTo: content.widthAnchor),
            issue.widthAnchor.constraint(equalTo: content.widthAnchor),
            body.widthAnchor.constraint(equalTo: content.widthAnchor),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            tabs.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor)
        ])
        rebuildFields()
        setMode(json: groups.isEmpty)
    }

    required init?(coder: NSCoder) { nil }

    private func setMode(json: Bool) {
        jsonMode = json
        if json { jsonEditor?.string = (try? KapPluginConfiguration.json(values)) ?? "{}" }
        formScroll.isHidden = json
        jsonScroll.isHidden = !json
        tabs.isHidden = json || groups.count < 2
        switchMode.isHidden = groups.isEmpty
        switchMode.title = json ? "Show Fields" : "Edit JSON…"
    }

    private func rebuildFields() {
        for view in form.arrangedSubviews {
            form.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        bindings.removeAll()
        guard groups.indices.contains(groupIndex) else { return }
        let group = groups[groupIndex]
        if let summary = group.description, !summary.isEmpty { add(makeDetail(summary)) }
        for field in group.fields {
            let initial = values[field.name]
            let title = NSTextField(labelWithString: field.title)
            title.font = .systemFont(ofSize: 13, weight: .medium)
            let editor = makeEditor(field: field, initial: initial)
            editor.view.setAccessibilityLabel(field.title)
            bindings.append(Binding(name: field.name, read: editor.value))
            let details = NSStackView(views: [title])
            details.orientation = .vertical
            details.alignment = .leading
            details.spacing = 3
            let help = [field.description, field.required ? "Required" : nil].compactMap { $0 }.joined(separator: " · ")
            if !help.isEmpty {
                let note = makeDetail(help)
                details.addArrangedSubview(note)
                note.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
            }
            if editor.view is NSSwitch || editor.view is NSColorWell {
                let spacer = NSView()
                spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
                let row = NSStackView(views: [details, spacer, editor.view])
                row.alignment = .centerY
                row.spacing = 12
                add(row)
            } else {
                let row = NSStackView(views: [details, editor.view])
                row.orientation = .vertical
                row.alignment = .leading
                row.spacing = 4
                add(row)
                details.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                editor.view.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
            }
        }
        formScroll.contentView.scroll(to: .zero)
    }

    private func add(_ view: NSView) {
        form.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -28).isActive = true
    }

    private func makeDetail(_ text: String) -> NSTextField {
        let detail = NSTextField(wrappingLabelWithString: text)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        return detail
    }

    private func makeEditor(field: Field, initial: Any?) -> (view: NSControl, value: () throws -> Any?) {
        if let options = field.options, !options.isEmpty {
            let choices = NSPopUpButton()
            choices.addItem(withTitle: "Select…")
            for option in options {
                let title = option as? String ?? String(describing: option)
                choices.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
            }
            if let initial = initial as? NSObject, let selected = options.firstIndex(where: { initial.isEqual($0) }) {
                choices.selectItem(at: selected + 1)
            }
            return (choices, {
                let index = choices.indexOfSelectedItem - 1
                return options.indices.contains(index) ? options[index] : initial
            })
        }
        if field.type == "boolean" {
            let toggle = NSSwitch()
            let on = initial as? Bool ?? false
            toggle.state = on ? .on : .off
            return (toggle, { initial == nil && !field.required && toggle.state == .off ? nil : toggle.state == .on })
        }
        if field.type == "hexColor" {
            let well = NSColorWell()
            well.colorWellStyle = .minimal
            well.supportsAlpha = false
            let base = Self.color(initial as? String) ?? .black
            well.color = base
            return (well, {
                guard let color = well.color.usingColorSpace(.sRGB) else { return initial }
                let hex = Self.hex(color)
                return hex == Self.hex(base) && (initial != nil || !field.required) ? initial : hex
            })
        }
        let input = NSTextField(string: Self.inputString(initial))
        if field.type == "keyboardShortcut" { input.placeholderString = "Command+Shift+K" }
        input.usesSingleLineMode = true
        return (input, {
            let text = input.stringValue
            if text == Self.inputString(initial) { return initial }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if field.type == "integer" {
                if trimmed.isEmpty { return nil }
                guard let number = Int(trimmed) else {
                    throw KapPluginError("\(field.title) needs a whole number.")
                }
                return number
            }
            if field.type == "number" {
                if trimmed.isEmpty { return nil }
                guard let number = Double(trimmed), number.isFinite else {
                    throw KapPluginError("\(field.title) needs a number.")
                }
                return number
            }
            if field.type == "object" || field.type == "array" {
                if trimmed.isEmpty { return nil }
                return try JSONSerialization.jsonObject(with: Data(text.utf8))
            }
            return text
        })
    }

    private static func inputString(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if let value, !(value is NSNull), let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) {
            return String(decoding: data, as: UTF8.self)
        }
        return ""
    }

    private static func color(_ value: String?) -> NSColor? {
        guard let value else { return nil }
        var hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
        if hex.count == 3 { hex = hex.map { String(repeating: String($0), count: 2) }.joined() }
        guard hex.count == 6, let rgb = Int(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func hex(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02x%02x%02x", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    private func captureValues() throws {
        window?.makeFirstResponder(nil)
        if jsonMode {
            guard let json = jsonEditor?.string,
                  let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                throw KapPluginError("Enter a JSON object.")
            }
            values = object
        } else {
            var next = values
            for binding in bindings { next[binding.name] = try binding.read() }
            values = next
        }
    }

    @objc private func changeGroup() {
        guard groups.indices.contains(tabs.selectedSegment), tabs.selectedSegment != groupIndex else { return }
        do {
            try captureValues()
            groupIndex = tabs.selectedSegment
            rebuildFields()
            issue.isHidden = true
        } catch {
            tabs.selectedSegment = groupIndex
            showError(error)
        }
    }

    @objc private func switchEditingMode() {
        do {
            try captureValues()
            if jsonMode { rebuildFields() }
            setMode(json: !jsonMode)
            issue.isHidden = true
        } catch { showError(error) }
    }

    @objc private func commit() {
        guard !saving else { return }
        do {
            try captureValues()
            let value = try KapPluginConfiguration.json(values)
            saving = true
            for control in [switchMode, saveButton, cancelButton, tabs] { control.isEnabled = false }
            saveButton.title = "Saving…"
            issue.isHidden = true
            Task {
                do {
                    try await save(value)
                    finish(.OK)
                } catch {
                    saving = false
                    for control in [switchMode, saveButton, cancelButton, tabs] { control.isEnabled = true }
                    saveButton.title = "Save"
                    showError(error)
                }
            }
        } catch { showError(error) }
    }

    @objc private func cancel() { if !saving { finish(.cancel) } }

    private func showError(_ error: Error) {
        issue.stringValue = error.localizedDescription
        issue.isHidden = false
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        if let window, let parent = window.sheetParent { parent.endSheet(window, returnCode: response) }
    }
}

@MainActor
private final class FlippedConfigView: NSView {
    override var isFlipped: Bool { true }
}
