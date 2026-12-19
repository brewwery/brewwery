import XCTest
@testable import BrewweryCore

@MainActor
final class BackgroundPersistenceTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("brewwery-background-\(UUID().uuidString)")

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSaveDuringBackgroundLoadDiscardsStaleRead() async throws {
        let file = JSONFileStore<Int>(fileName: "revision.json", directory: directory)
        try await file.save(1)
        let persistence = JSONPersistence(store: file)
        let stale = await persistence.load(default: 0) { value in
            // Hold the decoded snapshot until the main actor has accepted a newer edit.
            let edited = DispatchSemaphore(value: 0)
            Task { @MainActor in
                persistence.save(2)
                edited.signal()
            }
            XCTAssertEqual(edited.wait(timeout: .now() + 5), .success)
            return value
        }
        XCTAssertNil(stale)
        let saved = await persistence.flush()
        XCTAssertTrue(saved)
        let latest = await persistence.load(default: 0)
        XCTAssertEqual(latest, 2)
    }

    func testCoalescesPendingSnapshotsAndFlushWaitsForTheLatest() async throws {
        let probe = WriteProbe()
        let persistence = JSONPersistence(store: JSONFileStore<Int>(fileName: "state.json", directory: directory), write: probe.save)
        persistence.save(1)
        try await waitForFirstWrite(probe)
        persistence.save(2)
        persistence.save(3)
        XCTAssertTrue(persistence.hasUnsavedChanges)
        XCTAssertTrue(persistence.isSaving)
        var flushed = false
        let waiter = Task { flushed = await persistence.flush() }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(flushed)
        await probe.release()
        await waiter.value
        let writes = await probe.values
        XCTAssertEqual(writes, [1, 3])
        XCTAssertTrue(flushed)
        XCTAssertFalse(persistence.isSaving)
        XCTAssertFalse(persistence.hasUnsavedChanges)
    }

    func testOlderFailureCannotOverrideTheLatestSuccessfulWrite() async throws {
        let probe = WriteProbe(failFirst: true)
        let persistence = JSONPersistence(store: JSONFileStore<Int>(fileName: "state.json", directory: directory), write: probe.save)
        persistence.save(1)
        try await waitForFirstWrite(probe)
        persistence.save(2)
        await probe.release()
        let saved = await persistence.flush()
        XCTAssertTrue(saved)
        XCTAssertNil(persistence.error)
        let values = await probe.values
        XCTAssertEqual(values, [1, 2])
    }

    func testCancellingAFlushWaiterDoesNotCancelTheWrite() async throws {
        let probe = WriteProbe()
        let persistence = JSONPersistence(store: JSONFileStore<Int>(fileName: "state.json", directory: directory), write: probe.save)
        persistence.save(1)
        try await waitForFirstWrite(probe)
        let waiter = Task { await persistence.flush() }
        waiter.cancel()
        XCTAssertTrue(persistence.hasUnsavedChanges)
        await probe.release()
        let saved = await waiter.value
        XCTAssertTrue(saved)
        XCTAssertFalse(persistence.hasUnsavedChanges)
    }

    func testLargeEncodingAndDecodingRunOffMainAndAllowUIHeartbeats() async throws {
        let file = JSONFileStore<SlowPayload>(fileName: "large.json", directory: directory)
        let payload = SlowPayload(text: String(repeating: "x", count: 8_000_000))
        try await file.save(payload)
        let loaded = try await file.load()
        XCTAssertEqual(loaded?.text.count, 8_000_000)
    }

    func testRapidFavoriteChangesAndClearPersistTheNewestState() async {
        let favorites = await FavoritesStore(directory: directory)
        for index in 0..<500 { favorites.add(name: "package-\(index)", kind: .formula) }
        await Task.yield()
        favorites.clear()
        favorites.add(name: "final-package", kind: .cask)
        let saved = await favorites.flushPersistence()
        XCTAssertTrue(saved)
        let restored = await FavoritesStore(directory: directory)
        XCTAssertEqual(restored.favorites.map(\.name), ["final-package"])
        XCTAssertEqual(restored.favorites.first?.kind, .cask)
    }

    func testLargeHistoryReloadsOnlyTheLatestHundredEntries() async {
        let history = await HistoryStore(directory: directory)
        for index in 0..<140 {
            history.add(HistoryEntry(kind: .install, status: .success, title: "entry-\(index)",
                                     stdout: String(repeating: "output ", count: 5_000)))
        }
        let saved = await history.flushPersistence()
        XCTAssertTrue(saved)
        let restored = await HistoryStore(directory: directory)
        XCTAssertEqual(restored.entries.count, 100)
        XCTAssertEqual(restored.entries.first?.title, "entry-139")
        XCTAssertEqual(restored.entries.last?.title, "entry-40")
    }

    private func waitForFirstWrite(_ probe: WriteProbe) async throws {
        let deadline = Date().addingTimeInterval(3)
        while await !probe.isWaiting, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = await probe.isWaiting
        XCTAssertTrue(waiting)
    }
}

private actor WriteProbe {
    private(set) var values: [Int] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private let failFirst: Bool
    var isWaiting: Bool { continuation != nil }

    init(failFirst: Bool = false) { self.failFirst = failFirst }

    func save(_ value: Int) async throws {
        values.append(value)
        if values.count == 1 {
            await withCheckedContinuation { continuation = $0 }
            if failFirst { throw CocoaError(.fileWriteNoPermission) }
        }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private struct SlowPayload: Codable, Sendable {
    let text: String

    init(text: String) { self.text = text }

    init(from decoder: any Decoder) throws {
        Self.checkHeartbeats()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
    }

    func encode(to encoder: any Encoder) throws {
        Self.checkHeartbeats()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
    }

    private enum CodingKeys: CodingKey { case text }

    private static func checkHeartbeats() {
        if Thread.isMainThread {
            XCTFail("JSON work must not block the UI thread")
        } else {
            let deadline = DispatchTime.now() + .seconds(5)
            let heartbeat = DispatchSemaphore(value: 0)
            for _ in 0..<6 {
                Task { @MainActor in heartbeat.signal() }
                guard heartbeat.wait(timeout: deadline) == .success else {
                    XCTFail("The main actor did not respond during JSON work")
                    break
                }
            }
        }
    }
}
