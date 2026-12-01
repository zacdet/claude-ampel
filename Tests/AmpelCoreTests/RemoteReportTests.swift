import Foundation
import Testing
@testable import AmpelCore

@Suite("Remote report")
struct RemoteReportTests {
    // Remote clock: 1_796_134_964 s.
    let output = """
        T 1796134964
        S 3258703 223184 {"pid":3258703,"sessionId":"r1","name":"settings-ui","entrypoint":"claude-desktop","status":"busy","statusUpdatedAt":1796134960000,"startedAt":1795911781139,"hostSessionId":"local_aaa"}
        S 883482 431940 {"pid":883482,"sessionId":"r2","name":"side-project","entrypoint":"cli","status":"idle","statusUpdatedAt":1796000000000,"startedAt":1795703026081}
        S 4242 10 {"pid":4242,"sessionId":"stale","entrypoint":"cli","status":"busy","statusUpdatedAt":1795000000000,"startedAt":1795000000000}
        S 777 -1 {"pid":777,"sessionId":"no-etimes","entrypoint":"cli","status":"busy","statusUpdatedAt":1796000000000,"startedAt":1795000000000}
        S 1 1 {broken json
        H {"session_id":"r1","event":"PermissionRequest","tool":"Bash","notification_type":null,"subagent":false,"ts":1796134962000}
        H {garbage
        garbage line
        """

    @Test func parsesLiveSessions() {
        let report = RemoteReport.parse(output)
        #expect(report.files.map(\.sessionId) == ["r1", "r2", "no-etimes"])
        #expect(report.files.first?.name == "settings-ui")
    }

    @Test func dropsSessionsWhosePidWasReused() {
        // pid 4242 has run for 10 s, but its session file is from long before.
        #expect(!RemoteReport.parse(output).files.contains { $0.sessionId == "stale" })
    }

    @Test func parsesHookState() {
        let report = RemoteReport.parse(output)
        #expect(report.hooks["r1"]?.event == "PermissionRequest")
        #expect(report.hooks.count == 1)
    }

    @Test func emptyOutputIsEmptyReport() {
        let report = RemoteReport.parse("")
        #expect(report.files.isEmpty && report.hooks.isEmpty)
    }

    @Test func remoteSessionsCarryHostAndUseSharedRules() throws {
        let scanner = SessionScanner(sessionsDir: URL(fileURLWithPath: "/nonexistent"),
                                     stateDir: URL(fileURLWithPath: "/nonexistent"),
                                     desktopSessionsDir: nil)
        let report = RemoteReport.parse(output)
        let snapshots = scanner.snapshots(files: report.files, hooks: report.hooks,
                                          host: "dev@buildbox", seenAt: { _ in 0 })
        let r1 = try #require(snapshots.first { $0.id == "r1" })
        #expect(r1.light == .needsInput)   // newer hook beats busy file status
        #expect(r1.host == "dev@buildbox")
        #expect(r1.origin == .app)
        #expect(snapshots.first { $0.id == "r2" }?.origin == .terminal)
    }

    @Test func shiftsTimestampsOntoLocalClock() {
        // Mac clock is 60 s ahead of the server.
        let local: Int64 = (1_796_134_964 + 60) * 1000
        let report = RemoteReport.parse(output, localNowMs: local)
        let file = report.files.first(where: { $0.sessionId == "r1" })
        let expectedFileTs: Int64 = 1_796_134_960_000 + 60_000
        let expectedHookTs: Int64 = 1_796_134_962_000 + 60_000
        #expect(file?.statusUpdatedAt == expectedFileTs)
        #expect(report.hooks["r1"]?.ts == expectedHookTs)
    }

    @Test func smallClockDifferenceIsIgnored() {
        let local: Int64 = 1_796_134_964 * 1000 + 1_500   // network latency
        let report = RemoteReport.parse(output, localNowMs: local)
        #expect(report.hooks["r1"]?.ts == 1_796_134_962_000)
    }

    @Test func commandIsASingleLine() {
        #expect(!RemoteReport.command.contains("\n"))
    }
}

@Suite("SSH host names")
struct HostValidationTests {
    @Test func acceptsNormalHosts() {
        #expect(RemoteReport.isValidHost("dev@buildbox.example.com"))
        #expect(RemoteReport.isValidHost("myserver"))
        #expect(RemoteReport.isValidHost("user@10.0.0.5"))
    }

    @Test func rejectsOptionInjectionAndWhitespace() {
        #expect(!RemoteReport.isValidHost("-oProxyCommand=touch /tmp/x"))
        #expect(!RemoteReport.isValidHost("host name"))
        #expect(!RemoteReport.isValidHost(""))
        #expect(!RemoteReport.isValidHost("host;rm"))
        #expect(!RemoteReport.isValidHost("user@[fe80::1]"))   // scp/installer can't handle it
    }
}
