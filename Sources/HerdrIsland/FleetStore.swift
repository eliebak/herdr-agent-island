import AppKit
import Observation
import ServiceManagement

/// Single source of truth for the UI. Herdr is the source of truth for it:
/// a long-lived event subscription provides latency, and every event (plus a
/// slow timer) triggers a full `session.snapshot` re-fetch, which provides
/// truth. Status transitions are detected only in the snapshot diff, so
/// notifications can never double-fire.
@Observable
@MainActor
final class FleetStore {
    private(set) var agents: [AgentInfo] = []
    private(set) var tabsById: [String: TabInfo] = [:]
    private(set) var workspacesById: [String: WorkspaceInfo] = [:]
    private(set) var workspaceOrder: [WorkspaceInfo] = []
    private(set) var connected = false
    private(set) var lastError: String?

    let notifier = Notifier()
    let activator = TerminalActivator()

    /// Whether the floating notch island is shown. Persisted; the app
    /// delegate owns the actual window and reacts through `onIslandToggle`.
    var islandVisible: Bool = UserDefaults.standard.object(forKey: "ShowIsland") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(islandVisible, forKey: "ShowIsland")
            onIslandToggle?(islandVisible)
        }
    }
    @ObservationIgnored var onIslandToggle: ((Bool) -> Void)?

    /// Fired on every done/blocked transition — feeds the island's
    /// in-notch sneak-peek notifications.
    @ObservationIgnored var onAgentEvent: ((PeekItem) -> Void)?

    /// Fired after every snapshot apply — pushes counts into the island.
    @ObservationIgnored var onFleetUpdate: (() -> Void)?

    /// Dismisses any visible/queued island peeks (wired by the app delegate).
    @ObservationIgnored var onClearPeeks: (() -> Void)?

    /// Clears notifications everywhere: island peeks, delivered macOS
    /// notifications, and — in herdr itself — flips done-unseen agents to
    /// seen (focus-cycle + restore; herdr's own indicators clear too).
    /// Blocked agents are left alone: they still genuinely need input.
    func clearNotifications() {
        onClearPeeks?()
        notifier.clearAll()
        Task.detached(priority: .userInitiated) {
            do {
                let tabs = try HerdrClient.acknowledgeDoneAgents()
                await MainActor.run {
                    IslandLog.log("clear: acknowledged done agents across \(tabs) tabs")
                    self.scheduleRefresh()
                }
            } catch {
                await MainActor.run { IslandLog.log("clear failed: \(error)") }
            }
        }
    }

    /// Mirrors SMAppService.mainApp login-item status (no daemons, no
    /// LaunchAgent plists). Defaulted ON at first bundled launch.
    private(set) var launchAtLogin = false

    /// Requires a real app bundle; no-op under `swift run`/probes.
    private var loginItemAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    private func syncLaunchAtLogin() {
        guard loginItemAvailable else { return }
        let service = SMAppService.mainApp
        if UserDefaults.standard.object(forKey: "DidDefaultLaunchAtLogin") == nil {
            do {
                try service.register()
                IslandLog.log("launch-at-login: registered by default")
            } catch {
                IslandLog.log("launch-at-login: default registration failed: \(error)")
            }
            UserDefaults.standard.set(true, forKey: "DidDefaultLaunchAtLogin")
        }
        launchAtLogin = service.status == .enabled
        IslandLog.log("launch-at-login: status=\(service.status.rawValue) enabled=\(launchAtLogin)")
    }

    func setLaunchAtLogin(_ on: Bool) {
        guard loginItemAvailable else { return }
        let service = SMAppService.mainApp
        do {
            if on {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            IslandLog.log("launch-at-login: \(on ? "register" : "unregister") failed: \(error)")
        }
        launchAtLogin = service.status == .enabled
    }

    private var statusByPane: [String: AgentStatus] = [:]
    private var hasLoadedOnce = false
    private var stream: EventStream?
    private var refreshScheduled = false
    private var reconcileTimer: Timer?

    // MARK: - Derived state

    var fleet: [AgentInfo] {
        agents.filter(\.isAgent)
    }

    var workingCount: Int { fleet.filter { $0.agentStatus == .working }.count }
    var blockedCount: Int { fleet.filter { $0.agentStatus == .blocked }.count }
    var doneCount: Int { fleet.filter { $0.agentStatus == .done }.count }

    /// Agents waiting on Elie: finished-unseen plus blocked.
    var waitingCount: Int { doneCount + blockedCount }

    func agents(in workspace: WorkspaceInfo) -> [AgentInfo] {
        fleet
            .filter { $0.workspaceId == workspace.workspaceId }
            .sorted { a, b in
                let ta = tabsById[a.tabId]?.number ?? .max
                let tb = tabsById[b.tabId]?.number ?? .max
                if ta != tb { return ta < tb }
                return a.paneId < b.paneId
            }
    }

    func tabLabel(for agent: AgentInfo) -> String {
        if let tab = tabsById[agent.tabId] {
            if let label = tab.label, !label.isEmpty { return label }
            return "tab \(tab.number)"
        }
        return agent.tabId
    }

    // MARK: - Lifecycle

    func start() {
        activator.detect()
        notifier.setup()
        syncLaunchAtLogin()
        notifier.onActivate = { [weak self] paneId in self?.focus(paneId: paneId) }
        refresh()
        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: - Refresh

    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            refreshScheduled = false
            refresh()
        }
    }

    func refresh() {
        Task.detached(priority: .utility) {
            do {
                let snapshot = try HerdrClient.fetchSnapshot()
                await MainActor.run { self.apply(snapshot) }
            } catch {
                await MainActor.run { self.applyFailure("\(error)") }
            }
        }
    }

    private func applyFailure(_ message: String) {
        connected = false
        lastError = message
        stream?.stop()
        stream = nil
    }

    private func apply(_ snapshot: Snapshot) {
        connected = true
        lastError = nil
        if ProcessInfo.processInfo.environment["HERDR_ISLAND_DEBUG"] != nil {
            let test = snapshot.agents.first { $0.paneId == "wP:p3" }
            IslandLog.log("apply: \(snapshot.agents.count) agents, wP:p3=\(test?.agentStatus.rawValue ?? "absent") loaded=\(hasLoadedOnce)")
        }

        let newAgents = snapshot.agents
        if hasLoadedOnce {
            let workspaceLabels = Dictionary(
                uniqueKeysWithValues: snapshot.workspaces.map { ($0.workspaceId, $0.displayLabel) }
            )
            for agent in newAgents where agent.isAgent {
                let old = statusByPane[agent.paneId]
                let new = agent.agentStatus
                guard old != new else { continue }
                if new == .done || new == .blocked {
                    IslandLog.log("transition: \(agent.paneId) \(old?.rawValue ?? "nil") -> \(new.rawValue) (\(agent.name ?? agent.agentLabel))")
                    maybeNotify(agent: agent)
                    onAgentEvent?(PeekItem(
                        paneId: agent.paneId,
                        agentLabel: agent.name ?? agent.agentLabel,
                        workspaceLabel: workspaceLabels[agent.workspaceId] ?? agent.workspaceId,
                        topic: agent.topic,
                        status: new
                    ))
                } else if old == .done || old == .blocked {
                    notifier.clear(paneId: agent.paneId)
                }
            }
            // Panes that disappeared shouldn't leave stale notifications behind.
            let alive = Set(newAgents.map(\.paneId))
            for paneId in statusByPane.keys where !alive.contains(paneId) {
                notifier.clear(paneId: paneId)
            }
        }

        statusByPane = Dictionary(uniqueKeysWithValues: newAgents.map { ($0.paneId, $0.agentStatus) })
        hasLoadedOnce = true

        agents = newAgents
        tabsById = Dictionary(uniqueKeysWithValues: snapshot.tabs.map { ($0.tabId, $0) })
        workspacesById = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.workspaceId, $0) })
        workspaceOrder = snapshot.workspaces.sorted { $0.number < $1.number }

        ensureStream(paneIds: Set(newAgents.map(\.paneId)))
        onFleetUpdate?()
    }

    private func maybeNotify(agent: AgentInfo) {
        // Skip only when Elie is verifiably already looking at this pane.
        if agent.focused && activator.isTerminalFrontmost { return }
        let label = agent.name ?? agent.agentLabel
        let title = agent.agentStatus == .blocked ? "\(label) needs attention" : "\(label) finished"
        notifier.notify(paneId: agent.paneId, title: title, body: agent.topic)
    }

    // MARK: - Event stream

    private func ensureStream(paneIds: Set<String>) {
        if let stream, stream.paneIds == paneIds { return }
        stream?.stop()
        let newStream = EventStream(paneIds: paneIds)
        newStream.onEvent = { [weak self] name, data in
            Task { @MainActor in self?.handleEvent(name: name, data: data) }
        }
        newStream.onClose = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.stream = nil
                self.connected = false
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.refresh()
            }
        }
        stream = newStream
        newStream.start()
    }

    private func handleEvent(name: String, data: [String: Any]) {
        // Event names arrive both dotted (pane.focused) and snake_case
        // (pane_created) depending on the kind; match loosely.
        if name.contains("focused"), let paneId = Self.paneId(in: data) {
            notifier.clear(paneId: paneId)
        }
        scheduleRefresh()
    }

    private static func paneId(in data: [String: Any]) -> String? {
        if let paneId = data["pane_id"] as? String { return paneId }
        if let pane = data["pane"] as? [String: Any] { return pane["pane_id"] as? String }
        return nil
    }

    // MARK: - Actions

    func focus(paneId: String) {
        notifier.clear(paneId: paneId)
        activator.activateTerminal()
        Task.detached(priority: .userInitiated) {
            try? HerdrClient.focusAgent(target: paneId)
            await MainActor.run { self.scheduleRefresh() }
        }
    }
}
