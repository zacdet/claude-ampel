import Foundation

public enum StatusResolver {
    /// Combines the live session file and the last hook event: whichever
    /// source spoke most recently wins. A finished session is green until
    /// it has been seen (`seenAt`, ms) after it finished, then grey. A turn
    /// that ended with background work still running counts as working.
    public static func light(file: SessionFile, hook: HookRecord?, seenAt: Int64,
                             now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Light {
        var newest: (signal: Signal, at: Int64)?
        if let signal = file.signal {
            newest = (signal, file.statusUpdatedAt ?? 0)
        }
        if let hook, let signal = hook.signal, hook.ts > (newest?.at ?? Int64.min) {
            newest = (signal, hook.ts)
        }
        guard let newest else { return .idle }
        switch newest.signal {
        case .working: return .working
        case .needsInput: return .needsInput
        case .finished:
            // A closing question waits for the user, even after it was looked at.
            if hook?.asks == true { return .needsInput }
            if hook?.hasPendingWork(now: now) == true { return .working }
            return newest.at > seenAt ? .done : .idle
        }
    }

    /// Best guess from disk of when the session got its current light: the
    /// session file's status change if the file explains the light, otherwise
    /// the hook event that does (permission prompt, pending background work).
    public static func stateSince(file: SessionFile, hook: HookRecord?, light: Light) -> Int64 {
        let fileExplainsLight: Bool = switch (file.signal, light) {
        case (.working?, .working), (.needsInput?, .needsInput),
             (.finished?, .done), (.finished?, .idle): true
        default: false
        }
        if fileExplainsLight, let ts = file.statusUpdatedAt { return ts }
        return hook?.ts ?? file.statusUpdatedAt ?? 0
    }
}
