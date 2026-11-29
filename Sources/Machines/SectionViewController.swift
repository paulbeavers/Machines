import AppKit

/// The shared shape of the three content panes (Virtual Machines, Containers, Images): a table, an
/// empty-state message over it, and a status bar below. The menu bar and toolbar actions are
/// declared here; each pane implements and validates the ones that apply to it.
@MainActor
class SectionViewController: NSViewController, NSMenuItemValidation, NSToolbarItemValidation, NSMenuDelegate,
                             NSTableViewDataSource, NSTableViewDelegate {
    let tableView = ActionTableView()
    let scrollView = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    let statusAccessory = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyMessage = NSTextField(wrappingLabelWithString: "")
    private let emptyButton = NSButton(title: "", target: nil, action: nil)
    private let emptyStack = NSStackView()

    /// Shown in the status bar instead of the summary (progress, the last error).
    var message: String? { didSet { updateStatus() } }
    var messageIsError = false
    var busy = false { didSet { busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); spinner.isHidden = !busy } }

    override func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 760, height: 480))
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowSizeStyle = .medium
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        emptyTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        emptyTitle.textColor = .secondaryLabelColor
        emptyTitle.alignment = .center
        emptyMessage.textColor = .secondaryLabelColor
        emptyMessage.alignment = .center
        emptyMessage.preferredMaxLayoutWidth = 380
        emptyButton.bezelStyle = .rounded
        emptyStack.orientation = .vertical
        emptyStack.spacing = 10
        emptyStack.setViews([emptyTitle, emptyMessage, emptyButton], in: .center)
        emptyStack.setCustomSpacing(18, after: emptyMessage)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        statusAccessory.spacing = 8
        let statusBar = NSStackView(views: [statusAccessory, statusLabel, spinner])
        statusBar.spacing = 10
        statusBar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        [scrollView, emptyStack, separator, statusBar].forEach(root.addSubview)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.topAnchor.constraint(equalTo: separator.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 28),
            emptyStack.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor, constant: 10),
            emptyStack.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),
        ])
        view = root
        setUpTable()
    }

    /// Columns etc.
    func setUpTable() {}

    func addColumn(_ id: String, _ title: String, width: CGFloat, min: CGFloat = 40, max: CGFloat = 10000) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        col.title = title
        col.width = width
        col.minWidth = min
        col.maxWidth = max
        tableView.addTableColumn(col)
    }

    // MARK: Status and empty state

    /// The status bar text when there's no message ("3 machines, 1 running").
    var summary: String { "" }

    func updateStatus() {
        statusLabel.stringValue = message ?? summary
        statusLabel.textColor = message != nil && messageIsError ? .systemRed : .secondaryLabelColor
        statusLabel.toolTip = message
    }

    func show(_ text: String?, error: Bool = false) {
        messageIsError = error
        message = text
    }

    /// Nil hides the empty-state message.
    func setEmpty(title: String?, message: String = "", button: String? = nil, action: Selector? = nil) {
        emptyStack.isHidden = title == nil
        emptyTitle.stringValue = title ?? ""
        emptyMessage.stringValue = message
        emptyMessage.isHidden = message.isEmpty
        emptyButton.isHidden = button == nil
        emptyButton.title = button ?? ""
        emptyButton.target = self
        emptyButton.action = action
    }

    // MARK: Table helpers

    /// A text cell (with an optional leading image) for `column`, reused by identifier.
    func textCell(_ column: NSTableColumn?, _ text: String, image: NSImage? = nil, secondary: Bool = false,
                  monospaced: Bool = false, tooltip: String? = nil) -> NSView {
        let id = NSUserInterfaceItemIdentifier((column?.identifier.rawValue ?? "group") + (image != nil ? "+img" : ""))
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? TextCellView.make(id, withImage: image != nil)
        cell.textField?.stringValue = text
        cell.textField?.textColor = secondary ? .secondaryLabelColor : .labelColor
        cell.textField?.font = monospaced ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                                          : .systemFont(ofSize: NSFont.systemFontSize)
        cell.imageView?.image = image
        cell.toolTip = tooltip
        return cell
    }

    /// A small coloured status dot.
    static func dot(_ color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color])))
    }

    /// The row the user is acting on (a right-click selects the clicked row first).
    var actionRow: Int { tableView.selectedRow }

    @objc func tableDoubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        defaultAction()
    }

    /// Double-click or Return.
    func defaultAction() {}

    func numberOfRows(in tableView: NSTableView) -> Int { 0 }

    // MARK: Actions (overridden per pane)

    @objc func startStop(_ sender: Any?) {}
    @objc func restart(_ sender: Any?) {}
    @objc func pauseResume(_ sender: Any?) {}
    @objc func openTerminal(_ sender: Any?) {}
    @objc func openSSH(_ sender: Any?) {}
    @objc func showLogs(_ sender: Any?) {}
    @objc func showLogHistory(_ sender: Any?) {}
    @objc func openInBrowser(_ sender: Any?) {}
    @objc func showInFinder(_ sender: Any?) {}
    @objc func delete(_ sender: Any?) {}
    @objc func refresh(_ sender: Any?) {}

    /// Whether `action` applies right now.
    func canPerform(_ action: Selector) -> Bool { false }
    /// The menu/toolbar title for `action` in this pane ("Open Shell", "Stop"…), nil to leave it.
    func title(for action: Selector) -> String? { nil }
    /// The toolbar image for `action`, when it depends on the selection (play vs stop).
    func symbol(for action: Selector) -> String? { nil }
    /// The actions for the right-click menu, nil for a separator.
    var contextActions: [Selector?] { [] }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        if let title = title(for: action) { item.title = title }
        return canPerform(action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let action = item.action else { return false }
        if let title = title(for: action) { item.label = title; item.toolTip = title }
        if let symbol = symbol(for: action) { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label) }
        return canPerform(action)
    }

    /// Builds the right-click menu (actions for the clicked row).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, tableView.delegate?.tableView?(tableView, shouldSelectRow: row) ?? true else { return }
        if row != tableView.selectedRow { tableView.selectRowIndexes([row], byExtendingSelection: false) }
        for action in contextActions {
            guard let action else { menu.addItem(.separator()); continue }
            let item = menu.addItem(withTitle: title(for: action) ?? "", action: action, keyEquivalent: "")
            item.target = self
        }
    }
}

/// Return runs the pane's default action; Delete (⌫) removes.
final class ActionTableView: NSTableView {
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        let pane = delegate as? SectionViewController
        if [36, 76].contains(event.keyCode), plain, selectedRow >= 0, let pane {
            pane.defaultAction()
        } else if [51, 117].contains(event.keyCode), selectedRow >= 0, let pane {
            if pane.canPerform(#selector(SectionViewController.delete(_:))) { pane.delete(self) } else { NSSound.beep() }
        } else {
            super.keyDown(with: event)
        }
    }
}

final class TextCellView: NSTableCellView {
    static func make(_ id: NSUserInterfaceItemIdentifier, withImage: Bool) -> TextCellView {
        let cell = TextCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(text)
        cell.textField = text
        var constraints = [
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
        ]
        if withImage {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            constraints += [
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 12),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            ]
        } else {
            constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }
}

enum Format {
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func age(_ unix: Int) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: Date(timeIntervalSince1970: TimeInterval(unix)), relativeTo: Date())
    }

    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
}
