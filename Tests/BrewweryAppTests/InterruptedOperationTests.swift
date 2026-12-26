import BrewweryCore
import BrewweryTestSupport
import Darwin
import XCTest
@testable import Brewwery

/// SIGKILL only the test process we start, never a process found by name. Each launch
/// uses the actual AppEnvironment with the same isolated stores and no route to system brew.
@MainActor
final class InterruptedOperationTests: XCTestCase {
    private static let fixtureKey = "BREWWERY_TEST_INTERRUPTION_FIXTURE"

    func testStreamCancellationWaitsForHelperWithClosedPipes() async throws {
        try await exerciseCancellation(buffered: false)
    }

    func testBufferedCancellationWaitsForHelperWithClosedPipes() async throws {
        try await exerciseCancellation(buffered: true)
    }

    private func exerciseCancellation(buffered: Bool) async throws {
        let host = try await AppTestHarness(overrides: #"""
        dir=$(/usr/bin/dirname "$0")
        case "$1" in
          update|upgrade)
            trap '' TERM
            echo "$$" > "$dir/primary"
            /bin/sh -c 'trap "" TERM; echo "$$" > "$1"; exec /bin/sleep 10' \
              -- "$dir/grandchild.pid" </dev/null >/dev/null 2>&1 &
            exec /bin/sleep 0.6 ;;
          services) [ "$2" != restart ] || echo restart >> "$dir/commands" ;;
        esac
        """#)
        addTeardownBlock { await host.tearDown() }
        try host.fake.setOutdated()
        let app = host.environment
        let task = Task {
            if buffered { await app.refreshHomebrewMetadata() }
            else { await app.upgradePackage(.init(name: "jq", kind: .formula)) }
        }
        let reported = await host.fake.waitForGrandchildPID()
        let helper = try XCTUnwrap(reported)
        let file = host.fake.directory.appendingPathComponent("primary")
        let primary = try XCTUnwrap(pid_t(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(getpgid(helper), getpgid(primary))
        if buffered { task.cancel() } else { await app.operations.cancel() }
        let exited = await FakeBrew.waitUntilGone(primary, timeout: 3)
        XCTAssertTrue(exited)
        try await Task.sleep(for: .milliseconds(150))
        let journal = MutationJournal(directory: host.fake.directory)
        XCTAssertEqual(kill(helper, 0), 0)
        XCTAssertTrue(app.operations.isRunning)
        XCTAssertEqual(journal.inspect(), .busy)
        await app.performServiceAction(.restart, on: "redis")
        let commands = host.fake.directory.appendingPathComponent("commands")
        XCTAssertFalse(FileManager.default.fileExists(atPath: commands.path))
        await task.value
        XCTAssertNotEqual(kill(helper, 0), 0, "Do not release the mutation slot before the group exits")
        XCTAssertEqual(app.history.entries.first?.status, .cancelled)
        XCTAssertEqual(app.history.entries.first?.error?.code, .operationCancelled)
        XCTAssertFalse(app.operations.isRunning)
        XCTAssertEqual(journal.inspect(), .none)
        await app.performServiceAction(.restart, on: "redis")
        XCTAssertEqual(try String(contentsOf: commands, encoding: .utf8), "restart\n")
    }

    func testReopenWhileInstallStillRuns() async throws {
        try await exercise(command: "install", releaseBeforeReopen: false)
    }

    func testReopenAfterCleanupHasExited() async throws {
        try await exercise(command: "cleanup", releaseBeforeReopen: true)
    }

    func testKillAfterBufferedExitBeforeHistoryWrite() async throws {
        try await bufferedExit(saved: false)
    }

    func testKillAfterHistoryWriteDoesNotReplaceKnownSuccess() async throws {
        try await bufferedExit(saved: true)
    }

    func testOwnerProcess() async throws {
        guard let path = ProcessInfo.processInfo.environment[Self.fixtureKey] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let command = try String(contentsOf: root.appendingPathComponent("scenario"), encoding: .utf8)
        let app = try await environment(root)
        if command == "saved" || command == "unsaved" {
            let id = UUID()
            _ = try await app.operations.runBuffered(.update, historyID: id)
            if command == "saved" {
                app.history.add(HistoryEntry(id: id, kind: .brewUpdate, status: .success, title: "Updated"))
                let saved = await app.history.flushPersistence()
                XCTAssertTrue(saved)
            }
            try Data().write(to: root.appendingPathComponent("returned"))
            try await Task.sleep(for: .seconds(25))
        } else if command == "install" {
            await app.installPackage(.init(name: "fixture-formula", kind: .formula))
        } else {
            XCTAssertEqual(command, "cleanup")
            await app.cleanup.loadPreview()
            XCTAssertTrue(app.cleanup.canRunCleanup)
            await app.runCleanup(previewID: app.cleanup.previewID)
        }
        XCTFail("The parent should kill this process before the fixture is released")
    }

    private func exercise(command: String, releaseBeforeReopen: Bool) async throws {
        let fake = try FakeBrew(overrides: #"""
        fixture=$(/usr/bin/dirname "$0")
        case "$1:$2" in
          cleanup:-n)
            echo preview >> "$fixture/previews"
            echo 'Would remove: /fixture/Cellar/test/1 (1MB)'
            exit 0 ;;
          install:fixture-formula|cleanup:)
            echo "$1" >> "$fixture/invocations"
            echo "$$" > "$fixture/started"
            # Bounded even if the test supervisor is killed.
            for i in $(/usr/bin/jot 400); do
              [ -f "$fixture/release" ] && break
              /bin/sleep 0.05
            done
            if [ "$1" = "cleanup" ]; then code=7; else code=0; fi
            echo "$code" > "$fixture/ended"
            exit "$code" ;;
        esac
        """#)
        let root = fake.directory
        let release = root.appendingPathComponent("release")
        let owner = try launchOwner(root, command: command)
        defer {
            if owner.isRunning { kill(owner.processIdentifier, SIGKILL); owner.waitUntilExit() }
            try? Data().write(to: release)
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            fake.cleanUp()
        }
        try fake.setOutdated()
        let started = root.appendingPathComponent("started")
        try await wait { FileManager.default.fileExists(atPath: started.path) }
        let text = try String(contentsOf: started, encoding: .utf8)
        let brewPID = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(owner.processIdentifier, SIGKILL), 0)
        owner.waitUntilExit()
        XCTAssertEqual(owner.terminationReason, .uncaughtSignal)
        XCTAssertEqual(owner.terminationStatus, SIGKILL)
        if releaseBeforeReopen {
            try Data().write(to: release)
            try await wait { kill(brewPID, 0) != 0 && errno == ESRCH }
        }
        let reopened = try await environment(root)
        await reopened.prepare()
        XCTAssertTrue(reopened.history.entries.isEmpty)
        if !releaseBeforeReopen {
            guard case .running(let entry) = reopened.recovery else { return XCTFail("Expected live orphan, got \(reopened.recovery)") }
            XCTAssertEqual(entry.command, "brew install fixture-formula")
            XCTAssertEqual(kill(brewPID, 0), 0)
            do {
                _ = try await reopened.client.stream(.cleanup, kind: .cleanup, id: UUID())
                XCTFail("An overlapping streaming mutation started")
            } catch { XCTAssertEqual(error.code, .operationInProgress) }
            do {
                _ = try await reopened.client.updateMetadata()
                XCTFail("An overlapping buffered mutation started")
            } catch { XCTAssertEqual(error.code, .operationInProgress) }
            do { try await reopened.client.acknowledgeInterruption(entry.id); XCTFail("Acknowledged live child") } catch {}
            try Data().write(to: release)
            try await wait {
                await reopened.checkInterruption()
                if case .needsReview = reopened.recovery { return true }
                return false
            }
        }
        guard case .needsReview(let entry) = reopened.recovery else { return XCTFail("Expected unknown result, got \(reopened.recovery)") }
        let outcome = try String(contentsOf: root.appendingPathComponent("ended"), encoding: .utf8)
        XCTAssertEqual(outcome, command == "cleanup" ? "7\n" : "0\n")
        XCTAssertFalse(reopened.cleanup.canRunCleanup)
        do {
            _ = try await reopened.client.updateMetadata()
            XCTFail("An unreviewed mutation was overwritten")
        } catch { XCTAssertEqual(error.code, .operationRecoveryRequired) }
        await reopened.reviewInterruption()
        XCTAssertEqual(reopened.recovery, .none)
        let nextLaunch = try await environment(root)
        await nextLaunch.prepare()
        XCTAssertEqual(nextLaunch.recovery, .none)
        XCTAssertEqual(nextLaunch.history.entries.map(\.status), [.interrupted])
        XCTAssertEqual(nextLaunch.history.entries.first?.id, entry.id)
        if command == "cleanup" {
            // Initial preview, preflight before removal, and read-only recovery after restart.
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("previews"), encoding: .utf8), "preview\npreview\npreview\n")
            XCTAssertTrue(reopened.cleanup.canRunCleanup)
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("invocations"), encoding: .utf8), "\(command)\n")
        _ = try await nextLaunch.client.updateMetadata() // Explicit new mutation, after review.
    }

    private func launchOwner(_ root: URL, command: String) throws -> Process {
        try command.write(to: root.appendingPathComponent("scenario"), atomically: true, encoding: .utf8)
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        owner.arguments = ["xctest", "-XCTest", "BrewweryAppTests.InterruptedOperationTests/testOwnerProcess",
                           Bundle(for: Self.self).bundlePath]
        var vars = ProcessInfo.processInfo.environment
        vars[Self.fixtureKey] = root.path
        vars["BREWWERY_LIVE"] = "0"
        owner.environment = vars
        try owner.run()
        return owner
    }

    private func bufferedExit(saved: Bool) async throws {
        let fake = try FakeBrew()
        let root = fake.directory
        let owner = try launchOwner(root, command: saved ? "saved" : "unsaved")
        defer {
            if owner.isRunning { kill(owner.processIdentifier, SIGKILL); owner.waitUntilExit() }
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            fake.cleanUp()
        }
        try await wait { FileManager.default.fileExists(atPath: root.appendingPathComponent("returned").path) }
        XCTAssertEqual(kill(owner.processIdentifier, SIGKILL), 0)
        owner.waitUntilExit()
        let reopened = try await environment(root)
        await reopened.checkInterruption()
        if saved {
            XCTAssertEqual(reopened.recovery, .none)
            XCTAssertEqual(reopened.history.entries.map(\.status), [.success])
        } else {
            guard case .needsReview(let record) = reopened.recovery else { return XCTFail("Lost crash record before History write") }
            XCTAssertEqual(record.command, "brew update")
            XCTAssertTrue(reopened.history.entries.isEmpty)
        }
    }

    func testUnreadableRecordBlocksWritesButNotReads() async throws {
        let fake = try FakeBrew()
        defer { fake.cleanUp() }
        let contents = Data("invalid".utf8)
        let url = fake.directory.appendingPathComponent("pending-operation.json")
        try contents.write(to: url)
        let client = fake.makeClient()
        let snapshot = await client.recovery()
        XCTAssertEqual(snapshot, .unavailable)
        do {
            _ = try await client.updateMetadata()
            XCTFail("Changed Homebrew with an unreadable record")
        } catch { XCTAssertEqual(error.code, .operationRecoveryRequired) }
        _ = try await client.installedFormulae()
        XCTAssertEqual(try Data(contentsOf: url), contents)
    }

    private func environment(_ root: URL) async throws -> AppEnvironment {
        let settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent)))
        let brew = root.appendingPathComponent("brew").path
        settings.customHomebrewPath = brew
        let detector = HomebrewDetector(customPath: brew, candidatePaths: [], environment: ["PATH": root.path])
        return await AppEnvironment(client: HomebrewClient(detector: detector, journal: MutationJournal(directory: root)),
                              settings: settings, history: HistoryStore(directory: root),
                              favorites: FavoritesStore(directory: root), ignoredUpdates: IgnoredUpdateStore(directory: root),
                              updateDriver: nil)
    }

    private func wait(_ predicate: () async -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < until {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw NSError(domain: "Brewwery.InterruptionFixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for the isolated fixture"])
    }
}
