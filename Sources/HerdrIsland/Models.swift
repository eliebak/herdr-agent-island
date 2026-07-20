import Foundation

enum AgentStatus: String, Decodable, CaseIterable {
    case blocked, done, working, idle, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentStatus(rawValue: raw) ?? .unknown
    }

    /// Order in which statuses deserve attention.
    var rank: Int {
        switch self {
        case .blocked: return 0
        case .done: return 1
        case .working: return 2
        case .idle: return 3
        case .unknown: return 4
        }
    }

    var word: String {
        switch self {
        case .blocked: return "needs input"
        case .done: return "done"
        case .working: return "working"
        case .idle: return "idle"
        case .unknown: return "—"
        }
    }
}

struct AgentInfo: Decodable, Identifiable, Hashable {
    var paneId: String
    var workspaceId: String
    var tabId: String
    var terminalId: String?
    var agent: String?
    var name: String?
    var title: String?
    var terminalTitleStripped: String?
    var agentStatus: AgentStatus
    var focused: Bool
    var cwd: String?

    var id: String { paneId }

    /// True for panes herdr recognizes as running an agent.
    var isAgent: Bool { agent != nil || name != nil }

    /// The live one-line topic shown in the list: the terminal title if the
    /// agent sets one, else the agent-reported metadata title, else name/cwd.
    var topic: String {
        if let t = terminalTitleStripped, !t.isEmpty { return t }
        if let t = title, !t.isEmpty { return t }
        if let n = name, !n.isEmpty { return n }
        if let c = cwd { return (c as NSString).lastPathComponent }
        return paneId
    }

    var agentLabel: String { agent ?? "agent" }
}

struct TabInfo: Decodable, Hashable {
    var tabId: String
    var workspaceId: String
    var label: String?
    var number: Int
    var focused: Bool
}

struct WorkspaceInfo: Decodable, Identifiable, Hashable {
    var workspaceId: String
    var label: String?
    var number: Int
    var focused: Bool
    var activeTabId: String?

    var id: String { workspaceId }
    var displayLabel: String { (label?.isEmpty == false ? label! : "workspace \(number)") }
}

struct Snapshot: Decodable {
    var agents: [AgentInfo]
    var tabs: [TabInfo]
    var workspaces: [WorkspaceInfo]
    var focusedPaneId: String?
}

struct SnapshotResult: Decodable {
    var snapshot: Snapshot
}

struct APIErrorPayload: Decodable {
    var code: String
    var message: String
}

struct Envelope<T: Decodable>: Decodable {
    var id: String?
    var result: T?
    var error: APIErrorPayload?
}

/// One entry in the compact island's rotating working-agents ticker.
struct TickerItem: Equatable {
    let paneId: String
    let text: String
}

/// One in-notch notification: an agent finished or blocked. Displayed as a
/// Dynamic-Island-style side-wing peek (boring.notch sneak-peek pattern).
struct PeekItem: Equatable, Identifiable {
    let id = UUID()
    let paneId: String
    let agentLabel: String
    let workspaceLabel: String
    let topic: String
    let status: AgentStatus
}

enum HerdrError: Error, CustomStringConvertible {
    case socketUnavailable(String)
    case protocolError(String)
    case api(code: String, message: String)

    var description: String {
        switch self {
        case .socketUnavailable(let m): return "herdr socket unavailable: \(m)"
        case .protocolError(let m): return "protocol error: \(m)"
        case .api(let code, let message): return "herdr error \(code): \(message)"
        }
    }
}
