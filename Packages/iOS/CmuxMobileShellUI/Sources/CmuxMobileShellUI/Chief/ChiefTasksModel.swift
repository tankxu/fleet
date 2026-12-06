#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import Foundation
import Observation

/// The phone's copy of Chief's task list: pulled once, then replaced by every push.
@MainActor
@Observable
final class ChiefTasksModel {
    private(set) var tasks: [ChiefMobileTask] = []
    private(set) var isLoaded = false

    /// Follows the task list over `source` until its push stream ends.
    func run(source: MobileChiefSource) async {
        let changes = await source.taskChanges()
        if let list = try? await source.tasks() {
            tasks = list.tasks
            isLoaded = true
        }
        for await list in changes {
            tasks = list.tasks
            isLoaded = true
        }
    }

    /// Open tasks, for the tab's count.
    var openCount: Int { tasks.filter(\.isOpen).count }
}
#endif
