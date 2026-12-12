import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite("Fleet canvas pages")
struct FleetCanvasPageSetTests {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let d = UUID()

    private func twoPages() -> FleetCanvasPageSet {
        FleetCanvasPageSet(pages: [
            FleetCanvasPage(id: UUID(), tree: .container(axis: .horizontal, members: [.workspace(a), .workspace(b)], weights: [1, 1])),
            FleetCanvasPage(id: UUID(), tree: .workspace(c)),
        ])
    }

    @Test("A board stored before pages becomes page 1 with its layout intact")
    func legacyTreeMigratesToFirstPage() throws {
        let tree = FleetCanvasLayoutNode.container(axis: .vertical, members: [.workspace(a), .workspace(b)], weights: [0.3, 0.7])
        let pageSet = try #require(
            FleetCanvasPageStore.pageSet(in: "", legacyTree: FleetCanvasLayoutTreeStore.encode(tree))
        )
        #expect(pageSet.pages.count == 1)
        #expect(pageSet.selectedPage.tree == tree)
        // Stable across decodes, so an unsaved migration does not churn the page id.
        #expect(FleetCanvasPageStore.pageSet(in: "", legacyTree: FleetCanvasLayoutTreeStore.encode(tree)) == pageSet)
    }

    @Test("Pages round-trip, and stored junk cannot leave the set empty")
    func storeRoundTripsAndRepairs() throws {
        let pageSet = twoPages().addingPage()
        #expect(FleetCanvasPageStore.pageSet(in: FleetCanvasPageStore.encode(pageSet), legacyTree: "") == pageSet)

        let empty = try #require(FleetCanvasPageStore.pageSet(in: #"{"pages":[]}"#, legacyTree: ""))
        #expect(empty.pages.count == 1)
        #expect(empty.selectedPageId == empty.pages[0].id)
        #expect(FleetCanvasPageStore.pageSet(in: "not json", legacyTree: "") == nil)
    }

    @Test("New workspaces join the selected page; closed ones leave their page")
    func reconcilePlacesNewWorkspacesOnSelectedPage() {
        let pageSet = twoPages()
        let onSecond = pageSet.selectingPage(pageSet.pages[1].id)
        let reconciled = onSecond.reconciled(with: [a, c, d])
        #expect(reconciled.pages[0].tree == .workspace(a))
        #expect(reconciled.pages[1].tree?.workspaceIds == [c, d])
        #expect(reconciled.workspaceOrder == [a, c, d])
    }

    @Test("An empty board lays every workspace out on one page")
    func emptyBoardGeneratesLayout() {
        let reconciled = FleetCanvasPageSet.singlePage(nil).reconciled(with: [a, b])
        #expect(reconciled.selectedPage.tree?.workspaceIds == [a, b])
    }

    @Test("A workspace stored on two pages keeps only the first")
    func duplicateKeepsFirstPage() {
        let pageSet = FleetCanvasPageSet(pages: [
            FleetCanvasPage(id: UUID(), tree: .workspace(a)),
            FleetCanvasPage(id: UUID(), tree: .container(axis: .horizontal, members: [.workspace(a), .workspace(b)], weights: [1, 1])),
        ])
        let reconciled = pageSet.reconciled(with: [a, b])
        #expect(reconciled.pages[0].tree == .workspace(a))
        #expect(reconciled.pages[1].tree == .workspace(b))
    }

    @Test("Moving a card to another page keeps the current page selected")
    func movingToPage() {
        let pageSet = twoPages()
        let moved = pageSet.moving(b, toPage: pageSet.pages[1].id)
        #expect(moved.pages[0].tree == .workspace(a))
        #expect(moved.pages[1].tree?.workspaceIds == [c, b])
        #expect(moved.selectedPageId == pageSet.pages[0].id)
        #expect(moved.moving(b, toPage: pageSet.pages[1].id) == moved)
    }

    @Test("Deleting a page keeps its workspaces on the neighbouring page")
    func removingPageKeepsWorkspaces() {
        let pageSet = twoPages()
        let onSecond = pageSet.selectingPage(pageSet.pages[1].id)

        let removedSecond = onSecond.removingPage(pageSet.pages[1].id)
        #expect(removedSecond.pages.count == 1)
        #expect(removedSecond.pages[0].tree?.workspaceIds == [a, b, c])
        #expect(removedSecond.selectedPageId == pageSet.pages[0].id)

        let removedFirst = pageSet.removingPage(pageSet.pages[0].id)
        #expect(removedFirst.pages[0].tree?.workspaceIds == [c, a, b])

        let single = FleetCanvasPageSet.singlePage(.workspace(a))
        #expect(single.removingPage(single.pages[0].id) == single)
    }

    @Test("Moving a card to a new page adds the page without leaving this one")
    func movingToNewPage() {
        let pageSet = twoPages()
        let newPageId = UUID()
        let moved = pageSet.movingToNewPage(b, newPageId: newPageId)
        #expect(moved.pages.map(\.id) == pageSet.pages.map(\.id) + [newPageId])
        #expect(moved.pages[2].tree == .workspace(b))
        #expect(moved.pages[0].tree == .workspace(a))
        #expect(moved.selectedPageId == pageSet.selectedPageId)
    }

    @Test("Adding a page selects an empty page")
    func addingPageSelectsIt() {
        let pageSet = twoPages()
        let added = pageSet.addingPage()
        #expect(added.pages.count == 3)
        #expect(added.selectedPageIndex == 2)
        #expect(added.selectedPage.tree == nil)
    }

    @Test("Focusing a workspace selects its page")
    func selectingPageContainingWorkspace() {
        let pageSet = twoPages()
        #expect(pageSet.selectingPage(containing: c).selectedPageId == pageSet.pages[1].id)
        #expect(pageSet.selectingPage(containing: d) == pageSet)
    }

    @Test("Only the selected page's workspaces may render terminals")
    func visibleWorkspacesAreTheSelectedPage() {
        let pageSet = twoPages()
        let raw = FleetCanvasPageStore.encode(pageSet.selectingPage(pageSet.pages[1].id))
        #expect(FleetCanvasPageStore.visibleWorkspaceIds(storedPages: raw, legacyTree: "", workspaceIds: [a, b, c]) == [c])
        // Nothing stored yet: one generated page holds everything.
        #expect(FleetCanvasPageStore.visibleWorkspaceIds(storedPages: "", legacyTree: "", workspaceIds: [a, b]) == [a, b])
    }

    @Test("Only a workspace opening onto an empty page is welcomed")
    func welcomeOnlyOnEmptyPage() throws {
        let suite = "FleetCanvasPageSetTests.welcome.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: FleetCanvasSettings.enabledKey)

        let onEmptyPage = twoPages().addingPage()
        defaults.set(FleetCanvasPageStore.encode(onEmptyPage), forKey: FleetCanvasPageStore.defaultsKey)
        #expect(!FleetCanvasPageStore.selectedPageHasWorkspaces(in: defaults, workspaceIds: [a, b, c]))

        let onFirstPage = twoPages()
        defaults.set(FleetCanvasPageStore.encode(onFirstPage), forKey: FleetCanvasPageStore.defaultsKey)
        #expect(FleetCanvasPageStore.selectedPageHasWorkspaces(in: defaults, workspaceIds: [a, b, c]))

        defaults.set(false, forKey: FleetCanvasSettings.enabledKey)
        #expect(!FleetCanvasPageStore.selectedPageHasWorkspaces(in: defaults, workspaceIds: [a, b, c]))
    }

    @Test("Page numbers select pages, with 9 meaning the last")
    func pageNumbersMapToPages() {
        #expect(FleetCanvasPageCommand.pageIndex(forNumber: 1, pageCount: 3) == 0)
        #expect(FleetCanvasPageCommand.pageIndex(forNumber: 3, pageCount: 3) == 2)
        #expect(FleetCanvasPageCommand.pageIndex(forNumber: 4, pageCount: 3) == nil)
        #expect(FleetCanvasPageCommand.pageIndex(forNumber: 9, pageCount: 3) == 2)
        #expect(FleetCanvasPageCommand.pageIndex(forNumber: 0, pageCount: 3) == nil)
    }

    @Test("A card pulled onto this page from another leaves the other page")
    func replacingSelectedTreeTakesCardsOffOtherPages() {
        let pageSet = twoPages()
        let tree = FleetCanvasLayoutNode.container(axis: .horizontal, members: [.workspace(a), .workspace(b), .workspace(c)], weights: [1, 1, 1])
        let updated = pageSet.replacingSelectedTree(tree)
        #expect(updated.pages[0].tree == tree)
        #expect(updated.pages[1].tree == nil)
    }
}
