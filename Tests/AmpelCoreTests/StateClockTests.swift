import Foundation
import Testing
@testable import AmpelCore

private func snap(_ id: String, _ light: Light, estimate: Int64) -> SessionSnapshot {
    SessionSnapshot(id: id, title: id, origin: .terminal, host: nil, light: light,
                    pid: 1, hostSessionId: nil, cwd: nil, stateSince: estimate)
}

@Suite("State clock")
struct StateClockTests {
    @Test func firstSightingUsesTheEstimateFromDisk() {
        var clock = StateClock()
        let out = clock.update([snap("a", .working, estimate: 1_000)], now: 50_000)
        #expect(out.first?.stateSince == 1_000)
    }

    @Test func unchangedLightKeepsItsStart() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 50_000)
        // A later tool call moves the estimate, but the session is still yellow.
        let out = clock.update([snap("a", .working, estimate: 40_000)], now: 60_000)
        #expect(out.first?.stateSince == 1_000)
    }

    @Test func changedLightRestartsAtTheNewEstimate() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 50_000)
        let out = clock.update([snap("a", .needsInput, estimate: 55_000)], now: 56_000)
        #expect(out.first?.stateSince == 55_000)
    }

    @Test func estimateNeverLiesInTheFutureOrBeforeThePreviousState() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 50_000)
        // Stale estimate (older than the previous state): count from now instead.
        #expect(clock.update([snap("a", .done, estimate: 500)], now: 60_000).first?.stateSince == 60_000)
        // Clock skew putting the estimate in the future: clamp to now.
        #expect(clock.update([snap("a", .working, estimate: 99_000)], now: 70_000).first?.stateSince == 70_000)
    }

    @Test func yellowResumesTheTurnTimerAfterAnAnsweredPrompt() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 2_000)       // turn started at 1 s
        _ = clock.update([snap("a", .needsInput, estimate: 30_000)], now: 31_000)  // permission prompt
        #expect(clock.update([snap("a", .needsInput, estimate: 30_000)], now: 40_000).first?.stateSince == 30_000)
        // Answered: yellow continues counting from the start of the turn.
        let out = clock.update([snap("a", .working, estimate: 45_000)], now: 46_000)
        #expect(out.first?.stateSince == 1_000)
    }

    @Test func aNewTurnAfterFinishingStartsFresh() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 2_000)
        _ = clock.update([snap("a", .done, estimate: 20_000)], now: 21_000)
        let out = clock.update([snap("a", .working, estimate: 50_000)], now: 51_000)
        #expect(out.first?.stateSince == 50_000)
    }

    @Test func rowsSortByStateNotByLatestToolCall() {
        let older = snap("a", .working, estimate: 1_000)
        let newer = snap("b", .working, estimate: 5_000)
        #expect(SessionScanner.sorted([older, newer]).map(\.id) == ["b", "a"])
        #expect(SessionScanner.sorted([snap("c", .needsInput, estimate: 0), newer]).map(\.id) == ["c", "b"])
    }

    @Test func goneSessionsAreForgotten() {
        var clock = StateClock()
        _ = clock.update([snap("a", .working, estimate: 1_000)], now: 50_000)
        _ = clock.update([], now: 51_000)
        let out = clock.update([snap("a", .working, estimate: 45_000)], now: 52_000)
        #expect(out.first?.stateSince == 45_000)
    }
}

@Suite("State since estimate")
struct StateSinceEstimateTests {
    private func file(_ status: String, at ts: Int64) -> SessionFile {
        SessionFile(pid: 1, sessionId: "s", cwd: nil, name: nil, entrypoint: "cli", status: status,
                    statusUpdatedAt: ts, hostSessionId: nil)
    }

    private func hook(_ event: String, at ts: Int64, tool: String? = nil) -> HookRecord {
        HookRecord(sessionId: "s", event: event, tool: tool, notificationType: nil, ts: ts)
    }

    @Test func workingCountsFromWhenTheFileTurnedBusy() {
        let since = StatusResolver.stateSince(file: file("busy", at: 1_000),
                                              hook: hook("PreToolUse", at: 9_000, tool: "Bash"),
                                              light: .working)
        #expect(since == 1_000)
    }

    @Test func redFromHookCountsFromTheHook() {
        let since = StatusResolver.stateSince(file: file("busy", at: 1_000),
                                              hook: hook("PermissionRequest", at: 9_000), light: .needsInput)
        #expect(since == 9_000)
    }

    @Test func redFromFileCountsFromTheFile() {
        #expect(StatusResolver.stateSince(file: file("waiting", at: 4_000), hook: nil, light: .needsInput) == 4_000)
    }
}
