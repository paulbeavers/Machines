import AppKit

/// The app's preferences (UserDefaults) and where it keeps its data.
@MainActor
enum AppSettings {
    /// ~/Library/Application Support/Machines (VMs and their cached base images live under it).
    nonisolated static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Machines")
    }

    private static let terminalKey = "TerminalApp"
    private static let sectionKey = "SelectedSection"
    private static let showStoppedKey = "ShowStoppedContainers"

    /// The terminal app for consoles, shells and logs; Terminal when the chosen one is gone.
    static var terminal: TerminalApp {
        get {
            let saved = UserDefaults.standard.string(forKey: terminalKey).flatMap(TerminalApp.init(rawValue:))
            return saved.flatMap { $0.isInstalled ? $0 : nil } ?? .terminal
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: terminalKey) }
    }

    static var section: String? {
        get { UserDefaults.standard.string(forKey: sectionKey) }
        set { UserDefaults.standard.set(newValue, forKey: sectionKey) }
    }

    static var showStoppedContainers: Bool {
        get { UserDefaults.standard.bool(forKey: showStoppedKey) }
        set { UserDefaults.standard.set(newValue, forKey: showStoppedKey) }
    }
}

/// Terminal apps Machines can open windows in.
enum TerminalApp: String, CaseIterable {
    case terminal, iterm, kitty

    var name: String {
        switch self {
        case .terminal: return "Terminal"
        case .iterm: return "iTerm"
        case .kitty: return "kitty"
        }
    }

    var bundleID: String {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iterm: return "com.googlecode.iterm2"
        case .kitty: return "net.kovidgoyal.kitty"
        }
    }

    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    var isInstalled: Bool { self == .terminal || appURL != nil }
}

/// Opens a command in a new window of the chosen terminal app. The command goes into a small
/// throwaway script (it deletes itself when it starts), which every terminal can run: Terminal
/// and iTerm open `.command` files, kitty runs it as its program.
@MainActor
enum TerminalLauncher {
    /// `hold`: keep the window open after the command ends, so its last output (an exited
    /// `docker run`, a stopped log stream) can still be read. False if nothing could be opened.
    @discardableResult
    static func open(title: String, _ command: [String], hold: Bool = false) -> Bool {
        let app = AppSettings.terminal
        guard let script = writeScript(title: title, command: command, hold: hold) else { return false }
        var args: [String]
        switch app {
        case .terminal, .iterm:
            args = ["-b", app.bundleID, script.path]
        case .kitty:
            // `open -n`: a new kitty instance per window, which closes with its command.
            args = ["-n", "-b", app.bundleID, "--args", "--title", title, script.path]
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = args
        do { try p.run() } catch { return false }
        return true
    }

    /// Single-quoted for /bin/bash.
    nonisolated static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func writeScript(title: String, command: [String], hold: Bool) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Machines-launch")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("\(UUID().uuidString).command")
        let line = command.map(shellQuote).joined(separator: " ")
        var script = """
        #!/bin/bash
        rm -f -- "$0"
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        printf '\\033]0;%s\\007' \(shellQuote(title))
        clear

        """
        if hold {
            script += """
            \(line)
            status=$?
            printf '\\n\\033[2m[exited with status %d — press any key to close]\\033[0m' "$status"
            read -rsn1
            exit 0

            """
        } else {
            script += "exec \(line)\n"
        }
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        } catch {
            return nil
        }
    }

    /// Tells the user nothing opened.
    static func showFailure(in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Couldn't open \(AppSettings.terminal.name)"
        alert.informativeText = "Choose another terminal app in Machines → Settings."
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Machines → Settings…
@MainActor
final class SettingsWindowController: NSWindowController {
    private let terminalPopup = NSPopUpButton()
    private let folderLabel = NSTextField(labelWithString: "")

    init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 170),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)

        let installed = TerminalApp.allCases.filter(\.isInstalled)
        for t in installed {
            terminalPopup.addItem(withTitle: t.name)
            terminalPopup.lastItem?.representedObject = t.rawValue
            if let url = t.appURL {
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                icon.size = NSSize(width: 16, height: 16)
                terminalPopup.lastItem?.image = icon
            }
        }
        terminalPopup.selectItem(at: installed.firstIndex(of: AppSettings.terminal) ?? 0)
        terminalPopup.target = self
        terminalPopup.action = #selector(terminalChanged)

        let terminalNote = NSTextField(wrappingLabelWithString: "VM consoles, SSH sessions, container shells and logs open in this app.")
        terminalNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        terminalNote.textColor = .secondaryLabelColor

        folderLabel.stringValue = (VMLibrary.directory.path as NSString).abbreviatingWithTildeInPath
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.textColor = .secondaryLabelColor
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let reveal = NSButton(title: "Show in Finder", target: self, action: #selector(revealFolder))
        let folderRow = NSStackView(views: [folderLabel, reveal])
        folderRow.spacing = 8

        let grid = NSGridView(views: [
            [label("Open terminals in:"), terminalPopup],
            [NSGridCell.emptyContentView, terminalNote],
            [label("Virtual machines:"), folderRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.row(at: 1).topPadding = -4
        grid.row(at: 2).topPadding = 12
        grid.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            terminalNote.widthAnchor.constraint(equalToConstant: 320),
            folderRow.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        window.contentView = content
        window.center()
        window.setFrameAutosaveName("Settings")
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }

    @objc private func terminalChanged() {
        if let raw = terminalPopup.selectedItem?.representedObject as? String, let t = TerminalApp(rawValue: raw) {
            AppSettings.terminal = t
        }
    }

    @objc private func revealFolder() {
        try? FileManager.default.createDirectory(at: VMLibrary.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([VMLibrary.directory])
    }
}
