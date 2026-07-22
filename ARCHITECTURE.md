# Architecture

Design notes for Herdr Island — what was borrowed, what was measured, and why the moving parts look the way they do. Written during development (July 2026, against herdr v0.7.4); the herdr API details below were all verified empirically at that version.

## 1. Why a fresh build

The landscape at the time, briefly:

| Project | UI approach | Data source | License |
|---|---|---|---|
| **Agent Island** (tristan666666/agent-island) | Notch island (borderless transparent NSWindow over the physical notch) + MenuBarExtra | Polls Claude Code / Codex session logs | MIT |
| **boring.notch**, **NotchDrop** | Notch utilities (not agent monitors) | — | GPL-3.0 / MIT |
| **AgentNotch** | Notch, menu-bar fallback | OTLP telemetry (requires configuring each tool) | MIT |
| **Herdi.app** (herdr-remote) | MenuBarExtra window panel | Polls `herdr pane list` every 2 s, or a WebSocket relay | AGPL-3.0 |

Nothing sat on herdr's socket API with notch-quality UI. Herdi.app is architecturally closest but AGPL (copyleft) with a weaker data path; Agent Island is MIT but ~18k LOC of log-scraping, usage and updater code with ~0% herdr-relevant logic. The app needed is ~2.7k LOC of fresh Swift: writing it fresh keeps the license clean (MIT), the dependency count at zero, and puts the data layer on herdr's socket instead of CLI polling. Agent Island's notch window machinery and visual identity were borrowed under its MIT license (attribution in source headers and LICENSE); boring.notch and NotchDrop served as measured references for sizing and motion (values only, no code).

Framework: native Swift + SwiftUI, SwiftPM executable, macOS 14+, no Xcode project — `swift build` plus a small script (`build.sh`) assembles the `.app` bundle.

## 2. Herdr integration surface

### Socket API

- Unix socket at `$HERDR_SOCKET_PATH`, default `~/.config/herdr/herdr.sock`.
- Protocol: newline-delimited JSON (not JSON-RPC). Request `{"id":"...","method":"agent.list","params":{}}` → one response line with `result` or `error`.
- **One request per connection** — the server hangs up after answering (verified empirically). Exception: `events.subscribe` holds the connection open and streams event lines.
- `session.snapshot` returns agents + workspaces + tabs (with labels) in a single round-trip — the app's only read.
- `agent.focus {"target":"wX:pY"}` selects the pane/tab/workspace inside the herdr TUI and flips `done`→`idle` ("seen"). **It does not raise the terminal app** — there is no OS-level activation anywhere in herdr's focus path — so the companion app must activate the terminal itself.
- Status semantics: `done` = finished & unseen (backgrounded tab); `idle` = finished & seen; focusing converts done→idle; `blocked` = needs input.

### Events: stream, with poll reconciliation

- `events.subscribe {"subscriptions":[...]}` → ack, then NDJSON envelopes like `{"event":"pane.agent_status_changed","data":{...}}`.
- `pane.agent_status_changed` **requires a `pane_id` per subscription** (no wildcard — `*` and `""` both rejected when probed). So the app subscribes once per known pane, plus the unfiltered roster events (`pane.created` / `pane.closed` / `pane.exited` / `pane.agent_detected` / `pane.focused`, and the tab/workspace equivalents), and rebuilds the subscription connection whenever the pane roster changes.
- Plugin event hooks would also work but require installing a plugin — i.e. modifying herdr config — which this app deliberately never does. The socket stream needs zero herdr-side changes.
- Reconciliation: every event just triggers a debounced (150 ms) snapshot re-fetch, plus a 10 s timer and a re-fetch on reconnect. **The event stream provides latency; the snapshot provides truth.** Status transitions are detected only in the snapshot diff, so notifications can't double-fire.

### Notification semantics (patterns from herdr's focus-notify plugin)

- Notify only on `blocked` / `done`: title `"{agent} needs attention"` / `"{agent} finished"`, body = the pane's live topic.
- Suppression gate: skip only when the target pane is already `focused:true` **and** the terminal is the frontmost app.
- Clear a pane's notification when that pane gets focused; clear stale ones when a pane disappears.
- Terminal auto-detection improves on focus-notify's env-var config: walk the herdr client process's parent chain (`ps -axo pid,ppid,command`) until a process living inside a `.app` bundle appears; fall back to the first running known terminal; overridable via the `TerminalApp` default.

### "Clear" without an API

Herdr has no direct mark-seen API — `seen` flips only when a tab is focused. The Clear button therefore cycles herdr's *internal* focus through one pane per tab holding a `done` agent, then restores the originally focused pane (`HerdrClient.acknowledgeDoneAgents`). Since herdr never raises the terminal on focus, nothing OS-visible happens.

## 3. Structure

```
HerdrIsland.app (SwiftPM exe → bundled .app, LSUIElement, no daemons, no deps)
├─ HerdrClient      one-shot NDJSON requests + long-lived events.subscribe stream
│                    socket: $HERDR_SOCKET_PATH ?? ~/.config/herdr/herdr.sock
├─ FleetStore       @Observable; snapshot (agent/workspace/tab join) + event diffing;
│                    resubscribes when the pane roster changes; 10 s reconcile timer
├─ Notifier         UNUserNotificationCenter, sound: nil (visual only);
│                    identifier = pane_id; click → focus; cleared on pane.focused
├─ TerminalActivator ps-walk auto-detect of the terminal hosting herdr,
│                    NSWorkspace activate, then socket agent.focus
├─ IslandWindow     borderless floating notch window: click-through, fullscreen
│                    hiding, screen-lock hiding, hover tracking (see §5)
└─ SwiftUI           MenuBarExtra label + .window panel (PanelView), and the
                     island itself (IslandView) with compact/peek/expanded states
```

## 4. The island's look and feel

### Visual identity (Agent Island, MIT)

`IslandShape` verbatim — flat top with 6 pt outward top-corner flares outside the body, tangent-continuous quad curves, 14 pt bottom radius. Their locked color tokens remapped to herdr statuses (liveTeal → working, sky → done, alertAmber → blocked, alertRed → disconnected, terracotta → claude chip), their SF Rounded type scale, their white-opacity ladder, and their panel anatomy: 800 pt body, 22 pt header row sized into the notch strip with a notch-width spacer hiding the middle, tracked-uppercase section labels, chip pills, hairline-gradient footer divider, ultraThinMaterial frosted halo, and a static amber glow on the compact silhouette while any agent is blocked.

### Motion (measured from boring.notch / Agent Island / NotchDrop)

All knobs live in `IslandFeel` (IslandView.swift) with per-value provenance. The choices:

- Open = the canonical `.spring(response: 0.42, dampingFraction: 0.8)` (boring.notch and Agent Island converge on it); close = a faster `.spring(0.30, 0.95)` — a slow close reads as a fade.
- Agent Island's content choreography: content fades in `easeOut(0.18)` 60 ms after the shape starts; fades out `easeOut(0.10)` *before* the shape shrinks. Expanded content is laid out at final size and revealed by opacity, so live status updates can't reflow mid-spring.
- boring.notch's cancellable-task hover pattern: 80 ms expand-arm delay, 120 ms collapse grace.
- Compact dimensions cloned from boring.notch: closed width = notch + 4 pt, height 32 on non-notched displays.

### Sneak-peek notifications

boring.notch's battery-alert anatomy: content — black notch-width filler — content. Status icon + agent name on the left wing; topic (the payload, full white, first) + dim workspace label on the right. 4 s auto-dismiss via a cancellable Task, FIFO queue (limit 5), tap → focus that pane, `.smooth` morph.

Wings size to **content**: widths are measured from the actual strings at their render fonts (`TextMeasure`, SF Rounded NSFont) and capped generously — leading ≤ 25% of screen width, trailing ≤ 450 px past the notch's right edge, non-notch pill ≤ 55% — before any ellipsis. Extension is asymmetric; the whole silhouette shifts by `(trailing − leading)/2` so the black filler stays exactly over the physical notch (an invariant asserted by `--probe-geometry`). Readable content keeps a 16 pt clearance from the filler. The window is full-screen-width (NotchDrop's pattern) so wide peeks have room; it's transparent and click-through outside the shape, so the headroom costs nothing.

## 5. Window correctness

The hard-won parts, all in `IslandWindow.swift`:

- **Click-through**: the hosting view's `hitTest` returns nil outside the visible shape, but that alone still steals focus on click — so a global mouse monitor flips `window.ignoresMouseEvents` based on cursor position (Agent Island's trick).
- **Hover truth**: expansion hover is driven exclusively by the window controller's global mouse tracking tested against the *current* state's shape rect with a −4 pt outward inset as hysteresis (NotchDrop). SwiftUI `onHover` was a stale-hitbox bug: its tracking area follows the animating frame, so right after an expand/collapse it reports the old enlarged region. The controller also re-evaluates click-through on every state flip, not just on the next mouse move.
- **Fullscreen spaces**: the island fully disappears when a fullscreen app owns the active space, and reappears on returning to a normal space — without private APIs. Measured on-device: `NSScreen.visibleFrame` **never** reflects the active space (the menu-bar reservation persists during real fullscreen), so "menu bar gone" can't work as a signal. The reliable signal is the fullscreen window itself: macOS places it at exactly `x = screen.minX, y = safeAreaInsets.top, width = screen width, height = screen height − safeTop`. The check matches that shape with tight tolerances (width ±4 kills border-overlay apps that run near-screen-size layer-0 windows; the top-edge check kills zoomed windows, which start below the menu-bar reservation). Membership is by window center, so a fullscreen space on one display never hides the island on another. Known limitation: with "auto-hide menu bar" enabled, a zoomed window can fill the exact frame and read as fullscreen.
- **Screen lock**: hide on `com.apple.screenIsLocked` so the island doesn't ride the lock-screen slide animation; fade back in on unlock.
- **Display targeting**: prefers the built-in notched screen, falls back to the main display with a menu-bar-height pill (notch geometry from `safeAreaInsets.top` + the auxiliary top areas; Agent Island's `NotchInfo`).

## 6. Verification

- `--probe`: headless snapshot of the live fleet over the socket.
- `--probe-geometry`: computes the controller's exact hover rect per state (compact/peek/expanded, including a long-topic peek) and asserts centered / top-anchored / contained / filler-aligned / un-truncated.
- `--probe-clear`: runs the exact Clear mechanism headlessly and asserts done-count reaches zero with focus restored.
- Status transitions were tested end-to-end against a real herdr session using a scratch pane driven by `herdr pane report-agent` / `report-metadata`.
