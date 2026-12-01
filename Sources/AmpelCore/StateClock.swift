/// Remembers since when each session has shown its current light, so the
/// timer only restarts when the colour actually changes (not on every tool
/// call). The first time a session is seen, the estimate read from disk is used.
public struct StateClock: Sendable {
    private struct Entry {
        var light: Light
        var since: Int64
        /// Start of the current turn: kept through a red interruption so that
        /// yellow resumes counting from the prompt (like Vorssaint) after an
        /// answered permission prompt or question.
        var turnStart: Int64?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public mutating func update(_ snapshots: [SessionSnapshot], now: Int64) -> [SessionSnapshot] {
        var next: [String: Entry] = [:]
        let result = snapshots.map { snapshot -> SessionSnapshot in
            var snapshot = snapshot
            let estimate = min(snapshot.stateSince, now)
            let previous = entries[snapshot.id]
            var since: Int64
            if let previous {
                if previous.light == snapshot.light {
                    since = previous.since
                } else if snapshot.light == .working, previous.light == .needsInput,
                          let turnStart = previous.turnStart {
                    since = turnStart
                } else {
                    // Trust the disk estimate only if it is newer than the old state.
                    since = estimate > previous.since ? estimate : now
                }
            } else {
                since = estimate
            }

            let turnStart: Int64? = switch snapshot.light {
            case .working: previous?.light == .working || previous?.light == .needsInput
                ? (previous?.turnStart ?? since) : since
            case .needsInput: previous?.turnStart
            case .done, .idle: nil
            }
            snapshot.stateSince = since
            next[snapshot.id] = Entry(light: snapshot.light, since: since, turnStart: turnStart)
            return snapshot
        }
        entries = next
        return result
    }
}
