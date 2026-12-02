import Testing
@testable import AmpelCore

@Suite("App version")
struct AppVersionTests {
    @Test func comparesNumerically() {
        #expect(AppVersion.isNewer("v1.0.1", than: "1.0.0"))
        #expect(AppVersion.isNewer("1.10.0", than: "1.9.9"))
        #expect(AppVersion.isNewer("2", than: "1.9"))
    }

    @Test func equalOrOlderIsNotNewer() {
        #expect(!AppVersion.isNewer("v1.0.0", than: "1.0.0"))
        #expect(!AppVersion.isNewer("1.0", than: "1.0.0"))
        #expect(!AppVersion.isNewer("1.0.0", than: "1.0.1"))
    }

    @Test func malformedTagsAreIgnored() {
        #expect(!AppVersion.isNewer("v1.1.0-beta", than: "1.0.0"))
        #expect(!AppVersion.isNewer("latest", than: "1.0.0"))
        #expect(!AppVersion.isNewer("1..2", than: "1.0.0"))
        #expect(!AppVersion.isNewer("", than: "1.0.0"))
    }
}
