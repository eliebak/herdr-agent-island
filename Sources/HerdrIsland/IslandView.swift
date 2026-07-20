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

    // Geometry. Corner radii bracket boring.notch (closed bottom 14, opened
    // bottom 24) / NotchDrop (8 → 32).
    static let wingWidth: CGFloat = 84            // readable area beside the notch
    static let compactPillWidth: CGFloat = 240    // non-notch fallback pill
    static let compactRadius: CGFloat = 12
    static let expandedWidth: CGFloat = 560
    static let expandedHeight: CGFloat = 500
    static let expandedRadius: CGFloat = 26

    // Expanded typography / density.
    static let rowTopicSize: CGFloat = 13.5
    static let rowMetaSize: CGFloat = 11
    static let rowVerticalPadding: CGFloat = 8
    static let panelHorizontalPadding: CGFloat = 14

    static let haptics = true
}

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

    var compactSize: CGSize {
        if notch.hasNotch {
            return CGSize(width: notch.width + IslandFeel.wingWidth * 2, height: notch.height)
        }
        return CGSize(width: IslandFeel.compactPillWidth, height: max(notch.height, 24))
    }

    var expandedSize: CGSize {
        CGSize(
            width: max(compactSize.width, IslandFeel.expandedWidth),
            height: IslandFeel.expandedHeight
        )
    }

    var size: CGSize { state == .expanded ? expandedSize : compactSize }
}

/// Rectangle with square top corners and rounded bottom corners — the notch
/// housing silhouette. `radius` is animatable so the corners melt smoothly
/// between the compact and expanded values during the morph.
struct BottomRoundedRect: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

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
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The island: always-black housing (it blends with the physical notch, so
/// it deliberately ignores light/dark appearance). One shape, one view tree —
/// the silhouette springs between sizes while compact wings and the expanded
/// panel crossfade, with the count chips morphing between the two layouts
/// via matchedGeometryEffect.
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
            BottomRoundedRect(radius: expanded ? IslandFeel.expandedRadius : IslandFeel.compactRadius)
                .fill(.black)
                .overlay {
                    BottomRoundedRect(radius: expanded ? IslandFeel.expandedRadius : IslandFeel.compactRadius)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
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
            // Constant-parameter shadow (only opacity animates): animating
            // shadow radius forces expensive re-renders mid-spring.
            BottomRoundedRect(radius: expanded ? IslandFeel.expandedRadius : IslandFeel.compactRadius)
                .fill(Color.black)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                .opacity(expanded ? 1 : 0)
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

    // MARK: - Shared chip (matched between compact wings and expanded header)

    private func chip(_ id: String, count: Int, color: Color, icon: String, dimWhenZero: Bool = true) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text("\(count)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(count > 0 || !dimWhenZero ? color : Color.white.opacity(0.28))
        .matchedGeometryEffect(id: id, in: morph)
    }

    // MARK: - Compact

    private var compactContent: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                StatusDot(status: store.workingCount > 0 ? .working : .idle)
                Text("\(store.workingCount)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(store.workingCount > 0 ? .white : .white.opacity(0.45))
                    .matchedGeometryEffect(id: "chip.working", in: morph)
            }
            .frame(width: model.notch.hasNotch ? IslandFeel.wingWidth : nil)

            if model.notch.hasNotch {
                Spacer(minLength: model.notch.width)
            } else {
                Spacer()
            }

            HStack(spacing: 10) {
                if store.doneCount > 0 {
                    chip("chip.done", count: store.doneCount, color: AgentStatus.done.color, icon: "checkmark")
                }
                if store.blockedCount > 0 {
                    chip("chip.blocked", count: store.blockedCount, color: AgentStatus.blocked.color, icon: "hand.raised.fill")
                }
                if store.doneCount == 0 && store.blockedCount == 0 {
                    Circle()
                        .fill(store.connected ? Color.white.opacity(0.25) : Color.red.opacity(0.8))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: model.notch.hasNotch ? IslandFeel.wingWidth : nil)
        }
        .padding(.horizontal, 16)
        .frame(width: model.compactSize.width, height: model.compactSize.height)
    }

    // MARK: - Expanded
    //
    // Laid out at FINAL size inside a fixed frame, revealed by opacity only —
    // the panel never re-flows mid-spring, so live status updates during the
    // morph can't cause layout jank.

    private var expandedContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("Herdr")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Circle()
                    .fill(store.connected ? Color.green : Color.red)
                    .frame(width: 6, height: 6)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                    Text("\(store.workingCount)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .matchedGeometryEffect(id: "chip.working", in: morph)
                }
                .foregroundStyle(store.workingCount > 0 ? AgentStatus.working.color : Color.white.opacity(0.28))
                chip("chip.done", count: store.doneCount, color: AgentStatus.done.color, icon: "checkmark")
                chip("chip.blocked", count: store.blockedCount, color: AgentStatus.blocked.color, icon: "hand.raised.fill")
            }
            .padding(.horizontal, 20)
            .frame(height: max(model.notch.hasNotch ? model.notch.height + 12 : 0, 44))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, IslandFeel.panelHorizontalPadding)

            if store.fleet.isEmpty {
                Spacer()
                Text(store.connected ? "No agents in the herd" : "herdr isn't running")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(store.workspaceOrder) { workspace in
                            let agents = store.agents(in: workspace)
                            if !agents.isEmpty {
                                Text(workspace.displayLabel)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.38))
                                    .padding(.horizontal, IslandFeel.panelHorizontalPadding + 8)
                                    .padding(.top, 12)
                                    .padding(.bottom, 3)
                                ForEach(agents) { agent in
                                    IslandAgentRow(
                                        agent: agent,
                                        tabLabel: store.tabLabel(for: agent)
                                    ) {
                                        store.focus(paneId: agent.paneId)
                                        collapseNow()
                                    }
                                    .padding(.horizontal, IslandFeel.panelHorizontalPadding)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 14)
                }
            }
        }
        .frame(width: model.expandedSize.width, height: model.expandedSize.height)
    }
}

struct IslandAgentRow: View {
    let agent: AgentInfo
    let tabLabel: String
    let onFocus: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            StatusDot(status: agent.agentStatus)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(agent.topic)
                    .font(.system(size: IslandFeel.rowTopicSize, weight: .medium))
                    .foregroundStyle(agent.agentStatus == .idle ? Color.white.opacity(0.55) : .white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(agent.agentLabel)
                    Text("·").foregroundStyle(.white.opacity(0.2))
                    Text(tabLabel).lineLimit(1)
                    Text("·").foregroundStyle(.white.opacity(0.2))
                    Text(agent.agentStatus.word)
                        .foregroundStyle(agent.agentStatus.color.opacity(0.9))
                }
                .font(.system(size: IslandFeel.rowMetaSize))
                .foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 6)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, IslandFeel.rowVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.1 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { hovering = $0 }
        .onTapGesture(perform: onFocus)
    }
}
