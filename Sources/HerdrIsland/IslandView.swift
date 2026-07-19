import SwiftUI
import Observation

/// Geometry + expansion state for the island. The window controller and the
/// hosting view's hitTest both read `size`, so the interactive region always
/// matches what SwiftUI draws.
@Observable
@MainActor
final class IslandModel {
    enum IslandState { case compact, expanded }

    var state: IslandState = .compact
    private(set) var notch: NotchInfo

    init(notch: NotchInfo) {
        self.notch = notch
    }

    func updateNotch(_ info: NotchInfo) {
        notch = info
    }

    /// Width of the readable area on each side of the physical notch.
    static let wingWidth: CGFloat = 78

    var compactSize: CGSize {
        if notch.hasNotch {
            return CGSize(width: notch.width + Self.wingWidth * 2, height: notch.height)
        }
        return CGSize(width: 232, height: max(notch.height, 24))
    }

    var expandedSize: CGSize {
        CGSize(width: max(compactSize.width, 400), height: 440)
    }

    var size: CGSize { state == .expanded ? expandedSize : compactSize }
}

/// Rectangle with square top corners and rounded bottom corners — the notch
/// housing silhouette.
struct BottomRoundedRect: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, rect.height / 2, rect.width / 2)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        p.closeSubpath()
        return p
    }
}

struct IslandRootView: View {
    var model: IslandModel
    var store: FleetStore

    var body: some View {
        VStack(spacing: 0) {
            IslandView(model: model, store: store)
                .frame(width: model.size.width, height: model.size.height)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The island itself: always-black housing (it blends with the physical
/// notch, so it deliberately ignores light/dark appearance), compact count
/// wings, expanding on hover to the fleet list.
struct IslandView: View {
    var model: IslandModel
    var store: FleetStore
    @State private var collapseTask: Task<Void, Never>?

    private var expanded: Bool { model.state == .expanded }

    var body: some View {
        ZStack(alignment: .top) {
            BottomRoundedRect(radius: expanded ? 20 : 10)
                .fill(.black)
                .overlay {
                    BottomRoundedRect(radius: expanded ? 20 : 10)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                }
                .shadow(color: .black.opacity(expanded ? 0.45 : 0.25), radius: expanded ? 18 : 6, y: 4)

            if expanded {
                expandedContent
            } else {
                compactContent
            }
        }
        .onHover { hovering in
            collapseTask?.cancel()
            collapseTask = nil
            if hovering {
                setState(.expanded)
            } else {
                collapseTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    setState(.compact)
                }
            }
        }
    }

    private func setState(_ state: IslandModel.IslandState) {
        guard model.state != state else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            model.state = state
        }
    }

    // MARK: - Compact

    private var compactContent: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                StatusDot(status: store.workingCount > 0 ? .working : .idle)
                Text("\(store.workingCount)")
                    .foregroundStyle(store.workingCount > 0 ? .white : .white.opacity(0.45))
            }
            .frame(width: model.notch.hasNotch ? IslandModel.wingWidth : nil)

            if model.notch.hasNotch {
                Spacer(minLength: model.notch.width)
            } else {
                Spacer()
            }

            HStack(spacing: 9) {
                if store.doneCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                        Text("\(store.doneCount)")
                    }
                    .foregroundStyle(AgentStatus.done.color)
                }
                if store.blockedCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("\(store.blockedCount)")
                    }
                    .foregroundStyle(AgentStatus.blocked.color)
                }
                if store.doneCount == 0 && store.blockedCount == 0 {
                    Circle()
                        .fill(store.connected ? Color.white.opacity(0.25) : Color.red.opacity(0.8))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: model.notch.hasNotch ? IslandModel.wingWidth : nil)
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .padding(.horizontal, 16)
        .frame(width: model.compactSize.width, height: model.compactSize.height)
    }

    // MARK: - Expanded

    private var expandedContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Herdr")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Circle()
                    .fill(store.connected ? Color.green : Color.red)
                    .frame(width: 5, height: 5)
                Spacer()
                islandChip(count: store.workingCount, color: AgentStatus.working.color, icon: "play.fill")
                islandChip(count: store.doneCount, color: AgentStatus.done.color, icon: "checkmark")
                islandChip(count: store.blockedCount, color: AgentStatus.blocked.color, icon: "hand.raised.fill")
            }
            .padding(.horizontal, 16)
            .frame(height: max(model.notch.hasNotch ? model.notch.height : 0, 34))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            if store.fleet.isEmpty {
                Spacer()
                Text(store.connected ? "No agents in the herd" : "herdr isn't running")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(store.workspaceOrder) { workspace in
                            let agents = store.agents(in: workspace)
                            if !agents.isEmpty {
                                Text(workspace.displayLabel)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.38))
                                    .padding(.horizontal, 14)
                                    .padding(.top, 9)
                                    .padding(.bottom, 2)
                                ForEach(agents) { agent in
                                    IslandAgentRow(
                                        agent: agent,
                                        tabLabel: store.tabLabel(for: agent)
                                    ) {
                                        store.focus(paneId: agent.paneId)
                                        setState(.compact)
                                    }
                                    .padding(.horizontal, 6)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(width: model.expandedSize.width, height: model.expandedSize.height)
    }

    private func islandChip(count: Int, color: Color, icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(count > 0 ? color : Color.white.opacity(0.25))
    }
}

struct IslandAgentRow: View {
    let agent: AgentInfo
    let tabLabel: String
    let onFocus: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(status: agent.agentStatus)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(agent.topic)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(agent.agentStatus == .idle ? Color.white.opacity(0.55) : .white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(agent.agentLabel)
                    Text("·").foregroundStyle(.white.opacity(0.2))
                    Text(tabLabel).lineLimit(1)
                    Text("·").foregroundStyle(.white.opacity(0.2))
                    Text(agent.agentStatus.word)
                        .foregroundStyle(agent.agentStatus.color.opacity(0.9))
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.1 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(perform: onFocus)
    }
}
