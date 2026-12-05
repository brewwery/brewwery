import BrewweryCore
import SwiftUI

/// Immutable contents of the confirmation. Never rebuild the target list from mutable checkboxes.
struct UpgradeSelection: Equatable {
    let items: [OutdatedPackage]
    let commands: [HomebrewCommand]

    fileprivate init?(_ rows: [OutdatedPackage]) {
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
    private(set) var updates: [OutdatedPackage] = []
    private(set) var isLoading = true
    private(set) var error: BrewweryError?
    private(set) var lastChecked: Date?
    private(set) var selectedIDs = Set<OutdatedPackage.ID>()
    private var refreshGeneration = 0

    private let client: HomebrewClient
    private let operations: OperationCoordinator

    init(client: HomebrewClient, operations: OperationCoordinator? = nil) {
        self.client = client
        self.operations = operations ?? OperationCoordinator(client: client)
    }

    /// The number the Dock badge, the sidebar, the status bar and the menu bar all show.
    /// Keeping them on one property is what stops them from disagreeing.
    ///
    /// Pinned formulae are left out: pinning says "leave this alone", and a badge that
    /// counts them could never reach zero.
    var count: Int { updates.count { $0.pinned != true } }
    var pinnedCount: Int { updates.count { $0.pinned == true } }
    var formulaeCount: Int { updates.count { $0.kind == .formula } }
    var casksCount: Int { updates.count { $0.kind == .cask } }

    func setSelected(_ selected: Bool, for row: OutdatedPackage) {
        guard !operations.isRunning else { return }
        if selected {
            guard updates.contains(where: { $0.id == row.id && $0.pinned != true }) else { return }
            selectedIDs.insert(row.id)
        } else {
            selectedIDs.remove(row.id)
        }
    }

    func clearSelection() { selectedIDs.removeAll() }

    func selectionForConfirmation() -> UpgradeSelection? {
        guard !isLoading, error == nil else { return nil }
        return UpgradeSelection(updates.filter { selectedIDs.contains($0.id) })
    }

    /// A newly pinned, removed or changed target requires a new confirmation, not a partial substitute.
    func revalidate(_ selection: UpgradeSelection) async -> Bool {
        guard await reload(silently: true) else { return false }
        return Set(updates).isSuperset(of: selection.items)
    }

    /// Reads the outdated list. This does **not** refresh Homebrew's metadata.
    ///
    /// A `silent` refresh leaves `isLoading` alone and keeps the previous list on screen
    /// if it fails: it is what the periodic background check uses, and a page the user is
    /// reading should not flash a skeleton every half hour.
    func refresh(silently: Bool = false) async {
        _ = await reload(silently: silently)
    }

    private func reload(silently: Bool) async -> Bool {
        refreshGeneration += 1
        let generation = refreshGeneration
        if !silently { isLoading = true }
        error = nil
        // Cleared either way: a silent refresh does not raise the skeleton, but once it has
        // answered, the page is no longer loading.
        defer { if generation == refreshGeneration { isLoading = false } }

        do {
            let fresh = try await client.outdated()
            guard generation == refreshGeneration else { return false }
            updates = fresh
            selectedIDs.formIntersection(fresh.lazy.filter { $0.pinned != true }.map(\.id))
            lastChecked = Date()
            return true
        } catch {
            guard generation == refreshGeneration else { return false }
            if !silently { self.error = error }
            Log.updates.notice("Background outdated check failed: \(error.code.rawValue, privacy: .public)")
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
