# CLAUDE.md — Machines

A standalone macOS app: Linux VMs (Apple Virtualization framework) and Docker containers/images
in one standard Mac window. Created 2026-11-28 by merging `../shoji-machines` and
`../shoji-containers` (the Shoji companion apps) into one app with no ties to Shoji (user: "make
shoji-machines into a stand alone app that is not related to shoji … a standard mac desktop
application … called Machines … with the functionality of shoji machines and shoji containers").
The VM engine's history is in `../shoji-machines/CLAUDE.md` and MacLucent's
(`../mactile/Sources/MacLucent/VM`); the Docker client's in `../shoji-containers/CLAUDE.md`.

## Build, run

```bash
./scripts/build-app.sh            # → build/Machines.app
open build/Machines.app
```

- Signed ad-hoc with `Resources/Machines.entitlements` (com.apple.security.virtualization — VMs
  can't start without it) and DR `identifier "io.pbcs.Machines"`. Keep both.
- Commit and push only when asked; Co-Authored-By line at the end of commit messages.

## Release and website

```bash
./scripts/package.sh       # signed + notarized DMG → build/Machines-<date>-<commit>.dmg
./scripts/deploy-web.sh    # publish web/ + the DMG to https://machines.pbcs.io (needs `aws login`)
./scripts/deploy-cdn.sh    # once: certificate, CloudFront, DNS for machines.pbcs.io
```

- `package.sh` re-signs a copy in `build/package` with the Developer ID, hardened runtime and
  `Resources/Machines.entitlements`, notarizes and staples the app and then the DMG (notarytool
  profile `shoji-notary`, shared with ../PhotoOrganizer and ../shoji). Commit before packaging, or
  the build is stamped "(modified)".
- Website: `web/` (end users only, no developer content), published to S3
  `machines-downloads-<account>` behind CloudFront. The three scripts are copies of
  ../PhotoOrganizer's. `index.html` keeps the `DOWNLOAD-URL` / `DOWNLOAD-SIZE` /
  `RELEASE-VERSION` placeholders; the deploy script fills them in.
- The icon is drawn in code (`AppIcon.swift`); after changing it, re-export
  `web/assets/machines-icon.png` (512 px) and `favicon.png` (64 px) from `--render-icon`.

## Files (Sources/Machines)

| File | Role |
|---|---|
| `main.swift` | `--console` client mode, `--render-icon`, the single-instance lock, else the app |
| `AppDelegate.swift` | Launch, quit (asks, then `stopAll` with `.terminateLater`), signals, Dock menu; `MainMenu` |
| `MainWindowController.swift` | Window, split view, per-pane toolbar, `SidebarViewController` (source list with running badges) |
| `SectionViewController.swift` | Base pane: table, empty state, status bar, action selectors + validation, context menu |
| `VMListViewController.swift` | Virtual Machines pane, `NewVMSheet` |
| `DockerPanes.swift` | Containers and Images panes, `PullImageSheet` |
| `DockerModel.swift` | Shared Docker connection: events stream, reloads, stats, status messages, pull/prune |
| `DockerClient.swift` | Docker Engine API over the Unix socket (own HTTP/1.1 + chunked), API types |
| `VMLibrary.swift`, `QCOW2.swift`, `VMManager.swift` | VM engine (images, cloud-init seed, VZ config, lifecycle) |
| `ConsoleServer.swift` | Console socket server, `ConsoleClient` (answers the size query), `Duration` |
| `Settings.swift` | `AppSettings` (UserDefaults, data folder), `TerminalApp`, `TerminalLauncher`, Settings window |
| `AppIcon.swift`, `SelfTest.swift` | Icon; headless tests |

## Design notes

- Standard AppKit: system appearance and colours, unified toolbar, source-list sidebar,
  view-based tables with autosaved columns, sheets for New VM / Pull Image / confirmations,
  full menu bar, Settings window (⌘,), Dock menu to start/stop VMs. No themes, no translucency.
- **Actions** are selectors declared on `SectionViewController` (`startStop:`, `openTerminal:`,
  `delete:`…). Toolbar and menu items have a nil target; `MainWindowController.supplementalTarget`
  sends them to the visible pane even when the sidebar has focus. Each pane's `canPerform`,
  `title(for:)` and `symbol(for:)` drive enabling and the item's title/image (Start ↔ Stop).
  A right-click selects the clicked row, so actions always use `tableView.selectedRow`.
- **Terminals:** `TerminalLauncher` writes a self-deleting `.command` script (temp dir) and opens
  it in Terminal/iTerm (`open -b`) or kitty (`open -n -b … --args --title`). `hold:` waits for a
  key after the command ends (logs, `docker run`).
- **Consoles:** `ConsoleServer` serves each VM's hvc0 on `/tmp/machines-<uid>/<id>.sock` (short
  path: sun_path limit), replaying history to new clients; the terminal runs
  `Machines --console <socket> <name>`. The guest's prompt asks the terminal for its size
  (`CSI 18 t`, `VMLibrary.consoleScript`); `ConsoleClient` strips that query and answers it from
  the tty's size (`SizeQueryFilter`), so resizing works in every terminal app. Enter in a stopped
  VM's console starts it.
- **SSH** uses the VMs folder's `known_hosts`, passed as `UserKnownHostsFile="<path>"` — the
  quotes matter: ssh splits that option at spaces and the path has "Application Support".
- **Data:** `~/Library/Application Support/Machines/VMs` (`MACHINES_VMS_DIR` overrides). Guest
  files are named `machines-*`. VMs made by Shoji Machines (`~/.config/shoji/vms`) are not
  migrated automatically; their folders can be moved over (guest files differ only in name).
- **Docker:** `DockerModel.shared` is connected from launch (sidebar badge, events stream); the
  3 s timer reconnects when Docker starts later and, while a Docker pane is visible
  (`viewers`), refreshes status text and CPU/memory. `.info` messages clear after 5 s.

## Decisions carried over from the Shoji apps — keep these

- **Single instance = a lock on the VMs folder** (`VMFolderLock`: `flock` on `<VMs dir>/.lock`).
  A second launch opens the running copy's bundle (reopen event shows its window) and exits.
- **Quitting:** `applicationShouldTerminate` sets `quitting` before `stopAll` and cancels a second
  terminate. Signals: ignored if already quitting; during the "Quit Machines?" alert they
  `abortModal()`, which counts as Quit; otherwise `terminate`. A watchdog exits after 30 s.
  VM timers run in `.common` mode (they must fire during `.terminateLater`).
- **Docker:** lenient decoding (`"Ports": null`); reloads drop stale results (`reloadGeneration`);
  stream cancel/connect races guarded (`isCancelled` after setting fd, `connecting`, events `onEnd`
  only for the current stream); multi-tag image removal by id with `force=1`.

## Testing — the user's real VMs, Docker and desktop

- VM end-to-end, headless (activation policy `.prohibited`):
  `MACHINES_TEST=<log> MACHINES_VMS_DIR=<scratch> build/Machines.app/Contents/MacOS/Machines`
  (optional `MACHINES_TEST_IMAGE`). Always a scratch VMs dir; never touch the user's VMs. Copy
  (`cp -c`) a cached image into `<scratch>/images/` to skip the download.
- Docker: `MACHINES_DOCKER_TEST=<log> …/Machines` — only `machines-test-*` containers and
  `alpine:3.20` (removed only if it pulled it). Never stop/remove the user's containers or images
  (they run real projects), never start Docker for them, and don't trigger Remove/prune (modal
  sheets on their screen).
- macOS has no `timeout` command — use the `& P=$!` / `kill -0` loop.
- Screenshots of the window: launch with a scratch `MACHINES_VMS_DIR`, find the window id with
  `CGWindowListCopyWindowInfo`, `screencapture -l <id>`. Don't send keystrokes with System
  Events (they go to whatever app is frontmost); pick the pane via `defaults write
  io.pbcs.Machines SelectedSection containers` instead, and `defaults delete io.pbcs.Machines`
  afterwards.
