# Herdr Island

<!-- TODO: screenshot — island expanded over the notch with a few agents listed -->
![Herdr Island](docs/screenshot.png)

A tiny native macOS companion for [herdr](https://herdr.dev): a Dynamic-Island-style monitor that lives over the notch (or as a top-center pill on external displays) and gives you ambient awareness of your agent fleet. It shows how many agents are waiting on you, peeks into the notch when an agent finishes or needs input, expands on hover to the full fleet grouped by workspace, and one click brings your terminal frontmost with exactly that herdr pane focused. There's also a conventional menu-bar panel with the same information. Zero dependencies, ~2.7k lines of Swift, no daemons, and herdr is the single source of truth — the app is read-only against herdr's socket API except for `agent.focus`, which is the whole point.

## Requirements

- macOS 14+
- [herdr](https://herdr.dev) running (built against herdr v0.7.4's socket API)
- A Swift 5.9+ toolchain to build (Xcode or Command Line Tools)

## Build & install

```sh
./build.sh                     # swift build -c release + assembles dist/HerdrIsland.app
open dist/HerdrIsland.app
```

First launch: allow notifications when macOS asks (System Settings → Notifications → Herdr Island; style "Banners" or "Alerts" — the app never requests sound).

The app registers itself as a login item on first launch (toggle "Login" in the panel footer). Note: launch-at-login points at the app's location at registration time — if you move `HerdrIsland.app` somewhere else (e.g. into `/Applications`), re-toggle the Login checkbox so the login item tracks the new path.

Quit from the panel footer. To relaunch after a rebuild: `pkill HerdrIsland; open dist/HerdrIsland.app`.

### Dev loop

```sh
swift build
.build/debug/HerdrIsland --probe            # headless: prints the live fleet from the socket
.build/debug/HerdrIsland --probe-geometry   # asserts the island's hover-rect geometry per state
swift run                                   # menu bar UI without the bundle (notifications disabled — they need a real .app)
```

## Configuration

| Setting | How |
|---|---|
| Terminal to activate | `defaults write com.eliebakouch.herdr-island TerminalApp Ghostty` (app name or full `.app` path); delete to re-enable auto-detection |
| Socket path | inherits `$HERDR_SOCKET_PATH` if launched from inside herdr; defaults to `~/.config/herdr/herdr.sock` |
| Notch island | "Hide island" / "Show island" in the panel footer, or `defaults write com.eliebakouch.herdr-island ShowIsland -bool false` |
| Launch at login | "Login" checkbox in the panel footer (SMAppService login item, registered by default on first launch; no LaunchAgents) |
| Debug log | launch with `HERDR_ISLAND_DEBUG=1` to append events to `~/Library/Logs/HerdrIsland.log` (off by default; lines include pane topics) |

Everything that defines how the island *feels* — springs, hover delays, peek duration, wing caps, panel dimensions — lives in one place: `IslandFeel` at the top of `Sources/HerdrIsland/IslandView.swift`, each knob annotated with the provenance of its value.

## How it talks to herdr

- **Snapshot**: one `session.snapshot` request returns agents + workspaces + tabs in a single round-trip. Herdr answers one request per connection, so each fetch is a fresh short-lived unix-socket connection.
- **Live updates**: a long-lived `events.subscribe` connection streams pane/tab/workspace events; every event triggers a debounced snapshot re-fetch (plus a 10 s reconcile timer). Transitions are detected only in the snapshot diff, so notifications can't double-fire.
- **Focus**: herdr's `agent.focus` switches panes *inside* the TUI but never raises the terminal window, so the app activates the terminal itself (auto-detected by walking the herdr client's process tree to its hosting `.app`), then calls `agent.focus`.
- Nothing else: no daemons, no herdr config changes, no plugins. See [ARCHITECTURE.md](ARCHITECTURE.md) for the full picture.

## Known limitations

- **Fullscreen detection vs auto-hidden menu bar**: the island hides itself when a fullscreen app owns the active space, detected by matching the fullscreen window's exact shape (no private APIs). With "Automatically hide and show the menu bar" enabled, a zoomed (not fullscreen) window can fill that same frame and hide the island too.
- **Non-notched displays** get a small top-center pill instead of the notch silhouette — functional, but the island is designed to blend with a physical notch.
- `pane.agent_status_changed` has no wildcard subscription in herdr, so the event stream is torn down and rebuilt whenever the pane roster changes.

## Uninstall

`pkill HerdrIsland`, untoggle "Login" first (or remove the login item in System Settings → General → Login Items), delete `dist/HerdrIsland.app`. Nothing else is installed.

## Credits

- [Agent Island](https://github.com/tristan666666/agent-island) (MIT, © 2026 Eric Park) — the notch window machinery and the island's visual identity (shape, color tokens, type scale, panel anatomy) are adapted from it; attribution in the affected source headers and in [LICENSE](LICENSE).
- [boring.notch](https://github.com/TheBoredTeam/boring.notch) and [NotchDrop](https://github.com/Lakr233/NotchDrop) — reference points for sizing, spring parameters, and the sneak-peek interaction pattern (measured values only, no code).
- [herdr](https://herdr.dev) — the fleet, the statuses, and the focus semantics all come from its socket API.

MIT — see [LICENSE](LICENSE).
