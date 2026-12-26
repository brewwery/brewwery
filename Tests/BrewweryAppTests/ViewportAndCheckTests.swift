import AppKit
import BrewweryCore
import SwiftUI
import XCTest
@testable import Brewwery

@MainActor
final class ViewportAndCheckTests: XCTestCase {
    func testDrawerFillsTheViewportAndScrollsToItsLastAction() async throws {
        let host = try await AppTestHarness()
        addTeardownBlock { await host.tearDown() }
        let cask = Cask(token: "gcloud-cli")
        let size = CGSize(width: 840, height: 576)

        for listHeight: CGFloat in [64, 1400] {
            let window = try await host.host(
                PageScrollView { Text(cask.token).frame(height: listHeight) }
                    .overlay { PackageDetailDrawer(detail: .cask(cask), onClose: {}, onUninstall: { _ in }) }
                    .frame(width: size.width, height: size.height),
                size: size, settle: .milliseconds(150)
            )
            let root = try XCTUnwrap(window.contentView)
            let scrolls = host.scrollViews(in: root)
            let drawer = try XCTUnwrap(scrolls.first { abs($0.bounds.width - Metrics.drawerWidth) < 2 },
                                       "Scroll view sizes: \(scrolls.map(\.bounds))")
            let page = try XCTUnwrap(scrolls.first { $0.bounds.width > Metrics.drawerWidth + 20 })
            XCTAssertEqual(drawer.bounds.height, size.height - 57, accuracy: 2)
            let pageOffset = page.contentView.bounds.origin
            let document = try XCTUnwrap(drawer.documentView)
            XCTAssertGreaterThan(document.bounds.height, drawer.contentView.bounds.height)
            drawer.contentView.scroll(to: CGPoint(x: 0, y: document.bounds.maxY - drawer.contentView.bounds.height))
            drawer.reflectScrolledClipView(drawer.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(drawer.documentVisibleRect.maxY, document.bounds.maxY, accuracy: 2)
            XCTAssertEqual(page.contentView.bounds.origin, pageOffset)
            XCTAssertTrue(try host.snapshot(window, named: "drawer-bottom-\(Int(listHeight))").hasVisibleContent)
        }
    }

    func testManualCheckSpansBothCommandsKeepsRowsAndIgnoresRepeatedClicks() async throws {
        let host = try await AppTestHarness(overrides: #"""
        dir=$(/usr/bin/dirname "$0")
        wait_for() {
          i=0
          while [ ! -f "$dir/$1" ] && [ "$i" -lt 150 ]; do /bin/sleep 0.05; i=$((i+1)); done
        }
        if [ "$1" = update ]; then
          echo update >> "$dir/checks"
          wait_for allow-update
          exit 0
        fi
        if [ "$1" = outdated ] && [ -f "$dir/checks" ]; then
          /usr/bin/touch "$dir/reading"
          wait_for allow-read
          echo '{"formulae":[],"casks":[]}'
          exit 0
        fi
        """#)
        addTeardownBlock { await host.tearDown() }
        let app = host.environment
        let directory = host.fake.directory
        try host.fake.setOutdated(formulae: ["jq"])
        await app.system.load()
        await app.updates.refresh()
        app.state.select(.updates)
        let status = StatusMenu(app: app, showWindow: {})
        status.menu.delegate?.menuNeedsUpdate?(status.menu)
        status.menu.delegate?.menuWillOpen?(status.menu)
        defer { status.menu.delegate?.menuDidClose?(status.menu) }
        let check = try XCTUnwrap(status.menu.item(withTitle: "Check for updates"))
        let task = Task { await app.refreshHomebrewMetadata() }
        try await waitForFile("checks", in: directory)
        XCTAssertEqual(app.homebrewCheckPhase, .updatingMetadata)
        await app.refreshHomebrewMetadata()
        let window = try await host.host(RootView(), settle: .milliseconds(150))
        XCTAssertNotNil(status.menu.item(withTitle: "Updating Homebrew metadata..."))
        XCTAssertFalse(check.isEnabled)
        XCTAssertTrue(try host.snapshot(window, named: "manual-check-metadata").hasVisibleContent)
        try Data().write(to: directory.appendingPathComponent("allow-update"))
        try await waitForFile("reading", in: directory)
        XCTAssertEqual(app.homebrewCheckPhase, .readingPackages)
        XCTAssertNotNil(status.menu.item(withTitle: "Checking installed packages..."))
        XCTAssertFalse(check.isEnabled)
        XCTAssertTrue(app.updates.isLoading)
        XCTAssertEqual(app.updates.updates.map(\.name), ["jq"])
        XCTAssertTrue(try host.snapshot(window, named: "manual-check-packages").hasVisibleContent)
        await app.refreshHomebrewMetadata()
        try Data().write(to: directory.appendingPathComponent("allow-read"))
        await task.value
        XCTAssertNil(app.homebrewCheckPhase)
        XCTAssertTrue(app.updates.updates.isEmpty)
        XCTAssertEqual(app.history.entries.map(\.command), ["brew update"])
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("checks"), encoding: .utf8), "update\n")
    }

    func testManualCheckReloadsHomebrewVersionAfterSelfUpdate() async throws {
        let host = try await AppTestHarness(overrides: #"""
        case "$1" in
          --version) if [ -f "$0.new" ]; then echo "Homebrew 6.1.0"; exit 0; fi ;;
          config) if [ -f "$0.new" ]; then echo "HOMEBREW_VERSION: 6.1.0"; exit 0; fi ;;
          update) /usr/bin/touch "$0.new"; exit 0 ;;
        esac
        """#)
        addTeardownBlock { await host.tearDown() }
        try host.fake.setOutdated()
        let app = host.environment
        await app.prepare()
        XCTAssertEqual(app.system.info?.version, "4.5.0-test")
        await app.refreshHomebrewMetadata()
        XCTAssertEqual(app.system.info?.version, "6.1.0")
        XCTAssertEqual(app.history.entries.map(\.command), ["brew update"])
    }

    func testMetadataErrorAllowsAnotherCheck() async throws {
        let host = try await AppTestHarness(overrides: #"if [ "$1" = update ]; then echo offline >&2; exit 1; fi"#)
        addTeardownBlock { await host.tearDown() }
        try host.fake.setOutdated()
        for attempt in 1...2 {
            await host.environment.refreshHomebrewMetadata()
            XCTAssertNil(host.environment.homebrewCheckPhase)
            XCTAssertEqual(host.environment.history.entries.count, attempt)
            XCTAssertEqual(host.environment.history.entries.first?.status, .failed)
        }
    }

    private func waitForFile(_ name: String, in directory: URL) async throws {
        let path = directory.appendingPathComponent(name).path
        let deadline = ContinuousClock.now + .seconds(4)
        while !FileManager.default.fileExists(atPath: path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Test brew did not reach \(name)")
    }
}
