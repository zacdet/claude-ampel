import Foundation

public enum Origin: Equatable, Sendable {
    case app
    case terminal
}

public struct SessionSnapshot: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var origin: Origin
    /// SSH host the session runs on; `nil` for this Mac.
    public var host: String?
    public var light: Light
    /// PID of the `claude` process (on `host` for SSH sessions).
    public var pid: Int32
    /// `local_<uuid>` id of the Claude app session, if the app started it.
    public var hostSessionId: String?
    /// Folder the session was started in.
    public var cwd: String?
    /// Milliseconds since 1970 since when the session has had its current light.
    public var stateSince: Int64 = 0
    /// `hostSessionId` of the Claude app session this one was started from.
    public var parentHostSessionId: String? = nil
    /// Nesting level below a parent shown in the same list; set by `sorted`.
    public var depth = 0
}

/// Reads the live state of all local Claude Code sessions from disk.
public struct SessionScanner: Sendable {
    public var sessionsDir: URL
    public var stateDir: URL
    /// `~/Library/Application Support/Claude/claude-code-sessions` (titles, archive flag).
    public var desktopSessionsDir: URL?
    /// Whether the process that wrote this session file is still running.
    public var isAlive: @Sendable (SessionFile) -> Bool
    private let desktopCache = DesktopMetadataCache()

    public init(sessionsDir: URL, stateDir: URL, desktopSessionsDir: URL?,
                isAlive: @escaping @Sendable (SessionFile) -> Bool = SessionScanner.processIsAlive) {
        self.sessionsDir = sessionsDir
        self.stateDir = stateDir
        self.desktopSessionsDir = desktopSessionsDir
        self.isAlive = isAlive
    }

    public static var standard: SessionScanner {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return SessionScanner(
            sessionsDir: home.appendingPathComponent(".claude/sessions"),
            stateDir: home.appendingPathComponent(".claude/ampel/state"),
            desktopSessionsDir: home.appendingPathComponent(
                "Library/Application Support/Claude/claude-code-sessions"))
    }

    /// The PID must exist *and* must not have started after the session file
    /// was created; otherwise a crashed session's PID was reused by another process.
    @Sendable public static func processIsAlive(_ file: SessionFile) -> Bool {
        guard kill(file.pid, 0) == 0 || errno == EPERM else { return false }
        guard let startedAt = file.startedAt, let processStart = processStartMs(file.pid) else {
            return true
        }
        return processStart <= startedAt + 5_000
    }

    static func processStartMs(_ pid: Int32) -> Int64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Int64(start.tv_sec) * 1000 + Int64(start.tv_usec) / 1000
    }

    /// Newest modification time of the files directly in `path` (ms), or nil.
    static func lastWriteMs(in path: String) -> Int64? {
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let newest = urls.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
        return newest.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    /// Local sessions on this Mac.
    /// - Parameter seenAt: when the user last looked at a session (ms).
    /// - Returns: live sessions, most urgent first, then most recent first.
    public func scan(seenAt: (String) -> Int64) -> [SessionSnapshot] {
        let decoder = JSONDecoder()
        let files = jsonFiles(in: sessionsDir)
            .compactMap { try? decoder.decode(SessionFile.self, from: Data(contentsOf: $0)) }
            .filter { isAlive($0) }
        var hooks: [String: HookRecord] = [:]
        for file in files {
            let url = stateDir.appendingPathComponent("\(file.sessionId).json")
            hooks[file.sessionId] = (try? decoder.decode(HookRecord.self, from: Data(contentsOf: url)))?
                .withActivity(lastWrite: Self.lastWriteMs)
        }
        return snapshots(files: files, hooks: hooks, host: nil, seenAt: seenAt)
    }

    /// Turns already-loaded live session files (local or from an SSH host)
    /// into snapshots, using the Claude app metadata on this Mac for titles
    /// and to hide archived sessions.
    public func snapshots(files: [SessionFile], hooks: [String: HookRecord], host: String?,
                          seenAt: (String) -> Int64) -> [SessionSnapshot] {
        var seenIds = Set<String>()
        return files.compactMap { file in
            guard seenIds.insert(file.sessionId).inserted else { return nil }

            let desktop = file.hostSessionId.flatMap(desktopSession)
            if desktop?.isArchived == true { return nil }

            let hook = hooks[file.sessionId]
            let light = StatusResolver.light(file: file, hook: hook, seenAt: seenAt(file.sessionId))
            return SessionSnapshot(
                id: file.sessionId,
                title: title(file: file, desktopTitle: desktop?.title),
                origin: file.entrypoint == "claude-desktop" ? .app : .terminal,
                host: host,
                light: light,
                pid: file.pid,
                hostSessionId: file.hostSessionId,
                cwd: file.cwd,
                stateSince: StatusResolver.stateSince(file: file, hook: hook, light: light),
                parentHostSessionId: desktop?.spawnedFrom?.sessionId)
        }
    }

    /// Most urgent first, then newest state first. Keyed on `stateSince`, not
    /// on the last hook event, so rows don't swap on every tool call.
    /// A session started from another listed session follows it one level
    /// deeper; each group sorts by its most urgent member.
    public static func sorted(_ snapshots: [SessionSnapshot]) -> [SessionSnapshot] {
        let byHost = Dictionary(snapshots.compactMap { s in s.hostSessionId.map { ($0, s) } },
                                uniquingKeysWith: { a, _ in a })
        let children = Dictionary(grouping: snapshots.filter { $0.parentHostSessionId.map { byHost[$0] != nil } == true },
                                  by: { $0.parentHostSessionId! })
        func members(_ s: SessionSnapshot, _ seen: Set<String>) -> [SessionSnapshot] {
            guard let host = s.hostSessionId, !seen.contains(host) else { return [s] }
            return [s] + (children[host] ?? []).flatMap { members($0, seen.union([host])) }
        }
        func key(_ s: SessionSnapshot) -> (Light, Int64, String) {
            let top = members(s, []).max { ($0.light, $0.stateSince) < ($1.light, $1.stateSince) } ?? s
            return (top.light, top.stateSince, s.id)
        }
        func byUrgency(_ list: [SessionSnapshot]) -> [SessionSnapshot] {
            list.map { ($0, key($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
        }

        var result: [SessionSnapshot] = []
        var placed = Set<String>()
        func place(_ s: SessionSnapshot, depth: Int) {
            guard placed.insert(s.id).inserted else { return }
            var s = s
            s.depth = depth
            result.append(s)
            for child in byUrgency(children[s.hostSessionId ?? ""] ?? []) { place(child, depth: depth + 1) }
        }
        let roots = snapshots.filter { $0.parentHostSessionId.map { byHost[$0] == nil } ?? true }
        for s in byUrgency(roots) { place(s, depth: 0) }
        for s in byUrgency(snapshots) { place(s, depth: 0) }   // cycles
        return result
    }

    /// The sessions the floating panel shows: those that are not idle, plus
    /// the chats they were started from, so a child keeps its place below
    /// its parent after the parent is marked as seen.
    public static func active(_ snapshots: [SessionSnapshot]) -> [SessionSnapshot] {
        let parentOf = Dictionary(snapshots.compactMap { s in s.hostSessionId.map { ($0, s.parentHostSessionId) } },
                                  uniquingKeysWith: { a, _ in a })
        var keep = Set<String>()
        for s in snapshots where s.light != .idle {
            var host = s.parentHostSessionId
            while let h = host, parentOf[h] != nil, keep.insert(h).inserted { host = parentOf[h] ?? nil }
        }
        return snapshots.filter { $0.light != .idle || $0.hostSessionId.map(keep.contains) == true }
    }

    /// Ids to mark as seen when the user clicks `session`: the session, plus
    /// every chat started from it (at any depth) if none of them is still
    /// working or waiting for input.
    public static func seenTogether(_ session: SessionSnapshot, in snapshots: [SessionSnapshot]) -> [String] {
        var family: [SessionSnapshot] = []
        var hosts = Set(session.hostSessionId.map { [$0] } ?? [])
        var grew = true
        while grew {
            grew = false
            for s in snapshots where s.id != session.id && !family.contains(where: { $0.id == s.id }) {
                if let parent = s.parentHostSessionId, hosts.contains(parent) {
                    family.append(s)
                    if let host = s.hostSessionId { hosts.insert(host) }
                    grew = true
                }
            }
        }
        let quiet = ([session] + family).allSatisfy { $0.light <= .done }
        return [session.id] + (quiet ? family.map(\.id) : [])
    }

    /// Removes hook state of sessions that are gone (e.g. crashed without
    /// SessionEnd) once it is older than `maxAge` seconds.
    public func pruneHookState(keeping liveIds: Set<String>, maxAge: TimeInterval = 86_400) {
        let cutoff = Date().addingTimeInterval(-maxAge)
        for url in jsonFiles(in: stateDir) {
            let id = url.deletingPathExtension().lastPathComponent
            guard !liveIds.contains(id),
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                      .contentModificationDate,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Helpers

    private func jsonFiles(in dir: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        // `<pid>.<hash>.key` files sit next to the session files; never touch them.
        return urls.filter { $0.pathExtension == "json" }
    }

    private func title(file: SessionFile, desktopTitle: String?) -> String {
        for candidate in [desktopTitle, file.name] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespaces).isEmpty {
                return candidate
            }
        }
        if let cwd = file.cwd, !cwd.isEmpty {
            return URL(fileURLWithPath: cwd).lastPathComponent
        }
        return "Session \(file.sessionId.prefix(8))"
    }

    /// Claude app metadata lives at `<account>/<org>/<hostSessionId>.json`.
    private func desktopSession(_ hostSessionId: String) -> DesktopMetadataCache.Entry? {
        guard let root = desktopSessionsDir,
              !hostSessionId.contains("/"), !hostSessionId.contains("..") else { return nil }
        return desktopCache.lookup(hostSessionId, root: root)
    }
}

/// Caches where each Claude app session file lives and its decoded content,
/// re-decoding only when the file's modification date changes. Missing ids
/// are re-searched at most every 30 s.
final class DesktopMetadataCache: @unchecked Sendable {
    struct Entry: Decodable {
        struct Origin: Decodable { var sessionId: String? }
        var title: String?
        var isArchived: Bool?
        var spawnedFrom: Origin?
    }

    private struct Cached {
        var url: URL
        var modified: Date?
        var entry: Entry?
    }

    private let lock = NSLock()
    private var found: [String: Cached] = [:]
    private var missingSince: [String: Date] = [:]

    func lookup(_ id: String, root: URL) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default

        if var cached = found[id] {
            // Not `URL.resourceValues`: it caches per URL instance and would
            // never see the app rewrite the file (e.g. when a chat is renamed).
            let modified = (try? fm.attributesOfItem(atPath: cached.url.path))?[.modificationDate] as? Date
            guard let modified else {   // file moved or deleted (e.g. renamed to deleted_*)
                found[id] = nil
                return nil
            }
            if modified != cached.modified {
                cached.modified = modified
                cached.entry = (try? Data(contentsOf: cached.url))
                    .flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
                found[id] = cached
            }
            return cached.entry
        }

        if let since = missingSince[id], Date().timeIntervalSince(since) < 30 { return nil }
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let url = org.appendingPathComponent("\(id).json")
                guard fm.fileExists(atPath: url.path) else { continue }
                found[id] = Cached(url: url, modified: nil, entry: nil)
                missingSince[id] = nil
                lock.unlock()
                defer { lock.lock() }
                return lookup(id, root: root)
            }
        }
        missingSince[id] = Date()
        return nil
    }
}
