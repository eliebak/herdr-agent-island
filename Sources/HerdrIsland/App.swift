import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--probe") {
            runProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-geometry") {
            MainActor.assumeIsolated { runGeometryProbe() }
            return
        }
        if CommandLine.arguments.contains("--probe-clear") {
            runClearProbe()
            return
        }
        HerdrIslandApp.main()
    }

    /// Headless check of the island's hover geometry: for each state,
    /// computes the exact rect the controller tests the cursor against and
    /// asserts it's centered in and contained by the fixed window.
    @MainActor
    private static func runGeometryProbe() {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
        let notch = NotchInfo.detect(from: screen)
        let model = IslandModel(notch: notch)
        let win = IslandWindowController.windowSize(for: screen)
        guard let frame = screen?.frame else {
            print("no screen"); exit(1)
        }
        model.screenWidth = frame.width
        let winX = frame.midX - win.width / 2
        let winY = frame.maxY - win.height
        print("screen: \(Int(frame.width))x\(Int(frame.height))  notch: \(notch.hasNotch ? "yes" : "no") \(Int(notch.width))x\(Int(notch.height))")
        print("window: \(Int(win.width))x\(Int(win.height)) at (\(Int(winX)), \(Int(winY)))")

        // Content-sized peek with deliberately long strings — the wings
        // must absorb them without hitting the caps on this screen.
        let longTopic = "Review session capabilities and limitations across the whole fleet"
        let item = PeekItem(
            paneId: "probe",
            agentLabel: "hyperparameter-sweeper",
            workspaceLabel: "🏝 agent island",
            topic: longTopic,
            status: .done
        )
        model.enqueuePeek(item)

        var ok = true
        for (name, state) in [("compact", IslandModel.IslandState.compact),
                              ("peeking", .peeking),
                              ("expanded", .expanded)] {
            model.setState(state, animation: nil)
            let s = model.size
            // The controller's hover rect, in window-local coordinates.
            let hover = NSRect(
                x: win.width / 2 - s.width / 2 + model.xOffset,
                y: win.height - s.height,
                width: s.width,
                height: s.height
            ).insetBy(dx: IslandFeel.hoverInset, dy: IslandFeel.hoverInset)
            // The island rect itself must fit the window; the hover rect
            // legitimately overhangs it by -hoverInset (hysteresis margin).
            let island = hover.insetBy(dx: -IslandFeel.hoverInset, dy: -IslandFeel.hoverInset)
            let contained = island.minX >= 0 && island.maxX <= win.width
                && island.minY >= 0 && island.maxY <= win.height
            let centered = abs(hover.midX - model.xOffset - win.width / 2) < 0.5
            let atTop = abs(hover.maxY - (win.height - IslandFeel.hoverInset)) < 0.5
            let screenRect = NSRect(x: winX + hover.minX, y: winY + hover.minY,
                                    width: hover.width, height: hover.height)
            print("\(name): island \(Int(s.width))x\(Int(s.height)) offset=\(Int(model.xOffset))  hover(screen) x=[\(Int(screenRect.minX)),\(Int(screenRect.maxX))] y=[\(Int(screenRect.minY)),\(Int(screenRect.maxY))]  centered=\(centered) topAnchored=\(atTop) inWindow=\(contained)")
            ok = ok && centered && atTop && contained
        }

        // Peek wing checks: content fits (no truncation below the caps) and,
        // on notched screens, the black filler stays over the hardware.
        model.setState(.peeking, animation: nil)
        let topicW = TextMeasure.width(longTopic, size: 13, weight: .medium)
        let wsW = TextMeasure.width(item.workspaceLabel, size: 10, weight: .medium)
        let neededTrailing = topicW + 8 + wsW + 16
        let trailingCap = IslandFeel.peekMaxTrailingFromNotch - IslandFeel.peekNotchClearance
        if notch.hasNotch {
            let islandMinX = win.width / 2 - model.size.width / 2 + model.xOffset
            let fillerCenter = islandMinX + IslandShape.topCurl + model.peekLeading + model.peekNotchZone / 2
            let aligned = abs(fillerCenter - win.width / 2) < 0.5
            // Content-exact below the cap; hard-capped at 450px past the
            // notch's right edge (clearance + wing).
            let expected = min(neededTrailing, trailingCap)
            let sizedRight = abs(model.peekTrailing - max(expected, IslandFeel.peekMinWing)) < 0.5
            let underEdgeCap = model.peekTrailing + IslandFeel.peekNotchClearance
                <= IslandFeel.peekMaxTrailingFromNotch + 0.5
            print("peek wings: leading=\(Int(model.peekLeading)) trailing=\(Int(model.peekTrailing)) (needs \(Int(neededTrailing)), cap \(Int(trailingCap)))  fillerAligned=\(aligned) sizedRight=\(sizedRight) under450FromNotch=\(underEdgeCap)")
            ok = ok && aligned && sizedRight && underEdgeCap
        } else {
            let pillCap = frame.width * IslandFeel.peekMaxPillFraction
            let fits = model.peekPillWidth < pillCap ||
                       abs(model.peekPillWidth - pillCap) < 0.5
            let untruncated = model.peekPillWidth < pillCap
            print("peek pill: width=\(Int(model.peekPillWidth)) (topic needs \(Int(topicW)), cap \(Int(pillCap)))  fitsCap=\(fits) untruncated=\(untruncated)")
            ok = ok && fits && untruncated
        }

        model.dismissPeek(clearQueue: true)
        model.setState(.compact, animation: nil)
        print(ok ? "GEOMETRY PASS" : "GEOMETRY FAIL")
        exit(ok ? 0 : 1)
    }

    /// Headless run of the exact clear mechanism the Clear button uses:
    /// acknowledge done agents (focus-cycle + restore), print before/after.
    private static func runClearProbe() {
        do {
            let before = try HerdrClient.fetchSnapshot()
            let doneBefore = before.agents.filter { $0.isAgent && $0.agentStatus == .done }.count
            print("before: done=\(doneBefore) focused=\(before.focusedPaneId ?? "none")")
            let tabs = try HerdrClient.acknowledgeDoneAgents()
            let after = try HerdrClient.fetchSnapshot()
            let doneAfter = after.agents.filter { $0.isAgent && $0.agentStatus == .done }.count
            print("acknowledged \(tabs) tabs")
            print("after: done=\(doneAfter) focused=\(after.focusedPaneId ?? "none")")
            let focusRestored = before.focusedPaneId == after.focusedPaneId
            print(doneAfter == 0 && focusRestored ? "CLEAR PASS" : "CLEAR FAIL (focusRestored=\(focusRestored))")
            exit(doneAfter == 0 && focusRestored ? 0 : 1)
        } catch {
            print("clear probe failed: \(error)")
            exit(1)
        }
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
        store.onClearPeeks = { [weak self] in
            self?.islandController?.model.dismissPeek(clearQueue: true)
        }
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
            store.onAgentEvent = { [weak self] item in
                self?.islandController?.model.enqueuePeek(item)
            }
            store.onFleetUpdate = { [weak self] in
                guard let self else { return }
                self.islandController?.model.setWaitingCount(self.store.waitingCount)
            }
            islandController?.model.setWaitingCount(store.waitingCount)
        } else {
            store.onAgentEvent = nil
            store.onFleetUpdate = nil
            islandController?.hide()
            islandController = nil
        }
    }
}
