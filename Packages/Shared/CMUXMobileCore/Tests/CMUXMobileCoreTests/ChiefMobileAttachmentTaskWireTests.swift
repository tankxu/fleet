import Foundation
import Testing

@testable import CMUXMobileCore

@Suite("Chief attachments and tasks on the wire")
struct ChiefMobileAttachmentTaskWireTests {
    private let wire = ChiefMobileWire()

    @Test("a row without attachments (an older Mac) still decodes")
    func olderRowDecodes() throws {
        let json = #"{"id":"A","kind":"user","date":1800000000,"text":"hi"}"#
        let entry = try wire.decode(ChiefMobileEntry.self, from: Data(json.utf8))
        #expect(entry.attachments == nil)
    }

    @Test("attachments round-trip with snake_case keys")
    func attachmentsRoundTrip() throws {
        let entry = ChiefMobileEntry(
            id: "A", kind: "user", date: Date(timeIntervalSince1970: 1_800_000_000), text: "",
            attachments: [ChiefMobileAttachment(id: "x", kind: "image", name: "a.png", size: 42, hasThumbnail: true)]
        )
        let object = try #require(try wire.jsonObject(entry) as? [String: Any])
        let first = try #require((object["attachments"] as? [[String: Any]])?.first)
        #expect(first["has_thumbnail"] as? Bool == true)
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try wire.decode(ChiefMobileEntry.self, from: data) == entry)
    }

    @Test("a task list round-trips")
    func taskListRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let list = ChiefMobileTaskList(tasks: [
            ChiefMobileTask(id: "T-1", title: "Fix login", request: "Fix login", status: "waiting",
                            createdAt: date, updatedAt: date, completedAt: nil, result: nil, isStale: false,
                            events: [ChiefMobileTaskEvent(date: date, kind: "dispatched", text: "claude: fix",
                                                          workspaceID: "W", detail: "aether")]),
        ])
        let data = try JSONSerialization.data(withJSONObject: try wire.jsonObject(list))
        let decoded = try wire.decode(ChiefMobileTaskList.self, from: data)
        #expect(decoded == list)
        #expect(decoded.tasks[0].isOpen)
    }
}
