import Foundation
import Observation

/// Local operation log.
///
/// Matches the legacy `brewwery-operation-history` store: newest first, capped at 100
/// entries, with each output field trimmed before it is written. Nothing is uploaded,
/// synced, or used for telemetry — the file never leaves the Mac.
@MainActor
@Observable
public final class HistoryStore {
    public private(set) var entries: [HistoryEntry] = []
    public var persistenceError: String? { persistence.error }
    public var hasUnsavedChanges: Bool { persistence.hasUnsavedChanges }
    public var isSaving: Bool { persistence.isSaving }

    nonisolated static let maximumEntries = 100
    private let persistence: JSONPersistence<[HistoryEntry]>
    private let storageDirectory: URL

    public init(fileName: String = "history.json", directory: URL? = nil) async {
        storageDirectory = directory ?? brewweryApplicationSupportDirectory()
        persistence = JSONPersistence(store: JSONFileStore(fileName: fileName, directory: storageDirectory))
        await reload()
    }

    /// Records an operation and returns the stored entry so callers can surface a toast.
    @discardableResult
    public func add(_ entry: HistoryEntry) -> HistoryEntry {
        let compacted = Self.compact(entry)
        entries.insert(compacted, at: 0)
        if entries.count > Self.maximumEntries {
            entries.removeLast(entries.count - Self.maximumEntries)
        }
        persist()
        return compacted
    }

    /// Enrich the durable command receipts without reinserting cleared or evicted history.
    public func recordUpgradeResults(_ results: [SelectedUpgradeResult], selectionID: UUID,
                                     commands: [PackageKind: UUID], last: UUID,
                                     remaining: RemainingUpgrade?, impact: UpgradeImpact?) {
        let groups = Dictionary(grouping: results) { commands[$0.package.kind] ?? last }
        for (id, rows) in groups {
            guard let index = entries.firstIndex(where: { $0.id == id && $0.kind == .upgrade }) else { continue }
            entries[index].selectedUpgradeResults = rows
            entries[index].upgradeGroupID = selectionID
            entries[index].upgradeImpact = id == last ? impact : nil
            entries[index].remainingUpgrade = remaining.flatMap {
                RemainingUpgrade(installation: $0.installation, selection: $0.items, results: rows)
            }
        }
        persist()
    }

    public func clear() {
        entries = []
        persist()
    }

    public func retryPersistence() async {
        guard persistenceError != nil else { return }
        if hasUnsavedChanges { persist() } else { await reload() }
    }

    private func reload() async {
        if let loaded = await persistence.load(default: [], normalize: { rows in
            rows.prefix(Self.maximumEntries).map(Self.compact)
        }) {
            entries = loaded
        }
    }

    private func persist() {
        persistence.save(entries)
    }

    public func flushPersistence() async -> Bool { await persistence.flush() }

    /// A slow export destination must not hold up the app's own persistence queue.
    public func export(to url: URL) async throws {
        try await Task.detached(priority: .utility) { [entries, storageDirectory] in
            // An export is not a restorable store. Protect all state files, including the operation journal.
            let state = storageDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            let targetParent = url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
            guard [parent, targetParent].allSatisfy({ $0.caseInsensitiveCompare(state) != .orderedSame }) else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
            }
            try Self.exportData(entries).write(to: url, options: .atomic)
        }.value
    }

    private nonisolated static func exportData(_ entries: [HistoryEntry]) throws -> Data {
        struct Export: Encodable {
            let exportedAt: Date
            let entries: [HistoryEntry]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Local review metadata includes installation paths, not part of a shareable receipt.
        let exported = entries.map { entry in
            var copy = entry
            copy.remainingUpgrade = nil
            copy.upgradeGroupID = nil
            return copy
        }
        return try encoder.encode(Export(exportedAt: Date(), entries: exported))
    }

    public static func exportFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "brewwery-history-\(formatter.string(from: date)).json"
    }

    private nonisolated static func compact(_ entry: HistoryEntry) -> HistoryEntry {
        var compacted = entry
        compacted.stdout = BoundedOutput.compactHistory(entry.stdout)
        compacted.stderr = BoundedOutput.compactHistory(entry.stderr)
        compacted.details = BoundedOutput.compactHistory(entry.details)
        if let error = entry.error {
            compacted.error = BrewweryError(
                code: error.code,
                message: error.message,
                raw: BoundedOutput.compactHistory(error.raw)
            )
        }
        return compacted
    }
}
