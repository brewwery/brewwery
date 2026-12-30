import Foundation

/// Shared read-only index of brew info --installed --json=v2.
struct InstalledDependencyGraph {
    struct Node {
        let canonical: PackageReference
        let short: PackageReference
        let displayName: String?
        let dependencies: [PackageReference]?
        let pinned: Bool?
    }

    private let nodes: [PackageReference: Node]
    let ambiguous: Set<PackageReference>

    init(json: String?, useReceipts: Bool) {
        let index = json.flatMap { try? HomebrewJSON.decode(Installed.self, from: $0) }?.index(useReceipts: useReceipts)
        nodes = index?.nodes ?? [:]
        ambiguous = index?.ambiguous ?? []
    }

    subscript(_ key: PackageReference) -> Node? { nodes[key] }

    func key(_ reference: PackageReference) -> PackageReference {
        nodes[reference]?.canonical ?? reference
    }

    /// Collapse aliases and cycles before traversing children, not just when adding sizes.
    func walk(from roots: [PackageReference]) -> (visited: Set<PackageReference>, incomplete: Bool) {
        var pending = roots
        var visited = Set<PackageReference>()
        var incomplete = false
        while let next = pending.popLast() {
            guard visited.insert(key(next)).inserted else { continue }
            guard let node = nodes[next], let children = node.dependencies else {
                incomplete = true
                continue
            }
            pending.append(contentsOf: children)
        }
        return (visited, incomplete)
    }
}

/// Decode just the runtime dependency edges, not build tools, test tools or macOS constraints.
private struct Installed: Decodable {
    struct Formula: Decodable {
        let name: String
        let full_name: String?
        let dependencies: [String]?
        let recommended_dependencies: [String]?
        let pinned: Bool?
        let installed: [Keg]?

        struct Keg: Decodable {
            struct Dependency: Decodable { let full_name: String }
            private enum CodingKeys: String, CodingKey { case runtime_dependencies }
            let runtimeDependencies: [Dependency]?

            // An older or malformed receipt must not invalidate the entire inventory.
            init(from decoder: any Decoder) {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                runtimeDependencies = try? values?.decode([Dependency].self, forKey: .runtime_dependencies)
            }
        }

        // Disk usage spans every installed keg, including old versions. Upgrade Preview
        // uses the candidate's declared dependencies instead of old receipts.
        func runtimeDependencies(useReceipts: Bool) -> [String]? {
            let declared = dependencies.map { $0 + (recommended_dependencies ?? []) }
            guard useReceipts, let installed else { return declared }
            let receipts = installed.compactMap(\.runtimeDependencies)
            // A valid empty runtime_dependencies array is a known leaf. Missing
            // or malformed receipts cannot be replaced by the *candidate's* edges.
            guard !installed.isEmpty, receipts.count == installed.count else { return nil }
            return receipts.flatMap { $0.map(\.full_name) }
        }
    }

    struct Cask: Decodable {
        struct Dependencies: Decodable {
            let formula: StringOrArray?
            let cask: StringOrArray?
        }

        let token: String
        let full_token: String?
        let name: StringOrArray?
        let depends_on: Dependencies?
    }

    let formulae: [Formula]?
    let casks: [Cask]?

    func index(useReceipts: Bool) -> (nodes: [PackageReference: InstalledDependencyGraph.Node],
                                      ambiguous: Set<PackageReference>) {
        typealias Node = InstalledDependencyGraph.Node
        var nodes: [PackageReference: Node] = [:]
        var ambiguous = Set<PackageReference>()
        func add(_ kind: PackageKind, _ name: String, _ fullName: String?, _ displayName: String?,
                 _ dependencies: [PackageReference]?, pinned: Bool? = nil) {
            let canonical = PackageReference(name: fullName ?? name, kind: kind)
            let short = PackageReference(name: name, kind: kind)
            let node = Node(canonical: canonical, short: short, displayName: displayName,
                            dependencies: dependencies, pinned: pinned)
            // Only use a short alias if it identifies exactly one installed tap.
            for alias in Set([canonical, short]) {
                if nodes.updateValue(node, forKey: alias) != nil { ambiguous.insert(alias) }
            }
        }
        for formula in formulae ?? [] {
            let names = formula.runtimeDependencies(useReceipts: useReceipts)
            let dependencies = names?.map { PackageReference(name: $0, kind: .formula) }
            add(.formula, formula.name, formula.full_name, nil, dependencies, pinned: formula.pinned)
        }
        for cask in casks ?? [] {
            let dependencies = cask.depends_on.map { values in
                (values.formula?.values ?? []).map { PackageReference(name: $0, kind: .formula) }
                    + (values.cask?.values ?? []).map { PackageReference(name: $0, kind: .cask) }
            }
            add(.cask, cask.token, cask.full_token, cask.name?.first, dependencies)
        }
        for alias in ambiguous { nodes[alias] = nil }
        return (nodes, ambiguous)
    }
}
