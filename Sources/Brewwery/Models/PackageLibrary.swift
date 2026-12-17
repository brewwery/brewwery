import BrewweryCore
import SwiftUI

/// Installed formulae, casks and leaves.
///
/// Replaces the legacy Zustand `package-store` plus `hooks/use-packages.ts`. Shared by the
/// Dashboard, Packages, Casks, Discover, Search and Favorites screens so the installed
/// state they show cannot diverge.
@MainActor
@Observable
final class PackageLibrary {
    private(set) var formulae: [Formula] = []
    private(set) var casks: [Cask] = []
    private(set) var leaves: Set<String> = []
    /// Formulae held with `brew pin`, lower-cased.
    private(set) var pinned: Set<String> = []

    private(set) var formulaeError: BrewweryError?
    private(set) var casksError: BrewweryError?
    private(set) var isLoadingFormulae = true
    private(set) var isLoadingCasks = true

    private let client: HomebrewClient
    private var formulaGeneration = 0
    private var caskGeneration = 0
    private var pinGeneration = 0

    func invalidate() {
        formulaGeneration += 1
        caskGeneration += 1
        pinGeneration += 1
        formulae = []
        casks = []
        leaves = []
        pinned = []
        formulaeError = nil
        casksError = nil
        isLoadingFormulae = false
        isLoadingCasks = false
    }

    init(client: HomebrewClient) {
        self.client = client
    }

    var isLoading: Bool { isLoadingFormulae || isLoadingCasks }

    func error(for kind: PackageKind) -> BrewweryError? {
        kind == .formula ? formulaeError : casksError
    }

    func isLoading(_ kind: PackageKind) -> Bool {
        kind == .formula ? isLoadingFormulae : isLoadingCasks
    }

    @discardableResult
    func loadFormulae() async -> [Formula]? {
        formulaGeneration += 1
        let generation = formulaGeneration
        isLoadingFormulae = true
        defer { if generation == formulaGeneration { isLoadingFormulae = false } }

        do {
            let fresh = try await client.installedFormulae()
            guard generation == formulaGeneration else { return nil }
            formulae = fresh
            formulaeError = nil
            // Leaves only make sense once the formula list loaded; a failure here is not
            // worth failing the page over, so it degrades the filter rather than the list.
            let currentLeaves = try? await client.leaves()
            guard generation == formulaGeneration else { return nil }
            leaves = Set(currentLeaves?.map { $0.lowercased() } ?? [])
            await reloadPinned()
            return generation == formulaGeneration ? fresh : nil
        } catch {
            if generation == formulaGeneration { formulaeError = error }
            return nil
        }
    }

    func isPinned(_ formula: Formula) -> Bool {
        pinned.contains(formula.name.lowercased()) || formula.fullName.map { pinned.contains($0.lowercased()) } == true
    }

    func isPinned(name: String) -> Bool {
        pinned.contains(name.lowercased())
    }

    /// Re-reads only the pinned list, after a pin or unpin.
    func reloadPinned() async {
        pinGeneration += 1
        let generation = pinGeneration
        let formulaRequest = formulaGeneration
        let fresh = try? await client.pinnedFormulae()
        guard generation == pinGeneration, formulaRequest == formulaGeneration else { return }
        pinned = Set(fresh?.map { $0.lowercased() } ?? [])
    }

    @discardableResult
    func loadCasks() async -> [Cask]? {
        caskGeneration += 1
        let generation = caskGeneration
        isLoadingCasks = true
        defer { if generation == caskGeneration { isLoadingCasks = false } }

        do {
            let fresh = try await client.installedCasks()
            guard generation == caskGeneration else { return nil }
            casks = fresh
            casksError = nil
            return fresh
        } catch {
            if generation == caskGeneration { casksError = error }
            return nil
        }
    }

    @discardableResult
    func loadAll() async -> (formulae: [Formula]?, casks: [Cask]?) {
        async let formulae = loadFormulae()
        async let casks = loadCasks()
        return await (formulae, casks)
    }

    /// `isPackageInstalled` — case-insensitive lookup against the installed caches.
    func isInstalled(name: String, kind: PackageKind) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return switch kind {
        case .formula: formulae.contains { $0.name.lowercased() == normalized }
        case .cask: casks.contains { $0.token.lowercased() == normalized }
        }
    }

    /// `packageDisplayName` — the friendlier label when the package is installed.
    func displayName(for name: String, kind: PackageKind) -> String {
        let normalized = name.lowercased()
        return switch kind {
        case .formula:
            formulae.first { $0.name.lowercased() == normalized }?.fullName ?? name
        case .cask:
            casks.first { $0.token.lowercased() == normalized }?.name?.first ?? name
        }
    }

    func installedVersion(for name: String, kind: PackageKind) -> String? {
        let normalized = name.lowercased()
        return switch kind {
        case .formula: formulae.first { $0.name.lowercased() == normalized }?.installedVersion
        case .cask: casks.first { $0.token.lowercased() == normalized }?.installedVersion
        }
    }

    func isLeaf(_ formula: Formula) -> Bool {
        leaves.contains(formula.name.lowercased())
    }
}
