import SwiftUI
import AppKit

// Visual identity lifted from Agent Island
// (github.com/tristan666666/agent-island, MIT, © 2026 Eric Park):
// IslandShape verbatim, the locked color tokens, the SF Rounded type scale,
// and the white-text opacity ladder. Adapted: provider tokens are remapped
// to herdr agent statuses.

/// The notch silhouette: flat top with small OUTWARD fillets at both top
/// corners — the sides flare into the screen edge the way the hardware
/// housing does — and rounded bottom corners that mirror the physical
/// notch's inner curves. All corners are quad curves: tangent-continuous at
/// both ends, so curvature ramps in instead of jumping.
///
/// The flare occupies `topCurl` points on each side of the frame, OUTSIDE
/// the visual body — IslandModel grows every state's width by `topCurl * 2`
/// so the body keeps its width, and edge-anchored content insets itself by
/// `topCurl`.
struct IslandShape: InsettableShape {
    var inset: CGFloat = 0
    var bottomRadius: CGFloat = 14

    static let topCurl: CGFloat = 6

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        let curl = min(Self.topCurl, r.width / 4, r.height / 2)
        let radius = min(bottomRadius, r.width / 2 - curl, r.height - curl)

        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX - curl, y: r.minY + curl),
            control: CGPoint(x: r.maxX - curl, y: r.minY)
        )
        p.addLine(to: CGPoint(x: r.maxX - curl, y: r.maxY - radius))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX - curl - radius, y: r.maxY),
            control: CGPoint(x: r.maxX - curl, y: r.maxY)
        )
        p.addLine(to: CGPoint(x: r.minX + curl + radius, y: r.maxY))
        p.addQuadCurve(
            to: CGPoint(x: r.minX + curl, y: r.maxY - radius),
            control: CGPoint(x: r.minX + curl, y: r.maxY)
        )
        p.addLine(to: CGPoint(x: r.minX + curl, y: r.minY + curl))
        p.addQuadCurve(
            to: CGPoint(x: r.minX, y: r.minY),
            control: CGPoint(x: r.minX + curl, y: r.minY)
        )
        p.closeSubpath()
        return p
    }

    func inset(by amount: CGFloat) -> IslandShape {
        var s = self
        s.inset += amount
        return s
    }
}

/// Agent Island's locked color tokens, remapped to herdr statuses.
enum IslandColor {
    /// #3DD68C — Agent Island's live-status teal → `working`.
    static let liveTeal = Color(red: 61/255, green: 214/255, blue: 140/255)

    /// #5AA8F0 — Agent Island's sky blue → `done` (finished, unseen).
    static let sky = Color(red: 90/255, green: 168/255, blue: 240/255)

    /// #F5A524 — Agent Island's alert amber → `blocked`.
    static let alertAmber = Color(red: 245/255, green: 165/255, blue: 36/255)

    /// #E5484D — Agent Island's alert red → disconnected.
    static let alertRed = Color(red: 229/255, green: 72/255, blue: 77/255)

    /// #CC785C — Anthropic terracotta. Claude agent accent.
    static let claude = Color(red: 204/255, green: 120/255, blue: 92/255)

    /// White-text opacity ladder (Agent Island's, combine with any tier):
    /// 1.00 primary · 0.78 chip text · 0.55 labels · 0.40 secondary
    /// captions · 0.32 tertiary · 0.18 hints · 0.06 hairlines.
    static let chipText = Color.white.opacity(0.78)
    static let label = Color.white.opacity(0.55)
    static let secondary = Color.white.opacity(0.40)
    static let tertiary = Color.white.opacity(0.32)
    static let hint = Color.white.opacity(0.18)
    static let hairline = Color.white.opacity(0.06)
}

/// Agent Island's locked type scale (subset): one voice, SF Rounded, with
/// monospacedDigit() keeping live numbers steady.
enum IslandType {
    static let providerTitle = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let rowTitle      = Font.system(size: 13, weight: .medium, design: .rounded)
    static let label         = Font.system(size: 11, weight: .medium, design: .rounded)
    static let bodyNumber    = Font.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit()
    static let button        = Font.system(size: 11, weight: .semibold, design: .rounded)
    static let micro         = Font.system(size: 10, weight: .semibold, design: .rounded)
    static let sectionLabel  = Font.system(size: 10.5, weight: .semibold, design: .rounded)
    static let caption       = Font.system(size: 10, weight: .medium, design: .rounded)
    static let chip          = Font.system(size: 9, weight: .bold, design: .rounded).monospacedDigit()
}

extension AgentStatus {
    /// Status → Agent Island token.
    var islandColor: Color {
        switch self {
        case .working: return IslandColor.liveTeal
        case .blocked: return IslandColor.alertAmber
        case .done: return IslandColor.sky
        case .idle: return IslandColor.tertiary
        case .unknown: return IslandColor.hint
        }
    }
}

/// Append-only debug log at ~/Library/Logs/HerdrIsland.log — the unified
/// log redacts dynamic NSLog content as <private>, so peek/hover events
/// would be unobservable there. Opt-in: only written when the app is
/// launched with HERDR_ISLAND_DEBUG set (log lines include pane topics,
/// and an always-on append-only file would grow without bound).
enum IslandLog {
    private static let enabled =
        ProcessInfo.processInfo.environment["HERDR_ISLAND_DEBUG"] != nil

    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HerdrIsland.log")

    static func log(_ message: String) {
        guard enabled else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

/// Text measurement for content-sized island states (peek wings). Uses the
/// same SF Rounded faces the views render with.
enum TextMeasure {
    static func width(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let font: NSFont
        if let desc = base.fontDescriptor.withDesign(.rounded),
           let rounded = NSFont(descriptor: desc, size: size) {
            font = rounded
        } else {
            font = base
        }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// Agent Island's chip: 9pt bold rounded, tracked, on a faint pill.
struct IslandChipLabel: View {
    let text: String
    var tint: Color = IslandColor.chipText

    var body: some View {
        Text(text)
            .font(IslandType.chip)
            .tracking(0.8)
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                    )
            )
    }
}
