import AppKit

extension Notification.Name {
    /// Docker's containers, images, stats, connection or status message changed.
    static let dockerDidChange = Notification.Name("MachinesDockerDidChange")
}

/// The Docker daemon as the Containers and Images panes see it (Docker Desktop, Colima,
/// OrbStack, Podman — anything serving the Docker API on a Unix socket). Kept live with the
/// events stream; a timer reconnects when Docker starts later and refreshes status text and
/// CPU/memory while a Docker pane is on screen.
@MainActor
final class DockerModel {
    static let shared = DockerModel()

    private(set) var client: DockerClient?
    private(set) var connected = false
    private(set) var containers: [DockerContainer] = []
    private(set) var images: [DockerImage] = []
    private(set) var stats: [String: DockerStats] = [:]
    /// Progress or the last error of an action, for the status bar.
    private(set) var message: String?
    enum MessageKind { case progress, info, error }
    private(set) var messageKind = MessageKind.info
    private var messageClear: DispatchWorkItem?

    /// Panes showing Docker data right now (they get status and stats refreshes).
    var viewers = 0

    private var events: DockerStream?
    private var timer: Timer?
    private var reloadPending = false
    private var reloadGeneration = 0
    private var connecting = false
    private var statsInFlight = false

    private init() {}

    func start() {
        guard timer == nil else { return }
        connect()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.connected else { self.connect(); return }
                // Status text ("Up 5 minutes") only changes between events; keep it current.
                guard self.viewers > 0 else { return }
                Task { @MainActor in await self.reload(images: false) }
                self.refreshStats()
            }
        }
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        let e = events
        events = nil // so onEnd doesn't treat it as a lost daemon
        e?.cancel()
    }

    private func changed() { NotificationCenter.default.post(name: .dockerDidChange, object: self) }

    // MARK: Connection & data

    /// One connection attempt at a time (the timer retries while Docker starts, and a ping can
    /// take up to 3 s — an old, failing one must not tear down a newer connection).
    func connect() {
        guard !connecting else { return }
        guard let client = DockerClient.discover() else { setDisconnected(); return }
        self.client = client
        connecting = true
        Task { @MainActor in
            defer { connecting = false }
            guard (try? await client.request("GET", "/_ping", timeout: 3))?.ok == true else {
                if !connected { setDisconnected() }
                return
            }
            connected = true
            startEvents()
            await reload()
            refreshStats()
        }
    }

    private func setDisconnected() {
        let was = connected || !containers.isEmpty || !images.isEmpty
        connected = false
        events?.cancel()
        events = nil
        containers = []
        images = []
        stats = [:]
        if was { changed() }
    }

    /// Docker's event stream: reload whenever a container or image changes.
    private func startEvents() {
        guard let client, events == nil else { return }
        let filters = #"{"type":["container","image"]}"#.urlQueryEscaped
        var stream: DockerStream?
        stream = client.stream("GET", "/events?filters=\(filters)", onLine: { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleReload() } }
        }, onEnd: { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Only the current stream ending means the daemon went away (not one we cancelled
                    // or replaced); the timer then reconnects.
                    guard let self, let s = stream, self.events === s else { return }
                    self.events = nil
                    self.setDisconnected()
                }
            }
        })
        events = stream
    }

    /// Events come in bursts (a compose up is dozens); coalesce them.
    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                self?.reloadPending = false
                Task { @MainActor in await self?.reload() }
            }
        }
    }

    /// `images: false` — the periodic status refresh only needs the containers. An older reload
    /// that finishes after a newer one is dropped.
    func reload(images withImages: Bool = true) async {
        guard let client else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        do {
            async let containersJSON = client.get("/containers/json?all=1", as: [DockerContainer].self)
            async let imagesJSON: [DockerImage]? = withImages ? client.get("/images/json", as: [DockerImage].self) : nil
            let cs = try await containersJSON
            let ims = try await imagesJSON ?? images
            guard generation == reloadGeneration else { return } // a newer reload already applied
            let sorted = cs.sorted { a, b in
                let pa = a.composeProject ?? "~", pb = b.composeProject ?? "~" // compose groups first
                return (pa, a.name) < (pb, b.name)
            }
            let newImages = ims.sorted { $0.created > $1.created }
            guard sorted != containers || newImages != images else { return }
            containers = sorted
            images = newImages
            stats = stats.filter { id, _ in containers.contains { $0.id == id && $0.isRunning } }
            changed()
        } catch {
            show(error.localizedDescription, .error)
        }
    }

    private func refreshStats() {
        guard let client, !statsInFlight else { return }
        let running = containers.filter(\.isRunning).map(\.id)
        guard !running.isEmpty else { return }
        statsInFlight = true
        Task { @MainActor in
            // stream=false waits for two samples (≈1 s), which gives the CPU delta.
            await withTaskGroup(of: (String, DockerStats?).self) { group in
                for id in running {
                    group.addTask {
                        let r = try? await client.request("GET", "/containers/\(id)/stats?stream=false", timeout: 10)
                        return (id, r.flatMap { $0.ok ? DockerStats(json: $0.body) : nil })
                    }
                }
                for await (id, s) in group { if let s { stats[id] = s } }
            }
            statsInFlight = false
            changed()
        }
    }

    /// `.info` messages ("Pulled postgres:17") clear by themselves after a few seconds.
    func show(_ text: String?, _ kind: MessageKind = .progress) {
        message = text
        messageKind = kind
        messageClear?.cancel()
        if text != nil, kind == .info {
            let clear = DispatchWorkItem {
                MainActor.assumeIsolated {
                    let model = DockerModel.shared
                    if model.message == text { model.show(nil) }
                }
            }
            messageClear = clear
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: clear)
        }
        changed()
    }

    /// Run an API call, showing progress and any error in the status bar. The events stream
    /// refreshes the lists.
    func api(_ progress: String, _ work: @escaping (DockerClient) async throws -> Data) {
        guard let client else { return }
        show(progress)
        Task { @MainActor in
            do {
                _ = try await work(client)
                show(nil)
                await reload()
            } catch {
                show(error.localizedDescription, .error)
            }
        }
    }

    // MARK: Pulling and pruning images

    /// Pull `ref` ("name[:tag]" or "name@digest"); `progress` gets (status, fraction or nil).
    /// Cancel with the returned stream.
    func pull(_ ref: String, progress: @escaping @MainActor (String, Double?) -> Void,
              done: @escaping @MainActor (String?) -> Void) -> DockerStream? {
        guard let client else { done("Docker isn't running."); return nil }
        // A registry port's colon comes before the last slash.
        var image = ref, tag = "latest"
        if !ref.contains("@"), let colon = ref.lastIndex(of: ":"), !ref[colon...].contains("/") {
            image = String(ref[..<colon])
            tag = String(ref[ref.index(after: colon)...])
        }
        let path = ref.contains("@") ? "/images/create?fromImage=\(ref.urlQueryEscaped)"
                                     : "/images/create?fromImage=\(image.urlQueryEscaped)&tag=\(tag.urlQueryEscaped)"
        var layers: [String: (current: Double, total: Double)] = [:]
        var failure: String?
        return client.stream("POST", path, onLine: { line in
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            let error = o["error"] as? String
            let id = o["id"] as? String
            let detail = o["progressDetail"] as? [String: Any]
            let current = (detail?["current"] as? NSNumber)?.doubleValue ?? 0
            let total = (detail?["total"] as? NSNumber)?.doubleValue ?? 0
            let status = o["status"] as? String ?? ""
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let error { failure = error; return }
                    if let id, total > 0 { layers[id] = (current, total) }
                    let cur = layers.values.reduce(0) { $0 + $1.current }, tot = layers.values.reduce(0) { $0 + $1.total }
                    progress(status, tot > 0 ? cur / tot : nil)
                }
            }
        }, onEnd: { response, error in
            let message = error?.localizedDescription ?? (response.map { $0.ok ? nil : $0.errorMessage } ?? nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    done(failure ?? message)
                    Task { @MainActor in await DockerModel.shared.reload() }
                }
            }
        })
    }

    /// Remove dangling (untagged) images; the space freed, in bytes.
    func pruneDangling() async throws -> Int64 {
        guard let client else { return 0 }
        let filters = #"{"dangling":["true"]}"#.urlQueryEscaped
        let data = try await client.call("POST", "/images/prune?filters=\(filters)", timeout: 120)
        await reload()
        return ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["SpaceReclaimed"] as? NSNumber)?.int64Value ?? 0
    }

    var socketDescription: String {
        client.map { ($0.socketPath as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    static var dockerDesktopURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.docker.docker")
    }
}
