import AppKit

if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { AppIcon.render(to: CommandLine.arguments[i + 1]) }
    exit(0)
}

// A terminal window attached to a VM's console: `--console <socket> [name]` (no app, a byte pipe).
if let i = CommandLine.arguments.firstIndex(of: "--console"), i + 1 < CommandLine.arguments.count {
    let name = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : "VM"
    ConsoleClient.run(socketPath: CommandLine.arguments[i + 1], name: name)
}

MainActor.assumeIsolated {
    // One Machines per VMs folder: two would start the same VM against one disk image. The lock
    // is per folder, so a test run on a scratch folder never blocks the real app.
    if !VMFolderLock.acquire() {
        VMFolderLock.showRunningCopy()
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // A scripted test never appears in the Dock or on screen.
    app.setActivationPolicy(SelfTest.isRunning ? .prohibited : .regular)
    app.run()
}
