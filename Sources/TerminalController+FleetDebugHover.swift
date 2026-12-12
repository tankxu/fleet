#if DEBUG
import AppKit

extension TerminalController {
    /// `fleet.debug.hover`: a mouse move over a panel's terminal, at the cell
    /// where `text` appears in the viewport (its `occurrence`, the middle
    /// character) or at an explicit `row`/`column`. Drives the path hover
    /// preview on a tagged build without Accessibility rights; read the result
    /// back with `fleet.debug.hover_state` once the lookup delay has passed.
    func v2FleetDebugHover(params: [String: Any]) -> V2CallResult {
        guard let view = fleetDebugSurfaceView(params: params) else {
            return .err(code: "not_found", message: "No terminal on screen for that panel", data: nil)
        }
        guard let grid = view.pathHoverGrid() else {
            return .err(code: "unavailable", message: "Terminal has no grid yet", data: nil)
        }
        var cell: (row: Int, column: Int)?
        if let row = params["row"] as? Int, let column = params["column"] as? Int {
            cell = (row, column)
        } else if let needle = params["text"] as? String, !needle.isEmpty {
            var remaining = (params["occurrence"] as? Int) ?? 0
            rows: for row in 0..<grid.rows {
                let line = view.pathHoverReadViewportRow(row, columns: grid.columns) ?? ""
                var searchStart = line.startIndex
                while let range = line.range(of: needle, range: searchStart..<line.endIndex) {
                    if remaining == 0 {
                        let middle = line.index(range.lowerBound, offsetBy: needle.count / 2)
                        let column = line[..<middle].reduce(0) { $0 + Self.fleetDebugCellWidth($1) }
                        cell = (row, column)
                        break rows
                    }
                    remaining -= 1
                    searchStart = range.upperBound
                }
            }
        }
        guard let cell else {
            return .err(code: "not_found", message: "Text not in the viewport", data: nil)
        }
        let rect = grid.rect(row: cell.row, startColumn: cell.column, endColumn: cell.column + 1)
        let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let window = view.window,
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0
              ) else {
            return .err(code: "unavailable", message: "Could not make a mouse event", data: nil)
        }
        view.mouseMoved(with: event)
        return .ok(["row": cell.row, "column": cell.column])
    }

    /// `fleet.debug.hover_state`: what the path hover preview shows right now.
    func v2FleetDebugHoverState(params: [String: Any]) -> V2CallResult {
        guard let view = fleetDebugSurfaceView(params: params) else {
            return .err(code: "not_found", message: "No terminal on screen for that panel", data: nil)
        }
        return .ok(view.pathHoverDebugSnapshot())
    }

    private func fleetDebugSurfaceView(params: [String: Any]) -> GhosttyNSView? {
        guard let workspaceId = v2UUID(params, "workspace_id"), let panelId = v2UUID(params, "panel_id"),
              let (workspace, _) = ChiefFleetSnapshot.workspace(id: workspaceId),
              let view = workspace.terminalPanel(for: panelId)?.hostedView.surfaceView,
              view.window != nil else { return nil }
        return view
    }

    private static func fleetDebugCellWidth(_ character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFF00...0xFF60, 0xFFE0...0xFFE6:
            return 2
        default:
            return 1
        }
    }
}
#endif
