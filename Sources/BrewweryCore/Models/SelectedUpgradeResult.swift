import Foundation

/// A read-only record of the old versions, not permission to run an upgrade.
public struct RemainingUpgrade: Hashable, Codable, Sendable {
    public let installation: HomebrewInstallation
    public let items: [OutdatedPackage]

    /// A filtered view can narrow the receipt but must never add a target to it.
    public func restricted(to results: [SelectedUpgradeResult]) -> Self? {
        Self(installation: installation, selection: items, results: results)
    }

    init?(installation: HomebrewInstallation, selection: [OutdatedPackage], results: [SelectedUpgradeResult]) {
        let remaining = Set(results.compactMap { result -> String? in
            switch result.outcome {
            case .unchanged, .notRun: result.id
            case .updated, .unverified: nil
            }
        })
        self.items = selection.filter { remaining.contains($0.id) }
        guard !items.isEmpty else { return nil }
        self.installation = installation
    }
}

public struct SelectedUpgradeResult: Identifiable, Hashable, Codable, Sendable {
    public enum Outcome: Hashable, Codable, Sendable {
        case updated(from: [String], to: String)
        case unchanged([String])
        case notRun
        case unverified
    }

    public let package: PackageReference
    public let displayName: String
    public let outcome: Outcome
    public var id: String { package.id }

    static func reconcile(_ selection: [OutdatedPackage], startedKinds: Set<PackageKind>,
                          formulae: [Formula]?, casks: [Cask]?) -> [Self] {
        typealias Observation = (name: String, versions: [String]?)
        var inventory: [PackageReference: Observation] = [:]
        func index(_ name: String, _ kind: PackageKind, _ observation: Observation) {
            let key = PackageReference(name: name.lowercased(), kind: kind)
            // Two taps can report the same short name. Do not guess which one changed.
            inventory[key] = inventory[key] == nil ? observation : (name, nil)
        }
        for formula in formulae ?? [] {
            let observation = (formula.name, formula.installedVersions)
            index(formula.name, .formula, observation)
            if let full = formula.fullName, full.lowercased() != formula.name.lowercased() {
                index(full, .formula, observation)
            }
        }
        for cask in casks ?? [] {
            index(cask.token, .cask, (cask.displayName, cask.installedVersions))
        }

        return selection.map { item in
            let observed = inventory[PackageReference(name: item.name.lowercased(), kind: item.kind)]
            let before = item.installedVersions.filter { !$0.isEmpty }
            let after = Set((observed?.versions ?? []).filter { !$0.isEmpty })
            let outcome: Outcome
            if !startedKinds.contains(item.kind) {
                outcome = .notRun
            } else if before.isEmpty || after.isEmpty {
                outcome = .unverified
            } else if Set(before) == after {
                outcome = .unchanged(before)
            } else if let target = item.latestVersion, !before.contains(target), after.contains(target) {
                outcome = .updated(from: before, to: target)
            } else {
                outcome = .unverified
            }
            return Self(package: PackageReference(name: item.name, kind: item.kind),
                        displayName: item.kind == .cask ? observed?.name ?? item.name : item.name,
                        outcome: outcome)
        }
    }
}
