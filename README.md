# Herdr Island

A tiny native macOS app for ambient awareness of your [herdr](https://herdr.dev) agent fleet — an Agent-Island-style monitor where herdr is the single source of truth.

- **Notch island**: a floating black island over the physical notch (top-center pill on external displays) showing working / done / blocked counts, expanding on hover to the full fleet list. Click-through everywhere outside the visible shape; hides while the screen is locked; toggle it from the menu-bar panel footer (persisted as the `ShowIsland` default). Window machinery adapted from [Agent Island](https://github.com/tristan666666/agent-island) (MIT, © 2026 Eric Park).
- **Menu bar at-a-glance state**: working count, `✓N` finished-unseen, `!N` blocked (icon switches to a warning triangle when anything is blocked).
- **Fleet panel**: agents grouped by workspace — status glyph (pulsing green while working), live topic, agent kind, tab label. Dark-mode aware, zero dependencies.
- **Notifications** when an agent finishes (`done`) or needs input (`blocked`). Visual only — no sounds. Suppressed when you're already looking at that pane; auto-cleared when the pane is seen.
- **Click to jump**: clicking a row or a notification brings your terminal frontmost and focuses exactly that herdr pane (`agent.focus` over the socket).

No daemons, no herdr config changes — it's a normal user process that talks read-only to herdr's socket API (`~/.config/herdr/herdr.sock`), plus `agent.focus` when you click.

## Build & run

Requires macOS 14+ and a Swift 5.9+ toolchain (Xcode or Command Line Tools).

```sh
./build.sh                     # swift build -c release + assembles dist/HerdrIsland.app
open dist/HerdrIsland.app
```

First launch: allow notifications when macOS asks (System Settings → Notifications → Herdr Island; style "Banners" or "Alerts", sound off — the app never requests sound anyway).

Quit from the panel footer. To relaunch after a rebuild: `pkill HerdrIsland; open dist/HerdrIsland.app`.

### Dev loop

```sh
swift build
.build/debug/HerdrIsland --probe   # headless: prints the live fleet from the socket
swift run                          # menu bar UI without the bundle (notifications disabled — they need a real .app)
```

## How it works

- **Snapshot**: one `session.snapshot` request returns agents + workspaces + tabs (with labels) in a single round-trip. Herdr answers one request per connection, so each fetch is a fresh short-lived unix-socket connection.
- **Live updates**: a long-lived `events.subscribe` connection streams pane/tab/workspace events. `pane.agent_status_changed` must be subscribed per pane, so the stream is rebuilt whenever the pane roster changes. Every event just triggers a debounced snapshot re-fetch (plus a 10 s reconcile timer) — transitions are detected only in the snapshot diff, so notifications can't double-fire.
- **Focus**: herdr's `agent.focus` switches pane/tab/workspace *inside* the TUI but never raises the terminal window. The app activates the terminal itself, then calls `agent.focus`. The terminal is auto-detected at launch by walking the herdr client's process tree to the hosting `.app` (Ghostty on this machine); falls back to the first running known terminal.

## Configuration

| Setting | How |
|---|---|
| Terminal to activate | `defaults write com.eliebakouch.herdr-island TerminalApp Ghostty` (app name or full `.app` path); delete to re-enable auto-detection |
| Socket path | inherits `$HERDR_SOCKET_PATH` if launched from inside herdr; defaults to `~/.config/herdr/herdr.sock` |
| Notch island | "Hide island" / "Show island" in the panel footer, or `defaults write com.eliebakouch.herdr-island ShowIsland -bool false` |
| Launch at login | "Login" checkbox in the panel footer (SMAppService login item, registered by default on first launch; no LaunchAgents) |

## Uninstall

`pkill HerdrIsland`, delete `dist/HerdrIsland.app`. Nothing else is installed.
