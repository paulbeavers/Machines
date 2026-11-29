import AppKit

/// Machines: Linux virtual machines (Apple's Virtualization framework) and Docker containers and
/// images, in one window. VMs live in this process: closing the window keeps them running, and
/// quitting shuts them down cleanly.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated static let bundleID = "io.pbcs.Machines"

    private var mainWindow: MainWindowController!
    private var settings: SettingsWindowController?

    private var signalSources: [DispatchSourceSignal] = []
    /// A signal (kill, logout) asked us to quit: no question, just a clean shutdown.
    private var quittingFromSignal = false
    /// A quit is under way (VMs shutting down); further quit requests are ignored.
    private var quitting = false
    /// The "Quit Machines?" question is on screen.
    private var askingToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill` / logout: quit properly, so running VMs get a clean shutdown.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.signalReceived() }
            src.resume()
            signalSources.append(src)
            // If the main thread is stuck, a signal handled on it would never run: the watchdog
            // below exits anyway (armed on the first signal, from a background queue).
            let watchdog = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            watchdog.setEventHandler { Self.armWatchdog() }
            watchdog.resume()
            signalSources.append(watchdog)
        }
        NSApp.mainMenu = MainMenu.build()
        if SelfTest.run() { return } // scripted test (MACHINES_TEST / MACHINES_DOCKER_TEST), headless
        DockerModel.shared.start()
        mainWindow = MainWindowController()
        mainWindow.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // The Dock icon brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindow?.showWindow(nil) }
        return true
    }

    /// VMs keep running with the window closed; quit to stop them.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateCancel } // already shutting down; that quit finishes
        let running = VMManager.shared.running.count
        guard running > 0 else { return .terminateNow }
        if !SelfTest.isRunning, !quittingFromSignal {
            let alert = NSAlert()
            alert.messageText = "Quit Machines?"
            alert.informativeText = running == 1
                ? "The running virtual machine will be shut down."
                : "\(running) running virtual machines will be shut down."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            askingToQuit = true
            let answer = alert.runModal()
            askingToQuit = false
            // A signal while the question was up answers it: quit.
            guard answer == .alertFirstButtonReturn || quittingFromSignal else { return .terminateCancel }
        }
        quitting = true
        // Clean shutdown first (timers run in .common mode, so they fire while we wait).
        VMManager.shared.stopAll { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func signalReceived() {
        guard !quitting else { return } // a second kill / logout's SIGHUP after SIGTERM
        quittingFromSignal = true
        if askingToQuit {
            NSApp.abortModal() // the open "Quit?" question counts as answered (see above)
        } else {
            NSApp.terminate(nil)
        }
    }

    /// Exit even if the main thread never gets to the clean shutdown — longer than the slowest
    /// clean VM stop (15 s request + forced stop), so a working quit always finishes first.
    nonisolated private static func armWatchdog() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { exit(0) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        DockerModel.shared.shutdown()
    }

    // MARK: Menu actions

    @objc func showSettings(_ sender: Any?) {
        if settings == nil { settings = SettingsWindowController() }
        settings?.showWindow(nil)
    }

    @objc func showMainWindow(_ sender: Any?) {
        mainWindow?.showWindow(nil)
    }

    /// File → New Virtual Machine / Pull Image, also with the window closed.
    @objc func newVirtualMachine(_ sender: Any?) {
        mainWindow?.showWindow(nil)
        mainWindow?.show(.vms)
        mainWindow?.vmList.newVirtualMachine(sender)
    }

    @objc func pullImage(_ sender: Any?) {
        mainWindow?.showWindow(nil)
        mainWindow?.show(.images)
        mainWindow?.imageList.pullImage(sender)
    }

    // MARK: Dock menu: start and stop VMs without the window.

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let vms = VMManager.shared.all
        guard !vms.isEmpty else { return nil }
        let menu = NSMenu()
        for vm in vms {
            let item = NSMenuItem(title: vm.config.name, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let toggle = sub.addItem(withTitle: vm.state.isActive ? "Shut Down" : "Start",
                                     action: #selector(dockStartStop(_:)), keyEquivalent: "")
            toggle.target = self
            toggle.representedObject = vm.id
            let console = sub.addItem(withTitle: "Open Console", action: #selector(dockConsole(_:)), keyEquivalent: "")
            console.target = self
            console.representedObject = vm.id
            item.submenu = sub
            item.state = vm.state.isActive ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func dockStartStop(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let vm = VMManager.shared.instance(id) else { return }
        if vm.state.isActive { vm.stop() } else { vm.start() }
    }

    @objc private func dockConsole(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let vm = VMManager.shared.instance(id) else { return }
        if !ConsoleServer.openConsole(for: vm) { TerminalLauncher.showFailure(in: nil) }
    }
}

/// The menu bar.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ fill: (NSMenu) -> Void) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            fill(menu)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }

        _ = submenu("Machines") { m in
            add(m, "About Machines", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            m.addItem(.separator())
            add(m, "Settings…", #selector(AppDelegate.showSettings(_:)), ",")
            m.addItem(.separator())
            let services = add(m, "Services", nil)
            services.submenu = NSMenu(title: "Services")
            NSApp.servicesMenu = services.submenu
            m.addItem(.separator())
            add(m, "Hide Machines", #selector(NSApplication.hide(_:)), "h")
            add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
            m.addItem(.separator())
            add(m, "Quit Machines", #selector(NSApplication.terminate(_:)), "q")
        }
        _ = submenu("File") { m in
            add(m, "New Virtual Machine…", #selector(AppDelegate.newVirtualMachine(_:)), "n")
            add(m, "Pull Image…", #selector(AppDelegate.pullImage(_:)), "n", [.command, .shift])
            m.addItem(.separator())
            add(m, "Close", #selector(NSWindow.performClose(_:)), "w")
        }
        _ = submenu("Edit") { m in
            add(m, "Undo", Selector(("undo:")), "z")
            add(m, "Redo", Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cut", #selector(NSText.cut(_:)), "x")
            add(m, "Copy", #selector(NSText.copy(_:)), "c")
            add(m, "Paste", #selector(NSText.paste(_:)), "v")
            add(m, "Delete", #selector(NSText.delete(_:)), "\u{8}")
            add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
        }
        _ = submenu("View") { m in
            add(m, "Virtual Machines", #selector(MainWindowController.showVirtualMachines(_:)), "1")
            add(m, "Containers", #selector(MainWindowController.showContainers(_:)), "2")
            add(m, "Images", #selector(MainWindowController.showImages(_:)), "3")
            m.addItem(.separator())
            add(m, "Show Stopped Containers", #selector(ContainerListViewController.toggleShowStopped(_:)))
            m.addItem(.separator())
            add(m, "Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
            add(m, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }
        _ = submenu("Actions") { m in
            add(m, "Start", #selector(SectionViewController.startStop(_:)), "r")
            add(m, "Restart", #selector(SectionViewController.restart(_:)), "r", [.command, .shift])
            add(m, "Pause", #selector(SectionViewController.pauseResume(_:)))
            m.addItem(.separator())
            add(m, "Open Console", #selector(SectionViewController.openTerminal(_:)), "t")
            add(m, "Open SSH Session", #selector(SectionViewController.openSSH(_:)), "t", [.command, .shift])
            add(m, "Follow Logs", #selector(SectionViewController.showLogs(_:)), "l")
            add(m, "Log History", #selector(SectionViewController.showLogHistory(_:)), "l", [.command, .shift])
            add(m, "Open in Browser", #selector(SectionViewController.openInBrowser(_:)), "o")
            add(m, "Show in Finder", #selector(SectionViewController.showInFinder(_:)), "r", [.command, .option])
            m.addItem(.separator())
            add(m, "Remove Unused Images…", #selector(ImageListViewController.pruneImages(_:)))
        }
        let window = submenu("Window") { m in
            add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, "Zoom", #selector(NSWindow.performZoom(_:)))
            m.addItem(.separator())
            add(m, "Machines", #selector(AppDelegate.showMainWindow(_:)), "0")
            m.addItem(.separator())
            add(m, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        }
        NSApp.windowsMenu = window
        let help = submenu("Help") { _ in }
        NSApp.helpMenu = help
        return main
    }
}
