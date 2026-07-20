import SwiftUI

extension AgentStatus {
    /// Agent Island tokens for the live states (consistent across the menu
    /// panel and the island); semantic grays for the quiet ones so the
    /// menu-bar panel keeps adapting to light/dark.
    var color: Color {
        switch self {
        case .working: return IslandColor.liveTeal
        case .blocked: return IslandColor.alertAmber
        case .done: return IslandColor.sky
        case .idle: return Color.secondary.opacity(0.55)
        case .unknown: return Color.secondary.opacity(0.3)
        }
    }
}

struct StatusDot: View {
    let status: AgentStatus
    var size: CGFloat = 8
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(status.color)
            .frame(width: size, height: size)
            .overlay {
                if status == .working {
                    Circle()
                        .stroke(status.color.opacity(pulsing ? 0 : 0.7), lineWidth: 1.5)
                        .scaleEffect(pulsing ? 2.4 : 1)
                }
            }
            .onAppear {
                guard status == .working else { return }
                withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
                    pulsing = true
                }
            }
            .id(status)
    }
}

struct CountChip: View {
    let count: Int
    let color: Color
    let systemImage: String

    var body: some View {
        if count > 0 {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 8, weight: .bold))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
        }
    }
}

struct AgentRow: View {
    let agent: AgentInfo
    let tabLabel: String
    let onFocus: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(status: agent.agentStatus)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.topic)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(agent.agentStatus == .idle ? .secondary : .primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(agent.agentLabel)
                    Text("·").foregroundStyle(.quaternary)
                    Text(tabLabel).lineLimit(1)
                    Text("·").foregroundStyle(.quaternary)
                    Text(agent.agentStatus.word)
                        .foregroundStyle(agent.agentStatus.color)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .onTapGesture(perform: onFocus)
    }
}

struct PanelView: View {
    var store: FleetStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !store.connected && store.fleet.isEmpty {
                disconnected
            } else if store.fleet.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            footer
        }
        .frame(width: 344)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Herdr")
                .font(.system(size: 13, weight: .semibold))
            Circle()
                .fill(store.connected ? Color.green : Color.red)
                .frame(width: 5, height: 5)
                .opacity(0.8)
            if store.waitingCount > 0 {
                Button {
                    store.clearNotifications()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 8, weight: .bold))
                        Text("Clear")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.7), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Dismiss all notifications and mark finished agents seen in herdr")
            }
            Spacer()
            CountChip(count: store.workingCount, color: .green, systemImage: "play.fill")
            CountChip(count: store.doneCount, color: .cyan, systemImage: "checkmark")
            CountChip(count: store.blockedCount, color: .orange, systemImage: "hand.raised.fill")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                ForEach(store.workspaceOrder) { workspace in
                    let agents = store.agents(in: workspace)
                    if !agents.isEmpty {
                        Text(workspace.displayLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                            .padding(.horizontal, 10)
                            .padding(.top, 9)
                            .padding(.bottom, 3)
                        ForEach(agents) { agent in
                            AgentRow(agent: agent, tabLabel: store.tabLabel(for: agent)) {
                                store.focus(paneId: agent.paneId)
                                NSApp.keyWindow?.close()
                            }
                            .padding(.horizontal, 4)
                        }
                    }
                }
            }
            .padding(.bottom, 6)
        }
        .frame(maxHeight: 440)
    }

    private var disconnected: some View {
        VStack(spacing: 6) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("herdr isn't running")
                .font(.system(size: 12, weight: .medium))
            Text(store.lastError ?? "")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Button("Retry") { store.refresh() }
                .controlSize(.small)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "moon.zzz")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("No agents in the herd")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        HStack {
            Text("focuses \(store.activator.terminalName)")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            Toggle("Login", isOn: Binding(
                get: { store.launchAtLogin },
                set: { store.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            .controlSize(.mini)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .help("Start Herdr Island at login")
            Button(store.islandVisible ? "Hide island" : "Show island") {
                store.islandVisible.toggle()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

struct MenuBarLabel: View {
    var store: FleetStore

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: iconName)
            if !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
    }

    private var iconName: String {
        if !store.connected { return "circle.hexagongrid" }
        if store.blockedCount > 0 { return "exclamationmark.triangle.fill" }
        return store.workingCount > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid"
    }

    private var summary: String {
        guard store.connected else { return "" }
        var parts: [String] = []
        if store.workingCount > 0 { parts.append("\(store.workingCount)") }
        if store.doneCount > 0 { parts.append("✓\(store.doneCount)") }
        if store.blockedCount > 0 { parts.append("!\(store.blockedCount)") }
        return parts.joined(separator: " ")
    }
}
