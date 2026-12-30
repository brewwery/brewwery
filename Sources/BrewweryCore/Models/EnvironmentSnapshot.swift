import Foundation

/// A local observation, not a Brewfile or a set of commands to replay.
package struct EnvironmentSnapshot: Codable, Identifiable, Sendable {
    package struct Package: Codable, Sendable {
        package let displayName: String
        package let versions: [String]
    }

    package let id: UUID
    package let capturedAt: Date
    package let installation: HomebrewInstallation
    package let packages: [PackageReference: Package]
    package let services: [String: ServiceStatus]

    init(installation: HomebrewInstallation, formulae: [Formula], casks: [Cask],
         services: [BrewService]) throws(BrewweryError) {
        var inventory: [PackageReference: Package] = [:]
        func record(_ kind: PackageKind, _ name: String, _ label: String, _ versions: [String]?) throws(BrewweryError) {
            let key = PackageReference(name: name.trimmed.lowercased(), kind: kind)
            guard !key.name.isEmpty, inventory[key] == nil else {
                throw .parseFailed("Missing or ambiguous installed package identity.")
            }
            // A cask's display version can be upstream metadata. Use only installed versions.
            let values = Set(versions?.map(\.trimmed) ?? [])
            inventory[key] = Package(displayName: label, versions: values.contains("") ? [] : values.sorted())
        }
        for formula in formulae {
            try record(.formula, formula.id, formula.id, formula.installedVersions)
        }
        for cask in casks {
            try record(.cask, cask.token, cask.displayName, cask.installedVersions)
        }

        var statuses: [String: ServiceStatus] = [:]
        for service in services {
            let name = service.name.trimmed.lowercased()
            guard !name.isEmpty, statuses[name] == nil else {
                throw .parseFailed("Missing or ambiguous service identity.")
            }
            statuses[name] = service.status
        }

        id = UUID()
        capturedAt = Date()
        self.installation = installation
        packages = inventory
        self.services = statuses
    }
}

package struct SnapshotComparison: Sendable {
    package enum Value: Hashable, Sendable {
        case versions([String])
        case status(ServiceStatus)

        var isKnown: Bool {
            switch self {
            case .versions(let versions): !versions.isEmpty
            case .status(let status): status != .unknown
            }
        }
    }

    package enum Change: Sendable { case added, removed, changed, unchanged, unverified }

    package struct Row: Identifiable, Hashable, Sendable {
        package let name: String
        package let packageReference: PackageReference?
        package let before: Value?
        package let after: Value?
        package var id: String { packageReference?.id ?? "service:\(name)" }

        package var change: Change {
            guard let before else { return .added }
            guard let after else { return .removed }
            guard before.isKnown, after.isKnown else { return .unverified }
            return before == after ? .unchanged : .changed
        }
    }

    package let packages: [Row]
    package let services: [Row]

    package init?(before: EnvironmentSnapshot, after: EnvironmentSnapshot) {
        guard before.installation == after.installation else { return nil }
        packages = Set(before.packages.keys).union(after.packages.keys).map { key in
            let old = before.packages[key]
            let new = after.packages[key]
            return Row(name: new?.displayName ?? old?.displayName ?? key.name, packageReference: key,
                       before: old.map { .versions($0.versions) }, after: new.map { .versions($0.versions) })
        }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
        services = Set(before.services.keys).union(after.services.keys).sorted().map { name in
            Row(name: name, packageReference: nil, before: before.services[name].map(Value.status),
                after: after.services[name].map(Value.status))
        }
    }
}
