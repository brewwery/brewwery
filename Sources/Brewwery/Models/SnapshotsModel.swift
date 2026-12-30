import BrewweryCore
import Foundation
import Observation

@MainActor
@Observable
final class SnapshotsModel {
    let store: EnvironmentSnapshotStore
    private(set) var isCapturing = false
    private(set) var error: BrewweryError?
    private(set) var after: EnvironmentSnapshot?
    private(set) var before: EnvironmentSnapshot?
    private(set) var comparison: SnapshotComparison?

    init(directory: URL) {
        store = EnvironmentSnapshotStore(directory: directory)
    }

    /// Archive order, rather than wall-clock precision, distinguishes rapid successive captures.
    var baselines: [EnvironmentSnapshot] {
        guard let after, let index = store.entries.firstIndex(where: { $0.id == after.id }) else { return [] }
        return store.entries.dropFirst(index + 1).filter { $0.installation == after.installation }
    }

    func load() async {
        await store.load()
        if after == nil { selectSnapshot(store.entries.first?.id) }
    }

    func retryPersistence() async {
        guard store.persistenceError != nil else { return }
        await store.retryPersistence()
        selectSnapshot(store.entries.first?.id)
    }

    func selectSnapshot(_ id: UUID?) {
        after = store.entries.first { $0.id == id }
        compare(with: baselines.first?.id)
    }

    func compare(with id: UUID?) {
        before = baselines.first { $0.id == id }
        comparison = after.flatMap { SnapshotComparison(before: before ?? $0, after: $0) }
    }

    func delete(_ id: UUID) async {
        guard !isCapturing, after?.id == id, store.persistenceError == nil, !store.hasUnsavedChanges else { return }
        await store.delete(id)
        selectSnapshot(store.entries.first?.id)
    }

    func capture(using operations: OperationCoordinator) async {
        guard store.isLoaded, store.persistenceError == nil, !store.hasUnsavedChanges, !isCapturing else { return }
        isCapturing = true
        error = nil
        defer { isCapturing = false }
        do {
            let snapshot = try await operations.captureSnapshot()
            try Task.checkCancellation()
            await store.insert(snapshot)
            selectSnapshot(snapshot.id)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { self.error = .unknown(error) }
        }
    }
}
