import Foundation

/// A read-only estimate. Only the original selection supplies arguments to brew upgrade.
public struct UpgradePreview: Sendable {
    public let dependencies: [OutdatedPackage]
    public let runningServices: [BrewService]
    public let dependenciesIncomplete: Bool
    public let servicesIncomplete: Bool
    public let versionsIncomplete: Bool
    private let displayNames: [String: String]

    public func displayName(for row: OutdatedPackage) -> String {
        displayNames[row.id] ?? row.name
    }

    init(selected: [OutdatedPackage], outdated: [OutdatedPackage], installedJSON: String?, services: [BrewService]?) {
        let graph = InstalledDependencyGraph(json: installedJSON, useReceipts: false)
        func reference(_ row: OutdatedPackage) -> PackageReference {
            PackageReference(name: row.name, kind: row.kind)
        }

        // Walk through up-to-date intermediates too. A missing node is not a known leaf.
        let roots = selected.map(reference)
        let targets = Set(roots.map(graph.key))
        let (visited, incomplete) = graph.walk(from: roots)

        var changing = targets
        dependencies = outdated.filter { row in
            let ref = reference(row)
            let id = graph.key(ref)
            guard visited.contains(id), let node = graph[ref], row.pinned != true, node.pinned != true else { return false }
            return changing.insert(id).inserted
        }
        dependenciesIncomplete = incomplete
        var names: [String: String] = [:]
        var missingVersion = false
        for row in selected + dependencies {
            if let name = graph[reference(row)]?.displayName, !name.isEmpty { names[row.id] = name }
            if row.latestVersion?.trimmed.isEmpty != false || row.installedVersions.contains(where: { $0.trimmed.isEmpty })
                || (row.installedVersions.isEmpty && row.currentVersion?.trimmed.isEmpty != false) {
                missingVersion = true
            }
        }
        displayNames = names
        versionsIncomplete = missingVersion

        var seen = Set<String>()
        let serviceTargets = Set(changing.filter { $0.kind == .formula }.map { graph[$0]?.short ?? $0 })
        var incompleteServices = services == nil
        runningServices = (services ?? []).filter { service in
            let key = PackageReference(name: service.name, kind: .formula)
            guard serviceTargets.contains(key) else { return false }
            guard !graph.ambiguous.contains(key), service.status != .unknown else {
                incompleteServices = true
                return false
            }
            return service.status == .started && seen.insert(service.name).inserted
        }
        servicesIncomplete = incompleteServices
    }
}
