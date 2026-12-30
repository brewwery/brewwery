import Foundation
import Observation

/// Loaded only on the Snapshots page. An unreadable archive must never become an empty baseline.
@MainActor
@Observable
package final class EnvironmentSnapshotStore {
    package private(set) var entries: [EnvironmentSnapshot] = []
    package private(set) var isLoaded = false
    package private(set) var isLoading = false
    package private(set) var persistenceError: String?
    package var hasUnsavedChanges: Bool { pending != nil }
    private let archive: JSONFileStore<[EnvironmentSnapshot]>
    private var pending: Edit?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    // Only one edit is admitted until the write succeeds, including across Retry.
    private enum Edit: Sendable {
        case insert(EnvironmentSnapshot)
        case delete(UUID)

        func apply(to entries: inout [EnvironmentSnapshot]) {
            switch self {
            case .insert(let snapshot):
                if !entries.contains(where: { $0.id == snapshot.id }) { entries.insert(snapshot, at: 0) }
            case .delete(let id):
                entries.removeAll { $0.id == id }
            }
        }
    }

    package init(directory: URL) {
        archive = JSONFileStore(fileName: "environment-snapshots.json", directory: directory)
    }

    package func load() async {
        guard !isLoaded, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await archive.load() ?? []
            persistenceError = nil
            isLoaded = true
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    package func insert(_ snapshot: EnvironmentSnapshot) async {
        await submit(.insert(snapshot))
    }

    package func delete(_ id: UUID) async {
        guard entries.contains(where: { $0.id == id }) else { return }
        await submit(.delete(id))
    }

    private func submit(_ edit: Edit) async {
        guard isLoaded, persistenceError == nil, pending == nil else { return }
        pending = edit
        await savePending()
    }

    private func savePending() async {
        guard let edit = pending, saveTask == nil else { return }
        let task = Task {
            defer { saveTask = nil }
            do {
                entries = try await archive.update(default: []) { edit.apply(to: &$0) }
                pending = nil
                persistenceError = nil
            } catch {
                // Keep the unsaved result visible, but never retry with a stale array.
                edit.apply(to: &entries)
                persistenceError = error.localizedDescription
            }
        }
        saveTask = task
        await task.value
    }

    package func retryPersistence() async {
        guard persistenceError != nil else { return }
        if hasUnsavedChanges { await savePending() } else { await load() }
    }

    package func flushPersistence() async -> Bool {
        await saveTask?.value
        return !hasUnsavedChanges
    }
}
