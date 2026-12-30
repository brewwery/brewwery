import AppKit
import BrewweryCore
import SwiftUI
import XCTest
@testable import Brewwery

/// Renders every screen and overlay against the `brew` double.
///
/// Each render is checked for real content. With `BREWWERY_SNAPSHOT_DIR` set, the PNGs are
/// kept for review:
///
///     BREWWERY_SNAPSHOT_DIR=/tmp/brewwery-snapshots swift test --filter RenderingTests
@MainActor
final class RenderingTests: XCTestCase {
    private var harness: AppTestHarness!
    private var app: AppEnvironment { harness.environment }

    override func setUp() async throws {
        harness = try await AppTestHarness()
        await app.prepare()
        await harness.assertUsingDouble()
    }

    override func tearDown() async throws {
        await harness?.tearDown()
    }

    func testLongUpdateActionsWrapAtMinimumWindowWidth() async throws {
        let header = PageHeader(title: "Updates", filter: .constant("")) {
            ActionButton(title: "Actualiser la liste", systemImage: "arrow.clockwise") {}
            ActionButton(title: "Rechercher des mises à jour", systemImage: "arrow.triangle.2.circlepath") {}
            ActionButton(title: "Tout mettre à jour", systemImage: "arrow.down.circle") {}
        }
        let width = Metrics.minimumWindowSize.width - Metrics.sidebarWidth - 2 * Metrics.contentPadding - 1
        let view = NSHostingController(rootView: header.environment(app))
        let compact = view.sizeThatFits(in: CGSize(width: width, height: 500))
        let wide = view.sizeThatFits(in: CGSize(width: 1400, height: 500))
        XCTAssertLessThanOrEqual(compact.width, width)
        XCTAssertGreaterThanOrEqual(compact.height - wide.height, Metrics.controlHeight * 2)
    }

    func testLongSnapshotTitleAndActionFitAtMinimumWindowWidth() throws {
        // SwiftPM tests have no compiled main-bundle catalog. Size the actual translations.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Localization/Localizable.xcstrings"))
        let catalog = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        func label(_ key: String, _ language: String) throws -> String {
            if language == "en" { return key }
            let translations = try XCTUnwrap(strings[key]?["localizations"] as? [String: [String: Any]])
            let unit = try XCTUnwrap(translations[language]?["stringUnit"] as? [String: String])
            return try XCTUnwrap(unit["value"])
        }
        let width = Metrics.minimumWindowSize.width - Metrics.sidebarWidth - 2 * Metrics.contentPadding - 1
        for language in ["en", "de", "es", "fr", "pt"] {
            let title = try label("Environment snapshots", language)
            for key in ["Take snapshot", "Taking snapshot...", "Cancelling..."] {
                let action = try label(key, language)
                let header = PageHeader(title: "\(title)", filter: .constant("")) {
                    ActionButton(title: "\(action)", systemImage: "camera", isBusy: key != "Take snapshot") {}
                }
                let view = NSHostingController(rootView: header.environment(app))
                let compact = view.sizeThatFits(in: CGSize(width: width, height: 500))
                XCTAssertLessThanOrEqual(compact.width, width, "\(language): \(action)")
                if language == "fr" && key == "Taking snapshot..." {
                    let wide = view.sizeThatFits(in: CGSize(width: 1400, height: 500))
                    XCTAssertGreaterThan(compact.height, wide.height)
                }
            }
        }
    }

    func testEveryPageRendersInBothThemes() async throws {
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            for page in Page.allCases {
                app.state.select(page)
                let window = try await harness.host(RootView(), appearance: appearance)
                let image = try harness.snapshot(window, named: "page-\(page.rawValue)-\(theme)")
                XCTAssertTrue(image.hasVisibleContent, "\(page.rawValue) rendered blank in \(theme)")
            }
        }
    }

    func testSettingsCreditAndStorageErrorRenderInBothThemes() async throws {
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            let settings = try await harness.host(SettingsView().padding(24), size: CGSize(width: 1000, height: 2200), appearance: appearance)
            XCTAssertTrue(try harness.snapshot(settings, named: "settings-full-\(theme)").hasVisibleContent)
        }
        // A regular file where a storage directory should be makes writes fail reliably.
        let blocked = harness.fake.directory.appendingPathComponent("blocked-state")
        try Data("blocked".utf8).write(to: blocked)
        let favorites = await FavoritesStore(directory: blocked)
        favorites.add(name: "redis", kind: .formula)
        let environment = AppEnvironment(client: app.client, settings: app.settings, history: app.history,
                                         favorites: favorites, ignoredUpdates: app.ignoredUpdates, updateDriver: nil)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            let window = try await harness.host(RootView().environment(environment), appearance: appearance)
            XCTAssertTrue(try harness.snapshot(window, named: "storage-error-\(theme)").hasVisibleContent)
        }
    }

    func testConfirmationDialogShowsTheExactCommand() async throws {
        let request = ConfirmationRequest.uninstall(.init(name: "iterm2", kind: .cask))
        XCTAssertEqual(request.command, "brew uninstall --cask iterm2")
        XCTAssertEqual(request.confirmLabel, "Uninstall")

        let window = try await harness.host(
            ConfirmationDialogView(request: request, onCancel: {}, onConfirm: {}),
            size: CGSize(width: 720, height: 420),
            settle: .milliseconds(200)
        )
        XCTAssertTrue(try harness.snapshot(window, named: "overlay-confirmation").hasVisibleContent)
    }

    func testPackageDetailDrawerRendersEverySection() async throws {
        let info = PackageInfo(
            name: "redis",
            fullName: "redis",
            kind: .formula,
            description: "Persistent key-value database, with built-in net interface",
            homepage: "https://redis.io/",
            latestVersion: "8.2.1",
            installedVersion: "8.2.0",
            dependencies: ["openssl@3"],
            caveats: "To start redis now and restart at login:\n  brew services start redis",
            installed: true,
            rawJSON: "{\"formulae\":[]}"
        )

        let window = try await harness.host(
            PackageDetailDrawer(
                detail: .info(info),
                dependents: ["hiredis"],
                onClose: {},
                onUninstall: { _ in }
            ),
            size: CGSize(width: 900, height: 1_100),
            settle: .milliseconds(300)
        )
        XCTAssertTrue(try harness.snapshot(window, named: "overlay-drawer").hasVisibleContent)
    }

    func testProgressPanelRendersLiveOutputWhileRunning() async throws {
        let run = Task { await app.upgradePackage(.init(name: "redis", kind: .formula)) }
        _ = await harness.fake.waitForGrandchildPID()

        let window = try await harness.host(
            VStack { OperationProgressPanel() }.padding(24),
            size: CGSize(width: 900, height: 520),
            settle: .milliseconds(400)
        )
        XCTAssertEqual(app.operations.progress?.status, .running)
        XCTAssertTrue(try harness.snapshot(window, named: "overlay-progress-running").hasVisibleContent)

        await app.operations.cancel()
        await run.value
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(try harness.snapshot(window, named: "overlay-progress-cancelled").hasVisibleContent)
    }

    func testHomebrewNotFoundStateRenders() async throws {
        let suite = "brewwery-missing-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        // Fresh settings: the shared harness settings carry the double's path.
        let missing = AppEnvironment(
            client: HomebrewClient(
                detector: HomebrewDetector(candidatePaths: ["/nonexistent/brew"], environment: ["PATH": "/nonexistent"])
            ),
            settings: SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))),
            history: app.history,
            favorites: app.favorites,
            ignoredUpdates: app.ignoredUpdates
        )
        await missing.prepare()
        XCTAssertTrue(missing.system.isHomebrewMissing)

        let hosting = NSHostingView(rootView: RootView().environment(missing))
        hosting.frame = CGRect(origin: .zero, size: Metrics.defaultWindowSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        try await Task.sleep(for: .milliseconds(1_200))

        XCTAssertTrue(try harness.snapshot(window, named: "state-homebrew-not-found").hasVisibleContent)
    }
}

// MARK: - Brewfile comparison

extension RenderingTests {
    func testBrewfileComparisonRenders() async throws {
        app.brewfile.open(starter: StarterBrewfileCatalog.all[0])
        await app.checkBrewfile()
        XCTAssertNotNil(app.brewfile.plan)
        app.state.select(.brewfile)

        let window = try await harness.host(RootView())
        XCTAssertTrue(try harness.snapshot(window, named: "page-brewfile-comparison").hasVisibleContent)
    }
}
