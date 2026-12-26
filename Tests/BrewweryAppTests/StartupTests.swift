import BrewweryCore
import BrewweryTestSupport
import SwiftUI
import XCTest
@testable import Brewwery

@MainActor
final class StartupTests: XCTestCase {
    func testDashboardProbesCustomPathOnlyOnce() async throws {
        try await assertStartup(custom: true)
    }

    func testDashboardUsesConfigVersionForAutomaticPath() async throws {
        try await assertStartup(custom: false)
    }

    private func assertStartup(custom: Bool) async throws {
        // Opt-in local comparison. Wall-clock timing is too variable for a CI threshold.
        let repeats = Int(ProcessInfo.processInfo.environment["BREWWERY_STARTUP_RUNS"] ?? "") ?? 1
        for run in 1...min(20, max(1, repeats)) {
            let elapsed = try await launchDashboard(custom: custom)
            if repeats > 1 { print("DASHBOARD custom=\(custom) run=\(run) time=\(elapsed)") }
        }
    }

    private func launchDashboard(custom: Bool) async throws -> Duration {
        let harness = try await AppTestHarness(overrides: #"echo "$*" >> "$0.calls""#)
        addTeardownBlock { await harness.tearDown() }
        try harness.fake.setOutdated(formulae: ["jq"], casks: ["iterm2"])
        let app = harness.environment
        if !custom {
            app.settings.resetCustomHomebrewPath()
            await app.client.clearCustomPath() // PATH contains only the double.
        }

        // Include menu construction, but never install a system status item in the test runner.
        let openMenu = ProcessInfo.processInfo.environment["BREWWERY_STARTUP_OPEN_MENU"] == "1"
        var ready = false
        let start = ContinuousClock.now
        let status = StatusMenu(app: app, showWindow: {})
        let window = try await harness.host(RootView().task {
            await app.prepare()
            ready = true
        }, settle: .zero)
        defer { window.contentView = nil }
        if openMenu {
            let menu = status.menu
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate?.menuWillOpen?(menu)
            let submenus = menu.items.compactMap(\.submenu)
            XCTAssertEqual(submenus.count, 3)
            for submenu in submenus { submenu.delegate?.menuNeedsUpdate?(submenu) }
        }
        while !ready || app.services.isLoading {
            guard ContinuousClock.now - start < .seconds(15) else {
                XCTFail("Startup timed out")
                return .zero
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        let elapsed = ContinuousClock.now - start
        if openMenu { status.menu.delegate?.menuDidClose?(status.menu) }
        XCTAssertFalse(status.menu.items.isEmpty)
        XCTAssertEqual(app.system.detection?.path, harness.fake.executable.path)
        XCTAssertEqual(app.system.info?.version, "4.5.0-test")
        XCTAssertEqual(app.library.formulae.map(\.name), ["wget"])
        XCTAssertNil(app.library.casksError)
        XCTAssertEqual(app.updates.count, 2)
        XCTAssertEqual(app.services.services.count, 2)
        XCTAssertFalse(app.cleanup.isScanning)
        XCTAssertNil(app.cleanup.diskUsage)

        // Match whole argument vectors: list --versions is not a --version probe.
        let log = harness.fake.executable.appendingPathExtension("calls")
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        let reads = [
            "config", "--prefix", "--prefix", "services list --json", "outdated --json=v2",
            "list --formula --json=v2", "list --formula --versions --json",
            "list --cask --json=v2", "list --cask --versions --json", "leaves", "list --pinned"
        ]
        XCTAssertEqual(calls.sorted(), (custom ? ["--version"] + reads : reads).sorted())
        return elapsed
    }

    func testFailedSavedProbeStopsStartupAndDoesNotPoisonRetry() async throws {
        let harness = try await AppTestHarness(overrides: #"""
        echo "$*" >> "$0.calls"
        if [ "$1" = --version ] && [ ! -f "$0.ready" ]; then exit 1; fi
        """#)
        addTeardownBlock { await harness.tearDown() }
        let app = harness.environment
        let executable = harness.fake.executable
        await app.prepare()
        let log = try String(contentsOf: executable.appendingPathExtension("calls"), encoding: .utf8)
        XCTAssertEqual(log, "--version\n")
        XCTAssertEqual(app.system.error?.code, .homebrewChanged)
        XCTAssertEqual(app.settings.customHomebrewPath, executable.path)

        try Data().write(to: executable.appendingPathExtension("ready"))
        try harness.fake.setOutdated(formulae: ["jq"])
        await app.prepare()
        XCTAssertEqual(app.system.detection?.path, executable.path)
        XCTAssertEqual(app.updates.count, 1)
    }
}
