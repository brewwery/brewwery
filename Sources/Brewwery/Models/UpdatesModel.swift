import BrewweryCore
import SwiftUI

/// Immutable contents of the confirmation. Never rebuild the target list from mutable checkboxes.
struct UpgradeSelection: Equatable {
    let items: [OutdatedPackage]
    let commands: [HomebrewCommand]
    let installation: HomebrewInstallation

    fileprivate init?(_ rows: [OutdatedPackage], installation: HomebrewInstallation) {
        self.installation = installation
        var seen = Set<OutdatedPackage.ID>()
        items = rows.filter { seen.insert($0.id).inserted }
        guard !items.isEmpty, items.allSatisfy({ $0.pinned != true }) else { return nil }
        var groups: [HomebrewCommand] = []
        for kind in [PackageKind.formula, .cask] {
            let names = items.filter { $0.kind == kind }.map(\.name)
            guard !names.isEmpty else { continue }
            let command = HomebrewCommand.upgradeSelected(kind: kind, names: names)
            guard (try? command.arguments()) != nil else { return nil }
            groups.append(command)
        }
        commands = groups
    }
}

/// `hooks/use-updates.ts` — the outdated list and the `brew update` / `brew upgrade`
/// distinction.
@MainActor
@Observable
final class UpdatesModel {
    enum Filter: CaseIterable {
        case all, formulae, casks, pinned, ignored

        func label(ignoredCount: Int) -> LocalizedStringResource {
            switch self {
            case .all: "All"
            case .formulae: "Formulae"
            case .casks: "Casks"
            case .pinned: "Pinned"
            case .ignored: ignoredCount > 0 ? "Ignored (\(ignoredCount))" : "Ignored"
            }
        }
    }

    private(set) var updates: [OutdatedPackage] = []
    private(set) var isLoading = true
    private(set) var error: BrewweryError?
    private(set) var lastChecked: Date?
    /// Silent failures preserve the last good counts, but not actionable menu rows.
    private(set) var lastReadFailed = false
    private(set) var selectedIDs = Set<OutdatedPackage.ID>()
    var filter: Filter = .all { didSet { trimSelection() } }
    var query = "" { didSet { trimSelection() } }
    private var reviewItems: Set<OutdatedPackage>?
    private(set) var isCheckingRemaining = false
    private(set) var refreshGeneration = 0
    private(set) var installation: HomebrewInstallation?

    private let client: HomebrewClient
    private let operations: OperationCoordinator
    private let ignored: IgnoredUpdateStore

    init(client: HomebrewClient, operations: OperationCoordinator, ignored: IgnoredUpdateStore) {
        self.client = client
        self.operations = operations
        self.ignored = ignored
    }

    func rule(for row: OutdatedPackage) -> IgnoredUpdateStore.Rule? {
        guard let installation else { return nil }
        return ignored.rule(for: row, in: installation)
    }

    enum VisibilityAction {
        case ignoreVersion, snooze, restore
    }

    func setVisibility(_ action: VisibilityAction, for row: OutdatedPackage) {
        guard canEditSelection, let installation, updates.contains(row) else { return }
        switch action {
        case .ignoreVersion where isAvailable(row): ignored.ignoreVersion(row, in: installation)
        case .snooze where isAvailable(row): ignored.snooze(row, in: installation)
        case .restore: ignored.restore(row, in: installation)
        default: return
        }
        trimSelection()
    }

    func retryIgnoredUpdates() async {
        guard ignored.persistenceError != nil else { return }
        await ignored.retryPersistence()
        if let installation { ignored.reconcile(updates, in: installation) }
        trimSelection()
    }

    private func isAvailable(_ row: OutdatedPackage) -> Bool {
        row.pinned != true && rule(for: row) == nil
    }

    /// The number the Dock badge, the sidebar, the status bar and the menu bar all show.
    /// Keeping them on one property is what stops them from disagreeing.
    var availableUpdates: some Collection<OutdatedPackage> { updates.lazy.filter { self.isAvailable($0) } }
    var count: Int { availableUpdates.count }
    var ignoredCount: Int { updates.count { rule(for: $0) != nil } }
    var pinnedCount: Int { updates.count { $0.pinned == true && rule(for: $0) == nil } }
    var formulaeCount: Int { availableUpdates.count { $0.kind == .formula } }
    var casksCount: Int { availableUpdates.count { $0.kind == .cask } }

    var isReviewingRemaining: Bool { reviewItems != nil }
    var reviewIsEmpty: Bool { reviewItems?.isEmpty == true }
    var hasFilter: Bool {
        isReviewingRemaining || filter != .all || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var visibleUpdates: [OutdatedPackage] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return updates.filter { row in
            guard reviewItems?.contains(row) != false,
                  term.isEmpty || row.name.localizedCaseInsensitiveContains(term) else { return false }
            let hidden = rule(for: row) != nil
            switch filter {
            case .all: return !hidden
            case .formulae: return !hidden && row.kind == .formula
            case .casks: return !hidden && row.kind == .cask
            case .pinned: return !hidden && row.pinned == true
            case .ignored: return hidden
            }
        }
    }

    private var selectableIDs: Set<OutdatedPackage.ID> {
        Set(visibleUpdates.lazy.filter { self.isAvailable($0) }.map(\.id))
    }

    private var canEditSelection: Bool {
        !isLoading && !operations.isRunning && error == nil && ignored.persistenceError == nil
    }

    var canSelectAll: Bool { !selectableIDs.isSubset(of: selectedIDs) }
    var canUpgradeAll: Bool { canEditSelection && !hasFilter && count > 0 && selectedIDs.isEmpty }

    func selectAllVisible() {
        guard canEditSelection else { return }
        selectedIDs = selectableIDs
    }

    // A change of filter must never leave hidden rows in the next confirmation.
    private func trimSelection() {
        guard !selectedIDs.isEmpty else { return }
        selectedIDs.formIntersection(selectableIDs)
    }

    func showAllUpdates() {
        reviewItems = nil
        filter = .all
        query = ""
    }

    func setSelected(_ selected: Bool, for row: OutdatedPackage) {
        guard canEditSelection else { return }
        if selected {
            guard selectableIDs.contains(row.id) else { return }
            selectedIDs.insert(row.id)
        } else {
            selectedIDs.remove(row.id)
        }
    }

    func clearSelection() { selectedIDs.removeAll() }

    func invalidate() {
        refreshGeneration += 1
        installation = nil
        clearSelection()
        showAllUpdates()
        updates = []
        error = nil
        lastChecked = nil
        lastReadFailed = false
        isLoading = false
    }

    func singleUpgradeForConfirmation(_ row: OutdatedPackage) -> UpgradeSelection? {
        guard canEditSelection, !isReviewingRemaining, let installation,
              visibleUpdates.contains(row), isAvailable(row) else { return nil }
        return UpgradeSelection([row], installation: installation)
    }

    func selectionForConfirmation() -> UpgradeSelection? {
        guard canEditSelection, let installation else { return nil }
        return UpgradeSelection(visibleUpdates.filter { selectedIDs.contains($0.id) && isAvailable($0) }, installation: installation)
    }

    /// Freeze only the eligible names shown at confirmation, never a bare brew upgrade.
    func upgradeAllForConfirmation() -> UpgradeSelection? {
        guard canUpgradeAll, let installation else { return nil }
        return UpgradeSelection(Array(availableUpdates), installation: installation)
    }

    /// Only the freshly read rows can become a selection. The receipt is a scope, never a command.
    func reviewRemaining(_ remaining: RemainingUpgrade) async -> Bool {
        guard !isCheckingRemaining, !operations.isRunning, ignored.persistenceError == nil else { return false }
        isCheckingRemaining = true
        defer { isCheckingRemaining = false }
        clearSelection()
        let refreshed = await HomebrewInstallation.$expected.withValue(remaining.installation) {
            await reload(silently: false)
        }
        guard refreshed, !Task.isCancelled, !operations.isRunning,
              installation == remaining.installation else { return false }
        let matching = Set(remaining.items).intersection(availableUpdates)
        guard !matching.isEmpty else { return true }
        showAllUpdates()
        reviewItems = matching
        selectAllVisible()
        return true
    }

    /// A newly hidden, pinned, removed or changed target requires a fresh confirmation.
    func revalidate(_ selection: UpgradeSelection, excluding completed: Set<PackageKind>) async -> Bool {
        guard installation == selection.installation, await reload(silently: true) else { return false }
        return stillAvailable(selection, excluding: completed)
    }

    func stillAvailable(_ selection: UpgradeSelection, excluding completed: Set<PackageKind> = []) -> Bool {
        installation == selection.installation && ignored.persistenceError == nil
            && Set(availableUpdates).isSuperset(of: selection.items.filter { !completed.contains($0.kind) })
    }

    /// Reads the outdated list. This does **not** refresh Homebrew's metadata.
    ///
    /// A `silent` refresh leaves `isLoading` alone and keeps the previous list on screen
    /// if it fails: it is what the periodic background check uses, and a page the user is
    /// reading should not flash a skeleton at every check. Background notifications
    /// must distinguish a successful read from the last good data kept on screen.
    @discardableResult
    func refresh(silently: Bool = false, source: Result<HomebrewInstallation, BrewweryError>? = nil) async -> Bool {
        await reload(silently: silently, initialSource: source)
    }

    private func reload(silently: Bool, initialSource: Result<HomebrewInstallation, BrewweryError>? = nil) async -> Bool {
        refreshGeneration += 1
        let generation = refreshGeneration
        if !silently { isLoading = true }
        error = nil
        // Cleared either way: a silent refresh does not raise the skeleton, but once it has
        // answered, the page is no longer loading.
        defer { if generation == refreshGeneration { isLoading = false } }

        do {
            let source: HomebrewInstallation
            if let initialSource { source = try initialSource.get() }
            else { source = try await client.detector.installation() }
            let fresh = try await HomebrewInstallation.$expected.withValue(source) {
                try await client.outdated()
            }
            guard generation == refreshGeneration else { return false }
            if installation != source {
                clearSelection()
                reviewItems = nil
            }
            installation = source
            ignored.reconcile(fresh, in: source)
            updates = fresh
            // An empty review must not fall back to an unrestricted list on a background refresh.
            reviewItems?.formIntersection(availableUpdates)
            trimSelection()
            lastChecked = Date()
            lastReadFailed = false
            return true
        } catch {
            guard generation == refreshGeneration else { return false }
            let failure = BrewweryError.unknown(error)
            lastReadFailed = true
            if !silently || lastChecked == nil { self.error = failure }
            Log.updates.notice("Background outdated check failed: \(failure.code.rawValue, privacy: .public)")
            return false
        }
    }

    /// `brew update` — refreshes Homebrew's own metadata, never the installed packages.
    /// Returns the command output so the caller can log it.
    func updateMetadata(historyID: UUID? = nil) async -> Result<ProcessOutput, BrewweryError> {
        do {
            let output = try await operations.runBuffered(.update, historyID: historyID)
            return .success(output)
        } catch {
            self.error = error
            return .failure(error)
        }
    }
}
