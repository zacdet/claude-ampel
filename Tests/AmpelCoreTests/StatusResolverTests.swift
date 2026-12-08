import Foundation
import Testing
@testable import AmpelCore

private func file(_ status: String?, at ts: Int64 = 1_000, name: String? = "Session",
                  entrypoint: String? = "cli") -> SessionFile {
    SessionFile(pid: 42, sessionId: "s1", cwd: "/tmp/project", name: name,
                entrypoint: entrypoint, status: status, statusUpdatedAt: ts, hostSessionId: nil)
}

private func hook(_ event: String, at ts: Int64, tool: String? = nil,
                  notification: String? = nil) -> HookRecord {
    HookRecord(sessionId: "s1", event: event, tool: tool, notificationType: notification, ts: ts)
}

@Suite("Session file status")
struct SessionFileSignalTests {
    @Test func busyIsWorking() {
        #expect(StatusResolver.light(file: file("busy"), hook: nil, seenAt: 0) == .working)
    }

    @Test func shellMeansBackgroundWork() {
        // Terminal Claude writes "shell" when idle with a background shell running.
        #expect(StatusResolver.light(file: file("shell"), hook: nil, seenAt: 0) == .working)
    }

    @Test func waitingAndBlockedNeedInput() {
        #expect(StatusResolver.light(file: file("waiting"), hook: nil, seenAt: 0) == .needsInput)
        #expect(StatusResolver.light(file: file("blocked"), hook: nil, seenAt: 0) == .needsInput)
    }

    @Test func idleFinishedAfterSeenIsDone() {
        #expect(StatusResolver.light(file: file("idle", at: 2_000), hook: nil, seenAt: 1_000) == .done)
    }

    @Test func idleFinishedBeforeSeenIsIdle() {
        #expect(StatusResolver.light(file: file("idle", at: 1_000), hook: nil, seenAt: 2_000) == .idle)
    }

    @Test func freshlyStartedIdleSessionIsNotGreen() {
        // A session that was just opened (or restarted by the app) never ran a turn.
        var fresh = file("idle", at: 10_500)
        fresh.startedAt = 10_000
        #expect(StatusResolver.light(file: fresh, hook: nil, seenAt: 0) == .idle)

        var worked = file("idle", at: 60_000)
        worked.startedAt = 10_000
        #expect(StatusResolver.light(file: worked, hook: nil, seenAt: 0) == .done)
    }

    @Test func unknownStatusIsIdle() {
        #expect(StatusResolver.light(file: file("something-new"), hook: nil, seenAt: 0) == .idle)
        #expect(StatusResolver.light(file: file(nil), hook: nil, seenAt: 0) == .idle)
    }
}

@Suite("Hook events")
struct HookSignalTests {
    @Test func permissionRequestNeedsInput() {
        #expect(hook("PermissionRequest", at: 1).signal == .needsInput)
    }

    @Test func permissionAndElicitationNotificationsNeedInput() {
        #expect(hook("Notification", at: 1, notification: "permission_prompt").signal == .needsInput)
        #expect(hook("Notification", at: 1, notification: "elicitation_dialog").signal == .needsInput)
    }

    @Test func questionAndPlanToolsNeedInput() {
        #expect(hook("PreToolUse", at: 1, tool: "AskUserQuestion").signal == .needsInput)
        #expect(hook("PreToolUse", at: 1, tool: "ExitPlanMode").signal == .needsInput)
    }

    @Test func toolActivityIsWorking() {
        #expect(hook("UserPromptSubmit", at: 1).signal == .working)
        #expect(hook("PreToolUse", at: 1, tool: "Bash").signal == .working)
        #expect(hook("PostToolUse", at: 1, tool: "AskUserQuestion").signal == .working)
    }

    @Test func stopIsFinished() {
        #expect(hook("Stop", at: 1).signal == .finished)
        #expect(hook("StopFailure", at: 1).signal == .finished)
    }

    @Test func sessionStartIsIgnored() {
        #expect(hook("SessionStart", at: 1).signal == nil)
    }
}

@Suite("Combining file and hook")
struct CombinationTests {
    @Test func newerHookWins() {
        // File still says busy, but a permission prompt came in afterwards.
        let light = StatusResolver.light(file: file("busy", at: 1_000),
                                         hook: hook("PermissionRequest", at: 1_500), seenAt: 0)
        #expect(light == .needsInput)
    }

    @Test func newerFileWins() {
        // Permission was answered; file went busy again (no hook seen yet).
        let light = StatusResolver.light(file: file("busy", at: 3_000),
                                         hook: hook("PermissionRequest", at: 1_500), seenAt: 0)
        #expect(light == .working)
    }

    @Test func ignoredHookFallsBackToFile() {
        let light = StatusResolver.light(file: file("busy", at: 1_000),
                                         hook: hook("SessionStart", at: 5_000),
                                         seenAt: 0)
        #expect(light == .working)
    }

    @Test func stopHookUsesItsTimeForSeen() {
        let finished = hook("Stop", at: 5_000)
        #expect(StatusResolver.light(file: file("busy", at: 1_000), hook: finished, seenAt: 4_000) == .done)
        #expect(StatusResolver.light(file: file("busy", at: 1_000), hook: finished, seenAt: 6_000) == .idle)
    }
}

@Suite("Aggregate")
struct AggregateTests {
    @Test func worstLightWins() {
        #expect([Light.idle, .done, .working].max() == .working)
        #expect([Light.done, .needsInput, .working].max() == .needsInput)
        #expect([Light.idle, .done].max() == .done)
    }

    @Test func emptyIsIdle() {
        #expect([Light]().max() ?? .idle == .idle)
    }
}

@Suite("Pending background work")
struct PendingWorkTests {
    private func stop(at ts: Int64, pending: [String: Int64] = [:], wakeAt: Int64? = nil) -> HookRecord {
        var record = HookRecord(sessionId: "s1", event: "Stop", tool: nil, notificationType: nil, ts: ts)
        record.pending = pending
        record.wakeAt = wakeAt
        return record
    }

    @Test func finishedWithBackgroundTaskIsWorking() {
        let hook = stop(at: 2_000, pending: ["b8d481ow0": 1_500])
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: hook, seenAt: 0, now: 3_000) == .working)
    }

    @Test func finishedWithFutureWakeupIsWorking() {
        let hook = stop(at: 2_000, wakeAt: 22_000)
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: hook, seenAt: 0, now: 10_000) == .working)
    }

    @Test func passedWakeupNoLongerCounts() {
        // Wakeup was due a while ago (grace period over) and nothing happened.
        let hook = stop(at: 2_000, wakeAt: 22_000)
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: hook, seenAt: 0, now: 200_000) == .done)
    }

    @Test func needsInputStillWinsOverPendingWork() {
        let hook = stop(at: 2_000, pending: ["x": 1_500])
        #expect(StatusResolver.light(file: file("waiting", at: 3_000), hook: hook, seenAt: 0, now: 4_000) == .needsInput)
    }

    private let hour: Int64 = 3600 * 1000

    @Test func taskOlderThanThreeHoursIsLost() {
        let hook = stop(at: 5 * hour, pending: ["b1": 1 * hour])
        #expect(StatusResolver.light(file: file("idle", at: 5 * hour), hook: hook, seenAt: 0, now: 5 * hour) == .done)
    }

    @Test func workflowStillWritingIsWorking() {
        var hook = stop(at: 5 * hour, pending: ["w1": 1 * hour])
        hook.dirs = ["w1": "/runs/w1"]
        let live = hook.withActivity { $0 == "/runs/w1" ? 5 * hour - 60_000 : nil }
        #expect(StatusResolver.light(file: file("idle", at: 5 * hour), hook: live, seenAt: 0, now: 5 * hour) == .working)
    }

    @Test func workflowSilentForThreeHoursIsLost() {
        var hook = stop(at: 5 * hour, pending: ["w1": 1 * hour])
        hook.dirs = ["w1": "/runs/w1"]
        let silent = hook.withActivity { _ in 1 * hour + 60_000 }
        #expect(StatusResolver.light(file: file("idle", at: 5 * hour), hook: silent, seenAt: 0, now: 5 * hour) == .done)
    }

    @Test func activityOnlyCountsForOpenTasks() {
        var hook = stop(at: 5 * hour, pending: [:])
        hook.dirs = ["w1": "/runs/w1"]
        #expect(hook.withActivity { _ in 5 * hour }.pending ?? [:] == [:])
    }

    @Test func decodesPendingFields() throws {
        let json = #"{"session_id":"s1","event":"Stop","tool":null,"notification_type":null,"subagent":false,"ts":5,"pending":{"a":1},"wake_at":9}"#
        let record = try JSONDecoder().decode(HookRecord.self, from: Data(json.utf8))
        #expect(record.pending == ["a": 1])
        #expect(record.wakeAt == 9)
    }
}

@Suite("Closing question")
struct ClosingQuestionTests {
    private func stop(asks: Bool) -> HookRecord {
        var record = HookRecord(sessionId: "s1", event: "Stop", tool: nil, notificationType: nil, ts: 2_000)
        record.asks = asks
        return record
    }

    @Test func finishedWithAQuestionNeedsInput() {
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: stop(asks: true), seenAt: 0, now: 3_000)
                == .needsInput)
    }

    @Test func finishedWithoutAQuestionIsDone() {
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: stop(asks: false), seenAt: 0, now: 3_000)
                == .done)
    }

    @Test func seenDoesNotSilenceAnOpenQuestion() {
        // Looking at it does not answer it: stays red until the next prompt.
        #expect(StatusResolver.light(file: file("idle", at: 2_100), hook: stop(asks: true), seenAt: 9_000, now: 10_000)
                == .needsInput)
    }

    @Test func workingAgainIsYellow() {
        #expect(StatusResolver.light(file: file("busy", at: 5_000), hook: stop(asks: true), seenAt: 0, now: 6_000)
                == .working)
    }

    @Test func decodesAsks() throws {
        let json = #"{"session_id":"s1","event":"Stop","ts":5,"asks":true}"#
        #expect(try JSONDecoder().decode(HookRecord.self, from: Data(json.utf8)).asks == true)
    }
}
