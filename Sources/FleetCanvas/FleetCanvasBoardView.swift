import AppKit
import CmuxAppKitSupportUI
import SwiftUI

/// The fleet canvas: every workspace in the window as a live card, arranged by a
/// layout tree per page, one page at a time.
///
/// The board owns the pages, drag state, and persistence; cards and the page bar
/// receive immutable values plus closures, so nothing below the `ForEach`
/// boundary holds the tab manager.
struct FleetCanvasBoardView: View {
    @ObservedObject var tabManager: TabManager
    let appearance: WindowAppearanceSnapshot

    @AppStorage(FleetCanvasPageStore.defaultsKey) private var storedPages = ""

    /// The single tree stored before pages existed, read once to become page 1.
    @AppStorage(FleetCanvasLayoutTreeStore.defaultsKey) private var storedTree = ""

    /// Tree while a divider is being dragged or a drop is being applied. Kept out
    /// of defaults so a drag does not write to disk on every pointer sample.
    @State private var liveTree: FleetCanvasLayoutNode?

    /// Container weights as of a divider drag's start, so cumulative gesture
    /// translation maps to absolute weights instead of compounding.
    @State private var dragBaseFractions: [CGFloat]?

    /// Where the pointer is during a drag, in canvas coordinates. Resolved into
    /// intent on demand rather than stored, so the highlight and the drop can
    /// never disagree.
    @State private var dropLocation: CGPoint?

    /// Cards marked for grouping. Kept separate from `tabManager.selectedTabId`,
    /// which is keyboard focus and must stay single — a board can have one focused
    /// workspace and several marked ones at the same time.
    @State private var multiSelection: Set<UUID> = []

    /// Intent reported by the AppKit pane drop target, for drops that land on a
    /// card's terminal area where SwiftUI never sees them.
    @State private var bridgedIntent: FleetCanvasDropIntent?

    @State private var pageSetCache = FleetCanvasPageSetDecodeCache()

    /// Chief's unread badge beside the page bar. Narrow on purpose: it changes
    /// only with the count, never with Chief's streaming text.
    @ObservedObject private var chiefUnread = ChiefUnreadIndicator.shared

    private static let endThickness: CGFloat = 24

    /// Height of a card's own chrome: its header plus the pane's tab/action bar.
    /// Vertical dividers start below this so they cannot shadow either.
    private static let cardChromeHeight: CGFloat = 96

    private static let boardPadding: CGFloat = 16
    private static let pageBarBottomInset: CGFloat = 10
    private static let spacing: CGFloat = 16

    var body: some View {
        let pageSet = resolvedPageSet(for: tabManager.tabs.map(\.id))
        board(pageSet: pageSet)
            // Floats over the cards in its own child window: the layout keeps
            // every point it had before pages existed. A single page has
            // nothing to page between, so the bar only appears with a second;
            // Chief's unread badge brings the panel up on its own.
            .background {
                if pageSet.pages.count > 1 || chiefUnread.count > 0 {
                    FleetCanvasFloatingPanel(bottomInset: Self.pageBarBottomInset) {
                        bottomBar(pageSet: pageSet)
                    }
                }
            }
        .onChange(of: tabManager.selectedTabId) { _, selectedWorkspaceId in
            revealPage(containing: selectedWorkspaceId)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fleetCanvasPageCommand, object: tabManager)) { notification in
            switch FleetCanvasPageCommand.command(from: notification) {
            case .select(let number):
                let pageSet = currentPageSet()
                guard let index = FleetCanvasPageCommand.pageIndex(forNumber: number, pageCount: pageSet.pages.count) else { return }
                showPage(pageSet.pages[index].id)
            case .newPage:
                addPage()
            case .reveal(let workspaceId):
                revealPage(containing: workspaceId)
            case nil:
                break
            }
        }
    }

    private func board(pageSet: FleetCanvasPageSet) -> some View {
        GeometryReader { proxy in
            let workspaces = tabManager.tabs
            let selectedWorkspaceId = tabManager.selectedTabId
            let tree = resolvedTree(in: pageSet)
            let canvas = CGRect(origin: .zero, size: proxy.size)
                .insetBy(dx: Self.boardPadding, dy: Self.boardPadding)
            let solution = tree?.solve(in: canvas, spacing: Self.spacing) ?? .empty
            let workspacesById = Dictionary(
                workspaces.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let intent = dropIntent(solution: solution, tree: tree, canvas: canvas)

            ZStack(alignment: .topLeading) {
                FleetCanvasGlassSurface(depth: .canvas, colorScheme: appearance.chromeColorScheme)
                ForEach(solution.frames) { frame in
                    if let workspace = workspacesById[frame.workspaceId] {
                        card(
                            workspace: workspace,
                            selectedWorkspaceId: selectedWorkspaceId,
                            size: frame.rect.size,
                            dropEdge: groupEdge(in: intent, for: frame.workspaceId),
                            isInGroup: tree?.isInsideGroup(frame.workspaceId) ?? false,
                            pageCount: pageSet.pages.count,
                            pageIndex: pageSet.selectedPageIndex
                        )
                        .frame(width: frame.rect.width, height: frame.rect.height)
                        .offset(x: frame.rect.minX, y: frame.rect.minY)
                    }
                }
                ForEach(solution.dividers) { divider in
                    FleetCanvasResizeHandle(
                        axis: divider.axis == .horizontal ? .columns : .rows,
                        thickness: Self.spacing,
                        chromeInset: Self.cardChromeHeight,
                        onDrag: { delta in
                            applyDividerDrag(divider, delta: delta, tree: tree, committing: false)
                        },
                        onCommit: { delta in
                            applyDividerDrag(divider, delta: delta, tree: tree, committing: true)
                        },
                        onReset: { resetDivider(divider, tree: tree) }
                    )
                    .frame(width: divider.rect.width, height: divider.rect.height)
                    .offset(x: divider.rect.minX, y: divider.rect.minY)
                }
                if tree == nil {
                    emptyPage
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                // Insertion line for the resolved intent: a gap between members, or
                // one end of the board.
                if let insertion = insertionRect(for: intent, solution: solution, tree: tree, canvas: canvas) {
                    Capsule()
                        .fill(FleetCanvasTheme.reorderIndicator)
                        .frame(width: insertion.width, height: insertion.height)
                        .offset(x: insertion.minX, y: insertion.minY)
                        .allowsHitTesting(false)
                }
            }
            // One drop target for the whole board. Per-view drop areas cannot be
            // trusted here: cards and dividers are placed with `offset`, and each
            // divider carries an AppKit view that accepts hit testing so it can own
            // the resize cursor.
            .onReceive(NotificationCenter.default.publisher(for: FleetCanvasCardDropBridge.notificationName)) { notification in
                guard let report = FleetCanvasCardDropBridge.decode(notification) else { return }
                switch report.phase {
                case .hover:
                    guard let edge = report.edge else { return }
                    let intent = FleetCanvasDropIntent.group(workspaceId: report.workspaceId, edge: edge)
                    guard bridgedIntent != intent else { return }
                    bridgedIntent = intent
                case .exit:
                    bridgedIntent = nil
                case .perform:
                    guard let edge = report.edge, let tree else {
                        bridgedIntent = nil
                        return
                    }
                    let intent = FleetCanvasDropIntent.group(workspaceId: report.workspaceId, edge: edge)
                    bridgedIntent = nil
                    guard let draggedWorkspaceId else { return }
                    let updated = applying(intent, to: tree, draggedWorkspaceId: draggedWorkspaceId)
                    guard updated != tree else { return }
                    store(updated)
                    endWorkspaceDragRegistration()
                }
            }
            .onDrop(
                of: SidebarTabDragPayload.dropContentTypes,
                delegate: FleetCanvasBoardDropDelegate(
                    onLocationChange: { location in
                        guard dropLocation != location else { return }
                        dropLocation = location
                        if location == nil { endWorkspaceDragRegistration() }
                    },
                    onPerformDrop: { location in
                        commitDrop(
                            at: location,
                            solution: solution,
                            tree: tree,
                            canvas: canvas
                        )
                    }
                )
            )
        }
    }

    /// Intent for the current pointer position, or `nil` when no drag is over the
    /// board or the drop would change nothing.
    private func dropIntent(
        solution: FleetCanvasLayoutSolution,
        tree: FleetCanvasLayoutNode?,
        canvas: CGRect
    ) -> FleetCanvasDropIntent? {
        // A drop over a card's body arrives through the AppKit bridge; only the
        // seams, the board ends, and card headers reach SwiftUI directly.
        if let bridgedIntent, let tree, let draggedWorkspaceId {
            guard applying(bridgedIntent, to: tree, draggedWorkspaceId: draggedWorkspaceId) != tree else {
                return nil
            }
            return bridgedIntent
        }
        guard let dropLocation, let tree, let draggedWorkspaceId else { return nil }
        guard let intent = FleetCanvasDropResolver.intent(
            at: dropLocation,
            solution: solution,
            tree: tree,
            canvas: canvas,
            endThickness: Self.endThickness
        ) else { return nil }
        guard applying(intent, to: tree, draggedWorkspaceId: draggedWorkspaceId) != tree else { return nil }
        return intent
    }

    private func groupEdge(
        in intent: FleetCanvasDropIntent?,
        for workspaceId: UUID
    ) -> FleetCanvasLayoutEdge? {
        guard case let .group(targetId, edge) = intent, targetId == workspaceId else { return nil }
        return edge
    }

    /// Rectangle for the insertion line of a sibling drop.
    private func insertionRect(
        for intent: FleetCanvasDropIntent?,
        solution: FleetCanvasLayoutSolution,
        tree: FleetCanvasLayoutNode?,
        canvas: CGRect
    ) -> CGRect? {
        guard case let .sibling(path, index) = intent, let tree else { return nil }
        if let divider = solution.dividers.first(where: { $0.path == path && $0.leadingIndex + 1 == index }) {
            return divider.axis == .horizontal
                ? CGRect(x: divider.rect.midX - 1.5, y: divider.rect.minY + 6, width: 3, height: divider.rect.height - 12)
                : CGRect(x: divider.rect.minX + 6, y: divider.rect.midY - 1.5, width: divider.rect.width - 12, height: 3)
        }
        // A board end: draw along the canvas edge the drop would insert at.
        guard path == .root, let axis = tree.containerAxis else { return nil }
        let atStart = index == 0
        switch axis {
        case .horizontal:
            let x = atStart ? canvas.minX - 5 : canvas.maxX + 2
            return CGRect(x: x, y: canvas.minY + 6, width: 3, height: canvas.height - 12)
        case .vertical:
            let y = atStart ? canvas.minY - 5 : canvas.maxY + 2
            return CGRect(x: canvas.minX + 6, y: y, width: canvas.width - 12, height: 3)
        }
    }

    /// The tree that `intent` would produce.
    private func applying(
        _ intent: FleetCanvasDropIntent,
        to tree: FleetCanvasLayoutNode,
        draggedWorkspaceId: UUID
    ) -> FleetCanvasLayoutNode {
        switch intent {
        case let .sibling(path, index):
            return tree.moving(draggedWorkspaceId, intoContainerAt: path, atIndex: index)
        case let .group(targetId, edge):
            guard targetId != draggedWorkspaceId else { return tree }
            return tree.moving(draggedWorkspaceId, nextTo: targetId, edge: edge)
        }
    }

    /// Clears the shared drag registration so the portal stops passing hit
    /// testing through once the drag is over.
    private func endWorkspaceDragRegistration() {
        guard let draggedWorkspaceId else { return }
        AppDelegate.shared?.sidebarWorkspaceDragRegistry.end(workspaceId: draggedWorkspaceId)
    }

    private func commitDrop(
        at location: CGPoint,
        solution: FleetCanvasLayoutSolution,
        tree: FleetCanvasLayoutNode?,
        canvas: CGRect
    ) -> Bool {
        dropLocation = nil
        defer { endWorkspaceDragRegistration() }
        guard let tree,
              let draggedWorkspaceId,
              let intent = FleetCanvasDropResolver.intent(
                  at: location,
                  solution: solution,
                  tree: tree,
                  canvas: canvas,
                  endThickness: Self.endThickness
              )
        else { return false }
        let updated = applying(intent, to: tree, draggedWorkspaceId: draggedWorkspaceId)
        guard updated != tree else { return false }
        store(updated)
        return true
    }

    private func card(
        workspace: Workspace,
        selectedWorkspaceId: UUID?,
        size: CGSize,
        dropEdge: FleetCanvasLayoutEdge?,
        isInGroup: Bool,
        pageCount: Int,
        pageIndex: Int
    ) -> some View {
        let workspaceId = workspace.id
        return FleetWorkspaceCard(
            workspace: workspace,
            isSelected: workspaceId == selectedWorkspaceId,
            appearance: appearance,
            size: size,
            dropEdge: dropEdge,
            isMultiSelected: multiSelection.contains(workspaceId),
            isInGroup: isInGroup,
            multiSelectionCount: multiSelection.count,
            pageCount: pageCount,
            pageIndex: pageIndex,
            onSelect: { [weak workspace] in
                guard let workspace else { return }
                // A plain click is focus, so it also ends any grouping selection —
                // leaving a stale dashed ring around cards would make the next
                // context menu act on a selection the user forgot about.
                multiSelection.removeAll()
                tabManager.selectWorkspace(workspace)
            },
            onToggleMultiSelection: {
                if multiSelection.contains(workspaceId) {
                    multiSelection.remove(workspaceId)
                } else {
                    multiSelection.insert(workspaceId)
                }
            },
            onGroupSelection: { axis in
                groupMultiSelection(axis: axis, tree: currentTree())
            },
            onExitGroup: {
                guard let tree = currentTree() else { return }
                let updated = tree.liftingOutOfGroup(workspaceId)
                guard updated != tree else { return }
                store(updated)
            },
            onRenameCommit: { title in
                // Same mutation path as the sidebar, command palette, and CLI, so a
                // rename here also renames a mirrored remote tmux session and blocks
                // later auto-naming from overwriting it.
                tabManager.setCustomTitle(tabId: workspaceId, title: title, source: .user)
            },
            onRequestClose: { [weak workspace] in
                guard let workspace else { return }
                // Same path as the sidebar close button and the close shortcut, so a
                // pinned workspace still asks and a running process still warns.
                tabManager.closeWorkspaceWithConfirmation(workspace)
            },
            onMoveToPage: { pageIndex in
                let pageSet = currentPageSet()
                if let pageIndex {
                    guard pageSet.pages.indices.contains(pageIndex) else { return }
                    moveWorkspace(workspaceId, in: pageSet, to: pageSet.moving(workspaceId, toPage: pageSet.pages[pageIndex].id))
                } else {
                    moveWorkspace(workspaceId, in: pageSet, to: pageSet.movingToNewPage(workspaceId))
                }
            }
        )
        .equatable()
    }

    private func groupMultiSelection(axis: FleetCanvasSplitAxis, tree: FleetCanvasLayoutNode?) {
        guard let tree, multiSelection.count > 1 else { return }
        let updated = tree.grouping(Array(multiSelection), axis: axis)
        multiSelection.removeAll()
        guard updated != tree else { return }
        store(updated)
    }

    /// The pages in effect: what was stored (or the pre-pages tree as page 1),
    /// always reconciled against the window's current workspaces, since the pages
    /// outlive the workspaces they describe. With nothing stored, every
    /// workspace lands on one generated page.
    private func resolvedPageSet(for workspaceIds: [UUID]) -> FleetCanvasPageSet {
        let stored = pageSetCache.pageSet(in: storedPages, legacyTree: storedTree)
            ?? .singlePage(nil)
        return stored.reconciled(with: workspaceIds)
    }

    /// The selected page's tree: a live edit when a divider is being dragged,
    /// else the stored one.
    private func resolvedTree(in pageSet: FleetCanvasPageSet) -> FleetCanvasLayoutNode? {
        let pageWorkspaceIds = pageSet.selectedPage.tree?.workspaceIds ?? []
        return liveTree?.reconciled(with: pageWorkspaceIds) ?? pageSet.selectedPage.tree
    }

    /// The pages as of now, for closures. An equal card keeps the closures it was
    /// first given, so pages captured when they were built could be stale.
    private func currentPageSet() -> FleetCanvasPageSet {
        resolvedPageSet(for: tabManager.tabs.map(\.id))
    }

    /// The selected page's tree as of now, for card closures.
    private func currentTree() -> FleetCanvasLayoutNode? {
        resolvedTree(in: currentPageSet())
    }

    /// A page with no cards yet. Without this an empty page is a blank board
    /// that reads as broken rather than as a place to put work.
    private var emptyPage: some View {
        VStack(spacing: 10) {
            Text(String(localized: "fleetCanvas.pages.emptyTitle", defaultValue: "This page is empty"))
                .cmuxFont(size: 13, weight: .medium)
                .foregroundStyle(.secondary)
            Button(String(localized: "fleetCanvas.pages.newWorkspace", defaultValue: "New Workspace")) {
                // Same path as the New Workspace shortcut; the workspace joins the
                // selected page because new workspaces always do.
                tabManager.addWorkspace()
            }
            .controlSize(.regular)
        }
        .environment(\.colorScheme, appearance.chromeColorScheme)
    }

    /// The page bar, centered, with Chief's unread badge to its right. An
    /// invisible copy of the badge on the left keeps the page bar exactly where
    /// it sits without one; with a single page the badge is centered alone.
    @ViewBuilder
    private func bottomBar(pageSet: FleetCanvasPageSet) -> some View {
        let badge = chiefUnread.count > 0 ? chiefBadge : nil
        HStack(spacing: 8) {
            if pageSet.pages.count > 1 {
                if let badge {
                    badge.hidden().accessibilityHidden(true)
                }
                pageBar(pageSet: pageSet)
            }
            if let badge { badge }
        }
    }

    private var chiefBadge: FleetChiefUnreadBadge {
        FleetChiefUnreadBadge(
            count: chiefUnread.count,
            preview: chiefUnread.preview,
            colorScheme: appearance.chromeColorScheme,
            onOpen: { ChiefPanelController.shared.show(activate: true) }
        )
    }

    private func pageBar(pageSet: FleetCanvasPageSet) -> some View {
        FleetCanvasPageBar(
            items: pageSet.pages.enumerated().map { index, page in
                FleetCanvasPageBarItem(id: page.id, number: index + 1)
            },
            selectedPageId: pageSet.selectedPageId,
            colorScheme: appearance.chromeColorScheme,
            onSelect: { pageId in showPage(pageId) },
            onAdd: { addPage() },
            onRemove: { pageId in
                let updated = currentPageSet().removingPage(pageId)
                store(updated)
                focusVisibleWorkspace(in: updated)
            },
            onDropWorkspace: { workspaceId, pageId in
                endWorkspaceDragRegistration()
                let pageSet = currentPageSet()
                moveWorkspace(workspaceId, in: pageSet, to: pageSet.moving(workspaceId, toPage: pageId))
            }
        )
    }

    /// Commits a card's move to another page. Shared by the page bar's drop
    /// target and the card's Move to Page menu so both behave the same.
    private func moveWorkspace(_ workspaceId: UUID, in pageSet: FleetCanvasPageSet, to updated: FleetCanvasPageSet) {
        guard updated != pageSet else { return }
        multiSelection.remove(workspaceId)
        store(updated)
        focusVisibleWorkspace(in: updated)
    }

    private func addPage() {
        multiSelection.removeAll()
        store(currentPageSet().addingPage())
    }

    private func showPage(_ pageId: UUID) {
        let pageSet = currentPageSet()
        guard pageSet.selectedPageId != pageId else { return }
        let updated = pageSet.selectingPage(pageId)
        multiSelection.removeAll()
        store(updated)
        focusVisibleWorkspace(in: updated)
    }

    /// Moves keyboard focus onto the selected page when the focused workspace is
    /// not on it, so typing never goes to a terminal the board is not showing.
    private func focusVisibleWorkspace(in pageSet: FleetCanvasPageSet) {
        let visible = pageSet.selectedPage.tree?.workspaceIds ?? []
        guard let selected = tabManager.selectedTabId, !visible.contains(selected),
              let first = visible.first,
              let workspace = tabManager.tabs.first(where: { $0.id == first }) else { return }
        tabManager.selectWorkspace(workspace)
    }

    /// Brings the page holding a newly focused workspace into view, so the
    /// sidebar, `Next Workspace`, and the numbered shortcuts can reach any page.
    private func revealPage(containing workspaceId: UUID?) {
        guard let workspaceId else { return }
        let pageSet = currentPageSet()
        let updated = pageSet.selectingPage(containing: workspaceId)
        guard updated != pageSet else { return }
        multiSelection.removeAll()
        store(updated)
    }

    /// The dragged workspace, read from the drag pasteboard rather than from view
    /// state: the pasteboard is the one identity that survives a whole native drag
    /// session, including drags started in the sidebar.
    private var draggedWorkspaceId: UUID? {
        let raw = NSPasteboard(name: .drag).string(
            forType: NSPasteboard.PasteboardType(SidebarTabDragPayload.typeIdentifier)
        )
        return SidebarTabDragPayload.workspaceId(fromPasteboardString: raw)
    }

    private func applyDividerDrag(
        _ divider: FleetCanvasLayoutDivider,
        delta: CGFloat,
        tree: FleetCanvasLayoutNode?,
        committing: Bool
    ) {
        guard let tree else { return }
        // The gesture reports cumulative translation, so every sample is measured
        // from the weights as of the drag's start.
        let base = dragBaseFractions ?? divider.fractions
        if dragBaseFractions == nil { dragBaseFractions = base }
        guard let updatedFractions = FleetCanvasLayoutWeightDrag.adjusted(
            fractions: base,
            leadingIndex: divider.leadingIndex,
            delta: delta,
            usableLength: divider.usableLength
        ) else { return }
        let updated = tree.settingWeights(updatedFractions, at: divider.path)
        guard committing else {
            liveTree = updated
            return
        }
        dragBaseFractions = nil
        store(updated)
    }

    private func resetDivider(_ divider: FleetCanvasLayoutDivider, tree: FleetCanvasLayoutNode?) {
        guard let tree else { return }
        dragBaseFractions = nil
        store(tree.evenlyDistributing(at: divider.path))
    }

    private func store(_ tree: FleetCanvasLayoutNode) {
        store(currentPageSet().replacingSelectedTree(tree))
    }

    private func store(_ pageSet: FleetCanvasPageSet) {
        liveTree = nil
        storedPages = FleetCanvasPageStore.encode(pageSet)
        syncWorkspaceOrder(to: pageSet.workspaceOrder)
    }

    /// Pushes the board's visual order back into the workspace list.
    ///
    /// Without this the board grows a second, private ordering: the canvas reads
    /// page by page, left-to-right off each layout tree, while `Next Workspace`, the numbered
    /// selection shortcuts, and the sidebar all cycle through `tabManager.tabs`.
    /// Rearranging cards then makes "next" jump to whatever is visually left,
    /// because the two orders have drifted apart. One order, owned by the tab
    /// manager, is the only way those stay honest.
    ///
    /// The reorder goes through the shared batch API so pinned-workspace and group
    /// placement rules still apply; a rejected plan simply leaves the list as it
    /// was rather than forcing an illegal order.
    private func syncWorkspaceOrder(to layoutOrder: [UUID]) {
        guard layoutOrder != tabManager.tabs.map(\.id) else { return }
        _ = tabManager.reorderWorkspaces(orderedWorkspaceIds: layoutOrder)
    }
}
