/// The colour of one LED. Ordered by urgency: the most urgent light wins
/// when several sessions are folded into the menu bar LED.
public enum Light: Comparable, Sendable, CaseIterable {
    /// Grey: finished and already seen, or nothing happening.
    case idle
    /// Green: finished since you last looked.
    case done
    /// Yellow: Claude is working.
    case working
    /// Red: Claude is blocked until you answer (permission, question, plan).
    case needsInput
}

/// What a single source (session file or hook event) says about a session.
public enum Signal: Equatable, Sendable {
    case working
    case needsInput
    case finished
}
