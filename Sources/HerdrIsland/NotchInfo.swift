import AppKit

/// Notch geometry detection.
/// Adapted from Agent Island (github.com/tristan666666/agent-island, MIT,
/// © 2026 Eric Park), Sources/Model/NotchInfo.swift.
struct NotchInfo: Equatable {
    let width: CGFloat
    let height: CGFloat
    let hasNotch: Bool

    /// On a notched screen the silhouette must match the PHYSICAL notch, so
    /// `safeAreaInsets.top` is the height source there (the visible menu bar
    /// can run taller than the housing). In "Scaled to avoid the notch" mode
    /// `safeAreaInsets.top` is 0 and we fall through to the visible-menu-bar
    /// path. auxiliaryTopLeftArea / auxiliaryTopRightArea give the menu-bar
    /// regions on either side of the notch; the notch's own width is
    /// (screen width - left - right).
    static func detect(from screen: NSScreen?) -> NotchInfo {
        guard let screen else {
            return NotchInfo(width: 200, height: menuBarFallback(), hasNotch: false)
        }
        let safeTop = screen.safeAreaInsets.top

        if safeTop > 0 {
            let leftW = screen.auxiliaryTopLeftArea?.width ?? 0
            let rightW = screen.auxiliaryTopRightArea?.width ?? 0
            let width: CGFloat = (leftW > 0 && rightW > 0)
                ? screen.frame.width - leftW - rightW
                : 200
            return NotchInfo(width: width, height: safeTop, hasNotch: true)
        }
        return NotchInfo(width: 200, height: visibleMenuBarHeight(of: screen), hasNotch: false)
    }

    private static func visibleMenuBarHeight(of screen: NSScreen) -> CGFloat {
        let fromVisibleFrame = screen.frame.maxY - screen.visibleFrame.maxY
        if fromVisibleFrame > 0 { return fromVisibleFrame }
        if screen.safeAreaInsets.top > 0 { return screen.safeAreaInsets.top }
        return menuBarFallback()
    }

    private static func menuBarFallback() -> CGFloat {
        let t = NSStatusBar.system.thickness
        return t > 0 ? t : 24
    }
}
