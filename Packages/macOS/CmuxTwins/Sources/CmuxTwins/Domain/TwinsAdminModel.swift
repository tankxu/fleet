import Foundation
import Observation

/// The Twins page's coordinator: the registry, the list's live status, and
/// which page (list, a twin's detail, the new-twin wizard) is showing.
@MainActor
@Observable
public final class TwinsAdminModel {
    /// Which page is visible.
    public enum Route: Equatable, Sendable {
        /// The list.
        case list
        /// One twin.
        case detail(String)
        /// The new-twin wizard.
        case wizard
        /// Register an existing twin.
        case importTwin
    }

    /// Visible page.
    public var route: Route = .list
    /// Rows in registry order.
    public private(set) var rows: [TwinListRow] = []
    /// Registry load problem.
    public private(set) var registryIssue: TwinAdminIssue?
    /// The open detail page's model.
    public private(set) var detail: TwinDetailModel?
    /// The open wizard's model.
    public private(set) var wizard: TwinWizardModel?
    /// The open import page's model.
    public private(set) var importer: TwinImportModel?
    /// Where this build keeps the registry (shown in the empty state).
    public var registryPath: String { services.location.registryURL.path }
    /// Whether this is a dev build's private registry.
    public var isDevLocation: Bool { !services.location.isRelease }

    @ObservationIgnored private let services: TwinServices
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    /// Creates the model.
    public init(services: TwinServices) {
        self.services = services
    }

    /// Reloads the registry and every row's status.
    public func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in await self?.reload() }
    }

    /// Opens a twin.
    public func open(_ id: String) {
        guard let entry = rows.first(where: { $0.id == id })?.entry else { return }
        let model = TwinDetailModel(entry: entry, services: services)
        detail = model
        route = .detail(id)
        model.refreshAll()
    }

    /// Opens the wizard.
    public func startWizard() {
        wizard = TwinWizardModel(services: services, existing: rows.map(\.entry)) { [weak self] _ in
            self?.refresh()
        }
        route = .wizard
    }

    /// Opens the import page.
    public func startImport() {
        importer = TwinImportModel(services: services, existing: rows.map(\.entry)) { [weak self] _ in
            self?.refresh()
        }
        route = .importTwin
    }

    /// Back to the list; drops page models (and with them any secret still typed in).
    public func showList() {
        wizard?.discardSecrets()
        wizard = nil
        importer = nil
        detail?.discardSecrets()
        detail = nil
        route = .list
        refresh()
    }

    /// Stops background work (panel hidden).
    public func suspend() {
        refreshTask?.cancel()
    }

    private func reload() async {
        let registry: TwinRegistry
        do {
            registry = try await services.registry.load()
            registryIssue = nil
        } catch {
            registryIssue = TwinAdminIssue(error)
            rows = []
            return
        }
        rows = registry.twins.map { entry in
            var row = rows.first { $0.id == entry.id } ?? TwinListRow(entry: entry)
            row.entry = entry
            row.isLoading = true
            return row
        }
        await withTaskGroup(of: TwinListRow.self) { group in
            for row in rows {
                let services = services
                group.addTask { await Self.status(for: row.entry, services: services) }
            }
            for await row in group {
                guard !Task.isCancelled else { return }
                if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = row }
            }
        }
    }

    nonisolated private static func status(for entry: TwinRegistryEntry, services: TwinServices) async -> TwinListRow {
        var row = TwinListRow(entry: entry)
        row.isLoading = false
        let scripts = services.scripts(for: entry)
        do {
            row.launchdLoaded = try await scripts.launchdStatus().loaded
        } catch {
            // Untrusted code / exit 3: say so on the row; no further script runs for it.
            row.issue = TwinAdminIssue(error)
            if error is TwinCodeTrustFailure || (error as? TwinScriptFailure)?.isIntegrityRefusal == true { return row }
        }
        guard let client = try? services.client(for: entry) else {
            row.issue = .api(.badPort)
            return row
        }
        let responding = await client.isResponding()
        row.healthResponding = responding
        if responding {
            do {
                let health = try await client.health()
                row.channels = health.channels
                row.slotsTotal = health.slotSummary.reduce(0) { $0 + $1.total }
                row.slotsBusy = health.slotSummary.reduce(0) { $0 + $1.busy }
                row.slotsIsolated = health.slotSummary.reduce(0) { $0 + $1.isolated }
                row.latestTask = try await client.tasks().max { $0.id < $1.id }
                return row
            } catch {
                row.issue = TwinAdminIssue(error)
            }
        }
        // Gatekeeper down (or no owner token): read slots and tasks from disk via cli.js status.
        if let offline = try? await scripts.offlineStatus() {
            row.slotsTotal = offline.slots.count
            row.slotsBusy = offline.slots.filter(\.busy).count
            row.slotsIsolated = offline.slots.filter(\.isolated).count
            row.latestTask = row.latestTask ?? offline.recentTasks.max { $0.id < $1.id }
        }
        return row
    }
}
