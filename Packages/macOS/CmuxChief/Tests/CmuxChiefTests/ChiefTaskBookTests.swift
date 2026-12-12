import Foundation
import Testing

@testable import CmuxChief

@Suite("Chief task book")
struct ChiefTaskBookTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a typed request opens a running task titled by its first line")
    func opens() {
        var book = ChiefTaskBook()
        let task = book.open(request: "Fix the login bug\nit fails on Safari", date: start)
        #expect(task.id == "T-1")
        #expect(task.title == "Fix the login bug")
        #expect(task.status == .running)
        #expect(book.open(request: "next", date: start).id == "T-2")
    }

    @Test("decisions set a task waiting and answers set it running")
    func waitingAndRunning() {
        var book = ChiefTaskBook()
        let id = book.open(request: "deploy", date: start).id
        book.record(ChiefTaskEvent(date: start, kind: .decision, text: "Run `deploy.sh`?"), in: id)
        #expect(book.task(id)?.status == .waiting)
        book.record(ChiefTaskEvent(date: start, kind: .answered, text: "Allow"), in: id)
        #expect(book.task(id)?.status == .running)
        book.record(ChiefTaskEvent(date: start, kind: .agentNeedsInput, text: "Which branch?", workspaceID: "W"), in: id)
        #expect(book.task(id)?.status == .waiting)
    }

    @Test("dispatches link workspaces so later reports find the task")
    func linksWorkspaces() {
        var book = ChiefTaskBook()
        let id = book.open(request: "build it", date: start).id
        book.record(ChiefTaskEvent(date: start, kind: .dispatched, text: "claude: build", workspaceID: "W1"), in: id)
        #expect(book.openTask(forWorkspace: "W1")?.id == id)
        #expect(book.openTask(forWorkspace: "W2") == nil)
        let closed = book.setStatus(.done, of: id, result: "Built", date: start)
        #expect(closed)
        #expect(book.openTask(forWorkspace: "W1") == nil)
        #expect(book.latestTask(forWorkspace: "W1")?.id == id)
        #expect(book.task(id)?.completedAt == start)
        #expect(book.task(id)?.result == "Built")
    }

    @Test("merging moves steps and workspaces and hides the source")
    func merges() {
        var book = ChiefTaskBook()
        let first = book.open(request: "ship v2", date: start).id
        let second = book.open(request: "also update the docs", date: start.addingTimeInterval(60)).id
        book.record(ChiefTaskEvent(date: start.addingTimeInterval(61), kind: .dispatched, text: "docs", workspaceID: "W9"),
                    in: second)
        let merged = book.merge(second, into: first, date: start.addingTimeInterval(62))
        #expect(merged)
        #expect(book.task(second)?.status == .merged)
        #expect(book.task(second)?.mergedInto == first)
        #expect(book.task(first)?.workspaceIDs == ["W9"])
        #expect(book.visibleTasks.map(\.id) == [first])
        let selfMerge = book.merge(first, into: first, date: start)
        #expect(!selfMerge)
    }

    @Test("dismissed tasks leave the list; stale open tasks are flagged")
    func dismissAndStale() {
        var book = ChiefTaskBook()
        let id = book.open(request: "hi", date: start).id
        let dismissed = book.setStatus(.dismissed, of: id, result: nil, date: start)
        #expect(dismissed)
        #expect(book.visibleTasks.isEmpty)
        let open = book.open(request: "long job", date: start)
        #expect(!open.isStale(now: start.addingTimeInterval(3600)))
        #expect(open.isStale(now: start.addingTimeInterval(25 * 3600)))
    }

    @Test("the prompt block names the current task and lists open ones")
    func render() throws {
        var book = ChiefTaskBook()
        let id = book.open(request: "check CI", date: start).id
        book.record(ChiefTaskEvent(date: start, kind: .dispatched, text: "ci", workspaceID: "W1"), in: id)
        let text = try #require(book.render(currentTaskID: id, workspaceRefs: ["W1": "workspace:3"], now: start))
        #expect(text.contains("This turn is about task T-1"))
        #expect(text.contains("- T-1 [running] check CI"))
        #expect(text.contains("workspace:3"))
        let fresh = book.open(request: "new one", date: start).id
        let opened = try #require(book.render(currentTaskID: fresh, workspaceRefs: [:], now: start))
        #expect(opened.contains("This message opened task T-2"))
        #expect(ChiefTaskBook().render(currentTaskID: nil, workspaceRefs: [:], now: start) == nil)
    }

    @Test("the book round-trips through JSON and keeps numbering")
    func codable() throws {
        var book = ChiefTaskBook()
        _ = book.open(request: "a", date: start)
        let data = try JSONEncoder().encode(book)
        var decoded = try JSONDecoder().decode(ChiefTaskBook.self, from: data)
        #expect(decoded == book)
        #expect(decoded.open(request: "b", date: start).id == "T-2")
    }
}
