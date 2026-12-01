import Foundation

/// Where clicking a session takes the user.
public enum JumpTarget: Equatable, Sendable {
    /// Open the session in the Claude app (works for local and SSH app sessions).
    case claudeApp(URL)
    /// Bring the app that hosts this local process (Terminal, iTerm2, …) to the front.
    case localProcess(Int32)
    /// Nothing to jump to (terminal session on an SSH host).
    case none

    /// Same shape the Claude app itself accepts for `claude://code/continue`.
    static func isAppSessionId(_ id: String) -> Bool {
        let body = id.dropFirst("local_".count)
        return id.hasPrefix("local_") && (1...64).contains(body.count)
            && body.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }
    }

    public static func `for`(_ session: SessionSnapshot) -> JumpTarget {
        if let url = appURL(session) { return .claudeApp(url) }
        return session.host == nil ? .localProcess(session.pid) : .none
    }

    /// For a terminal session, also looks for the Claude app chat the terminal
    /// belongs to: first the chat that launched it, then (for terminals opened
    /// in the Claude app's own terminal pane) the most recently active chat in
    /// the same folder on this Mac.
    public static func `for`(_ session: SessionSnapshot, among sessions: [SessionSnapshot],
                             context: TerminalContext) -> JumpTarget {
        if let url = appURL(session) { return .claudeApp(url) }
        guard session.host == nil else { return .none }

        let appSessions = sessions.filter { $0.host == nil && appURL($0) != nil }
        if let launcher = appSessions.first(where: { context.launchedBy.contains($0.id) }),
           let url = appURL(launcher) {
            return .claudeApp(url)
        }
        if context.inClaudeApp, let cwd = session.cwd,
           let sameFolder = appSessions.filter({ $0.cwd == cwd }).max(by: { $0.stateSince < $1.stateSince }),
           let url = appURL(sameFolder) {
            return .claudeApp(url)
        }
        return .localProcess(session.pid)
    }

    private static func appURL(_ session: SessionSnapshot) -> URL? {
        guard let id = session.hostSessionId, isAppSessionId(id) else { return nil }
        return URL(string: "claude://code/continue?session=\(id)&source=ampel")
    }
}

/// What a local terminal session's environment says about where it runs.
public struct TerminalContext: Equatable, Sendable {
    /// CLI session ids of the Claude app chats that opened this terminal.
    public var launchedBy: [String]
    /// Running in the Claude app's terminal pane (`TERM_PROGRAM=claude-desktop`).
    public var inClaudeApp: Bool

    public init(launchedBy: [String], inClaudeApp: Bool) {
        self.launchedBy = launchedBy
        self.inClaudeApp = inClaudeApp
    }

    public init(environment env: [String: String]) {
        launchedBy = (env["CLAUDE_CODE_LAUNCHED_BY_SESSION_IDS"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        inClaudeApp = env["TERM_PROGRAM"] == "claude-desktop"
    }
}

/// Parent-process lookups on this Mac.
public enum ProcessTree {
    /// `pid`, its parent, grandparent, … up to launchd (1). Empty if `pid` does not exist.
    public static func ancestors(of pid: Int32) -> [Int32] {
        var chain: [Int32] = []
        var current = pid
        while current > 0, chain.count < 64, let info = info(current) {
            chain.append(current)
            if current == 1 { break }
            current = info.kp_eproc.e_ppid
        }
        return chain
    }

    /// Controlling terminal of `pid`, e.g. "/dev/ttys003".
    public static func ttyPath(of pid: Int32) -> String? {
        guard let info = info(pid) else { return nil }
        let device = info.kp_eproc.e_tdev
        guard device != UInt32.max, device != 0, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// Environment variables of a process owned by the current user.
    public static func environment(of pid: Int32) -> [String: String] {
        var argMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mib, 2, &argMax, &size, nil, 0) == 0, argMax > 0 else { return [:] }

        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        var length = buffer.count
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > MemoryLayout<Int32>.size else {
            return [:]
        }

        // Layout: argc, exec path, padding NULs, argv[0..<argc], then the environment.
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        func skipString() { while index < length, buffer[index] != 0 { index += 1 } }
        func skipNULs() { while index < length, buffer[index] == 0 { index += 1 } }
        skipString(); skipNULs()                       // exec path
        for _ in 0..<argc { skipString(); index += 1 }  // arguments (an argument may be empty)

        var env: [String: String] = [:]
        while index < length, buffer[index] != 0 {
            let start = index
            skipString()
            let entry = String(decoding: buffer[start..<index], as: UTF8.self)
            if let eq = entry.firstIndex(of: "=") {
                env[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
            }
            index += 1
        }
        return env
    }

    private static func info(_ pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }
}
