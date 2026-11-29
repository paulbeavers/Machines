import AppKit

/// Scripted end-to-end tests, run headless (never on screen, no Dock icon):
///
/// - `MACHINES_TEST=<log> MACHINES_VMS_DIR=<scratch> [MACHINES_TEST_IMAGE=debian-13] Machines`
///   creates a VM, boots it, talks to it through a real console client (this program run as
///   `--console`, like a terminal window does), checks its IP and SSH, shuts it down and quits.
/// - `MACHINES_DOCKER_TEST=<log> Machines` lists containers and images through the panes,
///   against the real Docker daemon. It only touches throwaway `machines-test-*` containers and
///   the `alpine:3.20` image (removed afterwards only if it pulled it).
@MainActor
enum SelfTest {
    nonisolated static var isRunning: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["MACHINES_TEST"] != nil || env["MACHINES_DOCKER_TEST"] != nil
    }

    static func run() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if let log = env["MACHINES_TEST"] { runVM(log: Log(log), imageID: env["MACHINES_TEST_IMAGE"] ?? "debian-13"); return true }
        if let log = env["MACHINES_DOCKER_TEST"] { runDocker(log: Log(log)); return true }
        return false
    }

    struct Log {
        let path: String
        init(_ path: String) {
            self.path = path
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        func callAsFunction(_ t: String) {
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data("\(t)\n".utf8)) }
        }
    }

    private static func runVM(log: Log, imageID: String) {
        Task { @MainActor in
            do {
                let cfg = try await VMLibrary.create(name: "t-machines", cpus: 2, memoryMB: 2048, diskGB: 10, imageID: imageID) { _, _ in }
                log("created \(cfg.id)")
                let vm = VMManager.shared.instance(cfg.id)!
                guard let server = ConsoleServer.server(for: vm) else { log("FAIL no console server"); NSApp.terminate(nil); return }
                log("socket \(server.path)")
                vm.start()
                for _ in 0..<240 where !String(decoding: vm.consoleHistory, as: UTF8.self).contains("$ ") {
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                log("prompt seen: \(String(decoding: vm.consoleHistory, as: UTF8.self).contains("$ "))")

                // A console client, exactly as a terminal window runs it, fed by a pipe.
                let client = Process()
                client.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
                client.arguments = ["--console", server.path, cfg.name]
                let input = Pipe(), output = Pipe()
                client.standardInput = input
                client.standardOutput = output
                try client.run()
                try await Task.sleep(nanoseconds: 1_000_000_000)
                input.fileHandleForWriting.write(Data("echo MACHINES-CONSOLE-OK $(uname -s)\n".utf8))
                try await Task.sleep(nanoseconds: 3_000_000_000)
                input.fileHandleForWriting.closeFile()
                client.terminate()
                let seen = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
                log("client got \(seen.count) bytes; round trip: \(seen.contains("MACHINES-CONSOLE-OK Linux"))")
                log("client tail: \(String(seen.suffix(300)).debugDescription)")

                var ip: String?
                for _ in 0..<40 { ip = vm.ipAddress; if ip != nil { break }; try await Task.sleep(nanoseconds: 500_000_000) }
                log("ip \(ip ?? "NONE")")
                if let ip {
                    let ssh = try? VMLibrary.run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no",
                                                                 "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5",
                                                                 "-o", "LogLevel=ERROR", "\(cfg.user)@\(ip)", "hostname; sudo -n whoami"])
                    log("ssh: \(ssh?.replacingOccurrences(of: "\n", with: " ") ?? "FAILED")")
                }
            } catch {
                log("ERROR \(error.localizedDescription)")
            }
            NSApp.terminate(nil) // applicationShouldTerminate shuts the VM down cleanly first
        }
    }

    private static func runDocker(log: Log) {
        Task { @MainActor in
            let docker = DockerClient.cliPath
            guard let client = DockerClient.discover() else { log("no Docker socket"); NSApp.terminate(nil); return }
            log("socket \(client.socketPath)")
            // Leave the user's own alpine:3.20 alone: only remove it if this test pulled it.
            let hadAlpine = (try? await client.request("GET", "/images/alpine:3.20/json"))?.ok == true
            _ = try? await client.call("POST", "/images/create?fromImage=alpine&tag=3.20", timeout: 120)
            func sh(_ args: [String]) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: docker)
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            sh(["run", "-d", "--name", "machines-test-web", "-p", "18090:80", "--label", "com.docker.compose.project=machines-test",
                "--label", "com.docker.compose.service=web", "alpine:3.20", "sleep", "600"])
            sh(["run", "-d", "--name", "machines-test-solo", "alpine:3.20", "sleep", "600"])
            DockerModel.shared.start()
            let containers = ContainerListViewController()
            let images = ImageListViewController()
            _ = containers.view
            _ = images.view
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            log("connected \(DockerModel.shared.connected)")
            log("--- containers"); containers.debugRows().filter { $0.contains("machines-test") }.forEach { log($0) }
            log("--- images (\(images.debugRows().count))"); images.debugRows().filter { $0.contains("alpine") }.forEach { log($0) }
            sh(["rm", "-f", "machines-test-web", "machines-test-solo"])
            if !hadAlpine { sh(["rmi", "alpine:3.20"]) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            log("after cleanup: \(containers.debugRows().filter { $0.contains("machines-test") }.count) test rows")
            NSApp.terminate(nil)
        }
    }
}
