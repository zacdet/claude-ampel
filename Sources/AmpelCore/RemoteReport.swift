import Foundation

/// Session state collected from an SSH host in a single round trip.
///
/// The remote side runs `RemoteReport.command`: a plain POSIX shell one-liner
/// (no jq needed) that prints one record per line:
///
///     T <remote epoch seconds>
///     S <pid> <elapsed seconds of pid, or -1> <session file JSON>   (live PIDs only)
///     H <hook state JSON>
public struct RemoteReport: Equatable, Sendable {
    public var files: [SessionFile]
    public var hooks: [String: HookRecord]

    public init(files: [SessionFile] = [], hooks: [String: HookRecord] = [:]) {
        self.files = files
        self.hooks = hooks
    }

    public static let command = [
        #"printf 'T %s\n' "$(date +%s)";"#,
        #"for f in "$HOME"/.claude/sessions/*.json; do [ -f "$f" ] || continue;"#,
        #"p=$(basename "$f" .json); case "$p" in ''|*[!0-9]*) continue;; esac;"#,
        #"kill -0 "$p" 2>/dev/null || continue;"#,
        #"e=$(ps -o etimes= -p "$p" 2>/dev/null | tr -d ' ');"#,
        // Re-read once if the file is caught mid-rewrite.
        #"c=$(cat "$f"); case "$c" in *'}') ;; *) sleep 0.2; c=$(cat "$f");; esac;"#,
        #"printf 'S %s %s ' "$p" "${e:--1}"; printf '%s' "$c" | tr -d '\n'; echo; done;"#,
        // Hook state of sessions that died without SessionEnd.
        #"find "$HOME"/.claude/ampel/state -name '*.json' -mtime +1 -delete 2>/dev/null;"#,
        #"for f in "$HOME"/.claude/ampel/state/*.json; do [ -f "$f" ] || continue;"#,
        #"printf 'H '; tr -d '\n' < "$f"; echo; done"#,
    ].joined(separator: " ")

    /// - Parameter localNowMs: this Mac's clock when the output arrived. If the
    ///   host's clock differs by more than a few seconds, remote timestamps are
    ///   shifted onto the Mac's clock so "seen" comparisons stay correct.
    public static func parse(_ output: String, localNowMs: Int64? = nil) -> RemoteReport {
        let decoder = JSONDecoder()
        var now: Int64?
        var report = RemoteReport()

        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
            switch parts.first {
            case "T":
                if parts.count > 1 { now = Int64(parts[1]) }
            case "S" where parts.count == 4:
                guard let elapsed = Int64(parts[2]),
                      let file = try? decoder.decode(SessionFile.self, from: Data(parts[3].utf8))
                else { continue }
                if pidWasReused(file: file, elapsedSeconds: elapsed, remoteNow: now) { continue }
                report.files.append(file)
            case "H" where parts.count > 1:
                let json = line.dropFirst(2)
                if let hook = try? decoder.decode(HookRecord.self, from: Data(json.utf8)) {
                    report.hooks[hook.sessionId] = hook
                }
            default:
                continue
            }
        }
        if let localNowMs, let now {
            let offset = localNowMs - now * 1000
            if abs(offset) > 3_000 { report.shift(by: offset) }
        }
        return report
    }

    mutating func shift(by offset: Int64) {
        for i in files.indices {
            files[i].statusUpdatedAt = files[i].statusUpdatedAt.map { $0 + offset }
            files[i].startedAt = files[i].startedAt.map { $0 + offset }
        }
        hooks = hooks.mapValues { hook in
            var hook = hook
            hook.ts += offset
            hook.wakeAt = hook.wakeAt.map { $0 + offset }
            hook.pending = hook.pending?.mapValues { $0 + offset }
            return hook
        }
    }

    /// Same rule as locally: the process must not have started after the
    /// session file was created. `ps` only has second resolution, hence the margin.
    static func pidWasReused(file: SessionFile, elapsedSeconds: Int64, remoteNow: Int64?) -> Bool {
        guard elapsedSeconds >= 0, let remoteNow, let startedAt = file.startedAt else { return false }
        let processStartMs = (remoteNow - elapsedSeconds) * 1000
        return processStartMs > startedAt + 6_000
    }

    /// `[user@]host` (or an alias from ~/.ssh/config). Rejects anything that
    /// ssh could interpret as an option or the shell as syntax.
    public static func isValidHost(_ host: String) -> Bool {
        host.wholeMatch(of: #/[A-Za-z0-9@._][A-Za-z0-9@._-]*/#) != nil
    }
}
