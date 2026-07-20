# Agent Island for Herdr — Research Report

Date: 2026-07-20. Goal: a clean macOS menu-bar app giving ambient awareness of the Herdr agent fleet (statuses, done/blocked notifications, click → terminal frontmost on the exact pane).

## 1. Landscape survey

From https://agent-island.dev/compare/ plus web search:

| Product | UI approach | Data source | Open source | Notes |
|---|---|---|---|---|
| **Agent Island** | Notch "island": borderless transparent NSWindow pinned over the physical notch, + a conventional MenuBarExtra menu | Filesystem polling of Claude Code / Codex session logs (`~/.claude/projects/**/*.jsonl`, `~/.codex/sessions`), state derived from mtime + transcript tail | **MIT** (github.com/tristan666666/agent-island) | Swift/SwiftUI, 129 files / ~18k LOC, built with plain `swiftc` (no Xcode project). Foreground turn-alarm, usage tracking, Sparkle updater. The visual-quality benchmark. |
| **Vibe Island** | Notch UI | 25 agent types | No — $14.99 | Most features (approval from notch, SSH remote), closed. |
| **CodexBar** | Menu bar | 60+ provider usage APIs | Yes | Usage/quota tracker, not a session monitor. |
| **ccusage** | CLI | Claude logs | Yes | Reporting only. |
| **AgentNotch** (AppGram) | Notch (falls back to menu bar) | OTLP telemetry on :4318 — requires configuring each tool to emit telemetry | MIT | Swift. Nice notch mechanics; data path wrong for herdr. |
| **so-agentbar / AgentPeek / ClaudeBar / Claude-Usage-Tracker / ClaudeUsageBar** | Menu bar (some with notch HUD) | Claude/Codex logs or usage APIs | mixed | All usage-tracker variants; none know about herdr. |
| **herdr-remote / Herdi.app** (dcolinmorgan) | MenuBarExtra `.window` panel, 360×480 SwiftUI | Polls `herdr pane list` CLI every 2 s (direct mode) or WebSocket relay on :8375 | **AGPL-3.0** | The only herdr-native one. Tiny (6 files, ~980 LOC, zero deps, pure `swift build`). Menu-bar only, no notch; focus = `herdr pane focus`. |

## 2. Fork vs fresh — decision: **build fresh, steal patterns**

- **Herdi.app** is architecturally exactly what we want (SwiftPM, MenuBarExtra window panel, @Observable store, `UNUserNotificationCenter`, focus via herdr CLI) but it is **AGPL** (copyleft), carries relay/SSH/keychain machinery we don't need, and its data path (CLI `Process` polling every 2 s + reading panes over ssh) is weaker than herdr's socket API. → **Reference, not fork.**
- **Agent Island** is MIT but 18k LOC of Claude/Codex log-scraping, usage, cost and Sparkle code — the herdr-relevant part is ~0%. Its reusable assets are the notch window machinery (`NotchInfo.swift`, `IslandWindowController.swift`) and terminal focusing via AppleScript — the latter unnecessary since herdr owns pane focus. → **Reference for visual quality; MIT-borrowable later if we add a notch island.**
- The app we need is ~1k LOC of fresh Swift. Writing it fresh keeps the license clean (MIT-able), the dependency count at zero, and lets the data layer sit on herdr's socket instead of CLI polling.

**Framework: native Swift + SwiftUI** (SwiftPM executable, macOS 14+, zero dependencies, no Xcode project — `swift build` + a small script assembles the `.app` bundle). Rust (Tauri/egui) and Electron were rejected: Electron is ~150 MB of runtime for a list; Tauri still needs a webview and gets a worse menu-bar story; every polished app in this niche (Agent Island, AgentNotch, Herdi) is Swift for a reason. MenuBarExtra `.window` gives an Agent-Island-quality panel with system material + dark mode for free.

MVP ships as a **menu-bar panel** (not a notch island): it works on every Mac/monitor, and it's what Herdi/most competitors do. The notch-island window is a possible v2 — Agent Island's `NotchInfo.swift` + `BorderlessFloatingWindow` are MIT and drop-in. (50/50 call resolved per instructions toward Agent Island quality *of the panel*, not the notch gimmick; noted here.)

## 3. Herdr integration surface (verified against source at `~/src/tries/2026-07-18-herdr/herdr` and live probing of v0.7.4)

### Socket API
- Unix socket at `$HERDR_SOCKET_PATH`, default **`~/.config/herdr/herdr.sock`** (`src/api/mod.rs`, `src/session.rs`).
- Protocol: **newline-delimited JSON** (not JSON-RPC). Request `{"id":"...","method":"agent.list","params":{}}` → one response line `{"id":"...","result":{"type":...}}` or `{"id":"...","error":{...}}`.
- **Verified empirically: one request per connection** — the server hangs up after answering. Exception: `events.subscribe` holds the connection open and streams event lines.
- `agent.list` → `result.agents[]` with `pane_id`, `workspace_id`, `tab_id`, `agent` ("claude"), `name`, `agent_status` ∈ `idle|working|blocked|done|unknown`, `terminal_title_stripped` (**the live topic**), `focused`, `cwd`, `state_labels`. IDs only — join `workspace.list` (has `label`, `number`, aggregated `agent_status`) and `tab.list --workspace` (has `label`) for human names.
- `agent.focus {"target":"wX:pY"}` — selects pane/tab/workspace inside the herdr TUI and flips `done`→`idle` ("seen"). **It does not raise the terminal app** — verified: no OS-level activation anywhere in herdr's focus path. The companion app must activate the terminal itself.
- Status semantics: `done` = finished & unseen (backgrounded tab), `idle` = finished & seen; focusing converts done→idle. `blocked` = needs input.

### Events (poll vs hooks vs stream → **stream, with poll reconciliation**)
- `events.subscribe {"subscriptions":[...]}` → ack `subscription_started`, then NDJSON envelopes `{"event":"pane.agent_status_changed","data":{pane_id, workspace_id, agent_status, agent, title, display_agent, state_labels}}`. Server pushes every 100 ms internally; client just blocks on read.
- **Verified: `pane.agent_status_changed` requires a `pane_id` per subscription** (no wildcard — probed `*` and `""`, both rejected). So: subscribe once per known pane, plus `pane.created` / `pane.closed` / `pane.exited` / `pane.agent_detected` / `pane.focused` (these work unfiltered) and rebuild the subscription connection when the roster changes.
- Plugin event hooks (`herdr-plugin.toml` `[[events]]` + env-var payload, as used by focus-notify) would also work but require **installing a plugin = modifying herdr config**, which is out of bounds for this project. Socket stream needs zero herdr-side changes.
- Fallback: snapshot re-poll (`agent.list`+`workspace.list`+`tab.list`, three cheap one-shot connections) on every event, on reconnect, and on a slow timer — the event stream provides latency, the snapshot provides truth.

### focus-notify plugin (audited clone) — patterns stolen
- Notify **only on `blocked` / `done`**; title `"{agent} needs attention"` / `"{agent} finished"`, body = pane title.
- Click → `open -a <terminal>` then **`herdr agent focus <pane_id>`** — no AppleScript window scripting; herdr is trusted to select the right pane.
- Suppression gate: skip the notification only when the target pane is already `focused:true` **and** the frontmost app is the terminal. Clear a pane's notification when that pane gets focused (`pane.focused` event).
- Terminal app is user-configured there (`HERDR_FOCUS_NOTIFY_ACTIVATE_APP=kitty`). We improve on this: auto-detect by walking the herdr client process's parent chain — on this machine it resolves to **Ghostty** (verified: herdr client pid → zsh → login → `/Applications/Ghostty.app`). Overridable via `defaults`.

## 4. Architecture (as built)

```
HerdrIsland.app (SwiftPM exe → bundled .app, LSUIElement, no daemons, no deps)
├─ HerdrClient      one-shot NDJSON requests + long-lived events.subscribe stream
│                    socket: $HERDR_SOCKET_PATH ?? ~/.config/herdr/herdr.sock
├─ FleetStore       @Observable; snapshot (agent/workspace/tab join) + event diffing;
│                    resubscribes when the pane roster changes; 10 s reconcile timer
├─ Notifier         UNUserNotificationCenter, sound: nil (visual only, per Elie's setup);
│                    identifier = pane_id; click → focus; cleared on pane.focused
├─ TerminalActivator ps-walk auto-detect of the terminal hosting herdr (Ghostty),
│                    NSWorkspace activate, then socket agent.focus
└─ SwiftUI           MenuBarExtra label: working/blocked counts at a glance
                     .window panel: fleet grouped by workspace, status glyphs,
                     live topic, dark-mode aware (semantic colors + materials)
```

Decisions of record: fresh build (license + fit) · Swift/SwiftUI (visual quality per weight) · socket event stream + snapshot reconciliation (latency + truth, no plugin install) · menu-bar panel now, notch island as MIT-borrowable v2 · sounds off everywhere · herdr strictly read-only except `agent.focus`, which is the product's whole point and mutates only UI focus state.

## 5b. v2.1: Dynamic-Island animation polish

Studied the two best open-source notch apps and copied their measured parameters (all knobs now live in `IslandFeel` in `IslandView.swift`):
- **boring.notch** (`ContentView.swift:123`): open `.spring(response: 0.42, dampingFraction: 0.8)`, close `.spring(0.45, 1.0)`, hover-open delay, 100 ms hover-out grace, cancellable hover task as debounce, fixed oversized window with content-only animation, shadow only while open, `matchedGeometryEffect` morphs.
- **NotchDrop**: single `.interactiveSpring(duration 0.5, extraBounce 0.25)`, −4 pt hit-rect inset as hysteresis, corner radius 8→32, fixed full-width window.
- **Agent Island** (`Theme/Animations.swift`): openMorph `.spring(0.42, 0.82)` — converges with boring.notch — closeMorph `.spring(0.30, 0.88)`, and the content choreography: fade in easeOut(0.18) 60 ms after the shape starts, fade out easeOut(0.10) *before* the shape shrinks, 0.45 s grace with re-checks.

What Herdr Island uses: open = the canonical `.spring(0.42, 0.8)`; close = Agent Island's faster `.spring(0.30, 0.95)` (boring.notch's 0.45 close reads as a slow fade — brief forbids); 80 ms expand-arm delay; 350 ms collapse grace; Agent Island's content fade choreography; boring.notch's cancellable-task hover pattern; `matchedGeometryEffect` so the wing counts morph into the header chips; constant-parameter shadow (opacity-only animation); expanded content laid out at final size and revealed by opacity so live status updates can't reflow mid-spring.

**Visual redesign to Agent Island's identity** (`IslandTheme.swift`, all MIT-attributed): their `IslandShape` verbatim — flat top with 6 pt outward top-corner flares (`topCurl`) outside the body, tangent-continuous quad curves, 14 pt bottom radius; their locked color tokens remapped to statuses (liveTeal #3DD68C → working, sky #5AA8F0 → done, alertAmber #F5A524 → blocked, alertRed #E5484D → disconnected, terracotta #CC785C → claude chip) — also adopted by the menu-bar panel; their SF Rounded type scale (providerTitle 13 semibold, rowTitle 13 medium, label 11, sectionLabel 10.5 tracked, chip 9 bold tracked, all numerics `monospacedDigit()`); their white-opacity ladder (0.78/0.55/0.40/0.32/0.18/0.06); their panel anatomy — 800 pt-wide body, 22 pt header row sized into the notch strip with a notch-width spacer hiding the middle, tracked-uppercase section labels, chip pills (white 0.06 fill + 0.08 strokeBorder, r3), hairline-gradient footer divider; their ultraThinMaterial frosted halo (−9 pt padding, blur 8, 0.55 opacity, faded with content); their warning-severity static amber glow on the compact silhouette when agents are blocked. Verified: expanded 812×416 and compact 252×24 both centered inside the fixed 900×600 window at screen top-center.

## 5c. v2.3: sneak-peek notifications, hover correctness, boring.notch sizing

From Elie's hands-on feedback. boring.notch became the reference for size + motion + notification wings:
- **In-notch notifications**: on every done/blocked transition the island itself now extends into a peek (boring.notch's battery-alert anatomy: content — black notch-width filler — content): status icon + agent name on the left wing, workspace + live topic on the right; 4 s auto-dismiss via boring.notch's cancellable-Task pattern (`scheduleSneakPeekHide`), `.smooth` morph like their sneak-peeks, FIFO queue (limit 5) when several agents finish together, tap → focus that pane. The compact ✓done count is gone (Elie: noise) — compact shows only the working count and, when present, the amber blocked count; done news arrives as peeks and lives in the expanded header.
- **Hover correctness**: expansion hover is now driven exclusively by the window controller's global mouse tracking tested against the CURRENT state's shape rect (compact/peek/expanded) with NotchDrop's −4 pt outward inset as hysteresis — SwiftUI `onHover` was the stale-hitbox bug: its tracking area follows the animating frame, so right after an expand/collapse it reported the old enlarged region. The controller also re-evaluates click-through on every state flip (`onGeometryChange`), not just on the next mouse move. Collapse grace cut 350 ms → 120 ms (boring.notch uses 100 ms) — leaving feels immediate.
- **Size**: compact cloned from boring.notch — closed width = notch + 4 pt, height 32 (their `nonNotchHeight` default; ours was a thin 24 that read smaller than boring.notch/Alcove).
- **Verification**: new `--probe-geometry` mode computes the controller's exact hover rect per state and asserts centered/top-anchored/contained against the fixed window — PASS (compact 212×32, peek 472×32, expanded 812×422 on the external display); app relaunched stable, log clean.

## 5d. v2.4: content-sized peek wings, fullscreen hiding, end-to-end tested

From Elie's screenshot (topic truncated to "Review session ca…" with free screen to the right):
- **Wings size to content**: peek wing widths are measured from the actual strings at their render fonts (`TextMeasure`, SF Rounded NSFont) and capped generously — trailing (topic) wing up to 45% of screen width, leading 25%, non-notch pill 55% — before any ellipsis. Asymmetric extension is expected; the whole silhouette shifts by `(trailing − leading)/2` so the black filler stays exactly over the physical notch (verified invariant in `--probe-geometry`). The window is now full-screen-width (NotchDrop's pattern) so wide peeks have room.
- **Clearance**: readable content stays `peekNotchClearance` (16 pt) away from the hardware filler on both sides.
- **Rebalance**: topic is the payload — full white `rowTitle`, first; workspace label demoted to 10 pt caption at 0.32 white, truncation prefers keeping it whole while the topic takes all remaining space. Agent name + status icon stay on the left wing.
- **Fullscreen spaces (mid-goal addition)**: the island fully disappears when a fullscreen app owns the active space — window ordered out, peeks dropped — and reappears instantly on returning to a normal space. Detection without private APIs (boring.notch uses MacroVisionKit): NSWorkspace space-change + app-activation notifications trigger a two-signal check — menu bar gone from the target screen AND another app owns a layer-0 window with exact full-screen bounds (the AND kills both the auto-hide-menu-bar and the big-standard-window false positives).
- **Topic fidelity fix**: `AgentInfo` now decodes herdr's `title` (agent-reported metadata topic); topic resolution is terminal title → metadata title → name → cwd.
- **End-to-end test (real herdr, scratch pane in wP driven by `pane report-agent`/`report-metadata`)**: working→done and working→blocked transitions each produced an island peek with the full 80-char topic un-truncated — logged wings: leading 176, trailing **584** (content-exact, cap 925), offset 204, width 1024 on the built-in notched display (notch 220×38). Debug log at `~/Library/Logs/HerdrIsland.log` (unified log redacts NSLog content). Scratch pane closed after. `--probe-geometry` extended with a long-topic peek case: filler-alignment and no-truncation assertions — PASS.

## 5. v2: the notch island (shipped)

As planned in §2, the floating island was added by borrowing Agent Island's MIT window machinery (attribution in the source headers): `NotchInfo` geometry detection (physical notch from `safeAreaInsets.top` + auxiliary areas; menu-bar-height pill fallback on non-notched displays — Elie's external LG has no notch, the built-in MacBook screen does when open), `BorderlessFloatingWindow` (borderless, transparent, `.popUpMenu` level, all-Spaces), the `hitTest`/`acceptsFirstMouse` hosting view, and the global-mouse-monitor click-through trick (`ignoresMouseEvents` flipped by cursor position — hitTest alone still steals focus). Deliberately not borrowed: page-swiping, occlusion store (no 30 Hz animation to pause), Mission Control preference, Sparkle. The island is always-black by design (it blends with the housing), compact wings show working / done+blocked counts, hover expands to the same fleet list as the menu-bar panel (which remains the secondary surface), and it hides on screen lock. Verified via the window server: on-screen at top-center, pop-up-menu layer, correct frame.

## 5e. v2.5: working-agents ticker in the compact wing

Replaced the left-wing working COUNT with a rotating ticker of the working agents' live topics (Elie's pick): one agent at a time — pulsing dot + topic (name only if the topic is empty) — swapping every `tickerInterval` (4 s) with a crossfade+slide; width is content-sized per item up to `tickerMaxWidth` (280 pt) and animates with the canonical open spring (no jitter). Tapping the ticker focuses the shown agent. Zero working → a calm faint dot. Blocked amber count on the right unchanged. Data flows store→model via an `onFleetUpdate` hook after every snapshot apply; the shown agent is kept stable across roster updates when still working. Verified live with three fake working agents (`report-agent`/`report-metadata`, scratch panes since closed): debug log shows rotation through all topics at 4 s cadence, width capped at 280.
