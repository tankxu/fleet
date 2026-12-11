import Foundation

/// One page of the fleet board: its own layout tree, shown one page at a time.
struct FleetCanvasPage: Codable, Equatable, Identifiable {
    let id: UUID
    /// `nil` for a page with no cards yet, which is how a new page starts.
    var tree: FleetCanvasLayoutNode?
}

/// The board split into pages, so a window with more workspaces than fit on
/// one screen can page through them instead of shrinking every card.
///
/// Every workspace lives on exactly one page. Like the single tree before it,
/// the set outlives the workspaces it describes and is reconciled against the
/// live list on every pass: closed workspaces drop out, and new ones join the
/// selected page, which is where the user is looking.
struct FleetCanvasPageSet: Codable, Equatable {
    /// Never empty.
    private(set) var pages: [FleetCanvasPage]
    private(set) var selectedPageId: UUID

    init(pages: [FleetCanvasPage], selectedPageId: UUID? = nil) {
        let pages = pages.isEmpty ? [FleetCanvasPage(id: Self.initialPageId, tree: nil)] : pages
        self.pages = pages
        self.selectedPageId = selectedPageId.flatMap { id in
            pages.contains(where: { $0.id == id }) ? id : nil
        } ?? pages[0].id
    }

    private enum CodingKeys: String, CodingKey {
        case pages
        case selectedPageId
    }

    /// Decodes through ``init(pages:selectedPageId:)`` so stored junk (no pages,
    /// a selection naming a deleted page) cannot break the invariants.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pages: try container.decode([FleetCanvasPage].self, forKey: .pages),
            selectedPageId: try container.decodeIfPresent(UUID.self, forKey: .selectedPageId)
        )
    }

    /// Id of the page a board starts with. Fixed rather than random so a board
    /// that has not stored its pages yet resolves to the same page on every pass.
    static let initialPageId = UUID(uuidString: "F1EE7CA0-0000-4000-8000-000000000001")!

    /// A single page holding `tree`, which is how a board stored before pages
    /// existed carries over.
    static func singlePage(_ tree: FleetCanvasLayoutNode?) -> FleetCanvasPageSet {
        FleetCanvasPageSet(pages: [FleetCanvasPage(id: initialPageId, tree: tree)])
    }

    var selectedPageIndex: Int {
        pages.firstIndex(where: { $0.id == selectedPageId }) ?? 0
    }

    var selectedPage: FleetCanvasPage { pages[selectedPageIndex] }

    /// Workspaces in board order: page by page, each in its layout order.
    var workspaceOrder: [UUID] { pages.flatMap { $0.tree?.workspaceIds ?? [] } }

    func pageId(containing workspaceId: UUID) -> UUID? {
        pages.first(where: { $0.tree?.workspaceIds.contains(workspaceId) == true })?.id
    }

    /// The set reconciled against the window's live workspaces: closed ones are
    /// pruned, a workspace stored on two pages keeps the first, and new ones
    /// join the selected page (laid out evenly when that page was empty).
    func reconciled(with workspaceIds: [UUID]) -> FleetCanvasPageSet {
        let live = Set(workspaceIds)
        var claimed = Set<UUID>()
        var updated = self
        for index in updated.pages.indices {
            let owned = (updated.pages[index].tree?.workspaceIds ?? [])
                .filter { live.contains($0) && !claimed.contains($0) }
            claimed.formUnion(owned)
            updated.pages[index].tree = updated.pages[index].tree?.reconciled(with: owned)
        }
        let unassigned = workspaceIds.filter { !claimed.contains($0) }
        guard !unassigned.isEmpty else { return updated }
        let selected = updated.selectedPageIndex
        if let tree = updated.pages[selected].tree {
            updated.pages[selected].tree = unassigned.reduce(tree) { $0.appendingToRoot($1) }
        } else {
            updated.pages[selected].tree = FleetCanvasLayoutNode.balanced(workspaceIds: unassigned)
        }
        return updated
    }

    func selectingPage(_ pageId: UUID) -> FleetCanvasPageSet {
        guard pages.contains(where: { $0.id == pageId }) else { return self }
        var updated = self
        updated.selectedPageId = pageId
        return updated
    }

    /// Selects the page holding `workspaceId`, so focusing a workspace from the
    /// sidebar or a shortcut brings its page into view.
    func selectingPage(containing workspaceId: UUID) -> FleetCanvasPageSet {
        guard let pageId = pageId(containing: workspaceId) else { return self }
        return selectingPage(pageId)
    }

    /// Appends an empty page, selected unless `selecting` is false.
    func addingPage(id: UUID = UUID(), selecting: Bool = true) -> FleetCanvasPageSet {
        var updated = self
        updated.pages.append(FleetCanvasPage(id: id, tree: nil))
        if selecting {
            updated.selectedPageId = id
        }
        return updated
    }

    /// Moves a workspace to a new page after the last one, staying on the
    /// current page as ``moving(_:toPage:)`` does.
    func movingToNewPage(_ workspaceId: UUID, newPageId: UUID = UUID()) -> FleetCanvasPageSet {
        addingPage(id: newPageId, selecting: false).moving(workspaceId, toPage: newPageId)
    }

    /// Removes a page, moving its cards onto the page before it (or after it,
    /// for the first page) so closing a page never closes a workspace. The last
    /// remaining page cannot be removed.
    func removingPage(_ pageId: UUID) -> FleetCanvasPageSet {
        guard pages.count > 1, let index = pages.firstIndex(where: { $0.id == pageId }) else { return self }
        let receiver = index == 0 ? 1 : index - 1
        var updated = self
        for workspaceId in pages[index].tree?.workspaceIds ?? [] {
            updated.pages[receiver].tree = updated.pages[receiver].tree?.appendingToRoot(workspaceId)
                ?? .workspace(workspaceId)
        }
        let receiverId = updated.pages[receiver].id
        updated.pages.remove(at: index)
        if selectedPageId == pageId {
            updated.selectedPageId = receiverId
        }
        return updated
    }

    /// Moves a workspace to the end of another page. The selected page stays
    /// selected: the card leaves the board the user is looking at.
    func moving(_ workspaceId: UUID, toPage pageId: UUID) -> FleetCanvasPageSet {
        guard let target = pages.firstIndex(where: { $0.id == pageId }),
              self.pageId(containing: workspaceId) != pageId else { return self }
        var updated = self
        for index in updated.pages.indices {
            updated.pages[index].tree = updated.pages[index].tree?.removing(workspaceId)
        }
        updated.pages[target].tree = updated.pages[target].tree?.appendingToRoot(workspaceId)
            ?? .workspace(workspaceId)
        return updated
    }

    /// The set with the selected page's tree replaced. Workspaces the new tree
    /// takes in leave whatever page held them, so a card dragged in from the
    /// sidebar moves here instead of appearing on two pages.
    func replacingSelectedTree(_ tree: FleetCanvasLayoutNode?) -> FleetCanvasPageSet {
        var updated = self
        let selected = selectedPageIndex
        let incoming = Set(tree?.workspaceIds ?? [])
        for index in updated.pages.indices where index != selected {
            for workspaceId in updated.pages[index].tree?.workspaceIds ?? [] where incoming.contains(workspaceId) {
                updated.pages[index].tree = updated.pages[index].tree?.removing(workspaceId)
            }
        }
        updated.pages[selected].tree = tree
        return updated
    }
}
