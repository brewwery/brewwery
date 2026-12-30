import Foundation

public struct DiskUsage: Sendable {
    public struct Package: Identifiable, Hashable, Sendable {
        public let reference: PackageReference
        public let bytes: Int64
        public let dependencyBytes: Int64?
        public var total: Int64? { dependencyBytes.map { bytes + $0 } }
        public var id: String { reference.id }
        fileprivate let dependencies: Set<PackageReference>
    }

    public struct Footprint: Sendable {
        public let bytes: Int64
        public let dependencies: [Package]
        public let shared: Set<PackageReference>
        public let dependencyBytes: Int64?
        public var total: Int64? { dependencyBytes.map { bytes + $0 } }
    }

    public let installation: HomebrewInstallation
    public let cellar: Int64
    public let caskroom: Int64
    public let cache: Int64
    public var total: Int64 { cellar + caskroom + cache }
    public let packages: [Package]
    public var largest: [Package] { Array(packages.prefix(5)) }
    public var estimatedCleanup: String?

    init(installation: HomebrewInstallation, cellar: Int64, caskroom: Int64, cache: Int64,
         sizes: [PackageReference: Int64], installedJSON: String?) throws {
        self.installation = installation
        self.cellar = cellar
        self.caskroom = caskroom
        self.cache = cache
        let graph = InstalledDependencyGraph(json: installedJSON, useReceipts: true)
        packages = try sizes.map { reference, bytes in
            try Task.checkCancellation()
            let (visited, incomplete) = graph.walk(from: [reference])
            var missing = incomplete
            var dependencies = Set<PackageReference>()
            var sum: Int64 = 0
            // Disk folders have short names. Only associate a canonical tap with a
            // folder when the short alias is unambiguous in the same installation.
            let root = graph.key(reference)
            for key in visited where key != root {
                guard let short = graph[key]?.short, graph[short]?.canonical == key, let size = sizes[short] else {
                    missing = true
                    continue
                }
                if dependencies.insert(short).inserted { sum += size }
            }
            return Package(reference: reference, bytes: bytes, dependencyBytes: missing ? nil : sum,
                           dependencies: dependencies)
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    /// Row totals overlap. Count the union of measured folders, excluding any
    /// dependencies that are already selected in their own right.
    public func footprint(for selection: Set<PackageReference>) -> Footprint {
        var bytes: Int64 = 0
        var included = Set<PackageReference>()
        var shared = Set<PackageReference>()
        var incomplete = false
        for package in packages where selection.contains(package.reference) {
            bytes += package.bytes
            if package.dependencyBytes == nil { incomplete = true }
            for dependency in package.dependencies where !selection.contains(dependency) {
                if !included.insert(dependency).inserted { shared.insert(dependency) }
            }
        }
        let dependencies = packages.filter { included.contains($0.reference) }
        return Footprint(bytes: bytes, dependencies: dependencies, shared: shared,
                         dependencyBytes: incomplete ? nil : dependencies.reduce(0) { $0 + $1.bytes })
    }
}
