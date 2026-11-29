import AppKit

/// What both Docker panes share: following `DockerModel`, the "Docker isn't running" state.
@MainActor
class DockerPaneViewController: SectionViewController {
    var model: DockerModel { .shared }

    override func setUpTable() {
        NotificationCenter.default.addObserver(self, selector: #selector(modelChanged), name: .dockerDidChange, object: nil)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        model.viewers += 1
        modelChanged()
        if model.connected { Task { await model.reload() } }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        model.viewers -= 1
    }

    @objc func modelChanged() {
        reloadRows()
        messageIsError = model.messageKind == .error
        message = model.message
        busy = model.message != nil && model.messageKind == .progress
        if !model.connected {
            setEmpty(title: "Docker Isn't Running",
                     message: "Start Docker Desktop, Colima, OrbStack or Podman and Machines connects by itself.",
                     button: DockerModel.dockerDesktopURL != nil ? "Open Docker Desktop" : nil,
                     action: #selector(openDockerDesktop))
        } else {
            updateEmpty()
        }
        view.window?.toolbar?.validateVisibleItems()
    }

    /// Rebuild the rows from the model, keeping the selection.
    func reloadRows() {}
    func updateEmpty() {}

    @objc func openDockerDesktop() {
        guard let url = DockerModel.dockerDesktopURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        model.show("Starting Docker Desktop…")
    }

    func confirm(_ title: String, _ info: String, button: String, then action: @escaping () -> Void) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { action() } }
    }

    func openInTerminal(title: String, _ command: [String], hold: Bool = false) {
        if !TerminalLauncher.open(title: title, command, hold: hold) { TerminalLauncher.showFailure(in: view.window) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        view.window?.toolbar?.validateVisibleItems()
    }
}

// MARK: - Containers

/// Docker containers, grouped by Compose project: start/stop, restart, pause, shell, logs, open
/// a published port, remove.
@MainActor
final class ContainerListViewController: DockerPaneViewController {
    private enum Row { case group(String), container(DockerContainer) }
    private var rows: [Row] = []
    private let stoppedToggle = NSButton(checkboxWithTitle: "Show stopped", target: nil, action: nil)

    override func setUpTable() {
        super.setUpTable()
        addColumn("name", "Name", width: 170, min: 100)
        addColumn("image", "Image", width: 150, min: 80)
        addColumn("status", "Status", width: 130, min: 80)
        addColumn("ports", "Ports", width: 100, min: 60)
        addColumn("cpu", "CPU", width: 48, min: 40, max: 80)
        addColumn("memory", "Memory", width: 70, min: 55, max: 110)
        tableView.autosaveName = "ContainerTable"
        tableView.autosaveTableColumns = true
        stoppedToggle.controlSize = .small
        stoppedToggle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        stoppedToggle.state = AppSettings.showStoppedContainers ? .on : .off
        stoppedToggle.target = self
        stoppedToggle.action = #selector(toggleShowStopped(_:))
        statusAccessory.addArrangedSubview(stoppedToggle)
    }

    private var showStopped: Bool { AppSettings.showStoppedContainers }

    private var selected: DockerContainer? {
        guard rows.indices.contains(actionRow), case .container(let c) = rows[actionRow] else { return nil }
        return c
    }

    override func reloadRows() {
        let selectedID = selected?.id
        let visible = showStopped ? model.containers
            : model.containers.filter { $0.isRunning || $0.isPaused || $0.state == "restarting" }
        // Group headers only when Compose projects are involved.
        let grouped = visible.contains { $0.composeProject != nil }
        var new: [Row] = []
        var lastProject: String?? = .none
        for ct in visible {
            if grouped, lastProject != .some(ct.composeProject) {
                lastProject = .some(ct.composeProject)
                new.append(.group(ct.composeProject.map { "\($0) (Compose)" } ?? "Standalone"))
            }
            new.append(.container(ct))
        }
        rows = new
        tableView.reloadData()
        if let selectedID, let i = rows.firstIndex(where: { if case .container(let c) = $0 { return c.id == selectedID }; return false }) {
            tableView.selectRowIndexes([i], byExtendingSelection: false)
        }
        updateStatus()
    }

    override func updateEmpty() {
        if !rows.isEmpty {
            setEmpty(title: nil)
        } else if model.containers.isEmpty {
            setEmpty(title: "No Containers", message: "Run one from Images, or with docker run or docker compose up in a terminal.")
        } else {
            setEmpty(title: "No Running Containers",
                     message: "\(Format.plural(model.containers.count, "stopped container")) hidden.",
                     button: "Show Stopped Containers", action: #selector(toggleShowStopped(_:)))
        }
    }

    override var summary: String {
        guard model.connected else { return "Not connected to Docker" }
        let running = model.containers.filter(\.isRunning).count
        return "\(running) running, \(model.containers.count - running) stopped — \(model.socketDescription)"
    }

    @objc func toggleShowStopped(_ sender: Any?) {
        AppSettings.showStoppedContainers.toggle()
        stoppedToggle.state = showStopped ? .on : .off
        modelChanged()
    }

    // MARK: Table

    override func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .container = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .group(let title):
            let cell = textCell(nil, title, secondary: true)
            (cell as? NSTableCellView)?.textField?.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            return cell
        case .container(let ct):
            let stopped = !ct.isRunning && !ct.isPaused
            switch tableColumn?.identifier.rawValue {
            case "name":
                return textCell(tableColumn, ct.composeService.map { "\($0) (\(ct.name))" } ?? ct.name,
                                image: Self.dot(color(ct)), secondary: stopped, tooltip: ct.name)
            case "image":
                return textCell(tableColumn, ct.image.hasPrefix("sha256:") ? String(ct.image.dropFirst(7).prefix(12)) : ct.image,
                                secondary: true, tooltip: ct.image)
            case "status":
                return textCell(tableColumn, ct.status, secondary: stopped)
            case "ports":
                let tip = ct.ports.map { "\($0.ip ?? "") \($0.publicPort.map(String.init) ?? "-")→\($0.privatePort)/\($0.type)" }
                    .joined(separator: "\n")
                return textCell(tableColumn, ct.portsText, secondary: ct.publishedPorts.isEmpty, monospaced: true, tooltip: tip)
            case "cpu":
                let s = ct.isRunning ? model.stats[ct.id] : nil
                return textCell(tableColumn, s.map { String(format: "%.0f%%", $0.cpuPercent) } ?? (ct.isRunning ? "…" : ""),
                                monospaced: true)
            case "memory":
                let s = ct.isRunning ? model.stats[ct.id] : nil
                let tip = s.flatMap { $0.memoryLimit > 0 ? "of \(Format.bytes($0.memoryLimit))" : nil }
                return textCell(tableColumn, s.map { Format.bytes($0.memoryBytes) } ?? "", monospaced: true, tooltip: tip)
            default:
                return nil
            }
        }
    }

    private func color(_ ct: DockerContainer) -> NSColor {
        switch ct.state {
        case "running": return .systemGreen
        case "paused", "restarting", "created": return .systemOrange
        case "dead": return .systemRed
        default: return ct.status.hasPrefix("Exited (0)") ? .tertiaryLabelColor : .systemRed
        }
    }

    override func defaultAction() { if selected?.isRunning == true { openTerminal(nil) } }

    // MARK: Actions

    override var contextActions: [Selector?] {
        [#selector(startStop(_:)), #selector(restart(_:)), #selector(pauseResume(_:)), nil,
         #selector(openTerminal(_:)), #selector(showLogs(_:)), #selector(showLogHistory(_:)), #selector(openInBrowser(_:)), nil,
         #selector(delete(_:))]
    }

    override func canPerform(_ action: Selector) -> Bool {
        if action == #selector(toggleShowStopped(_:)) { return model.connected }
        guard let ct = selected else { return false }
        let active = ct.isRunning || ct.isPaused
        switch action {
        case #selector(startStop(_:)): return true
        case #selector(restart(_:)), #selector(openTerminal(_:)): return ct.isRunning
        case #selector(pauseResume(_:)): return active
        case #selector(showLogs(_:)): return active // live logs only make sense while it runs
        case #selector(showLogHistory(_:)): return true
        case #selector(openInBrowser(_:)): return ct.isRunning && !ct.publishedPorts.isEmpty
        case #selector(delete(_:)): return !active
        default: return false
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleShowStopped(_:)) { item.state = showStopped ? .on : .off }
        return super.validateMenuItem(item)
    }

    override func title(for action: Selector) -> String? {
        let ct = selected
        switch action {
        case #selector(startStop(_:)):
            return ct?.isPaused == true ? "Resume" : (ct?.isRunning == true ? "Stop" : "Start")
        case #selector(restart(_:)): return "Restart"
        case #selector(pauseResume(_:)): return ct?.isPaused == true ? "Resume" : "Pause"
        case #selector(openTerminal(_:)): return "Open Shell"
        case #selector(showLogs(_:)): return "Follow Logs"
        case #selector(showLogHistory(_:)): return "Log History"
        case #selector(openInBrowser(_:)):
            return ct?.publishedPorts.first.map { "Open localhost:\($0) in Browser" } ?? "Open in Browser"
        case #selector(delete(_:)): return "Remove…"
        default: return nil
        }
    }

    override func symbol(for action: Selector) -> String? {
        let ct = selected
        switch action {
        case #selector(startStop(_:)): return ct?.isRunning == true && ct?.isPaused != true ? "stop.fill" : "play.fill"
        case #selector(pauseResume(_:)): return ct?.isPaused == true ? "playpause.fill" : "pause.fill"
        default: return nil
        }
    }

    override func startStop(_ sender: Any?) {
        guard let ct = selected else { return }
        if ct.isPaused {
            model.api("Resuming \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/unpause") }
        } else if ct.isRunning {
            model.api("Stopping \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/stop", timeout: 60) }
        } else {
            model.api("Starting \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/start", timeout: 60) }
        }
    }

    override func restart(_ sender: Any?) {
        guard let ct = selected else { return }
        model.api("Restarting \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/restart", timeout: 60) }
    }

    override func pauseResume(_ sender: Any?) {
        guard let ct = selected else { return }
        if ct.isPaused {
            model.api("Resuming \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/unpause") }
        } else {
            model.api("Pausing \(ct.name)…") { try await $0.call("POST", "/containers/\(ct.id)/pause") }
        }
    }

    override func openTerminal(_ sender: Any?) {
        guard let ct = selected else { return }
        // bash when the image has it, else sh.
        openInTerminal(title: "\(ct.name) — shell",
                       [DockerClient.cliPath, "exec", "-it", ct.name, "sh", "-c", "command -v bash >/dev/null && exec bash || exec sh"])
    }

    override func showLogs(_ sender: Any?) {
        guard let ct = selected else { return }
        openInTerminal(title: "\(ct.name) — logs", [DockerClient.cliPath, "logs", "-f", "--tail", "500", ct.name], hold: true)
    }

    /// The whole log so far, with timestamps, in a pager opened at the end (q quits). Works for
    /// stopped containers too, as long as they haven't been removed.
    override func showLogHistory(_ sender: Any?) {
        guard let ct = selected else { return }
        let q = TerminalLauncher.shellQuote
        openInTerminal(title: "\(ct.name) — log history",
                       ["/bin/sh", "-c", "\(q(DockerClient.cliPath)) logs --timestamps \(q(ct.name)) 2>&1 | less -R +G"])
    }

    override func openInBrowser(_ sender: Any?) {
        guard let port = selected?.publishedPorts.first, let url = URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    override func delete(_ sender: Any?) {
        guard let ct = selected, !ct.isRunning, !ct.isPaused else { return }
        confirm("Remove container “\(ct.name)”?",
                "\(ct.image) · \(ct.status)\nIts filesystem changes are lost; named volumes are kept.", button: "Remove") { [model] in
            model.api("Removing \(ct.name)…") { try await $0.call("DELETE", "/containers/\(ct.id)") }
        }
    }

    /// For the self-test: what the table shows.
    func debugRows() -> [String] {
        rows.map {
            switch $0 {
            case .group(let t): return "group: \(t)"
            case .container(let c): return "container: \(c.name) | \(c.image) | \(c.status) | \(c.portsText)"
            }
        }
    }
}

// MARK: - Images

/// Docker images: pull, run in a terminal, remove, remove unused.
@MainActor
final class ImageListViewController: DockerPaneViewController {
    private var images: [DockerImage] = []
    private var inUse: [String: Int] = [:]
    private var pullSheet: PullImageSheet?

    override func setUpTable() {
        super.setUpTable()
        addColumn("name", "Name", width: 220, min: 100)
        addColumn("id", "Image ID", width: 100, min: 70)
        addColumn("created", "Created", width: 110, min: 70)
        addColumn("size", "Size", width: 70, min: 50, max: 120)
        addColumn("usage", "Used By", width: 110, min: 60)
        tableView.autosaveName = "ImageTable"
        tableView.autosaveTableColumns = true
    }

    private var selected: DockerImage? { images.indices.contains(actionRow) ? images[actionRow] : nil }

    override func reloadRows() {
        let selectedID = selected?.id
        images = model.images
        inUse = Dictionary(grouping: model.containers, by: \.imageID).mapValues(\.count)
        tableView.reloadData()
        if let selectedID, let i = images.firstIndex(where: { $0.id == selectedID }) {
            tableView.selectRowIndexes([i], byExtendingSelection: false)
        }
        updateStatus()
    }

    override func updateEmpty() {
        if images.isEmpty {
            setEmpty(title: "No Images", message: "Pull one from a registry, e.g. postgres:17, redis or nginx.",
                     button: "Pull Image…", action: #selector(pullImage(_:)))
        } else {
            setEmpty(title: nil)
        }
    }

    override var summary: String {
        guard model.connected else { return "Not connected to Docker" }
        let total = images.reduce(Int64(0)) { $0 + $1.size }
        return "\(Format.plural(images.count, "image")), \(Format.bytes(total)) — \(model.socketDescription)"
    }

    // MARK: Table

    override func numberOfRows(in tableView: NSTableView) -> Int { images.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let im = images[row]
        let used = inUse[im.id] ?? 0
        switch tableColumn?.identifier.rawValue {
        case "name":
            let extra = im.tags.count > 1 ? " +\(im.tags.count - 1)" : ""
            let color: NSColor = used > 0 ? .systemGreen : im.isDangling ? .systemOrange : .tertiaryLabelColor
            return textCell(tableColumn, im.displayName + extra, image: Self.dot(color), tooltip: im.tags.joined(separator: "\n"))
        case "id": return textCell(tableColumn, im.shortID, secondary: true, monospaced: true)
        case "created": return textCell(tableColumn, Format.age(im.created), secondary: true)
        case "size": return textCell(tableColumn, Format.bytes(im.size), monospaced: true)
        case "usage":
            return textCell(tableColumn, used > 0 ? Format.plural(used, "container") : im.isDangling ? "Unused, untagged" : "Unused",
                            secondary: used == 0)
        default: return nil
        }
    }

    override func defaultAction() { openTerminal(nil) }

    // MARK: Actions

    override var contextActions: [Selector?] { [#selector(openTerminal(_:)), nil, #selector(delete(_:))] }

    override func canPerform(_ action: Selector) -> Bool {
        switch action {
        case #selector(pullImage(_:)): return model.connected && pullSheet == nil
        case #selector(pruneImages(_:)): return model.connected
        case #selector(openTerminal(_:)): return selected != nil
        case #selector(delete(_:)): return selected.map { (inUse[$0.id] ?? 0) == 0 } ?? false
        default: return false
        }
    }

    override func title(for action: Selector) -> String? {
        switch action {
        case #selector(openTerminal(_:)): return "Run in Terminal"
        case #selector(delete(_:)): return "Remove…"
        default: return nil
        }
    }

    override func symbol(for action: Selector) -> String? {
        action == #selector(openTerminal(_:)) ? "play.fill" : nil
    }

    override func openTerminal(_ sender: Any?) {
        guard let im = selected else { return }
        let ref = im.tags.first ?? im.shortID
        openInTerminal(title: "\(ref) — run", [DockerClient.cliPath, "run", "--rm", "-it", ref], hold: true)
    }

    override func delete(_ sender: Any?) {
        guard let im = selected, (inUse[im.id] ?? 0) == 0 else { return }
        let info = "\(im.shortID) · \(Format.bytes(im.size))"
            + (im.tags.count > 1 ? "\nAll its tags go with it: " + im.tags.joined(separator: ", ") : "")
        confirm("Remove image “\(im.displayName)”?", info, button: "Remove") { [model] in
            // By tag when it has exactly one; by id otherwise — and an image under several tags
            // can only be removed by id with force (Docker refuses "referenced in multiple
            // repositories"). Images in use are never offered for removal.
            let path = im.tags.count == 1 ? "/images/\(im.tags[0].urlQueryEscaped)"
                : "/images/\(im.id.urlQueryEscaped)" + (im.tags.count > 1 ? "?force=1" : "")
            model.api("Removing \(im.displayName)…") { try await $0.call("DELETE", path) }
        }
    }

    @objc func pullImage(_ sender: Any?) {
        guard pullSheet == nil, model.connected, let window = view.window else { return }
        let sheet = PullImageSheet()
        pullSheet = sheet
        window.beginSheet(sheet.window!) { [weak self] _ in self?.pullSheet = nil }
    }

    /// Prune dangling (untagged) images, after showing what that frees.
    @objc func pruneImages(_ sender: Any?) {
        guard let window = view.window else { return }
        let dangling = images.filter(\.isDangling)
        if dangling.isEmpty {
            let alert = NSAlert()
            alert.messageText = "No Unused Images"
            alert.informativeText = "Every image has a tag. Remove individual images with Remove."
            alert.beginSheetModal(for: window)
            return
        }
        confirm("Remove \(Format.plural(dangling.count, "untagged image"))?",
                "Frees up to \(Format.bytes(dangling.reduce(0) { $0 + $1.size })). Images used by a container are kept.",
                button: "Remove") { [model] in
            model.show("Removing unused images…")
            Task { @MainActor in
                do {
                    let freed = try await model.pruneDangling()
                    model.show("Freed \(Format.bytes(freed))", .info)
                } catch {
                    model.show(error.localizedDescription, .error)
                }
            }
        }
    }

    func debugRows() -> [String] {
        images.map { "image: \($0.displayName) | \($0.shortID) | \(Format.bytes($0.size)) | used by \(inUse[$0.id] ?? 0)" }
    }
}

/// File → Pull Image…
@MainActor
final class PullImageSheet: NSWindowController {
    private let field = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let pullButton = NSButton(title: "Pull", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var stream: DockerStream?

    init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 160), styleMask: [.titled],
                              backing: .buffered, defer: false)
        super.init(window: window)
        let title = NSTextField(labelWithString: "Pull Image")
        title.font = .systemFont(ofSize: NSFont.systemFontSize + 2, weight: .semibold)
        let info = NSTextField(wrappingLabelWithString: "An image name with an optional tag, like postgres:17 or ghcr.io/owner/app:latest.")
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "postgres:17"
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.style = .bar
        progress.isHidden = true
        pullButton.keyEquivalent = "\r"
        pullButton.target = self
        pullButton.action = #selector(pull)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        let buttons = NSStackView(views: [status, progress, cancelButton, pullButton])
        buttons.spacing = 8
        let stack = NSStackView(views: [title, info, field, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: field)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            info.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            progress.widthAnchor.constraint(equalToConstant: 120),
        ])
        window.contentView = content
        window.initialFirstResponder = field
    }

    required init?(coder: NSCoder) { fatalError() }

    private func close(_ code: NSApplication.ModalResponse) {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window, returnCode: code)
    }

    @objc private func cancel() {
        stream?.cancel()
        stream = nil
        close(.cancel)
    }

    @objc private func pull() {
        let ref = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !ref.isEmpty, stream == nil else { return }
        field.isEnabled = false
        pullButton.isEnabled = false
        progress.isHidden = false
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        status.textColor = .secondaryLabelColor
        status.stringValue = "Pulling…"
        stream = DockerModel.shared.pull(ref, progress: { [weak self] text, fraction in
            guard let self, self.stream != nil else { return }
            self.status.stringValue = text
            if let fraction {
                self.progress.isIndeterminate = false
                self.progress.doubleValue = fraction * 100
            }
        }, done: { [weak self] error in
            guard let self, self.stream != nil else { return } // cancelled
            self.stream = nil
            if let error {
                self.status.stringValue = error
                self.status.textColor = .systemRed
                self.progress.isHidden = true
                self.field.isEnabled = true
                self.pullButton.isEnabled = true
            } else {
                DockerModel.shared.show("Pulled \(ref)", .info)
                self.close(.OK)
            }
        })
    }
}
