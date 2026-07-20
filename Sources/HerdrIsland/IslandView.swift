import SwiftUI
import AppKit
import Observation

// MARK: - Feel knobs
//
// Every tunable that defines how the island FEELS lives here, with the
// provenance of each number. boring.notch is the reference for size,
// motion, and the sneak-peek notification wings:
//  · boring.notch ContentView.swift:123 —
//      open  .spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
//      close .spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)
//    sizing/matters.swift — closed notch = auxiliary-derived width + 4,
//    height 32 (nonNotchHeight default, Constants.swift:91); sneak peeks
//    animate with .smooth and auto-hide via a cancellable Task
//    (BoringViewCoordinator.scheduleSneakPeekHide).
//  · Agent Island Theme/Animations.swift — openMorph spring(0.42, 0.82)
//    (converges with boring.notch), closeMorph spring(0.30, 0.88); content
//    fades in easeOut(0.18) 60ms after the shape starts, fades out
//    easeOut(0.10) BEFORE the shape shrinks.
enum IslandFeel {
    // Springs — asymmetric: open has a hint of bounce, close snaps shut.
    static let openMorph = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
    static let closeMorph = Animation.spring(response: 0.30, dampingFraction: 0.95, blendDuration: 0)
    /// boring.notch animates sneak-peeks with `.smooth`.
    static let peekMorph = Animation.smooth(duration: 0.35)

    // Content choreography (Agent Island's).
    static let contentFadeIn = Animation.easeOut(duration: 0.18)
    static let contentFadeInDelay: TimeInterval = 0.06
    static let contentFadeOut = Animation.easeOut(duration: 0.10)
    static let collapseAfterFadeOut: TimeInterval = 0.10
    static let contentRiseOffset: CGFloat = -8

    // Hover. Expansion arms only when the pointer is inside the island's
    // CURRENT visible rect (controller-tracked, ±hoverInset hysteresis —
    // NotchDrop's trick). Leaving must feel immediate: short grace, just
    // enough to ride out a one-frame flicker (boring.notch uses 100ms).
    static let expandDelay: TimeInterval = 0.08
    static let collapseGrace: TimeInterval = 0.12
    static let hoverInset: CGFloat = -4

    // Geometry — compact dimensions cloned from boring.notch: closed width
    // is the notch + 4pt, closed height 32 on non-notched displays; our
    // wings extend beyond that because they carry a live count.
    static let compactHeight: CGFloat = 32        // boring.notch nonNotchHeight
    static let compactExtra: CGFloat = 4          // boring.notch notchWidth + 4
    static let wingWidth: CGFloat = 44            // count wings beside the notch
    static let compactPillWidth: CGFloat = 200    // non-notch fallback pill body

    // Peek (in-notch notification) geometry: status + agent on the left
    // wing, TOPIC (the payload) + dim workspace on the right (boring.notch
    // battery-alert layout: content — black notch filler — content). Wings
    // size to CONTENT, asymmetric, with generous caps before ellipsizing.
    static let peekDuration: TimeInterval = 4.0
    static let peekMinWing: CGFloat = 110
    static let peekMaxLeadingFraction: CGFloat = 0.25   // of screen width
    /// Max rightward extension measured from the RIGHT EDGE of the notch
    /// (Elie's cap): clearance + trailing wing never exceed this.
    static let peekMaxTrailingFromNotch: CGFloat = 450
    static let peekMaxPillFraction: CGFloat = 0.55      // non-notch single line
    static let peekNotchClearance: CGFloat = 16         // readable content stays this far from the notch filler
    static let peekQueueLimit = 5

    // Expanded panel (Agent Island's anatomy).
    static let expandedWidth: CGFloat = 800
    static let expandedContentHeight: CGFloat = 360
    static let footerHeight: CGFloat = 30
    static let headerRowHeight: CGFloat = 22
    static let rowVerticalPadding: CGFloat = 5.5
    static let contentSidePadding: CGFloat = 18

    static let haptics = true
}

/// Geometry + state for the island. The window controller and the hosting
/// view's hitTest both read `size`/`hoverRect`, so the interactive region
/// always matches the CURRENT state's visible shape — never the oversized
/// window canvas, never a stale rect from a previous state (the controller
/// is re-synced via `onGeometryChange` on every state flip).
@Observable
@MainActor
final class IslandModel {
    enum IslandState: Equatable { case compact, peeking, expanded }

    private(set) var state: IslandState = .compact
    private(set) var notch: NotchInfo
    private(set) var currentPeek: PeekItem?

    /// Width of the hosting screen, for peek-wing caps. Set by the window
    /// controller on every reposition.
    var screenWidth: CGFloat = 2000

    /// Content-sized peek wing widths (notched layout) / pill width
    /// (non-notch), recomputed for each peek item.
    private(set) var peekLeading: CGFloat = IslandFeel.peekMinWing
    private(set) var peekTrailing: CGFloat = IslandFeel.peekMinWing
    private(set) var peekPillWidth: CGFloat = 460

    /// Written by the window controller's global mouse tracking; the view
    /// reacts to changes. This is the ONLY hover source — SwiftUI onHover
    /// on an animating frame reports stale/interpolated regions.
    var pointerInside = false

    /// Fired after every state/geometry change so the controller can
    /// immediately re-evaluate click-through against the new rect.
    @ObservationIgnored var onGeometryChange: (() -> Void)?
    /// Focus request from a peek tap.
    @ObservationIgnored var onFocusRequest: ((String) -> Void)?

    private var peekQueue: [PeekItem] = []
    private var peekTask: Task<Void, Never>?

    init(notch: NotchInfo) {
        self.notch = notch
    }

    func updateNotch(_ info: NotchInfo) {
        notch = info
        onGeometryChange?()
    }

    func setState(_ new: IslandState, animation: Animation?) {
        guard state != new else { return }
        if let animation {
            withAnimation(animation) { state = new }
        } else {
            state = new
        }
        onGeometryChange?()
    }

    /// True while a fullscreen space is frontmost on the island's screen —
    /// no notch UI at all: the window is ordered out and peeks are dropped.
    var fullscreenSuppressed = false

    /// Waiting-on-you count (done-unseen + blocked), pushed from the store —
    /// the compact state sizes itself to this content.
    private(set) var waitingCount = 0

    func setWaitingCount(_ count: Int) {
        guard count != waitingCount else { return }
        withAnimation(IslandFeel.openMorph) { waitingCount = count }
        onGeometryChange?()
    }

    // MARK: Peeks (boring.notch sneak-peek lifecycle)

    func enqueuePeek(_ item: PeekItem) {
        guard !fullscreenSuppressed else {
            IslandLog.log("peek dropped (fullscreen): \(item.agentLabel)")
            return
        }
        guard state != .expanded else {             // panel already shows everything
            IslandLog.log("peek skipped (expanded): \(item.agentLabel)")
            return
        }
        if state == .peeking {
            if peekQueue.count < IslandFeel.peekQueueLimit {
                peekQueue.append(item)
                IslandLog.log("peek queued (#\(peekQueue.count)): \(item.agentLabel)")
            }
            return
        }
        showPeek(item)
    }

    private func showPeek(_ item: PeekItem) {
        computePeekWings(for: item)
        currentPeek = item
        setState(.peeking, animation: IslandFeel.peekMorph)
        schedulePeekHide()
        let line = "island peek: agent=\(item.agentLabel) status=\(item.status.rawValue) topic=\(item.topic)"
            + String(format: " leading=%.0f trailing=%.0f pill=%.0f offset=%.0f width=%.0f",
                     peekLeading, peekTrailing, peekPillWidth, xOffset, peekSize.width)
        NSLog("%@", line)
        IslandLog.log(line)
    }

    /// Content-sized wings: measure the actual strings at their render
    /// fonts, pad, and cap at generous fractions of the screen so a long
    /// topic extends far right (asymmetric, boring.notch-style) before
    /// ever ellipsizing.
    private func computePeekWings(for item: PeekItem) {
        let icon: CGFloat = 16
        let nameW = TextMeasure.width(item.agentLabel, size: 13, weight: .semibold)
        let topicW = TextMeasure.width(item.topic, size: 13, weight: .medium)
        let wsW = TextMeasure.width(item.workspaceLabel, size: 10, weight: .medium)
        let statusW = TextMeasure.width(item.status == .blocked ? "needs input" : "finished",
                                        size: 10, weight: .semibold)
        peekLeading = min(
            max(IslandFeel.peekMinWing, 14 + icon + 7 + nameW + 12),
            screenWidth * IslandFeel.peekMaxLeadingFraction
        )
        peekTrailing = min(
            max(IslandFeel.peekMinWing, topicW + 8 + wsW + 16),
            IslandFeel.peekMaxTrailingFromNotch - IslandFeel.peekNotchClearance
        )
        peekPillWidth = min(
            14 + icon + 7 + nameW + 8 + statusW + 10 + topicW + 8 + wsW + 14,
            screenWidth * IslandFeel.peekMaxPillFraction
        )
    }

    private func schedulePeekHide() {
        peekTask?.cancel()
        peekTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(IslandFeel.peekDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.advancePeekQueue()
        }
    }

    private func advancePeekQueue() {
        guard state == .peeking else { return }
        if !peekQueue.isEmpty {
            let next = peekQueue.removeFirst()
            computePeekWings(for: next)
            withAnimation(IslandFeel.peekMorph) { currentPeek = next }
            onGeometryChange?()
            schedulePeekHide()
        } else {
            dismissPeek()
        }
    }

    /// Ends the peek session (auto-timeout, tap, or hover-expand).
    func dismissPeek(clearQueue: Bool = false) {
        peekTask?.cancel()
        peekTask = nil
        if clearQueue { peekQueue.removeAll() }
        if state == .peeking {
            setState(.compact, animation: IslandFeel.closeMorph)
        }
        currentPeek = nil
    }

    // MARK: Geometry

    /// Effective top-strip height: real notch, or boring.notch's 32pt.
    var stripHeight: CGFloat {
        notch.hasNotch ? notch.height : IslandFeel.compactHeight
    }

    /// Width of the waiting indicator content (dot + count), or a minimal
    /// calm sliver when nothing is waiting.
    private var waitingContentWidth: CGFloat {
        guard waitingCount > 0 else { return 5 }
        return 6 + 6 + TextMeasure.width("\(waitingCount)", size: 11, weight: .semibold)
    }

    /// Compact hugs content. Non-notched displays get a small CENTERED pill
    /// just wide enough for the indicator — there is no hardware to blend
    /// with, so no filler, no fixed width. Notched displays keep the
    /// notch-width filler (it masks hardware) but the wings hug content too.
    var compactSize: CGSize {
        if notch.hasNotch {
            let leading = max(28, waitingContentWidth + 22)
            let trailing: CGFloat = 26   // connection hint dot area
            return CGSize(
                width: leading + notch.width + IslandFeel.compactExtra + trailing + IslandShape.topCurl * 2,
                height: stripHeight
            )
        }
        return CGSize(
            width: max(52, waitingContentWidth + 32) + IslandShape.topCurl * 2,
            height: stripHeight
        )
    }

    /// Content-sized peek. On notched screens the middle is the black
    /// notch-width filler plus clearance on both sides so nothing readable
    /// sits near the hardware.
    var peekSize: CGSize {
        let body = notch.hasNotch
            ? peekLeading + peekNotchZone + peekTrailing
            : peekPillWidth
        return CGSize(width: body + IslandShape.topCurl * 2, height: stripHeight)
    }

    /// The dead zone over the physical notch: hardware width + clearance.
    var peekNotchZone: CGFloat {
        notch.width + IslandFeel.peekNotchClearance * 2
    }

    /// Horizontal shift keeping the notch filler aligned with the physical
    /// notch when the wings are asymmetric (right wing extends further).
    var xOffset: CGFloat {
        guard state == .peeking, notch.hasNotch else { return 0 }
        return (peekTrailing - peekLeading) / 2
    }

    /// Agent Island's PanelHeader vertical math, on the effective strip.
    var headerZoneHeight: CGFloat {
        4 + IslandFeel.headerRowHeight
            + min(14, max(0, stripHeight - IslandFeel.headerRowHeight - 4))
    }

    var expandedSize: CGSize {
        CGSize(
            width: max(compactSize.width, IslandFeel.expandedWidth + IslandShape.topCurl * 2),
            height: headerZoneHeight + IslandFeel.expandedContentHeight + IslandFeel.footerHeight
        )
    }

    var size: CGSize {
        switch state {
        case .compact: return compactSize
        case .peeking: return peekSize
        case .expanded: return expandedSize
        }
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
        // The island is an always-black surface regardless of system
        // appearance; pin dark so semantic grays and materials read right.
        .environment(\.colorScheme, .dark)
    }
}

/// The island, in Agent Island's visual language, boring.notch's dimensions
/// and motion, with agent-event sneak-peek wings.
struct IslandView: View {
    var model: IslandModel
    var store: FleetStore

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

            switch model.state {
            case .expanded:
                expandedContent
                    .opacity(contentVisible ? 1 : 0)
                    .offset(y: contentVisible ? 0 : IslandFeel.contentRiseOffset)
                    .allowsHitTesting(contentVisible)
            case .peeking:
                if let peek = model.currentPeek {
                    peekContent(peek)
                        .id(peek.id)
                        .transition(.opacity)
                }
            case .compact:
                compactContent
            }
        }
        .frame(width: model.size.width, height: model.size.height)
        .background {
            // Agent Island's frosted halo behind the open panel.
            IslandShape()
                .fill(.ultraThinMaterial)
                .padding(-9)
                .blur(radius: 8)
                .opacity(contentVisible ? 0.55 : 0)
                .allowsHitTesting(false)
        }
        .background {
            // Constant-parameter shadow (only opacity animates).
            IslandShape()
                .fill(Color.black)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(false)
        }
        .background {
            // Warning-severity static glow while any agent is blocked.
            IslandShape()
                .fill(Color.black)
                .shadow(color: IslandColor.alertAmber.opacity(0.45), radius: 10, y: 2)
                .opacity(!expanded && store.blockedCount > 0 ? 1 : 0)
                .allowsHitTesting(false)
        }
        // Asymmetric peek wings: shift the whole composite (shape + halos)
        // so the black filler stays aligned over the physical notch.
        .offset(x: model.xOffset)
        .onChange(of: model.pointerInside) { _, inside in
            handleHover(inside)
        }
    }

    // MARK: - Hover choreography
    //
    // Driven exclusively by the controller's pointer tracking against the
    // current state's shape rect (never SwiftUI onHover — its tracking area
    // follows the animating frame and reports stale enlarged regions right
    // after an expand/collapse). boring.notch's cancellable-task pattern.

    private func handleHover(_ isHovering: Bool) {
        hoverTask?.cancel()
        hoverTask = isHovering ? Task { await armExpand() } : Task { await armCollapse() }
    }

    private func armExpand() async {
        guard model.state != .expanded else { return }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.expandDelay * 1_000_000_000))
        guard !Task.isCancelled, model.pointerInside, model.state != .expanded else { return }
        if IslandFeel.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        // Hovering a peek means "show me everything": fold the peek session
        // into the full panel.
        model.dismissPeek(clearQueue: true)
        model.setState(.expanded, animation: IslandFeel.openMorph)
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.contentFadeInDelay * 1_000_000_000))
        guard model.state == .expanded else { return }
        withAnimation(IslandFeel.contentFadeIn) {
            contentVisible = true
        }
    }

    /// Short grace (boring.notch's ~100ms), then content fades out fully,
    /// THEN the shape collapses.
    private func armCollapse() async {
        guard model.state == .expanded else { return }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.collapseGrace * 1_000_000_000))
        guard !Task.isCancelled, !model.pointerInside, model.state == .expanded else { return }
        withAnimation(IslandFeel.contentFadeOut) {
            contentVisible = false
        }
        try? await Task.sleep(nanoseconds: UInt64(IslandFeel.collapseAfterFadeOut * 1_000_000_000))
        guard !Task.isCancelled, !model.pointerInside, model.state == .expanded else { return }
        model.setState(.compact, animation: IslandFeel.closeMorph)
    }

    private func collapseNow() {
        hoverTask?.cancel()
        contentVisible = false
        model.setState(.compact, animation: IslandFeel.closeMorph)
    }

    // MARK: - Compact
    //
    // boring.notch dimensions, zero motion by design (ambient, not busy).
    // Left wing: how many agents are WAITING on Elie (done-unseen +
    // blocked) — fixed blue dot + count, empty when none. Blocked is
    // folded into that number, so the right wing stays minimal: just the
    // connection hint (red when herdr is unreachable), plus the static
    // amber glow on the silhouette while anything is blocked.

    private var compactContent: some View {
        Group {
            if model.notch.hasNotch {
                // Content-hugging wings around the hardware filler.
                HStack(spacing: 0) {
                    waitingIndicator
                        .padding(.leading, 11)
                    Spacer(minLength: model.notch.width + IslandFeel.compactExtra)
                    Circle()
                        .fill(store.connected ? IslandColor.hint : IslandColor.alertRed)
                        .frame(width: 5, height: 5)
                        .padding(.trailing, 11)
                }
                .padding(.horizontal, IslandShape.topCurl)
            } else {
                // Small centered pill, sized to content — no filler.
                waitingIndicator
            }
        }
        .frame(width: model.compactSize.width, height: model.compactSize.height)
        .contentShape(Rectangle())
        .onTapGesture(perform: expandNow)
    }

    @ViewBuilder
    private var waitingIndicator: some View {
        if store.waitingCount > 0 {
            HStack(spacing: 6) {
                Circle()
                    .fill(IslandColor.sky)
                    .frame(width: 6, height: 6)
                Text("\(store.waitingCount)")
                    .font(IslandType.bodyNumber)
                    .foregroundStyle(.white)
            }
        } else {
            Circle()
                .fill(store.connected ? IslandColor.hint : IslandColor.alertRed)
                .frame(width: 5, height: 5)
        }
    }

    /// Click-to-expand from the compact wing: same panel as hover-expand,
    /// but immediate — no arm delay.
    private func expandNow() {
        guard model.state != .expanded else { return }
        hoverTask?.cancel()
        if IslandFeel.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        model.dismissPeek(clearQueue: true)
        model.setState(.expanded, animation: IslandFeel.openMorph)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(IslandFeel.contentFadeInDelay * 1_000_000_000))
            guard model.state == .expanded else { return }
            withAnimation(IslandFeel.contentFadeIn) {
                contentVisible = true
            }
        }
    }

    // MARK: - Peek (in-notch notification)
    //
    // boring.notch battery-alert anatomy: content — black notch filler —
    // content. Tells Elie WHICH agent: name on the left wing, workspace +
    // live topic on the right. Tap → focus that pane.

    /// Wings sized to content by the model; the TOPIC is the payload (full
    /// white, first), workspace is small and dim. On notched screens the
    /// middle spacer covers the hardware plus clearance so nothing readable
    /// sits near the filler.
    private func peekContent(_ peek: PeekItem) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: peek.status == .blocked ? "hand.raised.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(peek.status.islandColor)
                Text(peek.agentLabel)
                    .font(IslandType.providerTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !model.notch.hasNotch {
                    Text(peek.status == .blocked ? "needs input" : "finished")
                        .font(IslandType.micro)
                        .foregroundStyle(peek.status.islandColor)
                        .padding(.leading, 2)
                        .layoutPriority(1)
                }
            }
            .padding(.leading, 14)

            Spacer(minLength: model.notch.hasNotch ? model.peekNotchZone : 10)

            HStack(spacing: 8) {
                Text(peek.topic)
                    .font(IslandType.rowTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(peek.workspaceLabel)
                    .font(IslandType.caption)
                    .foregroundStyle(IslandColor.tertiary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .padding(.trailing, 16)
        }
        .padding(.horizontal, IslandShape.topCurl)
        .frame(width: model.peekSize.width, height: model.peekSize.height)
        .contentShape(Rectangle())
        .onTapGesture {
            model.onFocusRequest?(peek.paneId)
            model.dismissPeek(clearQueue: false)
        }
    }

    // MARK: - Expanded (Agent Island's panel anatomy, unchanged)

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
                if store.waitingCount > 0 {
                    clearPill
                }
            }
            .padding(.trailing, 16 + IslandShape.topCurl)
        }
        .frame(height: IslandFeel.headerRowHeight)
        .padding(.top, 4)
        .padding(.bottom, min(14, max(0, model.stripHeight - IslandFeel.headerRowHeight - 4)))
    }

    /// Header-row Clear control: a small filled pill — visible but quiet,
    /// Agent Island chip language at a comfortable hit target.
    private var clearPill: some View {
        Button {
            store.clearNotifications()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 9, weight: .bold))
                Text("Clear")
                    .font(IslandType.button)
            }
            .foregroundStyle(IslandColor.chipText)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.white.opacity(0.15), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
        .help("Dismiss all notifications and mark finished agents seen in herdr")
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
