import Foundation

/// Keep successful deliveries even when a package is later pinned, hidden or no
/// longer outdated. A temporarily empty list must not reset notification history.
package actor NotifiedUpdateStore {
    package typealias Versions = [OutdatedPackage.ID: Set<String>]
    private typealias History = [HomebrewInstallation: Versions]
    private let file: JSONFileStore<History>
    private var history: History?

    package init(directory: URL) {
        file = JSONFileStore(fileName: "notified-updates.json", directory: directory)
    }

    package func versions(in installation: HomebrewInstallation) async throws -> Versions {
        if history == nil {
            let loaded = try await file.load()
            if history == nil { history = loaded ?? [:] }
        }
        return history?[installation] ?? [:]
    }

    package func record(_ releases: [OutdatedPackage.ID: String], in installation: HomebrewInstallation) async throws {
        var versions = try await versions(in: installation)
        for (id, version) in releases { versions[id, default: []].insert(version) }
        history?[installation] = versions
        try await save()
    }

    package func save() async throws {
        if let history { try await file.save(history) }
    }
}
