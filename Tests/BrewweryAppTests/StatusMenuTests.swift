import AppKit
import BrewweryCore
import XCTest
@testable import Brewwery

@MainActor
final class StatusMenuTests: XCTestCase {
    private func harness(overrides: String = "") async throws -> AppTestHarness {
        let host = try await AppTestHarness(overrides: #"echo "$*" >> "$0.calls""# + "\n" + overrides)
        addTeardownBlock { await host.tearDown() }
        return host
    }

    private func commands(_ host: AppTestHarness) throws -> [String] {
        try String(contentsOf: host.fake.executable.appendingPathExtension("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    private func open(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
    }

    private func close(_ menu: NSMenu) {
        menu.delegate?.menuDidClose?(menu)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(condition())
    }

    func testRepeatedOpenAndHoverUseOnlyTheActiveSnapshot() async throws {
        let host = try await harness()
        let app = host.environment
        var windows = 0
        let status = StatusMenu(app: app) { windows += 1 }
        let menu = status.menu
        let submenu = try XCTUnwrap(menu.items.compactMap(\.submenu).first)
        open(menu)
        XCTAssertNotNil(menu.item(withTitle: "Loading updates..."))
        XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Check for updates")).isEnabled)
        close(menu)
        XCTAssertFalse(FileManager.default.fileExists(atPath: host.fake.executable.path + ".calls"))

        try host.fake.setOutdated(formulae: ["jq", "redis", "gh", "wget"], casks: ["iterm2"], pinned: ["wget"])
        await app.prepare()
        let model = app.updates
        model.setVisibility(.ignoreVersion, for: try XCTUnwrap(model.updates.first { $0.name == "redis" }))
        model.setVisibility(.snooze, for: try XCTUnwrap(model.updates.first { $0.name == "gh" }))
        model.filter = .formulae
        model.query = "jq"
        model.selectAllVisible()
        let before = try commands(host)
        for _ in 0..<20 {
            open(menu)
            open(submenu)
            XCTAssertEqual(model.count, 2)
            XCTAssertNotNil(menu.item(withTitle: "2 updates available"))
            XCTAssertTrue(submenu.items.contains { $0.title.hasPrefix("Last checked ") })
            XCTAssertEqual(submenu.items.map(\.title).filter { $0.contains("→") }.sorted(),
                           ["iterm2   1.0.0 → 1.1.0", "jq   1.0.0 → 1.1.0"])
            close(submenu)
            close(menu)
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(try commands(host), before)
        XCTAssertEqual(windows, 0)
        XCTAssertEqual(app.state.page, .dashboard)
        XCTAssertEqual(model.selectedIDs, ["formula:jq"])
        XCTAssertEqual(model.query, "jq")
        let row = try XCTUnwrap(submenu.items.firstIndex { $0.title.hasPrefix("iterm2 ") })
        submenu.performActionForItem(at: row)
        XCTAssertEqual(app.state.page, .updates)
        XCTAssertEqual(model.filter, .casks)
        XCTAssertEqual(model.visibleUpdates.map(\.name), ["iterm2"])
        XCTAssertTrue(model.selectedIDs.isEmpty)
        submenu.performActionForItem(at: try XCTUnwrap(submenu.items.firstIndex { $0.title == "Show all updates" }))
        XCTAssertFalse(model.hasFilter)
        XCTAssertEqual(windows, 2)
        XCTAssertEqual(try commands(host), before)
        withExtendedLifetime(status) {}
    }

    func testServicesAndActivityReflectCommandsButNeverRunThemOnOpen() async throws {
        let host = try await harness(overrides: #"""
        case "$*" in
          "services list --json")
            redis=started
            [ ! -f "$0.stopped" ] || redis=stopped
            echo '[{"name":"etcd","status":"none"},{"name":"redis","status":"'$redis'","user":"secret-user"},{"name":"broken","status":"error"},{"name":"other","status":"scheduled"}]'
            exit 0 ;;
          "services stop redis")
            /usr/bin/touch "$0.stopped"
            echo "private command output"
            exit 0 ;;
        esac
        """#)
        let app = host.environment
        try host.fake.setOutdated()
        var windows = 0
        let status = StatusMenu(app: app) { windows += 1 }
        let services = try XCTUnwrap(status.menu.item(withTitle: "Services")?.submenu)
        let activity = try XCTUnwrap(status.menu.item(withTitle: "Recent Activity")?.submenu)
        open(status.menu)
        open(services)
        XCTAssertNotNil(services.item(withTitle: "Loading services..."))
        close(services)
        open(activity)
        XCTAssertNotNil(activity.item(withTitle: "No operations yet"))
        close(activity)
        close(status.menu)
        XCTAssertFalse(FileManager.default.fileExists(atPath: host.fake.executable.path + ".calls"))

        await app.prepare()
        let initial = try commands(host)
        XCTAssertEqual(initial.filter { $0 == "services list --json" }.count, 1)
        open(status.menu)
        open(services)
        XCTAssertTrue(services.items.first?.title.hasPrefix("Last checked ") == true)
        XCTAssertEqual(services.items.compactMap { $0.image == nil ? nil : $0.title },
                       ["redis · started", "etcd · stopped", "broken · error", "other · unknown"])
        close(services)
        close(status.menu)
        XCTAssertEqual(try commands(host), initial)

        await app.performServiceAction(.stop, on: "redis")
        await app.performServiceAction(.start, on: "broken")
        XCTAssertEqual(app.history.entries.map(\.status), [.failed, .success])
        let before = try commands(host)
        XCTAssertEqual(before.filter { $0.hasPrefix("services ") },
                       ["services list --json", "services stop redis", "services list --json",
                        "services start broken", "services list --json"])
        for _ in 0..<20 {
            open(status.menu)
            open(services)
            XCTAssertNotNil(services.item(withTitle: "redis · stopped"))
            XCTAssertNil(services.item(withTitle: "redis · started"))
            close(services)
            open(activity)
            let rows = activity.items.filter { $0.image != nil }
            XCTAssertEqual(rows.count, 2)
            let first = try XCTUnwrap(rows.first)
            let second = try XCTUnwrap(rows.dropFirst().first)
            XCTAssertTrue(first.title.hasPrefix("Failed to start broken"))
            XCTAssertTrue(second.title.hasPrefix("Stopped redis"))
            XCTAssertTrue(details(first).hasPrefix("failed · "))
            XCTAssertTrue(details(second).hasPrefix("success · "))
            XCTAssertFalse(rows.contains { ($0.title + details($0)).contains("private command output") })
            close(activity)
            close(status.menu)
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(try commands(host), before)
        XCTAssertEqual(windows, 0)
        XCTAssertEqual(app.state.page, .dashboard)

        app.state.toasts.forEach { app.state.dismiss($0.id) }
        services.performActionForItem(at: try XCTUnwrap(services.items.firstIndex { $0.title == "redis · stopped" }))
        XCTAssertEqual(app.state.page, .services)
        XCTAssertEqual(app.state.pendingService, "redis")
        let window = try await host.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(180))
        defer { window.contentView = nil }
        XCTAssertNil(app.state.pendingService)
        let scrolls = host.scrollViews(in: try XCTUnwrap(window.contentView))
        let page = try XCTUnwrap(scrolls.max { $0.bounds.width < $1.bounds.width })
        XCTAssertGreaterThan(page.documentVisibleRect.minY, 0, "Reveal the table below the operation progress panel")
        XCTAssertTrue(try host.snapshot(window, named: "menu-service").hasVisibleContent)
        activity.performActionForItem(at: try XCTUnwrap(activity.items.firstIndex { $0.title.hasPrefix("Stopped redis") }))
        XCTAssertEqual(app.state.page, .history)
        XCTAssertEqual(app.state.pendingHistoryGroup, app.history.entries.last?.id)
        try await waitUntil { app.state.pendingHistoryGroup == nil }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(try host.snapshot(window, named: "menu-history").hasVisibleContent)
        XCTAssertEqual(windows, 2)
        XCTAssertEqual(try commands(host), before)

        window.contentView = nil
        let filtered = try await host.host(HistoryView(filter: HistoryFilter(query: "unrelated")),
                                           size: CGSize(width: 660, height: 380))
        defer { filtered.contentView = nil }
        activity.performActionForItem(at: try XCTUnwrap(activity.items.firstIndex { $0.title.hasPrefix("Stopped redis") }))
        try await waitUntil { app.state.pendingHistoryGroup == nil }
        let history = try XCTUnwrap(host.scrollViews(in: try XCTUnwrap(filtered.contentView)).first)
        try await waitUntil { history.documentVisibleRect.minY > 0 }
        XCTAssertTrue(try host.snapshot(filtered, named: "menu-history-filtered").hasVisibleContent)
        XCTAssertEqual(try commands(host), before)

        let reopened = try await AppTestHarness(fake: host.fake)
        let restored = StatusMenu(app: reopened.environment, showWindow: {})
        let recent = try XCTUnwrap(restored.menu.item(withTitle: "Recent Activity")?.submenu)
        open(restored.menu)
        open(recent)
        XCTAssertEqual(recent.items.filter { $0.image != nil }.count, 2)
        XCTAssertTrue(try XCTUnwrap(recent.items.first).title.hasPrefix("Failed to start broken"))
        close(recent)
        close(restored.menu)
        await reopened.tearDown(removeFixture: false)
        XCTAssertEqual(try commands(host), before)
    }

    private func details(_ item: NSMenuItem) -> String {
        if #available(macOS 14.4, *) { return item.subtitle ?? "" }
        return item.title.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
    }

    func testServiceMenuLimitsRowsAndRevealsARunningServiceAtTheEndOfTheTable() async throws {
        let host = try await harness(overrides: #"""
        if [ "$*" = "services list --json" ]; then /bin/cat "$0.services"; exit 0; fi
        """#)
        let app = host.environment
        let fixture = host.fake.executable.appendingPathExtension("services")
        let stopped = (1...14).map { BrewService(name: "svc\($0)", status: .stopped) }
        try JSONEncoder().encode(stopped + [BrewService(name: "redis", status: .started)]).write(to: fixture)
        try host.fake.setOutdated()
        await app.prepare()
        let before = try commands(host)
        let status = StatusMenu(app: app, showWindow: {})
        let menu = try XCTUnwrap(status.menu.item(withTitle: "Services")?.submenu)
        open(menu)
        let rows = menu.items.filter { $0.image != nil }
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows.first?.title, "redis · started")
        XCTAssertNotNil(menu.item(withTitle: "+5 more"))
        let redis = try XCTUnwrap(menu.items.firstIndex { $0.title == "redis · started" })
        menu.performActionForItem(at: redis)
        close(menu)
        let window = try await host.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(180))
        XCTAssertNil(app.state.pendingService)
        let scrolls = host.scrollViews(in: try XCTUnwrap(window.contentView))
        let table = try XCTUnwrap(scrolls.first { ($0.documentView?.bounds.height ?? 0) >= 15 * 64 })
        let height = try XCTUnwrap(table.documentView).bounds.height
        try await waitUntil { table.documentVisibleRect.maxY >= height - 2 }
        XCTAssertTrue(try host.snapshot(window, named: "menu-long-services").hasVisibleContent)
        window.contentView = nil
        XCTAssertEqual(try commands(host), before)

        // The selected service may disappear between opening a submenu and clicking its row.
        app.state.select(.dashboard)
        open(menu)
        try JSONEncoder().encode(stopped).write(to: fixture)
        await app.services.refresh()
        let afterRefresh = try commands(host)
        menu.performActionForItem(at: redis)
        close(menu)
        XCTAssertEqual(app.state.page, .dashboard)
        XCTAssertNil(app.state.pendingService)
        XCTAssertEqual(try commands(host), afterRefresh)
    }

    func testRemovingPackageRefreshesServicesWithoutReadingOnMenuOpen() async throws {
        let host = try await harness(overrides: #"""
        case "$*" in
          "services list --json")
            if [ -f "$0.removed" ]; then echo '[]'; else echo '[{"name":"redis","status":"started"}]'; fi
            exit 0 ;;
          "uninstall redis") /usr/bin/touch "$0.removed"; exit 0 ;;
          list\ --formula*)
            if [ -f "$0.removed" ]; then echo '{"formulae":[]}'; else echo '{"formulae":[{"name":"redis","versions":["1"]}]}'; fi
            exit 0 ;;
        esac
        """#)
        try host.fake.setOutdated()
        let app = host.environment
        await app.prepare()
        let status = StatusMenu(app: app) { XCTFail("Redis is no longer installed") }
        let services = try XCTUnwrap(status.menu.item(withTitle: "Services")?.submenu)
        open(services)
        let redis = try XCTUnwrap(services.items.firstIndex { $0.title == "redis · started" })
        await app.uninstallPackage(.init(name: "redis", kind: .formula))
        let before = try commands(host)
        XCTAssertEqual(before.filter { $0 == "services list --json" }.count, 2)
        XCTAssertFalse(app.library.isInstalled(name: "redis", kind: .formula))
        services.performActionForItem(at: redis)
        close(services)
        open(services)
        XCTAssertNil(services.item(withTitle: "redis · started"))
        XCTAssertNotNil(services.item(withTitle: "No Homebrew services found"))
        close(services)
        XCTAssertEqual(try commands(host), before)
        withExtendedLifetime(status) {}
    }

    func testServiceFailureIsNotASuccessfulEmptyListOrStaleData() async throws {
        let host = try await harness(overrides: #"""
        if [ "$*" = "services list --json" ]; then
          if [ -f "$0.fail" ]; then exit 1; fi
          if [ -f "$0.empty" ]; then echo '[]'; exit 0; fi
        fi
        """#)
        let app = host.environment
        try host.fake.setOutdated()
        await app.prepare()
        let status = StatusMenu(app: app, showWindow: {})
        let services = try XCTUnwrap(status.menu.item(withTitle: "Services")?.submenu)
        for (flag, title) in [("fail", "Failed to load services"), ("empty", "No Homebrew services found")] {
            let marker = host.fake.executable.appendingPathExtension(flag)
            try Data().write(to: marker)
            await app.services.refresh()
            try FileManager.default.removeItem(at: marker)
            let before = try commands(host)
            open(status.menu)
            open(services)
            XCTAssertNotNil(services.item(withTitle: title))
            XCTAssertNil(services.item(withTitle: "redis · started"))
            close(services)
            close(status.menu)
            services.performActionForItem(at: services.numberOfItems - 1)
            XCTAssertEqual(app.state.page, .services)
            let window = try await host.host(RootView(), settle: .milliseconds(150))
            window.contentView = nil
            XCTAssertEqual(try commands(host), before)
        }
        app.services.invalidate()
        open(services)
        XCTAssertNotNil(services.item(withTitle: "Services not checked yet"))
        close(services)
    }

    func testRecentActivityIsBoundedAndClearedItemsCannotBeReplayed() async throws {
        let host = try await harness()
        let app = host.environment
        let status = StatusMenu(app: app, showWindow: {})
        let recent = try XCTUnwrap(status.menu.item(withTitle: "Recent Activity")?.submenu)
        for (i, result) in [HistoryStatus.success, .success, .success, .failed, .cancelled, .interrupted].enumerated() {
            app.history.add(HistoryEntry(kind: .install, status: result, title: "item \(i)", stdout: "private"))
        }
        open(recent)
        let rows = recent.items.filter { $0.image != nil }
        XCTAssertEqual(rows.map { String($0.title.prefix(6)) }, ["item 5", "item 4", "item 3", "item 2", "item 1"])
        XCTAssertTrue(details(try XCTUnwrap(rows.first)).hasPrefix("Interrupted · "))
        XCTAssertTrue(details(try XCTUnwrap(rows.dropFirst().first)).hasPrefix("cancelled · "))
        app.history.clear()
        recent.performActionForItem(at: 0)
        XCTAssertEqual(app.state.page, .dashboard)
        XCTAssertNil(app.state.pendingHistoryGroup)
        close(recent)
        open(recent)
        XCTAssertNotNil(recent.item(withTitle: "No operations yet"))
        close(recent)
        recent.performActionForItem(at: recent.numberOfItems - 1)
        XCTAssertEqual(app.state.page, .history)
        XCTAssertNil(app.state.pendingHistoryGroup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: host.fake.executable.path + ".calls"))
    }

    func testCheckRequestsTheWindowConfirmationNotAnImmediateCommand() async throws {
        let host = try await harness()
        let app = host.environment
        try host.fake.setOutdated(formulae: ["jq"])
        await app.prepare()
        let status = StatusMenu(app: app, showWindow: {})
        let before = try commands(host)
        open(status.menu)
        let index = try XCTUnwrap(status.menu.items.firstIndex { $0.title == "Check for updates" })
        XCTAssertTrue(status.menu.items[index].isEnabled)
        close(status.menu)
        status.menu.performActionForItem(at: index)
        XCTAssertEqual(app.state.page, .updates)
        XCTAssertTrue(app.state.pendingUpdateCheck)
        let window = try await host.host(RootView(), settle: .milliseconds(200))
        defer { window.contentView = nil }
        XCTAssertFalse(app.state.pendingUpdateCheck)
        XCTAssertTrue(try host.snapshot(window, named: "status-menu-check").hasVisibleContent)
        XCTAssertEqual(try commands(host), before)
        XCTAssertTrue(app.history.entries.isEmpty)
    }

    func testLiveProgressChangesWhileTrackingAndOpensTheRightPage() async throws {
        let host = try await harness(overrides: #"""
        if [ "$1" = upgrade ]; then
          echo "==> Upgrading redis"
          i=0
          while [ ! -f "$0.finish" ] && [ "$i" -lt 160 ]; do /bin/sleep 0.05; i=$((i+1)); done
          exit 0
        fi
        """#)
        let app = host.environment
        try host.fake.setOutdated(formulae: ["redis"])
        await app.prepare()
        let status = StatusMenu(app: app, showWindow: {})
        open(status.menu)
        let check = try XCTUnwrap(status.menu.item(withTitle: "Check for updates"))
        let run = Task { await app.upgradePackage(.init(name: "redis", kind: .formula)) }
        try await waitUntil {
            status.menu.item(withTitle: "Upgrading redis…") != nil && app.operations.progress?.stdout.isEmpty == false
        }
        XCTAssertFalse(check.isEnabled)
        let before = try commands(host)
        let submenu = try XCTUnwrap(status.menu.items.compactMap(\.submenu).first)
        open(submenu)
        close(submenu)
        let index = try XCTUnwrap(status.menu.items.firstIndex { $0.title == "Upgrading redis…" && !$0.isHidden })
        status.menu.performActionForItem(at: index)
        XCTAssertEqual(app.state.page, .updates)
        XCTAssertEqual(try commands(host), before)
        try host.fake.setOutdated()
        try Data().write(to: host.fake.executable.appendingPathExtension("finish"))
        await run.value
        try await waitUntil { check.isEnabled && status.menu.items[index].isHidden }
        XCTAssertEqual(app.operations.progress?.status, .success)
        XCTAssertNotNil(status.menu.item(withTitle: "No active updates"))
        close(status.menu)
        XCTAssertEqual(try commands(host).filter { $0.hasPrefix("upgrade ") }.count, 1)
    }

    func testInstallingACaskRoutesToCasksAndDoesNotRepeatTheInstall() async throws {
        let host = try await harness()
        let app = host.environment
        try host.fake.setOutdated()
        await app.prepare()
        let status = StatusMenu(app: app, showWindow: {})
        let run = Task { await app.installPackage(.init(name: "iterm2", kind: .cask)) }
        try await waitUntil { app.operations.progress?.status == .running }
        open(status.menu)
        let item = try XCTUnwrap(status.menu.items.firstIndex { $0.title == "Installing iterm2…" })
        close(status.menu)
        status.menu.performActionForItem(at: item)
        XCTAssertEqual(app.state.page, .casks)
        await run.value
        XCTAssertEqual(try commands(host).filter { $0.hasPrefix("install ") }, ["install --cask iterm2"])
    }

    func testStaleMenuItemDoesNotReplaceAnExistingFilter() async throws {
        let host = try await harness()
        let app = host.environment
        try host.fake.setOutdated(formulae: ["jq", "redis"])
        await app.prepare()
        app.updates.query = "jq"
        let status = StatusMenu(app: app) { XCTFail("The target has disappeared") }
        let submenu = try XCTUnwrap(status.menu.items.compactMap(\.submenu).first)
        open(status.menu)
        open(submenu)
        let index = try XCTUnwrap(submenu.items.firstIndex { $0.title.hasPrefix("redis ") })
        try host.fake.setOutdated(formulae: ["jq"])
        await app.refreshOutdatedInBackground()
        let before = try commands(host)
        submenu.performActionForItem(at: index)
        XCTAssertEqual(try commands(host), before)
        XCTAssertEqual(app.updates.query, "jq")
        XCTAssertEqual(app.state.page, .dashboard)
        close(submenu)
        close(status.menu)
    }

    func testLongListAndFailedRead() async throws {
        let host = try await harness()
        let app = host.environment
        let status = StatusMenu(app: app, showWindow: {})
        let submenu = try XCTUnwrap(status.menu.items.compactMap(\.submenu).first)
        try host.fake.setOutdated(formulae: (1...13).map { "item\($0)" })
        await app.prepare()
        open(status.menu)
        open(submenu)
        XCTAssertEqual(submenu.items.filter { $0.title.contains("→") }.count, 10)
        XCTAssertNotNil(submenu.item(withTitle: "+3 more"))
        let stale = try XCTUnwrap(submenu.items.firstIndex { $0.title.contains("→") })
        host.fake.clearOutdated()
        await app.updates.refresh()
        try await waitUntil { status.menu.item(withTitle: "Failed to load updates") != nil }
        XCTAssertFalse(submenu.items[stale].isEnabled)
        let before = try commands(host)
        submenu.performActionForItem(at: stale)
        XCTAssertEqual(app.state.page, .dashboard)
        XCTAssertEqual(app.updates.count, 13)
        close(submenu)
        open(submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Show all updates"])
        close(submenu)
        XCTAssertEqual(try commands(host), before)
        try host.fake.setOutdated(formulae: ["jq"])
        await app.updates.refresh()
        open(submenu)
        XCTAssertNotNil(submenu.items.first { $0.title.hasPrefix("jq ") })
        close(submenu)
        host.fake.clearOutdated()
        await app.refreshOutdatedInBackground()
        XCTAssertNil(app.updates.error)
        XCTAssertEqual(app.updates.count, 1)
        open(submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Show all updates"])
        close(submenu)
        close(status.menu)
    }

    /// Opt in on a Mac with a WindowServer session. No Accessibility permissions or clicks needed.
    func testAppKitMenuTracking() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BREWWERY_TEST_MENU_POPUP"] == "1")
        let host = try await harness()
        let app = host.environment
        try host.fake.setOutdated(formulae: ["jq", "redis"], casks: ["iterm2"])
        await app.prepare()
        await app.performServiceAction(.restart, on: "redis")
        let status = StatusMenu(app: app) { XCTFail("Opening a menu must not open a window") }
        let before = try commands(host)
        let menu = status.menu
        let submenus = menu.items.compactMap(\.submenu)
        XCTAssertEqual(submenus.count, 3)
        let point = NSPoint(x: 80, y: 370)
        // popUp blocks until tracking ends. Check the actual row inside AppKit's
        // tracking loop, not with a fixed delay or an expectation after it closes.
        var sawProgress = false
        let deadline = ContinuousClock.now + .seconds(2)
        let probe = Timer(timeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated {
                let menu = status.menu
                if app.homebrewCheckPhase == nil {
                    XCTAssertNotNil(menu.item(withTitle: "3 updates available"))
                    app.homebrewCheckPhase = .updatingMetadata
                    return
                }
                sawProgress = menu.items.contains { !$0.isHidden && $0.title == "Updating Homebrew metadata..." }
                if sawProgress || ContinuousClock.now >= deadline { menu.cancelTrackingWithoutAnimation() }
            }
        }
        RunLoop.main.add(probe, forMode: .eventTracking)
        RunLoop.main.add(probe, forMode: .common)
        menu.popUp(positioning: nil, at: point, in: nil)
        probe.invalidate()
        XCTAssertNotNil(menu.item(withTitle: "3 updates available"))
        XCTAssertEqual(app.homebrewCheckPhase, .updatingMetadata)
        XCTAssertTrue(sawProgress, "Live progress must be visible before the menu closes")
        app.homebrewCheckPhase = nil
        for (index, submenu) in submenus.enumerated() {
            let end = Timer(fire: Date().addingTimeInterval(0.2), interval: 0, repeats: false) { _ in
                MainActor.assumeIsolated { status.menu.items.compactMap(\.submenu)[index].cancelTrackingWithoutAnimation() }
            }
            RunLoop.main.add(end, forMode: .eventTracking)
            RunLoop.main.add(end, forMode: .common)
            submenu.popUp(positioning: nil, at: point, in: nil)
            end.invalidate()
        }
        XCTAssertEqual(submenus.first?.items.filter { $0.title.contains("→") }.count, 3)
        XCTAssertNotNil(menu.item(withTitle: "Services")?.submenu?.item(withTitle: "redis · started"))
        let recent = try XCTUnwrap(menu.item(withTitle: "Recent Activity")?.submenu)
        XCTAssertTrue(recent.items.contains { $0.title.hasPrefix("Restarted redis") && details($0).hasPrefix("success · ") })
        XCTAssertEqual(try commands(host), before)
        withExtendedLifetime(status) {}
    }
}
