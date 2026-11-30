import Foundation

/// Remembers the most recent decode of the stored layout tree.
///
/// The board resolves its tree on every body pass, while the stored string only
/// changes when a layout edit commits. Holds no observable state, so reading it
/// from `body` cannot feed back into another render.
@MainActor
final class FleetCanvasLayoutTreeDecodeCache {
    private let decode: (String) -> FleetCanvasLayoutNode?
    private var lastDecoded: (raw: String, tree: FleetCanvasLayoutNode?)?

    init(decode: @escaping (String) -> FleetCanvasLayoutNode? = FleetCanvasLayoutTreeStore.tree(in:)) {
        self.decode = decode
    }

    func tree(in raw: String) -> FleetCanvasLayoutNode? {
        if let lastDecoded, lastDecoded.raw == raw {
            return lastDecoded.tree
        }
        let tree = decode(raw)
        lastDecoded = (raw, tree)
        return tree
    }
}
