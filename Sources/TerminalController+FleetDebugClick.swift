#if DEBUG
import AppKit

extension TerminalController {
    /// `fleet.debug.click`: a mouse down and up at the centre of a panel's terminal,
    /// sent through its window, so hit testing and focus run as for a person's click.
    /// Dogfood checks of click-to-focus without Accessibility rights.
    func v2FleetDebugClick(params: [String: Any]) -> V2CallResult {
        guard let workspaceId = v2UUID(params, "workspace_id"), let panelId = v2UUID(params, "panel_id") else {
            return .err(code: "invalid_params", message: "workspace_id and panel_id are required", data: nil)
        }
        guard let (workspace, _) = ChiefFleetSnapshot.workspace(id: workspaceId),
              let view = workspace.terminalPanel(for: panelId)?.hostedView,
              let window = view.window else {
            return .err(code: "not_found", message: "No terminal on screen for that panel", data: nil)
        }
        let rect = view.convert(view.bounds, to: nil)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        let root = window.contentView?.superview ?? window.contentView
        let target = root?.hitTest(point)
        let hit = target.map { String(describing: type(of: $0)) } ?? "nil"
        // Straight to the view hit testing found: a window that isn't key (this app in the
        // background) would spend the click on activating itself.
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, Float(0))] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure
            ) else { continue }
            if type == .leftMouseDown { target?.mouseDown(with: event) } else { target?.mouseUp(with: event) }
        }
        return .ok(["point": NSStringFromPoint(point), "hit": hit])
    }
}
#endif
