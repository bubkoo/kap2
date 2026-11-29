import AppKit

@MainActor
final class KapPluginsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = KapPluginsWindow()

    private enum Tab: Int { case discover, installed }

    private struct InstalledMetadata: Decodable {
        let description: String?

        let repositoryURL: String?

        private enum Keys: String, CodingKey { case description, repository }
        private struct Repository: Decodable { let url: String? }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            description = try? values.decode(String.self, forKey: .description)
            repositoryURL = (try? values.decode(String.self, forKey: .repository))
                ?? (try? values.decode(Repository.self, forKey: .repository).url)
        }
    }

    private struct Row {
        let name: String
        let version: String
        let description: String
        let url: URL?
        let installed: KapPluginPackage?

        static func title(_ name: String) -> String {
            name.hasPrefix("kap-") ? String(name.dropFirst(4)) : name
        }
    }

    private let plugins: KapPlugins
    private let tabs = NSSegmentedControl()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let emptyState = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyAction = NSButton()
    private let catalogSpinner = NSProgressIndicator()
    private let refreshButton = NSButton()
    private let importButton = NSButton()
    private let npmButton = NSButton()
    private let status = NSTextField(wrappingLabelWithString: "")

    private var tab = Tab.discover
    private var catalog: [KapPlugins.RegistryPackage]?
    private var catalogError: String?
    private var catalogTask: Task<Void, Never>?
    private var rows: [Row] = []
    private var operationPending = false
    private var pendingPackage: String?
    private var configSheet: KapPluginConfigSheet?

    init(plugins: KapPlugins = .shared) {
        self.plugins = plugins
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 606, height: 490),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        setCenteredWindowTitle("Plugins", on: window)
        window.minSize = NSSize(width: 460, height: 306)
        window.isReleasedWhenClosed = false
        window.center()

        tabs.segmentCount = 2
        tabs.setLabel("Discover", forSegment: Tab.discover.rawValue)
        tabs.setLabel("Installed", forSegment: Tab.installed.rawValue)
        tabs.setWidth(90, forSegment: Tab.discover.rawValue)
        tabs.setWidth(90, forSegment: Tab.installed.rawValue)
        tabs.selectedSegment = tab.rawValue
        tabs.segmentStyle = .rounded
        tabs.trackingMode = .selectOne
        tabs.setAccessibilityLabel("Plugin tabs")
        tabs.target = self
        tabs.action = #selector(switchTab)

        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
        refreshButton.imagePosition = .imageOnly
        refreshButton.setAccessibilityLabel("Refresh plugin catalog")
        refreshButton.toolTip = "Refresh plugin catalog"
        refreshButton.target = self
        refreshButton.action = #selector(refreshCatalog)
        let navigation = NSView()
        navigation.addSubview(tabs)
        navigation.addSubview(refreshButton)
        tabs.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            navigation.heightAnchor.constraint(equalToConstant: 26),
            tabs.leadingAnchor.constraint(equalTo: navigation.leadingAnchor),
            tabs.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            refreshButton.trailingAnchor.constraint(equalTo: navigation.trailingAnchor),
            refreshButton.centerYAnchor.constraint(equalTo: navigation.centerYAnchor)
        ])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Plugin"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 66
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsColumnReordering = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Plugins")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let panel = Kap2SurfaceStack(frame: .zero)
        panel.style(cornerRadius: 18)
        panel.layer?.masksToBounds = true
        panel.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        emptyTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        emptyDetail.alignment = .center
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.maximumNumberOfLines = 3
        emptyAction.target = self
        emptyAction.action = #selector(handleEmptyAction)
        catalogSpinner.style = .spinning
        catalogSpinner.controlSize = .small
        catalogSpinner.isDisplayedWhenStopped = false
        for view in [catalogSpinner, emptyTitle, emptyDetail, emptyAction] {
            emptyState.addArrangedSubview(view)
        }
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 9
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(emptyState)

        importButton.title = "Import Folder…"
        importButton.target = self
        importButton.action = #selector(importFolder)
        npmButton.title = "Install from npm…"
        npmButton.target = self
        npmButton.action = #selector(installFromNPM)
        let actions = NSStackView(views: [importButton, npmButton])
        actions.spacing = 8
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail

        let footer = NSStackView(views: [status, actions])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 8
        let root = NSView()
        for view in [navigation, panel, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16).isActive = true
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16).isActive = true
        }
        window.contentView = root
        NSLayoutConstraint.activate([
            navigation.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            panel.topAnchor.constraint(equalTo: navigation.bottomAnchor, constant: 12),
            panel.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            status.widthAnchor.constraint(equalTo: footer.widthAnchor),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: panel.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
            emptyDetail.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(pluginsChanged),
                                               name: KapPlugins.changed, object: plugins)
        reload()
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        reload()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        loadCatalogIfNeeded()
    }

    private func loadCatalogIfNeeded() {
        if tab == .discover, catalog == nil, catalogError == nil { refreshCatalog() }
    }

    @objc private func switchTab() {
        if let selection = Tab(rawValue: tabs.selectedSegment) { select(selection) }
    }

    private func select(_ selection: Tab) {
        if tab != selection {
            tab = selection
            tabs.selectedSegment = selection.rawValue
            setStatus(nil)
            reload(resetScroll: true)
        }
        loadCatalogIfNeeded()
    }

    @objc private func refreshCatalog() {
        guard catalogTask == nil else { return }
        if !operationPending, let catalogError, status.stringValue == catalogError { setStatus(nil) }
        catalogError = nil
        catalogTask = Task {
            do { catalog = try await plugins.discover() }
            catch { catalogError = error.localizedDescription }
            catalogTask = nil
            reload()
        }
        reload()
    }

    @objc private func pluginsChanged() {
        if !operationPending, window?.isVisible == true { reload() }
    }

    private func reload(resetScroll: Bool = false) {
        let registry = (catalog ?? []).reduce(into: [String: KapPlugins.RegistryPackage]()) { lookup, entry in
            lookup[entry.name] = entry
        }
        let packages = plugins.packages
        let installedNames = Set(packages.map(\.name))
        rows = packages.map { package in
            let data = try? Data(contentsOf: package.root.appending(path: "package.json"))
            let metadata = data.flatMap { try? JSONDecoder().decode(InstalledMetadata.self, from: $0) }
            let entry = registry[package.name]
            let link = Self.webURL(metadata?.repositoryURL)
                ?? entry.flatMap { Self.registryURL(for: $0) }
            let description = metadata?.description.flatMap { $0.isEmpty ? nil : $0 }
                ?? entry?.description ?? package.services.map(\.title).joined(separator: ", ")
            return Row(name: package.name, version: package.version, description: description, url: link, installed: package)
        }
        if tab == .discover {
            rows += registry.values.filter { !installedNames.contains($0.name) }.map { entry in
                Row(name: entry.name, version: entry.version, description: entry.description ?? "",
                    url: Self.registryURL(for: entry), installed: nil)
            }
        }
        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let origin = scroll.contentView.bounds.origin
        table.reloadData()
        let target = resetScroll ? .zero : CGPoint(x: 0, y: min(origin.y, max(0, table.frame.height - scroll.contentSize.height)))
        scroll.contentView.scroll(to: target)
        scroll.reflectScrolledClipView(scroll.contentView)

        let canChange = !operationPending && plugins.loadError == nil
        importButton.isEnabled = canChange
        npmButton.isEnabled = canChange
        refreshButton.isHidden = tab == .installed
        refreshButton.isEnabled = catalogTask == nil
        if let issue = plugins.loadError { setStatus(issue, error: true) }
        else if tab == .discover, !rows.isEmpty, let catalogError, !operationPending {
            setStatus(catalogError, error: true)
        }
        updateEmptyState()
    }

    private func updateEmptyState() {
        emptyState.isHidden = !rows.isEmpty
        scroll.isHidden = rows.isEmpty
        catalogSpinner.stopAnimation(nil)
        guard rows.isEmpty else { return }
        emptyAction.isHidden = false
        if tab == .installed {
            emptyTitle.stringValue = "No Plugins Installed"
            emptyDetail.stringValue = "Find plugins for recording, editing and sharing."
            emptyAction.title = "Browse Plugins"
        } else if catalogTask != nil {
            emptyTitle.stringValue = "Loading Plugins…"
            emptyDetail.stringValue = ""
            emptyAction.isHidden = true
            catalogSpinner.startAnimation(nil)
        } else {
            emptyTitle.stringValue = catalogError == nil ? "No Plugins Found" : "Could Not Load Plugins"
            emptyDetail.stringValue = catalogError ?? ""
            emptyAction.title = "Refresh"
        }
        emptyDetail.isHidden = emptyDetail.stringValue.isEmpty
    }

    @objc private func handleEmptyAction() {
        if tab == .installed { select(.discover) }
        else { refreshCatalog() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        let name = Row.title(row.name)
        let title: NSView
        if row.url != nil {
            let link = NSButton(title: name, target: self, action: #selector(openPackageLink(_:)))
            link.isBordered = false
            link.font = .systemFont(ofSize: 13, weight: .semibold)
            link.contentTintColor = .controlAccentColor
            link.identifier = NSUserInterfaceItemIdentifier(row.name)
            link.toolTip = row.name
            link.lineBreakMode = .byTruncatingTail
            title = link
        } else {
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.lineBreakMode = .byTruncatingTail
            title = label
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let version = NSTextField(labelWithString: row.version)
        version.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        version.textColor = .secondaryLabelColor
        version.isHidden = row.version.isEmpty
        let heading = NSStackView(views: [title, version])
        heading.alignment = .firstBaseline
        heading.spacing = 8
        let description = NSTextField(wrappingLabelWithString: row.description)
        description.textColor = .secondaryLabelColor
        description.font = .systemFont(ofSize: 12)
        description.maximumNumberOfLines = 2
        description.lineBreakMode = .byTruncatingTail
        description.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        description.toolTip = row.description.isEmpty ? nil : row.description
        let labels = NSStackView(views: row.description.isEmpty ? [heading] : [heading, description])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        labels.setHuggingPriority(.defaultLow, for: .horizontal)

        let packageOn = row.installed != nil
        let enabled = !operationPending && plugins.loadError == nil
        let controls = NSStackView()
        controls.alignment = .centerY
        controls.spacing = 8
        if let package = row.installed {
            if recordServices(for: package).isEmpty == false {
                controls.addArrangedSubview(iconButton("slider.horizontal.3", label: "Recording Services for \(name)",
                    package: row.name, action: #selector(showRecordServices(_:)), enabled: enabled))
            }
            if package.hasConfig {
                controls.addArrangedSubview(iconButton("pencil", label: "Configure \(name)", package: row.name,
                    action: #selector(editConfig(_:)), enabled: enabled))
            }
        }

        let switchSlot = NSView()
        let switchControl = NSSwitch()
        switchControl.controlSize = .small
        switchControl.state = packageOn ? .on : .off
        switchControl.isEnabled = enabled
        switchControl.target = self
        switchControl.action = #selector(changeInstallation(_:))
        switchControl.identifier = NSUserInterfaceItemIdentifier(row.name)
        switchControl.setAccessibilityLabel("Install \(name)")
        switchControl.toolTip = packageOn ? "Remove \(row.name)" : "Install \(row.name)"
        let busy = pendingPackage == row.name
        switchControl.isHidden = busy
        let rowIndicator = NSProgressIndicator()
        rowIndicator.style = .spinning
        rowIndicator.controlSize = .small
        rowIndicator.isHidden = !busy
        if busy {
            rowIndicator.setAccessibilityLabel("Updating \(name)")
            rowIndicator.startAnimation(nil)
        }
        for view in [switchControl, rowIndicator] {
            view.translatesAutoresizingMaskIntoConstraints = false
            switchSlot.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: switchSlot.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: switchSlot.centerYAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            switchSlot.widthAnchor.constraint(equalToConstant: 38),
            switchSlot.heightAnchor.constraint(equalToConstant: 24)
        ])
        controls.addArrangedSubview(switchSlot)
        controls.setHuggingPriority(.required, for: .horizontal)

        let cell = NSTableCellView()
        let separator = NSBox()
        separator.boxType = .separator
        for view in [labels, controls, separator] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -12),
            labels.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            controls.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            controls.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
        if !row.description.isEmpty { description.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true }
        return cell
    }

    private func recordServices(for package: KapPluginPackage) -> [KapPluginService] {
        package.services.filter { $0.kind == .record }
    }

    private func iconButton(_ symbol: String, label: String, package: String, action: Selector, enabled: Bool) -> NSButton {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.target = self
        button.action = action
        button.identifier = NSUserInterfaceItemIdentifier(package)
        button.isEnabled = enabled
        return button
    }

    private static func webURL(_ string: String?) -> URL? {
        guard let string else { return nil }
        let address = string.hasPrefix("git+") ? String(string.dropFirst(4)) : string
        guard let url = URL(string: address), url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func registryURL(for package: KapPlugins.RegistryPackage) -> URL? {
        webURL(package.links?.repository) ?? URL(string: "https://www.npmjs.com/package/\(package.name)")
    }

    @objc private func openPackageLink(_ sender: NSButton) {
        if let url = rows.first(where: { $0.name == sender.identifier?.rawValue })?.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func setStatus(_ message: String?, error: Bool = false) {
        status.stringValue = message ?? ""
        status.textColor = error ? .systemRed : .secondaryLabelColor
        status.isHidden = status.stringValue.isEmpty
    }

    private func runOperation(_ message: String, package: String? = nil, focusOnError: Bool = false,
                              body: @escaping @MainActor () async throws -> String?) {
        guard !operationPending else { return }
        operationPending = true
        pendingPackage = package
        setStatus(message)
        reload()
        Task {
            do { setStatus(try await body()) }
            catch {
                if focusOnError && window?.isVisible != true { present() }
                setStatus(error.localizedDescription, error: true)
            }
            operationPending = false
            pendingPackage = nil
            reload()
        }
    }

    @objc private func changeInstallation(_ sender: NSSwitch) {
        guard let name = sender.identifier?.rawValue, !operationPending else { return }
        let installed = plugins.packages.first { $0.name == name }
        sender.state = installed == nil ? .off : .on
        if let installed { confirmRemoval(installed) }
        else { confirmRegistryInstall(name) }
    }

    private func confirmRegistryInstall(_ name: String) {
        confirm(title: "Install \(name)?", action: "Install",
                info: "Plugins run code on this Mac. Install packages you trust.") { [weak self] in
            self?.installFromRegistry(name)
        }
    }

    private func installFromRegistry(_ name: String) {
        runOperation("Installing \(name)…", package: name) {
            try await self.plugins.install(npmName: name)
            return "Installed \(name)"
        }
    }

    private func confirmRemoval(_ package: KapPluginPackage) {
        confirm(title: "Remove \(package.name)?", action: "Remove",
                info: "This removes the installed copy and its configuration.") { [weak self] in
            guard let self else { return }
            runOperation("Removing \(package.name)…", package: package.name) {
                try await self.plugins.uninstall(package)
                return "Removed \(package.name)"
            }
        }
    }

    private func confirm(title: String, action: String, info: String, perform: @escaping () -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { perform() }
        }
    }

    @objc private func importFolder() {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Kap Plugin"
        panel.prompt = "Import"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = panel.url, let self else { return }
            let name = folder.lastPathComponent
            Task {
                confirm(title: "Import \(name)?", action: "Import",
                        info: "Plugins run code on this Mac. Import packages you trust.") { [weak self] in
                    guard let self else { return }
                    runOperation("Importing \(name)…") {
                        try await self.plugins.install(folder: folder)
                        self.select(.installed)
                        return "Plugin installed."
                    }
                }
            }
        }
    }

    @objc private func installFromNPM() {
        guard let window, window.attachedSheet == nil else { return }
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 265, height: 24))
        input.placeholderString = "kap-package-name"
        input.setAccessibilityLabel("npm Package Name")
        let prompt = NSAlert()
        prompt.messageText = "Install a Kap Plugin"
        prompt.informativeText = "Enter the npm package name. Plugins run code on this Mac. Install packages you trust."
        prompt.accessoryView = input
        prompt.addButton(withTitle: "Install")
        prompt.addButton(withTitle: "Cancel")
        prompt.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.installFromRegistry(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @objc private func editConfig(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue,
              let package = plugins.packages.first(where: { $0.name == name }) else { return }
        runOperation("Loading configuration…", package: name) {
            let configuration = try await self.plugins.configuration(package)
            guard let window = self.window, window.isVisible, window.attachedSheet == nil else { return nil }
            let sheet = KapPluginConfigSheet(name: Row.title(name), configuration: configuration) { [plugins = self.plugins] json in
                try await plugins.setConfig(json, package: package)
            }
            self.configSheet = sheet
            if let settingsWindow = sheet.window {
                window.beginSheet(settingsWindow) { [weak self] response in
                    self?.configSheet = nil
                    if response == .OK { self?.setStatus("Plugin configuration saved.") }
                }
            }
            return nil
        }
    }

    @objc private func showRecordServices(_ sender: NSButton) {
        guard let package = plugins.packages.first(where: { $0.name == sender.identifier?.rawValue }) else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for service in recordServices(for: package) {
            let item = NSMenuItem(title: service.title, action: #selector(toggleRecordingService(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = service.id
            item.state = plugins.isEnabled(service) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func toggleRecordingService(_ sender: NSMenuItem) {
        if let service = plugins.service(sender.representedObject as? String, kind: .record) { toggleFromMenu(service) }
    }

    func toggleFromMenu(_ service: KapPluginService) {
        let enabled = !plugins.isEnabled(service)
        let package = plugins.packages.first { $0.services.contains { $0.id == service.id } }
        runOperation("Updating \(service.title)…", package: package?.name, focusOnError: true) {
            let changed = try await self.plugins.setEnabled(enabled, for: service)
            return changed ? "\(enabled ? "Enabled" : "Disabled") · \(service.title)" : "The plugin declined to enable."
        }
    }
}

@_cdecl("kap2_show_plugins")
@MainActor
func kap2ShowPlugins() { KapPluginsWindow.shared.present() }
