import BrewweryCore
import Foundation
import Observation
import UserNotifications

@MainActor
protocol PackageNotificationDriver: AnyObject {
    func authorization() async -> UNAuthorizationStatus
    func requestAlerts() async throws -> Bool
    func post(_ request: UNNotificationRequest) async throws
}

/// UNUserNotificationCenter requires an application bundle, not a SwiftPM executable.
@MainActor
final class SystemPackageNotifications: PackageNotificationDriver {
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier && Bundle.main.bundleURL.pathExtension == "app"
    }

    func authorization() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAlerts() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    func post(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }
}

@MainActor
@Observable
final class PackageNotifications {
    nonisolated static let identifier = "com.brewwery.app.package-updates"
    private let driver: (any PackageNotificationDriver)?
    private let store: NotifiedUpdateStore
    private let settings: SettingsStore
    private(set) var requesting = false
    private(set) var denied = false
    private(set) var failed = false
    private(set) var hasUnsavedChanges = false
    private var delivery: Task<Void, Never>?

    init(settings: SettingsStore, directory: URL, driver: (any PackageNotificationDriver)?) {
        self.settings = settings
        self.driver = driver
        store = NotifiedUpdateStore(directory: directory)
    }

    var isAvailable: Bool { driver != nil }
    var isDelivering: Bool { delivery != nil }

    func refreshPermission() async {
        guard let driver, !requesting else { return }
        let status = await driver.authorization()
        if !requesting { denied = status == .denied }
    }

    /// Only an explicit toggle may prompt. Background checks never request permission.
    func setEnabled(_ enabled: Bool) async {
        guard !requesting else { return }
        failed = false
        guard enabled, let driver else {
            settings.notifyPackageUpdates = false
            return
        }
        requesting = true
        defer { requesting = false }
        do {
            let status = await driver.authorization()
            let allowed = status == .notDetermined ? try await driver.requestAlerts() : status == .authorized
            settings.notifyPackageUpdates = allowed
            denied = !allowed
        } catch {
            settings.notifyPackageUpdates = false
            failed = true
        }
    }

    func notifyIfNeeded(in app: AppEnvironment) async {
        if hasUnsavedChanges, !(await flushPersistence()) { return }
        let updates = app.updates
        guard settings.notifyPackageUpdates, let driver, !isDelivering,
              let installation = updates.installation, updates.count > 0,
              app.canNotifyPackageUpdates else { return }
        let generation = updates.refreshGeneration
        let status = await driver.authorization()
        denied = status == .denied
        guard status == .authorized else { return }
        do {
            let sent = try await store.versions(in: installation)
            guard !Task.isCancelled, !isDelivering else { return }
            // Once submitted, finish the receipt even if the timer is rescheduled or the app quits.
            let task = Task {
                // Resolve eligibility immediately before posting, including any new rule or path change.
                guard settings.notifyPackageUpdates, updates.refreshGeneration == generation,
                      app.canNotifyPackageUpdates else { return }
                var releases: [OutdatedPackage.ID: String] = [:]
                var names: [String] = []
                for row in updates.availableUpdates {
                    guard let version = row.latestVersion, !version.isEmpty,
                          releases[row.id] == nil, sent[row.id]?.contains(version) != true else { continue }
                    releases[row.id] = version
                    names.append(row.name)
                }
                guard !names.isEmpty else { return }
                do {
                    try await driver.post(Self.request(for: names))
                } catch {
                    failed = true
                    Log.updates.error("Could not deliver the package notification")
                    return
                }
                failed = false
                do {
                    try await store.record(releases, in: installation)
                } catch {
                    hasUnsavedChanges = true
                    Log.updates.error("Could not save the package notification history")
                }
            }
            delivery = task
            await task.value
            delivery = nil
        } catch {
            failed = true
            Log.updates.error("Could not read package notification history")
        }
    }

    func flushPersistence() async -> Bool {
        await delivery?.value
        guard hasUnsavedChanges else { return true }
        do {
            try await store.save()
            hasUnsavedChanges = false
            return true
        } catch {
            return false
        }
    }

    private static func request(for names: [String]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = names.count == 1
            ? String(localized: "1 new Homebrew update")
            : String(localized: "\(names.count) new Homebrew updates")
        let preview = names.prefix(3).joined(separator: ", ")
        content.body = names.count > 3 ? String(localized: "\(preview) and \(names.count - 3) more") : preview
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }
}
