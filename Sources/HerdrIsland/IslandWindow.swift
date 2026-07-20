import AppKit
import SwiftUI

/// Floating island window machinery.
/// Adapted from Agent Island (github.com/tristan666666/agent-island, MIT,
/// © 2026 Eric Park): BorderlessFloatingWindow, IslandHostingView's
/// hitTest/acceptsFirstMouse, and IslandWindowController's click-through
/// mouse tracking, screen-change repositioning, and screen-lock hiding.
final class BorderlessFloatingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that only captures mouse events when the cursor is over the
/// visible island shape; anywhere else in the (much larger, transparent)
/// window frame, hitTest returns nil so clicks pass through.
final class IslandHostingView: NSHostingView<IslandRootView> {
    private let model: IslandModel

    init(rootView: IslandRootView, model: IslandModel) {
        self.model = model
        super.init(rootView: rootView)
    }

    @MainActor required dynamic init(rootView: IslandRootView) {
        fatalError("Use init(rootView:model:)")
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let b = bounds
        let size = model.size
        let rect = NSRect(
            x: b.midX - size.width / 2 + model.xOffset,
            y: b.maxY - size.height,
            width: size.width,
            height: size.height
        )
        return rect.contains(point) ? super.hitTest(point) : nil
    }

    /// The user hovers in from another focused app and expects the first
    /// click to act, not to just focus this window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class IslandWindowController {
    let window: NSWindow
    let model: IslandModel

    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var trackingTimer: Timer?
    private var screenChangeObserver: NSObjectProtocol?
    private var lockObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var hasSeenMouseEvent = false
    private(set) var fullscreenHidden = false

    /// Full screen width (NotchDrop's pattern) so content-sized peek wings
    /// can extend far right; transparent and click-through outside the
    /// island shape, so the headroom costs nothing.
    static func windowSize(for screen: NSScreen?) -> CGSize {
        CGSize(width: screen?.frame.width ?? 1200, height: 600)
    }

    init(store: FleetStore) {
        let screen = Self.targetScreen()
        let notch = NotchInfo.detect(from: screen)
        self.model = IslandModel(notch: notch)
        self.model.screenWidth = screen?.frame.width ?? 2000

        window = BorderlessFloatingWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize(for: screen)),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isMovable = false

        let host = IslandHostingView(
            rootView: IslandRootView(model: model, store: store),
            model: model
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        // Re-evaluate click-through the moment the island's rect changes —
        // waiting for the next mouse-move would leave a stale hitbox right
        // after an expand/collapse.
        model.onGeometryChange = { [weak self] in
            self?.updateMouseEventsBasedOnCursor()
        }
        model.onFocusRequest = { [weak store] paneId in
            store?.focus(paneId: paneId)
        }
    }

    func show() {
        repositionForCurrentScreen()
        evaluateFullscreen()
        if !fullscreenHidden {
            window.orderFrontRegardless()
        }
        installMouseTracking()
        observeScreenChanges()
        observeSessionState()
        observeSpaceChanges()
    }

    func hide() {
        teardownObservers()
        window.orderOut(nil)
    }

    deinit {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let o = screenChangeObserver { NotificationCenter.default.removeObserver(o) }
        if let o = lockObserver { DistributedNotificationCenter.default().removeObserver(o) }
        if let o = unlockObserver { DistributedNotificationCenter.default().removeObserver(o) }
        trackingTimer?.invalidate()
    }

    private func teardownObservers() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m); localMouseMonitor = nil }
        if let o = screenChangeObserver { NotificationCenter.default.removeObserver(o); screenChangeObserver = nil }
        if let o = lockObserver { DistributedNotificationCenter.default().removeObserver(o); lockObserver = nil }
        if let o = unlockObserver { DistributedNotificationCenter.default().removeObserver(o); unlockObserver = nil }
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); spaceObserver = nil }
        if let o = appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); appActivationObserver = nil }
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    // MARK: - Fullscreen spaces: no notch UI at all

    private func observeSpaceChanges() {
        let center = NSWorkspace.shared.notificationCenter
        spaceObserver = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluateFullscreen() }
        }
        appActivationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluateFullscreen() }
        }
    }

    private func evaluateFullscreen() {
        let fullscreen = Self.isFullscreenSpaceActive(on: Self.targetScreen())
        guard fullscreen != fullscreenHidden else { return }
        fullscreenHidden = fullscreen
        model.fullscreenSuppressed = fullscreen
        IslandLog.log("fullscreen space: \(fullscreen ? "entered — island hidden" : "left — island shown")")
        if fullscreen {
            model.dismissPeek(clearQueue: true)
            window.orderOut(nil)
        } else {
            window.orderFrontRegardless()
            updateMouseEventsBasedOnCursor()
        }
    }

    /// Fullscreen-space detection without private APIs, two signals ANDed:
    /// the menu bar is gone from the target screen (visibleFrame reaches the
    /// top) AND some other app has a layer-0 window whose bounds exactly
    /// equal the screen frame. The second check kills the false positive
    /// from the "auto-hide menu bar" preference; the first kills the false
    /// positive from full-screen-sized standard windows on other screens.
    static func isFullscreenSpaceActive(on screen: NSScreen?) -> Bool {
        guard let screen else { return false }
        let menuBarGone = screen.visibleFrame.maxY >= screen.frame.maxY - 1
        guard menuBarGone else { return false }

        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }

        // CG coordinates are top-left-origin relative to the primary screen.
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let target = CGRect(
            x: screen.frame.minX,
            y: primaryMaxY - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
        let myPid = pid_t(ProcessInfo.processInfo.processIdentifier)
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }
            if abs(bounds.minX - target.minX) < 1,
               abs(bounds.minY - target.minY) < 1,
               abs(bounds.width - target.width) < 1,
               abs(bounds.height - target.height) < 1 {
                return true
            }
        }
        return false
    }

    /// Prefer the built-in notched screen; otherwise the main display.
    private static func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    /// Click-through for everything outside the visible shape: watch the
    /// cursor globally and flip ignoresMouseEvents. The hitTest override
    /// alone isn't enough — without this, the window still steals focus on
    /// click even when hitTest returns nil.
    private func installMouseTracking() {
        window.ignoresMouseEvents = true

        let handler: (NSEvent) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hasSeenMouseEvent = true
                self.invalidateTrackingTimerIfReady()
                self.updateMouseEventsBasedOnCursor()
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler)
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            handler(event)
            return event
        }

        // Safety net for a cursor already inside the shape at launch;
        // self-invalidates once real mouseMoved events flow.
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.updateMouseEventsBasedOnCursor() }
        }
    }

    private func invalidateTrackingTimerIfReady() {
        guard hasSeenMouseEvent, let timer = trackingTimer else { return }
        timer.invalidate()
        trackingTimer = nil
    }

    /// The single source of hover truth: tests the cursor against the
    /// CURRENT state's shape rect (with NotchDrop's small outward inset as
    /// hysteresis), flips click-through, and publishes `pointerInside` to
    /// the model — the view never uses SwiftUI onHover for expansion, so an
    /// animating frame can't report a stale enlarged region.
    func updateMouseEventsBasedOnCursor() {
        let cursor = NSEvent.mouseLocation
        let win = window.frame
        let local = NSPoint(x: cursor.x - win.minX, y: cursor.y - win.minY)

        let size = model.size
        let rect = NSRect(
            x: win.width / 2 - size.width / 2 + model.xOffset,
            y: win.height - size.height,
            width: size.width,
            height: size.height
        ).insetBy(dx: IslandFeel.hoverInset, dy: IslandFeel.hoverInset)
        let inside = rect.contains(local)
        if window.ignoresMouseEvents == inside {
            window.ignoresMouseEvents = !inside
        }
        if model.pointerInside != inside {
            model.pointerInside = inside
        }
        if inside && !window.isKeyWindow {
            window.makeKey()
        }
    }

    private func observeScreenChanges() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.repositionForCurrentScreen() }
        }
    }

    /// Hide while the screen is locked so the island doesn't ride the
    /// lock-screen slide animation.
    private func observeSessionState() {
        let dc = DistributedNotificationCenter.default()
        lockObserver = dc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.window.orderOut(nil) }
        }
        unlockObserver = dc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.window.alphaValue = 0
                self.window.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.window.animator().alphaValue = 1
                }
            }
        }
    }

    private func repositionForCurrentScreen() {
        guard let screen = Self.targetScreen() else { return }
        model.screenWidth = screen.frame.width
        model.updateNotch(NotchInfo.detect(from: screen))
        let size = Self.windowSize(for: screen)
        let frame = screen.frame
        window.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height, width: size.width, height: size.height),
            display: true
        )
    }
}
