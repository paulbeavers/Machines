import AppKit

/// Virtual Machines: Linux server VMs on Apple's Virtualization framework, made from cloud images.
/// Create, start and stop them, open the serial console or SSH in a terminal window, delete.
@MainActor
final class VMListViewController: SectionViewController {
    private var vms: [VMInstance] = []
    private var timer: Timer?
    private var newSheet: NewVMSheet?

    override func setUpTable() {
        addColumn("name", "Name", width: 140, min: 90)
        addColumn("os", "Operating System", width: 150, min: 80)
        addColumn("cpus", "CPUs", width: 44, min: 36, max: 70)
        addColumn("memory", "Memory", width: 60, min: 50, max: 100)
        addColumn("disk", "Disk", width: 56, min: 44, max: 100)
        addColumn("status", "Status", width: 120, min: 70)
        addColumn("address", "Address", width: 120, min: 80)
        tableView.autosaveName = "VMTable"
        tableView.autosaveTableColumns = true

        NotificationCenter.default.addObserver(self, selector: #selector(vmsChanged), name: .vmsDidChange, object: nil)
        reload()
        // IP addresses appear a few seconds after boot, and uptime ticks: keep rows current.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window?.isVisible == true, !self.vms.isEmpty else { return }
                self.refreshRows()
            }
        }
    }

    // MARK: Data

    private var selectedVM: VMInstance? { vms.indices.contains(actionRow) ? vms[actionRow] : nil }

    private func reload() {
        let selected = selectedVM?.id
        vms = VMManager.shared.all
        tableView.reloadData()
        if let selected, let i = vms.firstIndex(where: { $0.id == selected }) {
            tableView.selectRowIndexes([i], byExtendingSelection: false)
        }
        updateEmpty()
        updateStatus()
    }

    private func refreshRows() {
        guard !vms.isEmpty else { return }
        tableView.reloadData(forRowIndexes: IndexSet(vms.indices), columnIndexes: IndexSet(tableView.tableColumns.indices))
        updateStatus()
    }

    @objc private func vmsChanged() {
        if vms.map(\.id) != VMManager.shared.all.map(\.id) { reload() } else { refreshRows() }
        view.window?.toolbar?.validateVisibleItems()
    }

    private func updateEmpty() {
        if vms.isEmpty {
            setEmpty(title: "No Virtual Machines",
                     message: "Make a Linux server — Debian, Ubuntu, Fedora, Rocky, Alma or Alpine. It boots in seconds, "
                        + "logs you in as \(NSUserName().lowercased()) with your SSH keys, and gets its own IP address on this Mac.",
                     button: "New Virtual Machine…", action: #selector(newVirtualMachine(_:)))
        } else {
            setEmpty(title: nil)
        }
    }

    override var summary: String {
        let running = vms.filter { $0.state.isActive }.count
        return "\(Format.plural(vms.count, "virtual machine")), \(running) running"
    }

    // MARK: Table

    override func numberOfRows(in tableView: NSTableView) -> Int { vms.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let vm = vms[row], cfg = vm.config
        switch tableColumn?.identifier.rawValue {
        case "name":
            return textCell(tableColumn, cfg.name, image: Self.dot(stateColor(vm.state)))
        case "os":
            return textCell(tableColumn, CloudImage.image(cfg.image)?.name ?? cfg.image)
        case "cpus":
            return textCell(tableColumn, "\(cfg.cpus)", monospaced: true)
        case "memory":
            return textCell(tableColumn, cfg.memoryMB >= 1024 ? "\(cfg.memoryMB / 1024) GB" : "\(cfg.memoryMB) MB", monospaced: true)
        case "disk":
            return textCell(tableColumn, "\(cfg.diskGB) GB", monospaced: true)
        case "status":
            var label = vm.state.label
            if vm.state == .running, let t = vm.startedAt { label += " · " + Duration.short(Date().timeIntervalSince(t)) }
            var tip: String?
            if case .failed(let m) = vm.state { tip = m }
            return textCell(tableColumn, label, secondary: vm.state == .stopped, tooltip: tip)
        case "address":
            let text = vm.state == .running ? (vm.ipAddress ?? "Waiting for IP…") : ""
            return textCell(tableColumn, text, secondary: vm.ipAddress == nil, monospaced: true,
                            tooltip: vm.ipAddress.map { "ssh \(cfg.user)@\($0)" })
        default:
            return nil
        }
    }

    private func stateColor(_ s: VMInstance.State) -> NSColor {
        switch s {
        case .running: return .systemGreen
        case .starting, .stopping: return .systemOrange
        case .failed: return .systemRed
        case .stopped: return .tertiaryLabelColor
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        view.window?.toolbar?.validateVisibleItems()
    }

    override func defaultAction() { openTerminal(nil) }

    // MARK: Actions

    override var contextActions: [Selector?] {
        [#selector(startStop(_:)), nil, #selector(openTerminal(_:)), #selector(openSSH(_:)), nil,
         #selector(showInFinder(_:)), nil, #selector(delete(_:))]
    }

    override func canPerform(_ action: Selector) -> Bool {
        let vm = selectedVM
        switch action {
        case #selector(newVirtualMachine(_:)): return newSheet == nil
        case #selector(startStop(_:)), #selector(openTerminal(_:)), #selector(showInFinder(_:)): return vm != nil
        case #selector(openSSH(_:)): return vm?.state == .running
        case #selector(delete(_:)): return vm.map { !$0.state.isActive } ?? false
        default: return false
        }
    }

    override func title(for action: Selector) -> String? {
        switch action {
        case #selector(startStop(_:)):
            guard let vm = selectedVM else { return "Start" }
            return vm.state == .stopping ? "Force Shut Down" : vm.state.isActive ? "Shut Down" : "Start"
        case #selector(openTerminal(_:)): return "Open Console"
        case #selector(openSSH(_:)): return "Open SSH Session"
        case #selector(showInFinder(_:)): return "Show in Finder"
        case #selector(delete(_:)): return "Move to Trash…"
        default: return nil
        }
    }

    override func symbol(for action: Selector) -> String? {
        guard action == #selector(startStop(_:)) else { return nil }
        return selectedVM?.state.isActive == true ? "stop.fill" : "play.fill"
    }

    @objc func newVirtualMachine(_ sender: Any?) {
        guard newSheet == nil, let window = view.window else { return }
        let sheet = NewVMSheet(existing: Set(vms.map(\.id)))
        newSheet = sheet
        sheet.onCreated = { [weak self] id in
            guard let self else { return }
            self.reload()
            if let i = self.vms.firstIndex(where: { $0.id == id }) {
                self.tableView.selectRowIndexes([i], byExtendingSelection: false)
                self.tableView.scrollRowToVisible(i)
                self.openConsole(self.vms[i]) // first boot: watch cloud-init
            }
        }
        window.beginSheet(sheet.window!) { [weak self] _ in self?.newSheet = nil }
    }

    override func startStop(_ sender: Any?) {
        guard let vm = selectedVM else { return }
        show(nil)
        if vm.state.isActive {
            if vm.state == .stopping { vm.forceStop() } else { vm.stop() }
        } else {
            vm.start()
        }
    }

    override func openTerminal(_ sender: Any?) {
        if let vm = selectedVM { openConsole(vm) }
    }

    /// The serial console in a terminal window (starts the VM if it's off).
    private func openConsole(_ vm: VMInstance) {
        if !ConsoleServer.openConsole(for: vm) { TerminalLauncher.showFailure(in: view.window) }
    }

    override func openSSH(_ sender: Any?) {
        guard let vm = selectedVM else { return }
        guard let ip = vm.ipAddress else {
            show("\(vm.config.name) has no IP address yet — give it a few seconds to boot.")
            return
        }
        show(nil)
        // A separate known_hosts: recreated VMs reuse addresses with new host keys. Quoted for
        // ssh, which splits the option's value at spaces ("Application Support").
        let known = VMLibrary.directory.appendingPathComponent("known_hosts").path
        let ok = TerminalLauncher.open(title: "\(vm.config.name) — ssh",
                                       ["/usr/bin/ssh", "-o", "StrictHostKeyChecking=accept-new",
                                        "-o", "UserKnownHostsFile=\"\(known)\"", "\(vm.config.user)@\(ip)"])
        if !ok { TerminalLauncher.showFailure(in: view.window) }
    }

    override func showInFinder(_ sender: Any?) {
        guard let vm = selectedVM else { return }
        NSWorkspace.shared.activateFileViewerSelecting([vm.folder])
    }

    override func delete(_ sender: Any?) {
        guard let vm = selectedVM, !vm.state.isActive, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Move “\(vm.config.name)” to the Trash?"
        alert.informativeText = "Its disk (\(vm.config.diskGB) GB) and settings go to the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            do {
                try VMManager.shared.delete(vm)
                self.show(nil)
            } catch {
                self.show(error.localizedDescription, error: true)
            }
            self.reload()
        }
    }
}

/// File → New Virtual Machine…: a sheet with the image and size, then the download/progress.
@MainActor
final class NewVMSheet: NSWindowController, NSTextFieldDelegate {
    var onCreated: ((String) -> Void)?

    private let nameField = NSTextField()
    private let image = NSPopUpButton()
    private let cpus = NSPopUpButton()
    private let memory = NSPopUpButton()
    private let disk = NSPopUpButton()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let createButton = NSButton(title: "Create", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let existing: Set<String>
    /// The name the sheet filled in, replaced when the image changes (unless the user typed one).
    private var autoName = ""
    private static var lastImageID = "debian-13"

    private let memoryChoices = [1024, 2048, 4096, 8192, 16384]
    private let diskChoices = [10, 20, 40, 80, 160]
    private let cpuChoices = [1, 2, 4, 6, 8, 12]

    init(existing: Set<String>) {
        self.existing = existing
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        super.init(window: window)

        let cores = ProcessInfo.processInfo.activeProcessorCount
        cpus.addItems(withTitles: cpuChoices.filter { $0 <= cores }.map { "\($0)" })
        cpus.selectItem(withTitle: "2")
        let ramMB = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)
        memory.addItems(withTitles: memoryChoices.filter { $0 <= ramMB / 2 }.map { "\($0 / 1024) GB" })
        memory.selectItem(withTitle: "2 GB")
        disk.addItems(withTitles: diskChoices.map { "\($0) GB" })
        disk.selectItem(withTitle: "20 GB")
        image.addItems(withTitles: CloudImage.all.map(\.name))
        image.selectItem(at: CloudImage.all.firstIndex { $0.id == Self.lastImageID } ?? 0)
        image.target = self
        image.action = #selector(imageChanged)
        nameField.placeholderString = "e.g. dev-server"
        nameField.delegate = self
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.style = .bar
        progress.isIndeterminate = true
        progress.isHidden = true
        createButton.keyEquivalent = "\r"
        createButton.target = self
        createButton.action = #selector(create)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)

        let title = NSTextField(labelWithString: "New Virtual Machine")
        title.font = .systemFont(ofSize: NSFont.systemFontSize + 2, weight: .semibold)
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        let grid = NSGridView(views: [
            [label("Name:"), nameField],
            [label("Operating system:"), image],
            [NSGridCell.emptyContentView, note],
            [label("CPUs:"), cpus],
            [label("Memory:"), memory],
            [label("Disk size:"), disk],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.row(at: 2).topPadding = -4
        grid.row(at: 3).topPadding = 6
        [cpus, memory, disk].forEach { $0.widthAnchor.constraint(equalToConstant: 100).isActive = true }

        let buttons = NSStackView(views: [status, progress, cancelButton, createButton])
        buttons.spacing = 8
        let stack = NSStackView(views: [title, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 480),
            nameField.widthAnchor.constraint(equalToConstant: 300),
            note.widthAnchor.constraint(equalToConstant: 300),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            progress.widthAnchor.constraint(equalToConstant: 120),
        ])
        window.contentView = content
        window.initialFirstResponder = nameField

        autoName = suggestedName()
        nameField.stringValue = autoName
        updateNote()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var selectedImage: CloudImage { CloudImage.all[max(0, image.indexOfSelectedItem)] }

    /// "ubuntu", "ubuntu-2", … from the image's first word, avoiding existing VMs.
    private func suggestedName() -> String {
        let base = selectedImage.id.split(separator: "-").first.map(String.init) ?? "vm"
        var n = 1
        while existing.contains(n == 1 ? base : "\(base)-\(n)") { n += 1 }
        return n == 1 ? base : "\(base)-\(n)"
    }

    @objc private func imageChanged() {
        Self.lastImageID = selectedImage.id
        if nameField.stringValue == autoName || nameField.stringValue.isEmpty {
            autoName = suggestedName()
            nameField.stringValue = autoName
        }
        updateNote()
    }

    private func updateNote() {
        let img = selectedImage
        note.stringValue = img.isCached ? "Already downloaded." : "Downloads about \(img.downloadMB) MB the first time."
    }

    private func setBusy(_ busy: Bool, _ text: String, fraction: Double? = nil, error: Bool = false) {
        [nameField, image, cpus, memory, disk, createButton, cancelButton].forEach { $0.isEnabled = !busy }
        status.stringValue = text
        status.textColor = error ? .systemRed : .secondaryLabelColor
        progress.isHidden = !busy
        if let fraction {
            progress.isIndeterminate = false
            progress.doubleValue = fraction * 100
        } else {
            progress.isIndeterminate = true
        }
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    @objc private func cancel() {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window, returnCode: .cancel)
    }

    @objc private func create() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { setBusy(false, "Give the virtual machine a name.", error: true); return }
        guard !existing.contains(VMLibrary.slug(name)) else {
            setBusy(false, "There's already one called \(VMLibrary.slug(name)).", error: true); return
        }
        let mem = memoryChoices.first { "\($0 / 1024) GB" == memory.titleOfSelectedItem } ?? 2048
        let gb = diskChoices.first { "\($0) GB" == disk.titleOfSelectedItem } ?? 20
        let cpuCount = Int(cpus.titleOfSelectedItem ?? "2") ?? 2
        let imageID = selectedImage.id
        setBusy(true, "Preparing…")
        weak let sheet = self
        Task { @MainActor in
            do {
                let config = try await VMLibrary.create(name: name, cpus: cpuCount, memoryMB: mem, diskGB: gb,
                                                        imageID: imageID) { text, fraction in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let pct = fraction.map { String(format: " %.0f%%", $0 * 100) } ?? ""
                            sheet?.setBusy(true, text + pct, fraction: fraction)
                        }
                    }
                }
                if let window, let parent = window.sheetParent { parent.endSheet(window, returnCode: .OK) }
                onCreated?(config.id)
            } catch {
                setBusy(false, error.localizedDescription, error: true)
            }
        }
    }
}
