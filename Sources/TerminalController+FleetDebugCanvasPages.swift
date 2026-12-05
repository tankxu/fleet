#if DEBUG
import AppKit

extension TerminalController {
    /// `fleet.debug.canvas_page`: runs a board page command (`new`, or `select`
    /// with a 1-based `number`) through the same notification the page
    /// shortcuts post, then reports the stored pages. With no `action` it only
    /// reports. Drives page checks on a tagged build without Accessibility rights.
    func v2FleetDebugCanvasPage(params: [String: Any]) -> V2CallResult {
        guard let workspaceId = v2UUID(params, "workspace_id"),
              let (_, manager) = ChiefFleetSnapshot.workspace(id: workspaceId) else {
            return .err(code: "invalid_params", message: "workspace_id of an open workspace is required", data: nil)
        }
        switch params["action"] as? String {
        case "new":
            FleetCanvasPageCommand.post(.newPage, to: manager)
        case "select":
            guard let number = params["number"] as? Int else {
                return .err(code: "invalid_params", message: "number is required for select", data: nil)
            }
            FleetCanvasPageCommand.post(.select(number: number), to: manager)
        default:
            break
        }
        let defaults = UserDefaults.standard
        let pageSet = FleetCanvasPageStore.pageSet(
            in: defaults.string(forKey: FleetCanvasPageStore.defaultsKey) ?? "",
            legacyTree: defaults.string(forKey: FleetCanvasLayoutTreeStore.defaultsKey) ?? ""
        )
        return .ok([
            "selected_page": pageSet.map { $0.selectedPageIndex + 1 } ?? 1,
            "pages": pageSet?.pages.map { page in (page.tree?.workspaceIds ?? []).map(\.uuidString) } ?? [],
            "selected_workspace_id": manager.selectedTabId?.uuidString ?? NSNull(),
        ])
    }
}
#endif
