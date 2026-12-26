import BrewweryCore
import BrewweryTestSupport
import SwiftUI
import XCTest
@testable import Brewwery

@MainActor
final class DiskUsageTests: XCTestCase {
    private func fixture(_ extra: String = "") async throws -> AppTestHarness {
        let harness = try await AppTestHarness(overrides: #"""
        echo "$*" >> "$0.calls"
        dir=$(/usr/bin/dirname "$0")
        \#(extra)
        case "$*" in
          'cleanup -n')
            echo "Would remove: $dir/Cellar/jq/1 (1MB)"
            echo "This operation would free approximately 1MB of disk space." >&2
            exit 0 ;;
          cleanup)
            /bin/mv "$dir/Cellar/jq/1" "$dir/confirmed" || exit 1
            echo "Removing: $dir/Cellar/jq/1 (1MB)"
            exit 0 ;;
        esac
        """#)
        addTeardownBlock { await harness.tearDown() }
        await harness.assertUsingDouble()
        return harness
    }

    private func calls(_ fake: FakeBrew) throws -> [String] {
        let file = fake.executable.appendingPathExtension("calls")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
            .filter { $0 != "--version" && $0 != "--prefix" }
    }

    private func waitFor(_ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try !condition() {
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testScanIsExplicitAndOnlyConfirmedPreviewCanChangeFiles() async throws {
        let harness = try await fixture()
        let app = harness.environment
        let model = app.cleanup
        let fake = harness.fake
        let root = fake.directory
        let fm = FileManager.default
        let mb = 1_048_576
        let files = [
            "Cellar/jq/1/bin/jq": 1, "Cellar/jq/2/bin/jq": 2, "Cellar/redis/1/data": 4,
            "Caskroom/iterm2/1/App": 6, "Cache/downloads/.bottle": 2, "External/untouched": 8
        ]
        for (path, count) in files {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0xA5, count: count * mb).write(to: url)
        }
        try fm.linkItem(at: root.appendingPathComponent("Cellar/jq/1/bin/jq"),
                        to: root.appendingPathComponent("Cellar/jq/1/second-link"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Caskroom/iterm2/link"),
                                  withDestinationURL: root.appendingPathComponent("External"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Cache/loop"), withDestinationURL: root)
        await app.prepare()
        let startup = try calls(fake)
        app.state.select(.cleanup)
        let window = try await harness.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(150))
        defer { window.contentView = nil }
        XCTAssertEqual(try calls(fake), startup)
        XCTAssertFalse(model.isScanning)
        XCTAssertNil(model.diskUsage)
        XCTAssertTrue(try harness.snapshot(window, named: "disk-idle").hasVisibleContent)

        let staleID = model.previewID
        model.startScan()
        model.startScan()
        XCTAssertTrue(model.isScanning)
        try await waitFor { !model.isScanning }
        XCTAssertNil(model.scanError)
        let report = try XCTUnwrap(model.diskUsage)
        XCTAssertEqual(report.cellar, Int64(7 * mb))
        XCTAssertEqual(report.caskroom, Int64(6 * mb))
        XCTAssertEqual(report.cache, Int64(2 * mb))
        XCTAssertEqual(report.total, Int64(15 * mb))
        XCTAssertEqual(report.largest.map(\.id), ["cask:iterm2", "formula:redis", "formula:jq"])
        XCTAssertEqual(report.largest.map(\.bytes), [6, 4, 3].map { Int64($0 * mb) })
        XCTAssertEqual(report.estimatedCleanup, "1MB")
        XCTAssertEqual(try calls(fake).dropFirst(startup.count), ["--cellar", "--caskroom", "--cache", "cleanup -n"])
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.canRunCleanup)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(try harness.snapshot(window, named: "disk-compact").hasVisibleContent)

        await app.runCleanup(previewID: model.previewID) // a scan alone must never arm cleanup
        await model.loadPreview()
        XCTAssertTrue(model.canRunCleanup)
        XCTAssertEqual(model.preview?.items.count, 1)
        XCTAssertEqual(model.preview?.totalSize, "1MB")
        await app.runCleanup(previewID: staleID)
        XCTAssertTrue(model.canRunCleanup)
        XCTAssertTrue(app.history.entries.isEmpty)
        XCTAssertFalse(try calls(fake).contains("cleanup"))
        for (path, count) in files {
            let contents = try Data(contentsOf: root.appendingPathComponent(path))
            XCTAssertTrue(contents == Data(repeating: 0xA5, count: count * mb), path)
        }

        let approved = model.previewID
        await app.runCleanup(previewID: approved)
        await app.runCleanup(previewID: approved)
        XCTAssertEqual(try calls(fake).filter { $0 == "cleanup" }.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("confirmed/bin/jq").path))
        XCTAssertEqual(app.history.entries.map(\.kind), [.cleanup])
        XCTAssertEqual(app.history.entries.first?.status, .success)
        XCTAssertFalse(model.canRunCleanup)
        XCTAssertNil(model.diskUsage)
    }

    func testCancellationAndNavigationDuringSlowScan() async throws {
        let harness = try await fixture(#"""
        if [ "$1" = "--cache" ] && [ ! -f "$0.release" ]; then
          /bin/sleep 4
        fi
        """#)
        let fake = harness.fake
        let app = harness.environment
        let model = app.cleanup
        await model.loadPreview()
        XCTAssertTrue(model.canRunCleanup)
        let oldPreview = model.previewID
        app.state.select(.cleanup)
        model.startScan()
        try await waitFor { try calls(fake).contains("--cache") }
        app.state.select(.history)
        XCTAssertTrue(model.isScanning)
        XCTAssertFalse(model.canRunCleanup)
        model.invalidate()
        XCTAssertTrue(model.isCancellingScan)
        await app.runCleanup(previewID: oldPreview)
        try Data().write(to: fake.executable.appendingPathExtension("release"))
        try await waitFor { !model.isScanning }
        XCTAssertFalse(model.isCancellingScan)
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertEqual(model.diskUsage?.total, 0) // all three roots absent
        XCTAssertNil(model.scanError)
        XCTAssertEqual(try calls(fake).filter { $0 == "cleanup -n" }.count, 2)
        XCTAssertFalse(try calls(fake).contains("cleanup"))
        let changed = await app.changeHomebrewPath(nil)
        XCTAssertTrue(changed.valid)
        XCTAssertNil(model.diskUsage)
    }

    func testRapidCancelAndRestartCannotOverlapCacheProcesses() async throws {
        let host = try await fixture(#"""
        if [ "$1" = "--cache" ] && [ ! -f "$0.ready" ]; then
          trap '' TERM
          echo "$$" >> "$0.running"
          exec /bin/sleep 1.5
        fi
        """#)
        let model = host.environment.cleanup
        let marker = host.fake.executable.appendingPathExtension("running")
        model.startScan()
        try await waitFor { FileManager.default.fileExists(atPath: marker.path) }
        for _ in 0..<3 {
            model.invalidate()
            model.startScan()
            try await Task.sleep(for: .milliseconds(100))
        }
        try await waitFor { !model.isScanning }
        let pids = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n").compactMap { pid_t($0) }
        XCTAssertEqual(pids.count, 1)
        XCTAssertTrue(pids.allSatisfy { kill($0, 0) != 0 })
        XCTAssertNil(model.diskUsage)
        XCTAssertFalse(try calls(host.fake).contains("cleanup -n"))
        try Data().write(to: host.fake.executable.appendingPathExtension("ready"))
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertNotNil(model.diskUsage)
    }

    func testCancellationStopsSlowProbeBeforeNextCommand() async throws {
        let host = try await fixture(#"""
        if [ "$1" = "--version" ] && [ -f "$0.hold" ]; then
          echo "$$" > "$0.probe"
          exec /bin/sleep 4
        fi
        """#)
        let app = host.environment
        let exe = host.fake.executable
        let marker = exe.appendingPathExtension("probe")
        try Data().write(to: exe.appendingPathExtension("hold"))
        app.cleanup.startScan()
        try await waitFor { FileManager.default.fileExists(atPath: marker.path) }
        let start = ContinuousClock.now
        app.cleanup.invalidate()
        _ = await app.client.detector.currentCustomPath()
        try await waitFor { !app.cleanup.isScanning }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        let log = try String(contentsOf: exe.appendingPathExtension("calls"), encoding: .utf8)
        XCTAssertFalse(log.contains("--prefix"))
        XCTAssertNil(app.cleanup.scanError)
        XCTAssertNil(app.cleanup.diskUsage)
    }

    func testCancelledCleanupShowsRunOutcomeNotAPreviewFailure() async throws {
        let host = try await fixture(#"""
        if [ "$*" = cleanup ]; then exec /bin/sleep 3; fi
        """#)
        let app = host.environment
        try host.fake.setOutdated()
        await app.prepare()
        app.state.select(.cleanup)
        await app.cleanup.loadPreview()
        let approved = app.cleanup.previewID
        let task = Task { await app.runCleanup(previewID: approved) }
        try await waitFor { try calls(host.fake).contains("cleanup") && app.operations.progress?.status == .running }
        await app.operations.cancel()
        await task.value
        XCTAssertEqual(app.cleanup.error?.code, .operationCancelled)
        XCTAssertEqual(String(localized: app.cleanup.errorTitle), "Cleanup cancelled")
        XCTAssertEqual(app.history.entries.first?.status, .cancelled)
        let window = try await host.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(120))
        defer { window.contentView = nil }
        XCTAssertTrue(try host.snapshot(window, named: "cleanup-cancelled").hasVisibleContent)
        app.cleanup.applyFailure(.init(code: .operationTimeout, message: "Timeout"))
        XCTAssertEqual(String(localized: app.cleanup.errorTitle), "Cleanup timed out")
    }

    func testRefusesUnexpectedOrLinkedRootsBeforePreview() async throws {
        let harness = try await fixture(#"""
        if [ "$1" = "--cache" ] && [ ! -f "$0.retry" ]; then echo /; exit 0; fi
        """#)
        let fake = harness.fake
        let model = harness.environment.cleanup
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertEqual(model.scanError?.code, .invalidFilePath)
        try Data().write(to: fake.executable.appendingPathExtension("retry"))
        try FileManager.default.createSymbolicLink(at: fake.directory.appendingPathComponent("Cache"),
                                                    withDestinationURL: fake.directory)
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertEqual(model.scanError?.code, .invalidFilePath)
        XCTAssertNil(model.diskUsage)
        XCTAssertFalse(model.canRunCleanup)
        XCTAssertFalse(try calls(fake).contains { $0.hasPrefix("cleanup") })
    }

    func testFailedDryRunCannotTurnUsageIntoEstimatedSavingsOrAuthorizeCleanup() async throws {
        let harness = try await fixture(#"if [ "$*" = "cleanup -n" ]; then exit 1; fi"#)
        let model = harness.environment.cleanup
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertNil(try XCTUnwrap(model.diskUsage).estimatedCleanup)
        XCTAssertFalse(model.canRunCleanup)
        await model.loadPreview()
        XCTAssertEqual(model.error?.code, .cleanupPreviewFailed)
        XCTAssertEqual(String(localized: model.errorTitle), "Failed to preview cleanup")
        XCTAssertFalse(model.canRunCleanup)
        XCTAssertFalse(try calls(harness.fake).contains("cleanup"))
    }

    func testEmptyDryRunAndPackageChangeInvalidateTheReport() async throws {
        let harness = try await fixture(#"if [ "$*" = "cleanup -n" ]; then exit 0; fi"#)
        let app = harness.environment
        let root = harness.fake.directory.appendingPathComponent("Cellar")
        for index in 1...6 {
            let directory = root.appendingPathComponent("package\(index)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 1, count: index * 65_536).write(to: directory.appendingPathComponent("binary"))
        }
        app.cleanup.startScan()
        try await waitFor { !app.cleanup.isScanning }
        let report = try XCTUnwrap(app.cleanup.diskUsage)
        XCTAssertEqual(report.largest.map(\.reference.name), (2...6).reversed().map { "package\($0)" })
        XCTAssertEqual(report.total, 21 * 65_536)
        XCTAssertEqual(report.estimatedCleanup, Int64(0).formatted(.byteCount(style: .file, spellsOutZero: false)))
        await app.cleanup.loadPreview()
        XCTAssertFalse(app.cleanup.canRunCleanup)
        await app.invalidateAfterPackageChange()
        XCTAssertNil(app.cleanup.diskUsage)
        XCTAssertNil(app.cleanup.preview)
        XCTAssertFalse(try calls(harness.fake).contains("cleanup"))
    }

    func testChangedPrefixDuringScanDiscardsResults() async throws {
        let harness = try await fixture(#"""
        case "$1" in
          --cache) /usr/bin/touch "$0.changed" ;;
          --prefix) if [ -f "$0.changed" ]; then echo "$dir/other"; exit 0; fi ;;
        esac
        """#)
        let model = harness.environment.cleanup
        model.startScan()
        try await waitFor { !model.isScanning }
        XCTAssertNil(model.diskUsage)
        XCTAssertEqual(model.scanError?.code, .homebrewChanged)
        XCTAssertFalse(model.canRunCleanup)
        XCTAssertFalse(try calls(harness.fake).contains { $0.hasPrefix("cleanup") })
    }
}
