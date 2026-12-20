import BrewweryCore
import BrewweryTestSupport
import SwiftUI
import UserNotifications
import XCTest
@testable import Brewwery

@MainActor
private final class RecordingNotifications: PackageNotificationDriver {
    var permission: UNAuthorizationStatus = .authorized
    var prompts = 0
    var rejectDelivery = false
    var onPost: (() throws -> Void)?
    var requests: [UNNotificationRequest] = []

    func authorization() async -> UNAuthorizationStatus { permission }

    func requestAlerts() async throws -> Bool {
        prompts += 1
        permission = .authorized
        return true
    }

    func post(_ request: UNNotificationRequest) async throws {
        if rejectDelivery { throw CocoaError(.fileWriteUnknown) }
        try onPost?()
        requests.append(request)
    }
}

@MainActor
final class PackageNotificationTests: XCTestCase {
    private let center = RecordingNotifications()

    private func makeHarness() async throws -> AppTestHarness {
        let harness = try await AppTestHarness(fake: FakeBrew(), notificationDriver: center)
        addTeardownBlock { await harness.tearDown() }
        await harness.assertUsingDouble()
        return harness
    }

    func testQAProfileUsesItsOwnNotificationPreferenceAndReceipts() async throws {
        let fake = try FakeBrew()
        defer { fake.cleanUp() }
        try fake.setOutdated(formulae: ["jq"])
        let profile = QALaunch(name: "notifications-\(fake.fixtureID)")
        defer {
            UserDefaults.standard.removePersistentDomain(forName: profile.preferencesSuite)
            try? FileManager.default.removeItem(at: profile.directory)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profile.preferencesSuite))
        defaults.set(fake.executable.path, forKey: SettingsStore.Key.customHomebrewPath)
        let app = await profile.makeEnvironment(notificationDriver: center)
        XCTAssertTrue(app.packageNotifications.isAvailable)
        XCTAssertFalse(app.settings.notifyPackageUpdates)
        let detection = await app.client.detect()
        XCTAssertEqual(detection.path, fake.executable.path)
        await app.prepare()
        XCTAssertTrue(center.requests.isEmpty)
        await app.packageNotifications.setEnabled(true)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.map(\.content.body), ["jq"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: profile.directory.appendingPathComponent("notified-updates.json").path))
        let reopened = await profile.makeEnvironment(notificationDriver: center)
        XCTAssertTrue(reopened.settings.notifyPackageUpdates)
        await reopened.prepare()
        XCTAssertEqual(center.requests.count, 1)
    }

    func testNoDuplicatesAfterRestartAndNoIgnoredSnoozedOrPinnedTargets() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env[AppTestHarness.fixtureKey] else {
            let harness = try await makeHarness()
            let fake = harness.fake
            let suite = "brewwery-notification-tests-\(fake.fixtureID)"
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            try fake.setOutdated(formulae: ["redis", "jq", "postgresql@17"], casks: ["iterm2", "firefox"],
                                 pinned: ["postgresql@17"])
            for phase in ["first", "reopen"] {
                try await harness.launchProcess(self, phase: phase)
                // xctest can exit successfully with zero matching tests.
                let report = fake.directory.appendingPathComponent(phase)
                let messages = try JSONDecoder().decode([String].self, from: Data(contentsOf: report))
                XCTAssertEqual(messages, phase == "first" ? ["jq, firefox"] : ["jq"])
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fake.grandchildPIDFile.path))
            return
        }

        let fake = FakeBrew(fixtureID: try XCTUnwrap(UUID(uuidString: id)))
        let harness = try await AppTestHarness(fake: fake, suiteName: "brewwery-notification-tests-\(fake.fixtureID)",
                                         notificationDriver: center)
        await harness.assertUsingDouble()
        let app = harness.environment
        let phase = try XCTUnwrap(env[AppTestHarness.phaseKey])
        await app.prepare()
        if phase == "first" {
            XCTAssertFalse(app.settings.notifyPackageUpdates)
            XCTAssertEqual(app.settings.packageCheckInterval, .halfHour)
            let rows = app.updates.updates
            app.updates.setVisibility(.ignoreVersion, for: try XCTUnwrap(rows.first { $0.id == "formula:redis" }))
            app.updates.setVisibility(.snooze, for: try XCTUnwrap(rows.first { $0.id == "cask:iterm2" }))
            app.settings.packageCheckInterval = .sixHours
            await app.packageNotifications.setEnabled(true)
            app.updates.filter = .ignored
            app.updates.query = "redis"
            await app.refreshOutdatedInBackground()
            await app.refreshOutdatedInBackground()
            let notice = try XCTUnwrap(center.requests.first)
            XCTAssertEqual(notice.identifier, PackageNotifications.identifier)
            XCTAssertEqual(notice.content.title, "2 new Homebrew updates")
            XCTAssertEqual(notice.content.body, "jq, firefox")
            XCTAssertNil(notice.trigger)
        } else {
            XCTAssertEqual(phase, "reopen")
            XCTAssertTrue(app.settings.notifyPackageUpdates)
            XCTAssertEqual(app.settings.packageCheckInterval, .sixHours)
            XCTAssertEqual(app.updates.ignoredCount, 2)
            XCTAssertEqual(app.updates.pinnedCount, 1)
            await app.refreshOutdatedInBackground()
            XCTAssertTrue(center.requests.isEmpty, "no duplicate at launch or on the next timer tick")

            // The total stays at two. Only jq's offered version changed.
            let input = #"{"formulae":[{"name":"jq","current_version":"1.2.0"},{"name":"redis","current_version":"1.1.0"},{"name":"postgresql@17","current_version":"2.0","pinned":true}],"casks":[{"name":"iterm2","current_version":"2.0"},{"name":"firefox","current_version":"1.1.0"}]}"#
            try input.write(to: fake.outdatedFile, atomically: true, encoding: .utf8)
            await app.refreshOutdatedInBackground()
            await app.refreshOutdatedInBackground()
            XCTAssertEqual(center.requests.first?.content.title, "1 new Homebrew update")
            XCTAssertEqual(center.requests.first?.content.body, "jq")
        }
        XCTAssertEqual(app.updates.count, 2)
        XCTAssertEqual(center.requests.count, 1)
        XCTAssertEqual(center.prompts, 0)
        XCTAssertTrue(app.history.entries.isEmpty)
        let flushed = await app.flushPersistence()
        XCTAssertTrue(flushed)
        try JSONEncoder().encode(center.requests.map(\.content.body)).write(to: fake.directory.appendingPathComponent(phase))
    }

    func testOnlyTheToggleMayAskPermissionAndDisablingDoesNotResetReceipts() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        center.permission = .notDetermined
        try harness.fake.setOutdated(formulae: ["jq"])
        await app.prepare()
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.prompts, 0)
        XCTAssertTrue(center.requests.isEmpty)
        await app.packageNotifications.setEnabled(true)
        XCTAssertEqual(center.prompts, 1)
        center.permission = .denied
        await app.refreshOutdatedInBackground()
        XCTAssertTrue(app.packageNotifications.denied)
        XCTAssertTrue(center.requests.isEmpty)
        center.permission = .authorized
        await app.refreshOutdatedInBackground()
        await app.packageNotifications.setEnabled(false)
        try harness.fake.setOutdated(formulae: ["jq", "git"])
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(app.updates.count, 2)
        XCTAssertEqual(center.requests.count, 1)
        await app.packageNotifications.setEnabled(true)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.map(\.content.body), ["jq", "git"])
        XCTAssertEqual(center.prompts, 1)
    }

    func testFailedReadAndRejectedDeliveryNeverMarkAReleaseAsSent() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        try harness.fake.setOutdated(formulae: ["jq"])
        await app.prepare()
        await app.packageNotifications.setEnabled(true)
        harness.fake.clearOutdated()
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(app.updates.count, 1, "the badge still has cached data")
        XCTAssertTrue(center.requests.isEmpty)
        try harness.fake.setOutdated(formulae: ["jq"])
        center.rejectDelivery = true
        await app.refreshOutdatedInBackground()
        XCTAssertTrue(app.packageNotifications.failed)
        center.rejectDelivery = false
        await app.refreshOutdatedInBackground()
        await app.refreshOutdatedInBackground()
        XCTAssertFalse(app.packageNotifications.failed)
        XCTAssertEqual(center.requests.map(\.content.body), ["jq"])
    }

    func testOnlyHiddenUpdatesAreSilentAndEmptyListDoesNotResetReceipts() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        try harness.fake.setOutdated(formulae: ["redis", "git"], casks: ["iterm2"], pinned: ["git"])
        await app.prepare()
        let rows = app.updates.updates
        let cask = try XCTUnwrap(rows.first { $0.name == "iterm2" })
        app.updates.setVisibility(.ignoreVersion, for: try XCTUnwrap(rows.first { $0.name == "redis" }))
        app.updates.setVisibility(.snooze, for: cask)
        await app.packageNotifications.setEnabled(true)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(app.updates.count, 0)
        XCTAssertTrue(center.requests.isEmpty)
        app.updates.setVisibility(.restore, for: cask)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.map(\.content.body), ["iterm2"])
        try harness.fake.setOutdated()
        await app.refreshOutdatedInBackground()
        XCTAssertTrue(app.updates.updates.isEmpty)
        try harness.fake.setOutdated(casks: ["iterm2"])
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.count, 1)
    }

    func testReceiptsBelongToOneInstallationAndPackageKind() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        let other = try FakeBrew()
        defer { other.cleanUp() }
        try harness.fake.setOutdated(formulae: ["git"])
        try other.setOutdated(formulae: ["git"])
        await app.packageNotifications.setEnabled(true)
        await app.prepare()
        let changed = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(changed.valid)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.count, 2)
        try other.setOutdated(casks: ["git"])
        await app.refreshOutdatedInBackground()
        let restored = await app.changeHomebrewPath(harness.fake.executable.path)
        XCTAssertTrue(restored.valid)
        await app.refreshOutdatedInBackground()
        XCTAssertEqual(center.requests.map(\.content.body), ["git", "git", "git"])
    }

    func testRetryFailedReceiptWithoutSendingAgain() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        let file = harness.directory.appendingPathComponent("notified-updates.json")
        try harness.fake.setOutdated(formulae: ["jq"])
        center.onPost = { try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
        await app.packageNotifications.setEnabled(true)
        await app.prepare()
        XCTAssertTrue(app.packageNotifications.hasUnsavedChanges)
        let blocked = await app.flushPersistence()
        XCTAssertFalse(blocked)
        center.onPost = nil
        try FileManager.default.removeItem(at: file)
        await app.refreshOutdatedInBackground()
        XCTAssertFalse(app.packageNotifications.hasUnsavedChanges)
        let reopened = try await AppTestHarness(fake: harness.fake, notificationDriver: center)
        await reopened.assertUsingDouble()
        await reopened.environment.packageNotifications.setEnabled(true)
        await reopened.environment.prepare()
        XCTAssertEqual(center.requests.map(\.content.body), ["jq"])
        await reopened.tearDown(removeFixture: false)
    }

    func testEnabledNotificationSettingsRender() async throws {
        let harness = try await makeHarness()
        await harness.environment.packageNotifications.setEnabled(true)
        harness.environment.settings.packageCheckInterval = .sixHours
        let window = try await harness.host(SettingsView().padding(24), size: CGSize(width: 1000, height: 2200),
                                            settle: .milliseconds(250))
        XCTAssertTrue(try harness.snapshot(window, named: "settings-notifications").hasVisibleContent)
    }

    func testClickRevealsUpdatesWithoutSelectingOrRunningAnything() async throws {
        let harness = try await makeHarness()
        let app = harness.environment
        try harness.fake.setOutdated(formulae: ["jq"])
        await app.prepare()
        app.updates.filter = .ignored
        app.updates.query = "redis"
        app.openNotifiedUpdates()
        XCTAssertEqual(app.state.page, .updates)
        XCTAssertFalse(app.updates.hasFilter)
        XCTAssertEqual(app.updates.visibleUpdates.map(\.name), ["jq"])
        app.updates.selectAllVisible()
        XCTAssertEqual(app.updates.selectedIDs, ["formula:jq"])
        app.openNotifiedUpdates()
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertTrue(app.history.entries.isEmpty)
    }
}
