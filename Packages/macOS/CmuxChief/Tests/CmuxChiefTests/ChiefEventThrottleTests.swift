import CmuxChief
import Foundation
import Testing

@Suite("Chief event throttle")
struct ChiefEventThrottleTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test("A repeated event with the same text is shown once")
    func dedupesSameText() {
        var throttle = ChiefEventThrottle()
        func admit(_ workspace: String, _ kind: String, _ text: String, _ offset: TimeInterval) -> Bool {
            throttle.admit(workspaceID: workspace, kind: kind, text: text, now: start.addingTimeInterval(offset))
        }
        #expect(admit("A", "finished", "Done: tests pass", 0))
        #expect(!admit("A", "finished", "Done:  tests pass", 120))
        #expect(admit("A", "finished", "Done: tests pass", ChiefEventThrottle.duplicateWindow + 1))
    }

    @Test("One workspace reports each kind at most every 20 seconds")
    func perWorkspaceInterval() {
        var throttle = ChiefEventThrottle()
        func admit(_ workspace: String, _ kind: String, _ text: String, _ offset: TimeInterval) -> Bool {
            throttle.admit(workspaceID: workspace, kind: kind, text: text, now: start.addingTimeInterval(offset))
        }
        #expect(admit("A", "finished", "one", 0))
        #expect(!admit("A", "finished", "two", 5))
        #expect(admit("A", "needs-input", "which branch?", 5))
        #expect(admit("B", "finished", "two", 5))
        #expect(admit("A", "finished", "three", 25))
    }

    @Test("At most eight rows in two minutes across all workspaces")
    func globalLimit() {
        var throttle = ChiefEventThrottle()
        func admit(_ workspace: String, _ kind: String, _ text: String, _ offset: TimeInterval) -> Bool {
            throttle.admit(workspaceID: workspace, kind: kind, text: text, now: start.addingTimeInterval(offset))
        }
        for index in 0..<ChiefEventThrottle.globalLimit {
            #expect(admit("W\(index)", "finished", "done", Double(index)))
        }
        #expect(!admit("W99", "finished", "done", 30))
        #expect(admit("W99", "finished", "done", ChiefEventThrottle.globalWindow + 10))
    }
}
