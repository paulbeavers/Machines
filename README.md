# Machines

Linux virtual machines and Docker containers for macOS, in one window.

- **Virtual machines** on Apple's Virtualization framework, made from cloud images: Debian 13/12,
  Ubuntu 26.04/24.04/26.10, Fedora, Rocky 10, AlmaLinux 10 and Alpine. They boot in seconds, log
  you in as your Mac user with passwordless `sudo` and your `~/.ssh/*.pub` keys, and get their
  own IP address. Open a VM's serial console (works without networking) or an SSH session in
  your terminal app.
- **Containers and images** from any Docker-compatible engine on a Unix socket: Docker Desktop,
  Colima, OrbStack, Podman, Rancher Desktop. Start, stop, restart, pause, open a shell, follow
  logs or read the log history, open a published port in your browser, remove; pull, run and
  remove images, and remove unused ones. Compose projects are grouped, and CPU and memory are
  shown live.

```bash
./scripts/build-app.sh            # → build/Machines.app
open build/Machines.app
```

Download the signed app from https://machines.pbcs.io, or build it yourself:
`./scripts/package.sh` makes a signed, notarized DMG when a Developer ID certificate is present.

- VMs keep running when the window is closed; quitting Machines shuts them down cleanly.
- Consoles, shells and logs open in Terminal, iTerm or kitty (Machines → Settings).
- VMs and cached images live in `~/Library/Application Support/Machines/VMs`.
- Requires an Apple Silicon Mac, macOS 13+, and a Swift toolchain to build.

## License

MIT — see [LICENSE](LICENSE).
