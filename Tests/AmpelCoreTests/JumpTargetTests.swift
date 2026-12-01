import Foundation
import Testing
@testable import AmpelCore

private func snapshot(id: String = "s1", host: String? = nil, hostSessionId: String? = nil, pid: Int32 = 42,
                      cwd: String? = "/Users/me/project", stateSince: Int64 = 0) -> SessionSnapshot {
    SessionSnapshot(id: id, title: "t", origin: hostSessionId == nil ? .terminal : .app, host: host,
                    light: .done, pid: pid, hostSessionId: hostSessionId, cwd: cwd, stateSince: stateSince)
}

@Suite("Jump target")
struct JumpTargetTests {
    @Test func appSessionOpensDeepLink() {
        let target = JumpTarget.for(snapshot(hostSessionId: "local_0b7e2c1a-4f3d-4e8a-9c21-5d6f7a8b9c0d"))
        #expect(target == .claudeApp(URL(string:
            "claude://code/continue?session=local_0b7e2c1a-4f3d-4e8a-9c21-5d6f7a8b9c0d&source=ampel")!))
    }

    @Test func appSessionOnSSHHostAlsoOpensDeepLink() {
        // The Claude app runs SSH sessions itself; the id is a local_ id on this Mac.
        let target = JumpTarget.for(snapshot(host: "dev@buildbox", hostSessionId: "local_7c3e9f10-2b44"))
        #expect(target == .claudeApp(URL(string: "claude://code/continue?session=local_7c3e9f10-2b44&source=ampel")!))
    }

    @Test func malformedHostSessionIdIsNotPutIntoAURL() {
        #expect(JumpTarget.for(snapshot(hostSessionId: "local_x&session=last")) == .localProcess(42))
        #expect(JumpTarget.for(snapshot(host: "h", hostSessionId: "evil/../x")) == .none)
    }

    @Test func localTerminalSessionFocusesItsProcess() {
        #expect(JumpTarget.for(snapshot(pid: 12390)) == .localProcess(12390))
    }

    @Test func remoteTerminalSessionHasNoTarget() {
        #expect(JumpTarget.for(snapshot(host: "dev@buildbox", pid: 883482)) == .none)
    }
}

@Suite("Terminal inside the Claude app")
struct ClaudeAppTerminalTests {
    let appA = snapshot(id: "cli-a", hostSessionId: "local_aaa", cwd: "/Users/me/project", stateSince: 100)
    let appB = snapshot(id: "cli-b", hostSessionId: "local_bbb", cwd: "/Users/me/project", stateSince: 900)
    let appOther = snapshot(id: "cli-c", hostSessionId: "local_ccc", cwd: "/Users/me/other", stateSince: 950)
    let remoteSame = snapshot(id: "cli-r", host: "h", hostSessionId: "local_rrr", cwd: "/Users/me/project",
                              stateSince: 999)
    let panel = snapshot(id: "term", pid: 77789, cwd: "/Users/me/project")

    @Test func launchingSessionWins() {
        let context = TerminalContext(launchedBy: ["cli-a"], inClaudeApp: true)
        let target = JumpTarget.for(panel, among: [appA, appB, appOther, panel], context: context)
        #expect(target == .claudeApp(URL(string: "claude://code/continue?session=local_aaa&source=ampel")!))
    }

    @Test func otherwiseMostRecentAppSessionInSameFolder() {
        let context = TerminalContext(launchedBy: [], inClaudeApp: true)
        let target = JumpTarget.for(panel, among: [appA, appB, appOther, remoteSame, panel], context: context)
        #expect(target == .claudeApp(URL(string: "claude://code/continue?session=local_bbb&source=ampel")!))
    }

    @Test func noMatchingFolderFallsBackToProcess() {
        let lonely = snapshot(id: "term", pid: 5, cwd: "/elsewhere")
        let context = TerminalContext(launchedBy: [], inClaudeApp: true)
        #expect(JumpTarget.for(lonely, among: [appA, lonely], context: context) == .localProcess(5))
    }

    @Test func plainTerminalIgnoresFolderMatch() {
        let context = TerminalContext(launchedBy: [], inClaudeApp: false)
        #expect(JumpTarget.for(panel, among: [appA, appB, panel], context: context) == .localProcess(77789))
    }
}

@Suite("Process tree")
struct ProcessTreeTests {
    @Test func ancestorsOfThisProcessEndAtLaunchd() {
        let chain = ProcessTree.ancestors(of: getpid())
        #expect(chain.first == getpid())
        #expect(chain.contains(getppid()))
        #expect(chain.last == 1)
    }

    @Test func readsEnvironmentOfOwnProcess() {
        let env = ProcessTree.environment(of: getpid())
        #expect(env["HOME"] == ProcessInfo.processInfo.environment["HOME"])
    }

    @Test func unknownPidHasNoAncestors() {
        #expect(ProcessTree.ancestors(of: 999_999).isEmpty)
    }
}
