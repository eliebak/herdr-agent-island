import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--probe") {
            runProbe()
            return
        }
        HerdrIslandApp.main()
    }

    /// Headless check of the data layer: fetch a snapshot and print the fleet.
    private static func runProbe() {
        do {
            let snapshot = try HerdrClient.fetchSnapshot()
            let fleet = snapshot.agents.filter(\.isAgent)
            let counts = Dictionary(grouping: fleet, by: \.agentStatus).mapValues(\.count)
            print("socket: \(HerdrClient.socketPath())")
            print("fleet: \(fleet.count) agents, \(snapshot.workspaces.count) workspaces")
            for status in AgentStatus.allCases where counts[status] != nil {
                print("  \(status.rawValue): \(counts[status]!)")
            }
            let tabs = Dictionary(uniqueKeysWithValues: snapshot.tabs.map { ($0.tabId, $0) })
            let workspaces = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.workspaceId, $0) })
            for agent in fleet.sorted(by: { $0.paneId < $1.paneId }) {
                let ws = workspaces[agent.workspaceId]?.label ?? agent.workspaceId
                let tab = tabs[agent.tabId]?.label ?? agent.tabId
                print("  [\(agent.agentStatus.rawValue)] \(agent.topic)  (\(ws) · \(tab) · \(agent.paneId))")
            }
        } catch {
            print("probe failed: \(error)")
            exit(1)
        }
    }
}

struct HerdrIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(store: delegate.store)
        } label: {
            MenuBarLabel(store: delegate.store)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = FleetStore()
    private var islandController: IslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        store.onIslandToggle = { [weak self] visible in self?.setIslandVisible(visible) }
        if store.islandVisible {
            setIslandVisible(true)
        }
    }

    private func setIslandVisible(_ visible: Bool) {
        if visible {
            if islandController == nil {
                islandController = IslandWindowController(store: store)
            }
            islandController?.show()
        } else {
            islandController?.hide()
            islandController = nil
        }
    }
}
