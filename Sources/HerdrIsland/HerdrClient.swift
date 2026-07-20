import Foundation

/// Client for herdr's newline-delimited JSON socket API.
///
/// The server answers exactly one request per connection and then hangs up;
/// `events.subscribe` is the exception — that connection stays open and
/// streams event lines. Both shapes live here.
enum HerdrClient {

    static func socketPath() -> String {
        if let p = ProcessInfo.processInfo.environment["HERDR_SOCKET_PATH"], !p.isEmpty {
            return p
        }
        return NSHomeDirectory() + "/.config/herdr/herdr.sock"
    }

    // MARK: - Low-level socket

    static func connect() throws -> Int32 {
        let path = socketPath()
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HerdrError.socketUnavailable("socket(): errno \(errno)") }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        let copied: Bool = path.withCString { cs in
            guard strlen(cs) < capacity else { return false }
            withUnsafeMutablePointer(to: &addr.sun_path) { raw in
                let dst = UnsafeMutableRawPointer(raw).assumingMemoryBound(to: CChar.self)
                strcpy(dst, cs)
            }
            return true
        }
        guard copied else {
            close(fd)
            throw HerdrError.socketUnavailable("socket path too long: \(path)")
        }

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let e = errno
            close(fd)
            throw HerdrError.socketUnavailable("connect(\(path)): errno \(e)")
        }
        return fd
    }

    static func writeLine(_ fd: Int32, _ data: Data) throws {
        var payload = data
        payload.append(0x0A)
        try payload.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buf.count {
                let n = write(fd, buf.baseAddress!.advanced(by: offset), buf.count - offset)
                guard n > 0 else { throw HerdrError.protocolError("write failed: errno \(errno)") }
                offset += n
            }
        }
    }

    /// Reads one newline-terminated line. Returns nil on EOF before any data.
    static func readLine(_ fd: Int32, buffer: inout Data) -> Data? {
        while true {
            if let idx = buffer.firstIndex(of: 0x0A) {
                let line = buffer.prefix(upTo: idx)
                buffer.removeSubrange(...idx)
                return Data(line)
            }
            var chunk = [UInt8](repeating: 0, count: 1 << 16)
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return buffer.isEmpty ? nil : { defer { buffer.removeAll() }; return buffer }() }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    // MARK: - One-shot requests

    static func requestRaw(method: String, params: Any) throws -> Data {
        let fd = try connect()
        defer { close(fd) }
        let request: [String: Any] = ["id": "herdr-island", "method": method, "params": params]
        try writeLine(fd, try JSONSerialization.data(withJSONObject: request))
        var buffer = Data()
        guard let line = readLine(fd, buffer: &buffer) else {
            throw HerdrError.protocolError("server closed connection without responding to \(method)")
        }
        return line
    }

    static func request<T: Decodable>(_ method: String, params: Any = [String: String](), as type: T.Type) throws -> T {
        let line = try requestRaw(method: method, params: params)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Envelope<T>.self, from: line)
        if let error = envelope.error {
            throw HerdrError.api(code: error.code, message: error.message)
        }
        guard let result = envelope.result else {
            throw HerdrError.protocolError("empty result for \(method)")
        }
        return result
    }

    static func fetchSnapshot() throws -> Snapshot {
        try request("session.snapshot", as: SnapshotResult.self).snapshot
    }

    static func focusAgent(target: String) throws {
        _ = try requestRaw(method: "agent.focus", params: ["target": target])
    }

    static func focusPane(paneId: String) throws {
        _ = try requestRaw(method: "pane.focus", params: ["pane_id": paneId])
    }

    /// Flips every done-unseen agent to seen WITHOUT stealing focus.
    ///
    /// herdr has no direct mark-seen API — `seen` flips only when a tab is
    /// focused (`mark_active_tab_seen` / `switch_tab` in herdr's source) —
    /// so this cycles herdr's INTERNAL focus through one pane per tab that
    /// holds a done agent, then restores the originally focused pane.
    /// herdr never raises the terminal app on focus, so nothing OS-visible
    /// happens. Returns the number of tabs acknowledged.
    static func acknowledgeDoneAgents() throws -> Int {
        let snapshot = try fetchSnapshot()
        let original = snapshot.focusedPaneId
        var tabs = Set<String>()
        for agent in snapshot.agents
        where agent.isAgent && agent.agentStatus == .done && !tabs.contains(agent.tabId) {
            tabs.insert(agent.tabId)
            try focusPane(paneId: agent.paneId)
        }
        if !tabs.isEmpty, let original {
            try focusPane(paneId: original)
        }
        return tabs.count
    }
}

/// Long-lived `events.subscribe` connection. Emits raw event dictionaries on a
/// background queue; the owner decides what to do with them.
final class EventStream {
    let paneIds: Set<String>
    var onEvent: ((_ name: String, _ data: [String: Any]) -> Void)?
    var onClose: (() -> Void)?

    private let queue = DispatchQueue(label: "herdr-island.events")
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var stopped = false

    init(paneIds: Set<String>) {
        self.paneIds = paneIds
    }

    func start() {
        queue.async { [weak self] in self?.run() }
    }

    func stop() {
        lock.lock()
        stopped = true
        let fd = self.fd
        self.fd = -1
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func run() {
        do {
            let fd = try HerdrClient.connect()
            lock.lock()
            if stopped {
                lock.unlock()
                close(fd)
                return
            }
            self.fd = fd
            lock.unlock()

            var subscriptions: [[String: Any]] = [
                ["type": "pane.created"], ["type": "pane.closed"], ["type": "pane.exited"],
                ["type": "pane.agent_detected"], ["type": "pane.focused"],
                ["type": "tab.created"], ["type": "tab.closed"], ["type": "tab.renamed"],
                ["type": "tab.focused"],
                ["type": "workspace.created"], ["type": "workspace.closed"],
                ["type": "workspace.renamed"], ["type": "workspace.focused"],
            ]
            for paneId in paneIds.sorted() {
                subscriptions.append(["type": "pane.agent_status_changed", "pane_id": paneId])
            }
            let request: [String: Any] = [
                "id": "herdr-island-events",
                "method": "events.subscribe",
                "params": ["subscriptions": subscriptions],
            ]
            try HerdrClient.writeLine(fd, try JSONSerialization.data(withJSONObject: request))

            var buffer = Data()
            while let line = HerdrClient.readLine(fd, buffer: &buffer) {
                if isStopped { return }
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if let name = obj["event"] as? String {
                    onEvent?(name, obj["data"] as? [String: Any] ?? [:])
                }
                // The first line is the subscription_started ack; ignore anything without "event".
            }
        } catch {
            // fall through to close notification
        }
        if !isStopped { onClose?() }
    }
}
