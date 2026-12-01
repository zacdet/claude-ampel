/// `~/.claude/sessions/<pid>.json`, written live by every running `claude`
/// process (terminal and Claude app alike). Undocumented format: decode
/// leniently and only rely on the few fields below.
public struct SessionFile: Decodable, Equatable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var name: String?
    /// "cli" for terminal sessions, "claude-desktop" for the Claude app.
    public var entrypoint: String?
    /// Seen: "busy", "idle", "waiting", "shell" (idle, background shell running);
    /// the binary also knows "blocked".
    public var status: String?
    /// Milliseconds since 1970.
    public var statusUpdatedAt: Int64?
    /// `local_<uuid>` of the Claude app session, if launched by the app.
    public var hostSessionId: String?
    /// Milliseconds since 1970 when the process started.
    public var startedAt: Int64?

    /// An idle status written this soon after start means no turn has run yet.
    static let startupGraceMs: Int64 = 5_000

    private var neverWorked: Bool {
        guard let startedAt, let statusUpdatedAt else { return false }
        return statusUpdatedAt <= startedAt + Self.startupGraceMs
    }

    public var signal: Signal? {
        switch status {
        case "busy", "shell": .working
        case "waiting", "blocked": .needsInput
        case "idle": neverWorked ? nil : .finished
        default: nil
        }
    }
}
