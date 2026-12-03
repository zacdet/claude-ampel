import Foundation
import Testing
@testable import AmpelCore

private func snap(_ id: String, _ light: Light, since: Int64 = 0, parent: String? = nil) -> SessionSnapshot {
    SessionSnapshot(id: id, title: id, origin: .app, host: nil, light: light, pid: 1,
                    hostSessionId: "local_\(id)", cwd: nil, stateSince: since,
                    parentHostSessionId: parent.map { "local_\($0)" })
}

@Suite("Sub-sessions")
struct SubSessionTests {
    @Test func childFollowsItsParentIndented() {
        let out = SessionScanner.sorted([
            snap("parent", .done, since: 1), snap("other", .done, since: 2),
            snap("child", .done, since: 3, parent: "parent"),
        ])
        #expect(out.map(\.id) == ["parent", "child", "other"])
        #expect(out.map(\.depth) == [0, 1, 0])
    }

    @Test func groupMovesUpWithItsMostUrgentMember() {
        let out = SessionScanner.sorted([
            snap("parent", .idle), snap("other", .done),
            snap("child", .needsInput, parent: "parent"),
        ])
        #expect(out.map(\.id) == ["parent", "child", "other"])
    }

    @Test func childWithoutVisibleParentStaysTopLevel() {
        let out = SessionScanner.sorted([snap("orphan", .working, parent: "gone"), snap("x", .idle)])
        #expect(out.map(\.id) == ["orphan", "x"])
        #expect(out.map(\.depth) == [0, 0])
    }

    @Test func cycleKeepsEverySession() {
        let out = SessionScanner.sorted([snap("a", .idle, parent: "b"), snap("b", .idle, parent: "a")])
        #expect(Set(out.map(\.id)) == ["a", "b"])
    }

    @Test func panelKeepsAGreyParentOfAnActiveChild() {
        let sorted = SessionScanner.sorted([
            snap("parent", .idle), snap("child", .working, parent: "parent"),
            snap("grand", .idle, parent: "child"), snap("quiet", .idle),
        ])
        #expect(SessionScanner.active(sorted).map(\.id) == ["parent", "child"])
    }

    @Test func seeingAFinishedChatAlsoSeesItsFinishedSubChats() {
        let list = SessionScanner.sorted([
            snap("parent", .done), snap("child", .done, parent: "parent"),
            snap("grand", .idle, parent: "child"), snap("other", .done),
        ])
        let parent = list.first { $0.id == "parent" }!
        #expect(Set(SessionScanner.seenTogether(parent, in: list)) == ["parent", "child", "grand"])
    }

    @Test func anActiveSubChatKeepsTheOthersUnseen() {
        let list = SessionScanner.sorted([
            snap("parent", .done), snap("child", .done, parent: "parent"),
            snap("busy", .working, parent: "parent"),
        ])
        let parent = list.first { $0.id == "parent" }!
        #expect(SessionScanner.seenTogether(parent, in: list) == ["parent"])
    }
}
