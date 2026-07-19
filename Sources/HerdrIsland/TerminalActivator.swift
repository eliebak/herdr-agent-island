import AppKit

/// Brings the terminal app hosting the herdr client frontmost.
///
/// `herdr agent focus` only switches panes inside the herdr TUI — it never
/// raises the terminal window — so the app has to activate the terminal
/// itself, then let herdr select the pane.
final class TerminalActivator {
    private(set) var terminalAppURL: URL?

    /// Well-known terminals, used as a fallback when process-tree detection fails.
    private static let knownBundleIds = [
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "com.googlecode.iterm2",
        "com.github.wez.wezterm",
        "org.alacritty",
        "com.apple.Terminal",
    ]

    func detect() {
        if let override = UserDefaults.standard.string(forKey: "TerminalApp"), !override.isEmpty {
            terminalAppURL = Self.resolveOverride(override)
            if terminalAppURL != nil { return }
        }
        terminalAppURL = Self.terminalHostingHerdrClient() ?? Self.firstRunningKnownTerminal()
    }

    var terminalName: String {
        terminalAppURL.map { $0.deletingPathExtension().lastPathComponent } ?? "terminal"
    }

    var isTerminalFrontmost: Bool {
        guard let url = terminalAppURL,
              let front = NSWorkspace.shared.frontmostApplication?.bundleURL else { return false }
        return front == url
    }

    func activateTerminal() {
        guard let url = terminalAppURL else { return }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url }) {
            running.activate()
        } else {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - Detection

    private static func resolveOverride(_ value: String) -> URL? {
        if value.contains("/") {
            let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            let candidate = URL(fileURLWithPath: "\(dir)/\(value).app")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Finds a running `herdr` client process and walks its parent chain until
    /// it hits a process living inside an .app bundle.
    private static func terminalHostingHerdrClient() -> URL? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        var parentOf: [Int: Int] = [:]
        var commandOf: [Int: String] = [:]
        var herdrClients: [Int] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = Int(parts[0]), let ppid = Int(parts[1]) else { continue }
            let command = String(parts[2])
            parentOf[pid] = ppid
            commandOf[pid] = command
            // The interactive client is a bare `herdr` invocation (no subcommand args).
            let executable = command.split(separator: " ").first.map(String.init) ?? command
            if (executable == "herdr" || executable.hasSuffix("/herdr")), executable == command {
                herdrClients.append(pid)
            }
        }
        for client in herdrClients {
            var pid = client
            for _ in 0..<12 {
                guard let parent = parentOf[pid], parent > 1 else { break }
                if let command = commandOf[parent],
                   let range = command.range(of: ".app/Contents/MacOS/") {
                    let appPath = String(command[command.startIndex..<range.lowerBound]) + ".app"
                    return URL(fileURLWithPath: appPath)
                }
                pid = parent
            }
        }
        return nil
    }

    private static func firstRunningKnownTerminal() -> URL? {
        for bundleId in knownBundleIds {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                return app.bundleURL
            }
        }
        return nil
    }
}
