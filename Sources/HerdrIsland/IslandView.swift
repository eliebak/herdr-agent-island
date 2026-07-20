import SwiftUI
import AppKit
import Observation

// MARK: - Feel knobs
//
// Every tunable that defines how the island FEELS lives here, with the
// provenance of each number. Sources (verbatim from their repos):
//  · boring.notch ContentView.swift:123 —
//      open  .spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
//      close .spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)
//    plus a 100ms hover-out grace, a hover-open delay, fixed oversized
//    window with content-only animation, shadow only while open.
//  · Agent Island Theme/Animations.swift —
//      openMorph  .spring(response: 0.42, dampingFraction: 0.82)  (same!)
//      closeMorph .spring(response: 0.30, dampingFraction: 0.88)
//    plus: content fades in easeOut(0.18) 60ms after the shape starts,
//    fades out easeOut(0.10) BEFORE the shape shrinks, 0.45s hover-out
//    grace with re-checks, haptic on hover-in.
// Both projects converge on the same open spring; for close we take Agent
// Island's faster 0.30 (boring.notch's 0.45 close reads as a slow fade,
// which the brief forbids) at near-critical damping.
enum IslandFeel {
    // Springs — asymmetric: open has a hint of bounce, close snaps shut.
    static let openMorph = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
    static let closeMorph = Animation.spring(response: 0.30, dampingFraction: 0.95, blendDuration: 0)

    // Content choreography (Agent Island's). Content fades in slightly after
    // the shape starts growing, and fades out fully BEFORE the shape shrinks
    // — the panel never shows squeezed content.
    static let contentFadeIn = Animation.easeOut(duration: 0.18)
    static let contentFadeInDelay: TimeInterval = 0.06
    static let contentFadeOut = Animation.easeOut(duration: 0.10)
    static let collapseAfterFadeOut: TimeInterval = 0.10
    static let contentRiseOffset: CGFloat = -8

    // Hover hysteresis. A short arm delay keeps a cursor merely crossing the
    // top of the screen from popping the panel (boring.notch defaults to a
    // deliberate 0.3s; we want it eager, so 80ms). The collapse grace rides
    // out onHover flicker when the pointer crosses child views (boring.notch
    // uses 100ms, Agent Island 450ms; the panel here is tall, so mid-range).
    static let expandDelay: TimeInterval = 0.08
    static let collapseGrace: TimeInterval = 0.35

    // Geometry — Agent Island's: expanded panel body 800pt wide
    // (IslandModel.expandedWidth), silhouette bottom radius 14, topCurl
    // flares outside the body, header row 22pt sized into the notch strip,
    // 30pt footer. Compact wings are wider than their 38pt logo tabs
    // because ours carry a dot + count.
    static let wingWidth: CGFloat = 72            // readable area beside the notch
    static let compactPillWidth: CGFloat = 240    // non-notch fallback pill body
    static let expandedWidth: CGFloat = 800       // panel body (Agent Island's)
    static let expandedContentHeight: CGFloat = 360
    static let footerHeight: CGFloat = 30
    static let headerRowHeight: CGFloat = 22

    // Expanded density.
    static let rowVerticalPadding: CGFloat = 5.5
    static let contentSidePadding: CGFloat = 18   // Agent Island's panel inset

    static let haptics = true
}

/// Geometry + expansion state for the island. The window controller and the
/// hosting view's hitTest both read `size`, so the interactive region always
/// matches what SwiftUI draws. Widths include the IslandShape topCurl flares
/// (the body cedes `topCurl` per side, Agent Island convention).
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

    var compactSize: CGSize {
        let body = notch.hasNotch
            ? notch.width + IslandFeel.wingWidth * 2
            : IslandFeel.compactPillWidth
        return CGSize(width: body + IslandShape.topCurl * 2, height: max(notch.height, 24))
    }

    /// Header zone replicates Agent Island's PanelHeader vertical math:
    /// 4pt top padding + 22pt title row + enough bottom padding to clear
    /// the physical notch line.
    var headerZoneHeight: CGFloat {
        4 + IslandFeel.headerRowHeight
            + min(14, max(0, notch.height - IslandFeel.headerRowHeight - 4))
    }

    var expandedSize: CGSize {
        CGSize(
            width: max(compactSize.width, IslandFeel.expandedWidth + IslandShape.topCurl * 2),
            height: headerZoneHeight + IslandFeel.expandedContentHeight + IslandFeel.footerHeight
        )
    }

    var size: CGSize { state == .expanded ? expandedSize : compactSize }
}

struct IslandRootView: View {
    var model: IslandModel
    var store: FleetStore

    var body: some View {
        VStack(spacing: 0) {
            IslandView(model: model, store: store)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The island is an always-black surface regardless of system
        // appearance; pin dark so semantic grays and materials read right.
        .environment(\.colorScheme, .dark)
    }
}

/// The island, in Agent Island's visual language: black IslandShape
/// silhouette with top flares, SF Rounded type, the locked color tokens,
/// tracked-uppercase section labels, chip pills, hairline-gradient footer,
/// and the ultraThinMaterial frosted halo behind the expanded panel.
struct IslandView: View {
    var model: IslandModel
    var store: FleetStore

    @State private var hovering = false
    @State private var contentVisible = false
    @State private var hoverTask: Task<Void, Never>?
    @Namespace private var morph

    private var expanded: Bool { model.state == .expanded }

    var body: some View {
        ZStack(alignment: .top) {
            IslandShape()
                .fill(.black)
                .overlay {
                    IslandShape().stroke(IslandColor.hairline, lineWidth: 1)
                }

            if expanded {
                expandedContent
                    .opacity(contentVisible ? 1 : 0)
                    .offset(y: contentVisible ? 0 : IslandFeel.contentRiseOffset)
                    .allowsHitTesting(contentVisible)
            } else {
                compactContent
            }
        }
        .frame(width: model.size.width, height: model.size.height)
        .background {
            // Agent Island's frosted halo: a backdrop blur of the desktop
            // behind the window, extended 9pt past the silhouette, faded in
            // with the panel content.
            IslandShape()
                .fill(.ultraThinMaterial)
                .padding(-9)
                .blur(radius: 8)
                .opacity(contentVisible ? 0.55 : 0)
                .allowsHitTesting(false)
        }
        .background {
            // Constant-parameter shadow (only opacity animates): animating
            // shadow radius forces expensive re-renders mid-spring.
            IslandShape()
                .fill(Color.black)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(false)
        }
        .background {
            // Agent Island's warning-severity static glow, on the compact
            // silhouette while any agent is blocked.
            IslandShape()
                .fill(Color.black)
                .shadow(color: IslandColor.alertAmber.opacity(0.45), radius: 10, y: 2)
                .opacity(!expanded && store.blockedCount > 0 ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover(perform: handleHover)
    }

    // MARK: - Hover choreography
    //
    // boring.notch's cancellable-task pattern (hoverTask?.cancel() on every
    // hover flip is the debounce) driving Agent Island's timing. One task
    // owns the pending transition, so a flicker can never strand the panel
    // half-open or fire a stale collapse.

    private func handleHover(_ isHovering: Bool) {
        hovering = isHovering
        hoverTask?.cancel()
        hoverTask = isHovering ? Task { await armExpand() } : Task { await armCollapse() }
    }

    private func armExpand() async {
        guard model.state == .compact else { return }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.expandDelay * 1_000_000_000))
        guard !Task.isCancelled, hovering, model.state == .compact else { return }
        if IslandFeel.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        withAnimation(IslandFeel.openMorph) {
            model.state = .expanded
        }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.contentFadeInDelay * 1_000_000_000))
        guard model.state == .expanded else { return }
        withAnimation(IslandFeel.contentFadeIn) {
            contentVisible = true
        }
    }

    /// Grace window rides out hover flicker; every step re-checks that the
    /// cursor is still genuinely gone. Content fades out fully, THEN the
    /// shape collapses — never both at once.
    private func armCollapse() async {
        guard model.state == .expanded else { return }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.collapseGrace * 1_000_000_000))
        guard !Task.isCancelled, !hovering, model.state == .expanded else { return }
        withAnimation(IslandFeel.contentFadeOut) {
            contentVisible = false
        }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.collapseAfterFadeOut * 1_000_000_000))
        guard !Task.isCancelled, !hovering, model.state == .expanded else { return }
        withAnimation(IslandFeel.closeMorph) {
            model.state = .compact
        }
    }

    private func collapseNow() {
        hoverTask?.cancel()
        contentVisible = false
        withAnimation(IslandFeel.closeMorph) {
            model.state = .compact
        }
    }

    // MARK: - Compact
    //
    // Wings either side of the notch, Agent Island compact-state style:
    // status signal on the left flank, attention counts on the right.

    private var compactContent: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                StatusDot(status: store.workingCount > 0 ? .working : .idle, size: 6)
                Text("\(store.workingCount)")
                    .font(IslandType.bodyNumber)
                    .foregroundStyle(store.workingCount > 0 ? .white : IslandColor.tertiary)
                    .matchedGeometryEffect(id: "count.working", in: morph)
            }
            .frame(width: model.notch.hasNotch ? IslandFeel.wingWidth : nil)

            if model.notch.hasNotch {
                Spacer(minLength: model.notch.width)
            } else {
                Spacer()
            }

            HStack(spacing: 10) {
                if store.doneCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                        Text("\(store.doneCount)")
                            .font(IslandType.bodyNumber)
                            .matchedGeometryEffect(id: "count.done", in: morph)
                    }
                    .foregroundStyle(IslandColor.sky)
                }
                if store.blockedCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text("\(store.blockedCount)")
                            .font(IslandType.bodyNumber)
                            .matchedGeometryEffect(id: "count.blocked", in: morph)
                    }
                    .foregroundStyle(IslandColor.alertAmber)
                }
                if store.doneCount == 0 && store.blockedCount == 0 {
                    Circle()
                        .fill(store.connected ? IslandColor.hint : IslandColor.alertRed)
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: model.notch.hasNotch ? IslandFeel.wingWidth : nil)
        }
        .padding(.horizontal, 12 + IslandShape.topCurl)
        .frame(width: model.compactSize.width, height: model.compactSize.height)
    }

    // MARK: - Expanded
    //
    // Agent Island's panel anatomy: fixed header row sized into the notch
    // strip (with a notch-width spacer hiding the middle), content area,
    // fixed footer opening with a hairline gradient. Laid out at FINAL size
    // and revealed by opacity only, so live updates can't reflow mid-spring.

    private var expandedContent: some View {
        VStack(spacing: 0) {
            header
            fleetList
            footer
        }
        .frame(width: model.expandedSize.width, height: model.expandedSize.height)
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                StatusDot(status: store.connected ? .working : .blocked, size: 6)
                Text("Herdr")
                    .font(IslandType.providerTitle)
                    .foregroundStyle(.white)
                IslandChipLabel(text: "\(store.fleet.count) AGENTS")
            }
            .padding(.leading, 16 + IslandShape.topCurl)

            Spacer(minLength: model.notch.hasNotch ? model.notch.width : 12)

            HStack(spacing: 12) {
                headerCount("count.working", count: store.workingCount,
                            icon: "play.fill", color: IslandColor.liveTeal, word: "working")
                headerCount("count.done", count: store.doneCount,
                            icon: "checkmark", color: IslandColor.sky, word: "done")
                headerCount("count.blocked", count: store.blockedCount,
                            icon: "hand.raised.fill", color: IslandColor.alertAmber, word: "blocked")
            }
            .padding(.trailing, 16 + IslandShape.topCurl)
        }
        .frame(height: IslandFeel.headerRowHeight)
        .padding(.top, 4)
        .padding(.bottom, min(14, max(0, model.notch.height - IslandFeel.headerRowHeight - 4)))
    }

    private func headerCount(_ id: String, count: Int, icon: String, color: Color, word: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
            Text("\(count)")
                .font(IslandType.bodyNumber)
                .matchedGeometryEffect(id: id, in: morph)
            Text(word)
                .font(IslandType.caption)
                .foregroundStyle(IslandColor.secondary)
        }
        .foregroundStyle(count > 0 ? color : IslandColor.tertiary)
    }

    private var fleetList: some View {
        Group {
            if store.fleet.isEmpty {
                VStack {
                    Spacer()
                    Text(store.connected ? "No agents in the herd" : "herdr isn't running")
                        .font(IslandType.rowTitle)
                        .foregroundStyle(IslandColor.secondary)
                    Spacer()
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(store.workspaceOrder) { workspace in
                            let agents = store.agents(in: workspace)
                            if !agents.isEmpty {
                                Text(workspace.displayLabel.uppercased())
                                    .font(IslandType.sectionLabel)
                                    .tracking(0.8)
                                    .foregroundStyle(IslandColor.tertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 11)
                                    .padding(.bottom, 3)
                                ForEach(agents) { agent in
                                    IslandAgentRow(
                                        agent: agent,
                                        tabLabel: store.tabLabel(for: agent)
                                    ) {
                                        store.focus(paneId: agent.paneId)
                                        collapseNow()
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                }
            }
        }
        .padding(.horizontal, IslandFeel.contentSidePadding + IslandShape.topCurl)
        .frame(height: IslandFeel.expandedContentHeight)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.clear, IslandColor.hairline, IslandColor.hairline, .clear],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(height: 1)
            .padding(.horizontal, 22 + IslandShape.topCurl)

            HStack {
                Text("click an agent to focus \(store.activator.terminalName)")
                    .font(IslandType.caption)
                    .foregroundStyle(IslandColor.secondary)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.connected ? IslandColor.liveTeal : IslandColor.alertRed)
                        .frame(width: 4, height: 4)
                    Text(store.connected ? "live" : "reconnecting…")
                        .font(IslandType.caption)
                        .foregroundStyle(IslandColor.secondary)
                }
            }
            .padding(.horizontal, 16 + IslandShape.topCurl)
            .frame(maxHeight: .infinity)
        }
        .frame(height: IslandFeel.footerHeight)
    }
}

/// Single-line fleet row at Agent Island density: dot · topic · tab · status.
struct IslandAgentRow: View {
    let agent: AgentInfo
    let tabLabel: String
    let onFocus: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(status: agent.agentStatus, size: 7)
            Text(agent.topic)
                .font(IslandType.rowTitle)
                .foregroundStyle(agent.agentStatus == .idle ? IslandColor.label : .white)
                .lineLimit(1)
            if let name = agent.agent {
                IslandChipLabel(text: name.uppercased(),
                                tint: name == "claude" ? IslandColor.claude : IslandColor.chipText)
            }
            Spacer(minLength: 8)
            Text(tabLabel)
                .font(IslandType.label)
                .foregroundStyle(IslandColor.secondary)
                .lineLimit(1)
            Text(agent.agentStatus.word)
                .font(IslandType.micro)
                .foregroundStyle(agent.agentStatus.islandColor)
                .frame(width: 74, alignment: .trailing)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(IslandColor.label)
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, IslandFeel.rowVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.06 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(perform: onFocus)
    }
}
