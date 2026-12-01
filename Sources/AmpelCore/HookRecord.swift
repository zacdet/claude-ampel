/// The last lifecycle event of a session, written by `hooks/ampel-hook.sh`
/// to `~/.claude/ampel/state/<session_id>.json`. The hook already drops
/// subagent events and notifications that don't ask for input.
public struct HookRecord: Decodable, Equatable, Sendable {
    public var sessionId: String
    public var event: String
    public var tool: String?
    public var notificationType: String?
    /// Milliseconds since 1970.
    public var ts: Int64
    /// Background tasks Claude started that have not reported back yet
    /// (task id -> start time, ms).
    public var pending: [String: Int64]?
    /// When a `ScheduleWakeup` timer will resume the session (ms).
    public var wakeAt: Int64?
    /// The turn ended with a question to the user (closing card or final "?").
    public var asks: Bool?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case event, tool, ts
        case notificationType = "notification_type"
        case pending
        case wakeAt = "wake_at"
        case asks
    }

    /// Grace after a wakeup's due time before we stop expecting it.
    static let wakeGraceMs: Int64 = 120_000
    /// Background tasks older than this are assumed lost.
    static let pendingMaxAgeMs: Int64 = 3 * 3600 * 1000

    /// Claude ended its turn but will resume by itself (background task or timer).
    public func hasPendingWork(now: Int64) -> Bool {
        if let wakeAt, wakeAt + Self.wakeGraceMs > now { return true }
        return (pending ?? [:]).values.contains { $0 > now - Self.pendingMaxAgeMs }
    }

    /// Tools that block the session until the user responds.
    static let inputTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    /// `nil` means "this event says nothing about the main session's state".
    public var signal: Signal? {
        switch event {
        // The hook only records permission/elicitation notifications.
        case "PermissionRequest", "Notification":
            return .needsInput
        case "PreToolUse":
            return tool.map(Self.inputTools.contains) == true ? .needsInput : .working
        case "UserPromptSubmit", "PostToolUse":
            return .working
        case "Stop", "StopFailure":
            return .finished
        default:
            return nil
        }
    }
}
