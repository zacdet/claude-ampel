import Foundation
import Testing
@testable import AmpelCore

/// Builds a throwaway directory layout that mirrors ~/.claude and the
/// Claude app's support folder.
private final class Fixture {
    let root: URL
    var sessions: URL { root.appendingPathComponent("sessions") }
    var state: URL { root.appendingPathComponent("state") }
    var desktop: URL { root.appendingPathComponent("desktop") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampel-tests-\(UUID().uuidString)")
        for dir in [sessions, state, desktop] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ json: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try json.write(to: url, atomically: true, encoding: .utf8)
    }

    func session(pid: Int32, id: String, status: String, at ts: Int64 = 1_000, name: String? = nil,
                 cwd: String = "/Users/me/code/project", entrypoint: String = "cli",
                 host: String? = nil) throws {
        var fields = [
            "\"pid\": \(pid)", "\"sessionId\": \"\(id)\"", "\"cwd\": \"\(cwd)\"",
            "\"entrypoint\": \"\(entrypoint)\"", "\"status\": \"\(status)\"",
            "\"statusUpdatedAt\": \(ts)", "\"kind\": \"interactive\"",
        ]
        if let name { fields.append("\"name\": \"\(name)\"") }
        if let host { fields.append("\"hostSessionId\": \"\(host)\"") }
        try write("{\(fields.joined(separator: ", "))}", to: sessions.appendingPathComponent("\(pid).json"))
    }

    func hook(id: String, event: String, at ts: Int64, tool: String? = nil) throws {
        let toolJSON = tool.map { "\"\($0)\"" } ?? "null"
        try write("""
            {"session_id": "\(id)", "event": "\(event)", "tool": \(toolJSON),
             "notification_type": null, "subagent": false, "ts": \(ts)}
            """, to: state.appendingPathComponent("\(id).json"))
    }

    func desktopSession(_ host: String, title: String, archived: Bool) throws {
        try write("{\"title\": \"\(title)\", \"isArchived\": \(archived)}",
                  to: desktop.appendingPathComponent("acct/org/\(host).json"))
    }

    func scanner(alive: Set<Int32>) -> SessionScanner {
        SessionScanner(sessionsDir: sessions, stateDir: state, desktopSessionsDir: desktop,
                       isAlive: { alive.contains($0.pid) })
    }
}

@Suite("Session scanner")
struct SessionScannerTests {
    @Test func listsLiveSessionsWithLightAndOrigin() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", name: "Refactor auth")
        try fx.session(pid: 2, id: "b", status: "waiting", name: "Ampel", entrypoint: "claude-desktop")

        let snapshots = SessionScanner.sorted(fx.scanner(alive: [1, 2]).scan(seenAt: { _ in 0 }))

        #expect(snapshots.map(\.id) == ["b", "a"])   // most urgent first
        #expect(snapshots[0].light == .needsInput)
        #expect(snapshots[0].origin == .app)
        #expect(snapshots[1].light == .working)
        #expect(snapshots[1].origin == .terminal)
        #expect(snapshots[1].title == "Refactor auth")
    }

    @Test func longWorkflowThatStillWritesKeepsTheSessionWorking() throws {
        let fx = try Fixture()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let fourHoursAgo = now - 4 * 3600 * 1000
        let run = fx.root.appendingPathComponent("runs/wf_1")
        try fx.write("{}", to: run.appendingPathComponent("agent-1.jsonl"))
        try fx.session(pid: 1, id: "a", status: "idle", at: fourHoursAgo)
        try fx.write("""
            {"session_id": "a", "event": "Stop", "ts": \(now - 60_000),
             "pending": {"w1": \(fourHoursAgo), "w2": \(fourHoursAgo)},
             "dirs": {"w1": "\(run.path)", "w2": "\(fx.root.path)/runs/gone"}}
            """, to: fx.state.appendingPathComponent("a.json"))

        let snapshot = try #require(fx.scanner(alive: [1]).scan(seenAt: { _ in 0 }).first)
        #expect(snapshot.light == .working)
    }

    @Test func skipsDeadProcesses() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy")
        try fx.session(pid: 2, id: "b", status: "busy")
        #expect(fx.scanner(alive: [2]).scan(seenAt: { _ in 0 }).map(\.id) == ["b"])
    }

    @Test func ignoresKeyFilesAndGarbage() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy")
        try fx.write("secret", to: fx.sessions.appendingPathComponent("1.abcdef.key"))
        try fx.write("{not json", to: fx.sessions.appendingPathComponent("3.json"))
        #expect(fx.scanner(alive: [1, 3]).scan(seenAt: { _ in 0 }).map(\.id) == ["a"])
    }

    @Test func hookStateOverridesOlderFileStatus() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", at: 1_000)
        try fx.hook(id: "a", event: "PermissionRequest", at: 2_000, tool: "Bash")
        #expect(fx.scanner(alive: [1]).scan(seenAt: { _ in 0 }).first?.light == .needsInput)
    }

    @Test func seenTimestampTurnsGreenIntoGrey() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "idle", at: 1_000)
        try fx.session(pid: 2, id: "b", status: "idle", at: 1_000)
        let lights = fx.scanner(alive: [1, 2]).scan(seenAt: { $0 == "a" ? 5_000 : 0 })
        #expect(lights.first { $0.id == "a" }?.light == .idle)
        #expect(lights.first { $0.id == "b" }?.light == .done)
    }

    @Test func titleFallsBackToFolderName() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", name: nil, cwd: "/Users/me/code/claude-ampel")
        #expect(fx.scanner(alive: [1]).scan(seenAt: { _ in 0 }).first?.title == "claude-ampel")
    }

    @Test func appSessionsUseAppTitleAndHideArchived() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", name: nil, entrypoint: "claude-desktop", host: "local_1")
        try fx.session(pid: 2, id: "b", status: "busy", name: "x", entrypoint: "claude-desktop", host: "local_2")
        try fx.desktopSession("local_1", title: "Sidebar title", archived: false)
        try fx.desktopSession("local_2", title: "Old", archived: true)

        let snapshots = fx.scanner(alive: [1, 2]).scan(seenAt: { _ in 0 })
        #expect(snapshots.map(\.id) == ["a"])
        #expect(snapshots.first?.title == "Sidebar title")
    }

    @Test func renamedAppSessionShowsTheNewTitle() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", entrypoint: "claude-desktop", host: "local_1")
        try fx.desktopSession("local_1", title: "Before", archived: false)
        let scanner = fx.scanner(alive: [1])
        #expect(scanner.scan(seenAt: { _ in 0 }).first?.title == "Before")

        try fx.desktopSession("local_1", title: "After", archived: false)
        let file = fx.desktop.appendingPathComponent("acct/org/local_1.json")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: file.path)
        #expect(scanner.scan(seenAt: { _ in 0 }).first?.title == "After")
    }

    @Test func appSessionKnowsTheSessionItWasStartedFrom() throws {
        let fx = try Fixture()
        try fx.session(pid: 1, id: "a", status: "busy", entrypoint: "claude-desktop", host: "local_2")
        try fx.write("{\"title\": \"Side task\", \"spawnedFrom\": {\"sessionId\": \"local_1\"}}",
                     to: fx.desktop.appendingPathComponent("acct/org/local_2.json"))
        #expect(fx.scanner(alive: [1]).scan(seenAt: { _ in 0 }).first?.parentHostSessionId == "local_1")
    }

    @Test func reusedPidIsNotAlive() {
        let me = getpid()
        guard let myStart = SessionScanner.processStartMs(me) else {
            Issue.record("could not read own process start time")
            return
        }
        func file(startedAt: Int64) -> SessionFile {
            SessionFile(pid: me, sessionId: "x", cwd: nil, name: nil, entrypoint: nil, status: "busy",
                        statusUpdatedAt: nil, hostSessionId: nil, startedAt: startedAt)
        }
        // Session file created after this process started: genuine.
        #expect(SessionScanner.processIsAlive(file(startedAt: myStart + 1_000)))
        // Session file older than the process: PID was reused.
        #expect(!SessionScanner.processIsAlive(file(startedAt: myStart - 60_000)))
    }

    @Test func missingDirectoriesYieldNothing() {
        let nowhere = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        let scanner = SessionScanner(sessionsDir: nowhere, stateDir: nowhere,
                                     desktopSessionsDir: nil, isAlive: { _ in true })
        #expect(scanner.scan(seenAt: { _ in 0 }).isEmpty)
    }
}
