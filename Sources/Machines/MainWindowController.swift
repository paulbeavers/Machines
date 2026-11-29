import AppKit

/// The main window: a source-list sidebar (Virtual Machines, Containers, Images), the selected
/// pane, and a unified toolbar whose buttons follow the pane.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    enum Section: String, CaseIterable {
        case vms, containers, images

        var title: String {
            switch self {
            case .vms: return "Virtual Machines"
            case .containers: return "Containers"
            case .images: return "Images"
            }
        }
        var symbol: String {
            switch self {
            case .vms: return "server.rack"
            case .containers: return "shippingbox"
            case .images: return "square.stack.3d.up"
            }
        }
    }

    let vmList = VMListViewController()
    let containerList = ContainerListViewController()
    let imageList = ImageListViewController()
    private let sidebar = SidebarViewController()
    private let content = PaneContainerViewController()
    private let split = NSSplitViewController()
    private(set) var section: Section = .vms

    private var pane: SectionViewController {
        switch section {
        case .vms: return vmList
        case .containers: return containerList
        case .images: return imageList
        }
    }

    init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 380)
        window.title = "Machines"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 280
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 480
        split.splitViewItems = [sidebarItem, contentItem]
        split.splitView.autosaveName = "MainSplit"
        sidebar.onSelect = { [weak self] in self?.show($0) }

        section = AppSettings.section.flatMap(Section.init(rawValue:)) ?? .vms
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false

        window.contentViewController = split
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.setFrameAutosaveName("MainWindow")
        if !window.setFrameUsingName("MainWindow") { window.center() }
        show(section, force: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ section: Section, force: Bool = false) {
        guard force || section != self.section else { return }
        self.section = section
        AppSettings.section = section.rawValue
        sidebar.select(section)
        content.show(pane)
        window?.title = section.title
        rebuildToolbar()
        window?.makeFirstResponder(pane.tableView)
    }

    @objc func showVirtualMachines(_ sender: Any?) { show(.vms) }
    @objc func showContainers(_ sender: Any?) { show(.containers) }
    @objc func showImages(_ sender: Any?) { show(.images) }

    /// Menu and toolbar actions reach the visible pane even while the sidebar has focus.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if pane.responds(to: action) { return pane }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    // MARK: Toolbar

    private struct Tool {
        let id: String, label: String, symbol: String, action: Selector
    }

    private static let tools: [Tool] = [
        Tool(id: "newVM", label: "New Virtual Machine", symbol: "plus", action: #selector(VMListViewController.newVirtualMachine(_:))),
        Tool(id: "pull", label: "Pull Image", symbol: "arrow.down.circle", action: #selector(ImageListViewController.pullImage(_:))),
        Tool(id: "startStop", label: "Start", symbol: "play.fill", action: #selector(SectionViewController.startStop(_:))),
        Tool(id: "restart", label: "Restart", symbol: "arrow.clockwise", action: #selector(SectionViewController.restart(_:))),
        Tool(id: "pause", label: "Pause", symbol: "pause.fill", action: #selector(SectionViewController.pauseResume(_:))),
        Tool(id: "terminal", label: "Open Console", symbol: "terminal", action: #selector(SectionViewController.openTerminal(_:))),
        Tool(id: "ssh", label: "Open SSH Session", symbol: "network", action: #selector(SectionViewController.openSSH(_:))),
        Tool(id: "logs", label: "Follow Logs", symbol: "doc.text", action: #selector(SectionViewController.showLogs(_:))),
        Tool(id: "browser", label: "Open in Browser", symbol: "safari", action: #selector(SectionViewController.openInBrowser(_:))),
        Tool(id: "prune", label: "Remove Unused Images", symbol: "sparkles", action: #selector(ImageListViewController.pruneImages(_:))),
        Tool(id: "delete", label: "Delete", symbol: "trash", action: #selector(SectionViewController.delete(_:))),
    ]

    private static let fixed: [NSToolbarItem.Identifier] = [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace]

    private func ids(for section: Section) -> [NSToolbarItem.Identifier] {
        let names: [String]
        switch section {
        case .vms: names = ["startStop", "terminal", "ssh", "delete", "space", "newVM"]
        case .containers: names = ["startStop", "restart", "pause", "terminal", "logs", "browser", "delete"]
        case .images: names = ["terminal", "delete", "prune", "space", "pull"]
        }
        return names.map { $0 == "space" ? .space : NSToolbarItem.Identifier($0) }
    }

    private func rebuildToolbar() {
        guard let toolbar = window?.toolbar else { return }
        while toolbar.items.count > Self.fixed.count { toolbar.removeItem(at: Self.fixed.count) }
        for (i, id) in ids(for: section).enumerated() { toolbar.insertItem(withItemIdentifier: id, at: Self.fixed.count + i) }
        toolbar.validateVisibleItems()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.fixed + ids(for: section) }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.fixed + [.space] + Self.tools.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tool = Self.tools.first(where: { $0.id == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = tool.label
        item.paletteLabel = tool.label
        item.toolTip = tool.label
        item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)
        item.action = tool.action
        item.isBordered = true
        return item // target nil: the responder chain reaches the pane (see supplementalTarget)
    }
}

/// Holds the visible pane.
@MainActor
final class PaneContainerViewController: NSViewController {
    override func loadView() { view = NSView(frame: CGRect(x: 0, y: 0, width: 760, height: 480)) }

    func show(_ pane: NSViewController) {
        guard !children.contains(pane) else { return }
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        addChild(pane)
        pane.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pane.view)
        NSLayoutConstraint.activate([
            pane.view.topAnchor.constraint(equalTo: view.topAnchor),
            pane.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pane.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pane.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }
}

/// The source list, with running counts as badges.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row { case header(String), item(MainWindowController.Section) }
    private let rows: [Row] = [.header("Linux"), .item(.vms), .header("Docker"), .item(.containers), .item(.images)]
    private let table = NSTableView()
    var onSelect: ((MainWindowController.Section) -> Void)?

    override func loadView() {
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 400))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        table.style = .sourceList
        table.headerView = nil
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowSizeStyle = .default
        table.dataSource = self
        table.delegate = self
        table.floatsGroupRows = false
        scroll.documentView = table
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(countsChanged), name: .vmsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(countsChanged), name: .dockerDidChange, object: nil)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.sizeLastColumnToFit() // the one column spans the sidebar
    }

    func select(_ section: MainWindowController.Section) {
        _ = view
        guard let i = rows.firstIndex(where: { if case .item(section) = $0 { return true }; return false }),
              table.selectedRow != i else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
    }

    private var shownBadges: [String?] = []

    @objc private func countsChanged() {
        let badges = MainWindowController.Section.allCases.map(badge)
        guard badges != shownBadges else { return }
        shownBadges = badges
        let selected = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(selected, byExtendingSelection: false)
    }

    private func badge(_ section: MainWindowController.Section) -> String? {
        let n: Int
        switch section {
        case .vms: n = VMManager.shared.running.count
        case .containers: n = DockerModel.shared.containers.filter(\.isRunning).count
        case .images: return nil
        }
        return n > 0 ? "\(n)" : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -2),
            ])
            return cell
        case .item(let section):
            let cell = NSTableCellView()
            let image = NSImageView(image: NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)!)
            image.contentTintColor = .controlAccentColor
            let label = NSTextField(labelWithString: section.title)
            label.lineBreakMode = .byTruncatingTail
            let badge = NSTextField(labelWithString: self.badge(section) ?? "")
            badge.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            badge.textColor = .secondaryLabelColor
            badge.toolTip = "Running"
            for v in [image, label, badge] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
            cell.imageView = image
            cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                badge.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
                badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRow >= 0, case .item(let section) = rows[table.selectedRow] else { return }
        onSelect?(section)
    }
}
