import BrewweryCore
import BrewweryTestSupport
import XCTest
@testable import Brewwery

@MainActor
final class SnapshotsTests: XCTestCase {
    private func fixture(_ overrides: String = "") async throws -> AppTestHarness {
        let harness = try await AppTestHarness(overrides: overrides)
        addTeardownBlock { await harness.tearDown() }
        await harness.assertUsingDouble()
        return harness
    }

    private func capture(_ app: AppEnvironment) async throws -> UUID {
        await app.captureSnapshot()
        let saved = await app.flushPersistence()
        XCTAssertTrue(saved)
        XCTAssertNil(app.snapshots.error)
        return try XCTUnwrap(app.snapshots.after?.id)
    }

    func testBaselineSelectionAndDeletionDoNotMixInstallations() async throws {
        let harness = try await fixture()
        let app = harness.environment
        let model = app.snapshots
        await model.load()
        let first = try await capture(app)
        let second = try await capture(app)
        let other = try FakeBrew()
        defer { other.cleanUp() }
        let switched = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(switched.valid)
        let third = try await capture(app)
        XCTAssertNil(model.before)
        let restored = await app.changeHomebrewPath(harness.fake.executable.path)
        XCTAssertTrue(restored.valid)
        let last = try await capture(app)
        XCTAssertEqual(model.before?.id, second)
        XCTAssertEqual(model.baselines.map(\.id), [second, first])
        model.compare(with: first)
        XCTAssertEqual(model.before?.id, first)
        model.compare(with: third)
        XCTAssertNil(model.before)
        await model.delete(second) // a stale confirmation cannot delete a different snapshot
        XCTAssertEqual(model.store.entries.count, 4)
        await model.delete(last)
        XCTAssertEqual(model.after?.id, third)
        XCTAssertNil(model.before)
        let saved = await app.flushPersistence()
        XCTAssertTrue(saved)
        let reopened = SnapshotsModel(directory: harness.directory)
        await reopened.load()
        XCTAssertEqual(reopened.store.entries.map(\.id), [third, second, first])
        reopened.selectSnapshot(second)
        XCTAssertEqual(reopened.before?.id, first)
    }

    func testCorruptArchiveIsNotReplacedByCaptureAndRetryReloadsIt() async throws {
        let harness = try await fixture()
        let archive = harness.directory.appendingPathComponent("environment-snapshots.json")
        let app = harness.environment
        await app.snapshots.load()
        let id = try await capture(app)
        let original = try Data(contentsOf: archive)
        let broken = Data("invalid".utf8)
        try broken.write(to: archive)
        let reopened = SnapshotsModel(directory: harness.directory)
        await reopened.load()
        XCTAssertNotNil(reopened.store.persistenceError)
        await reopened.capture(using: app.operations)
        XCTAssertEqual(try Data(contentsOf: archive), broken)
        try original.write(to: archive)
        await reopened.retryPersistence()
        XCTAssertNil(reopened.store.persistenceError)
        XCTAssertEqual(reopened.after?.id, id)
    }

    func testRetryAppliesOnlyPendingEditAndCannotRestoreDeletedSnapshots() async throws {
        let harness = try await fixture()
        let app = harness.environment
        let model = app.snapshots
        await model.load()
        let first = try await capture(app)
        let other = SnapshotsModel(directory: harness.directory)
        await other.load()
        let archive = harness.directory.appendingPathComponent("environment-snapshots.json")
        let previous = try Data(contentsOf: archive)
        let broken = Data("unreadable".utf8)
        try broken.write(to: archive, options: .atomic)
        await app.captureSnapshot()
        let saved = await app.flushPersistence()
        XCTAssertFalse(saved)
        XCTAssertTrue(model.store.hasUnsavedChanges)
        XCTAssertNotNil(model.store.persistenceError)
        XCTAssertFalse(app.canCaptureSnapshot)
        XCTAssertEqual(try Data(contentsOf: archive), broken)
        let pending = try XCTUnwrap(model.after?.id)
        XCTAssertNotEqual(first, pending)

        try previous.write(to: archive, options: .atomic)
        await other.delete(first)
        await other.capture(using: app.operations)
        let foreign = try XCTUnwrap(other.after?.id)
        XCTAssertNotEqual(first, foreign)
        await model.retryPersistence()
        let retried = await app.flushPersistence()
        XCTAssertTrue(retried)
        XCTAssertNil(model.store.persistenceError)
        XCTAssertEqual(model.before?.id, foreign)
        let reopened = SnapshotsModel(directory: harness.directory)
        await reopened.load()
        XCTAssertEqual(reopened.store.entries.map(\.id), [pending, foreign])

        // The second writer still only knows about its own snapshot.
        await other.delete(foreign)
        let afterDelete = SnapshotsModel(directory: harness.directory)
        await afterDelete.load()
        XCTAssertEqual(afterDelete.store.entries.map(\.id), [pending])
    }

    func testSlowCaptureExcludesMutationAndCancellationReleasesSlot() async throws {
        let harness = try await fixture(#"""
        if [ "$1" = services ]; then
          /usr/bin/touch "$0.reading"
          exec /bin/sleep 10
        fi
        """#)
        let app = harness.environment
        await app.snapshots.load()
        let task = Task { await app.captureSnapshot() }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: harness.fake.executable.path + ".reading") {
            guard ContinuousClock.now < deadline else { return XCTFail("Snapshot did not start") }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(app.snapshots.isCapturing)
        XCTAssertFalse(app.canChangePath)
        XCTAssertFalse(app.canCaptureSnapshot)
        do {
            _ = try await app.operations.runBuffered(.pin(formula: "wget"))
            XCTFail("Mutation overlapped capture")
        } catch {
            XCTAssertEqual(error.code, .operationInProgress)
        }
        task.cancel()
        await task.value
        XCTAssertNil(app.snapshots.error)
        XCTAssertTrue(app.snapshots.store.entries.isEmpty)
        XCTAssertFalse(app.operations.isRunning)
        XCTAssertTrue(app.canCaptureSnapshot)
    }
}
