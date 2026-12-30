import Foundation

/// Observed changes outside the selection, not evidence that a command caused them.
public struct UpgradeImpact: Codable, Hashable, Sendable {
    public struct Change: Codable, Hashable, Identifiable, Sendable {
        public let package: PackageReference
        public let displayName: String
        public let before: [String]
        public let after: [String]
        public var id: String { package.id }
    }

    public let changes: [Change]
    public let isIncomplete: Bool
    public internal(set) var serviceHealth: ServiceHealth?

    public typealias Inventory = (formulae: [Formula]?, casks: [Cask]?)

    init(before: Inventory, after: Inventory, excluding selection: [OutdatedPackage]) {
        let selected = Set(selection.map { PackageReference(name: $0.name.lowercased(), kind: $0.kind) })
        let shortNames = Set(selection.map {
            PackageReference(name: Self.shortName($0.name), kind: $0.kind)
        })
        var incomplete = false
        typealias Observation = (displayName: String, versions: Set<String>)
        func index(_ inventory: Inventory) -> [PackageReference: Observation] {
            var rows: [PackageReference: Observation] = [:]
            func add(_ kind: PackageKind, _ name: String, _ displayName: String, _ versions: [String]?) {
                let key = PackageReference(name: name.lowercased(), kind: kind)
                let short = PackageReference(name: Self.shortName(name), kind: kind)
                // A short inventory token cannot disambiguate two taps. Never count a target twice.
                guard !selected.contains(key), !selected.contains(short),
                      key != short || !shortNames.contains(short) else { return }
                let installed = Set(versions?.map(\.trimmed) ?? [])
                guard !installed.isEmpty, !installed.contains(""), rows[key] == nil else {
                    incomplete = true
                    rows[key] = (displayName, [])
                    return
                }
                rows[key] = (displayName, installed)
            }
            if inventory.formulae == nil || inventory.casks == nil { incomplete = true }
            for formula in inventory.formulae ?? [] {
                add(.formula, formula.id, formula.id, formula.installedVersions)
            }
            for cask in inventory.casks ?? [] {
                add(.cask, cask.token, cask.displayName, cask.installedVersions)
            }
            return rows
        }

        let old = index(before)
        let new = index(after)
        // Missing rows and metadata-only versions cannot establish a version transition.
        var changes: [Change] = []
        for (key, current) in new {
            guard let previous = old[key], !previous.versions.isEmpty, !current.versions.isEmpty,
                  previous.versions != current.versions else { continue }
            changes.append(Change(package: key, displayName: current.displayName,
                                  before: previous.versions.sorted(), after: current.versions.sorted()))
        }
        self.changes = changes.sorted { $0.id < $1.id }
        isIncomplete = incomplete || old.keys != new.keys
    }

    private static func shortName(_ name: String) -> String {
        (name.split(separator: "/").last.map(String.init) ?? name).lowercased()
    }
}
