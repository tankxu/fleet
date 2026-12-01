import Foundation

/// Persists the board's pages.
///
/// Boards stored before pages existed kept one tree under
/// ``FleetCanvasLayoutTreeStore/defaultsKey``; that tree becomes the first page
/// the first time pages are read, so upgrading keeps the layout.
enum FleetCanvasPageStore {
    static let defaultsKey = "fleetCanvasPages"

    /// The stored pages, else the legacy tree as a single page, else `nil`.
    /// Unreadable values fall through rather than break the board.
    static func pageSet(in raw: String, legacyTree legacyRaw: String) -> FleetCanvasPageSet? {
        if !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let pageSet = try? JSONDecoder().decode(FleetCanvasPageSet.self, from: data) {
            return pageSet
        }
        guard let legacyTree = FleetCanvasLayoutTreeStore.tree(in: legacyRaw) else { return nil }
        return .singlePage(legacyTree)
    }

    /// Workspaces on the selected page, in layout order — the only cards the
    /// board draws, and so the only workspaces whose terminals may render.
    static func visibleWorkspaceIds(
        storedPages raw: String,
        legacyTree legacyRaw: String,
        workspaceIds: [UUID]
    ) -> [UUID] {
        let pageSet = pageSet(in: raw, legacyTree: legacyRaw) ?? .singlePage(nil)
        return pageSet.reconciled(with: workspaceIds).selectedPage.tree?.workspaceIds ?? []
    }

    /// Whether a workspace created now would join a page that already has cards.
    /// The welcome banner is for an empty page, not for every card added to one.
    static func selectedPageHasWorkspaces(in defaults: UserDefaults, workspaceIds: [UUID]) -> Bool {
        guard defaults.bool(forKey: FleetCanvasSettings.enabledKey) else { return false }
        return !visibleWorkspaceIds(
            storedPages: defaults.string(forKey: defaultsKey) ?? "",
            legacyTree: defaults.string(forKey: FleetCanvasLayoutTreeStore.defaultsKey) ?? "",
            workspaceIds: workspaceIds
        ).isEmpty
    }

    static func encode(_ pageSet: FleetCanvasPageSet) -> String {
        guard let data = try? JSONEncoder().encode(pageSet) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Remembers the most recent decode of the stored pages, for the same reason
/// as ``FleetCanvasLayoutTreeDecodeCache``: the board resolves its pages on
/// every body pass, while the stored string only changes when an edit commits.
@MainActor
final class FleetCanvasPageSetDecodeCache {
    private var lastDecoded: (raw: String, legacyRaw: String, pageSet: FleetCanvasPageSet?)?

    func pageSet(in raw: String, legacyTree legacyRaw: String) -> FleetCanvasPageSet? {
        if let lastDecoded, lastDecoded.raw == raw, lastDecoded.legacyRaw == legacyRaw {
            return lastDecoded.pageSet
        }
        let pageSet = FleetCanvasPageStore.pageSet(in: raw, legacyTree: legacyRaw)
        lastDecoded = (raw, legacyRaw, pageSet)
        return pageSet
    }
}
