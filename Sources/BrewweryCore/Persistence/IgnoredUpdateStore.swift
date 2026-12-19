import Foundation
import Observation

/// Local presentation and bulk-upgrade preferences. Never changes Homebrew's pin state.
@MainActor
@Observable
public final class IgnoredUpdateStore {
    public enum Rule: Codable, Equatable, Sendable {
        case version(String)
        case snoozed(until: Date)
    }

    private typealias Rules = [HomebrewInstallation: [OutdatedPackage.ID: Rule]]
    private var rules: Rules = [:]
    private let persistence: JSONPersistence<Rules>
    package let directory: URL
    private let now: () -> Date
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public var persistenceError: String? { persistence.error }
    public var hasUnsavedChanges: Bool { persistence.hasUnsavedChanges }

    public init(directory: URL? = nil, now: @escaping () -> Date = Date.init) async {
        self.now = now
        self.directory = directory ?? brewweryApplicationSupportDirectory()
        persistence = JSONPersistence(store: JSONFileStore(fileName: "ignored-updates.json", directory: self.directory))
        await reload()
    }

    deinit { expiry?.cancel() }

    public func rule(for row: OutdatedPackage, in installation: HomebrewInstallation) -> Rule? {
        rules[installation]?[row.id]
    }

    public func ignoreVersion(_ row: OutdatedPackage, in installation: HomebrewInstallation) {
        guard let version = row.latestVersion, !version.isEmpty else { return }
        set(.version(version), for: row, in: installation)
    }

    public func snooze(_ row: OutdatedPackage, in installation: HomebrewInstallation) {
        set(.snoozed(until: now().addingTimeInterval(7 * 24 * 60 * 60)), for: row, in: installation)
    }

    public func restore(_ row: OutdatedPackage, in installation: HomebrewInstallation) {
        set(nil, for: row, in: installation)
    }

    private func set(_ rule: Rule?, for row: OutdatedPackage, in installation: HomebrewInstallation) {
        guard persistence.error == nil else { return }
        rules[installation, default: [:]][row.id] = rule
        save()
    }

    /// A missing version is not evidence of a new release. A snooze follows the package
    /// across releases, whereas a version exclusion ends when the offered version changes.
    public func reconcile(_ rows: [OutdatedPackage], in installation: HomebrewInstallation) {
        guard persistence.error == nil, let current = rules[installation] else { return }
        let date = now()
        var kept = current
        for row in rows {
            switch current[row.id] {
            case .version(let version):
                if let latest = row.latestVersion, !latest.isEmpty, latest != version { kept[row.id] = nil }
            case .snoozed(let until) where until <= date:
                kept[row.id] = nil
            default: break
            }
        }
        if kept != current {
            rules[installation] = kept
            save()
        }
    }

    public func retryPersistence() async {
        guard persistenceError != nil else { return }
        if hasUnsavedChanges { save() } else { await reload() }
    }

    public func flushPersistence() async -> Bool { await persistence.flush() }

    private func reload() async {
        guard let loaded = await persistence.load(default: [:]) else { return }
        rules = loaded
        expireSnoozes()
    }

    private func save() {
        rules = rules.filter { !$0.value.isEmpty }
        persistence.save(rules)
        scheduleExpiry()
    }

    private func expireSnoozes() {
        let date = now()
        let kept = rules.mapValues { entries in
            entries.filter { _, rule in
                if case .snoozed(let until) = rule { return until > date }
                return true
            }
        }
        if kept != rules {
            rules = kept
            save()
        } else {
            scheduleExpiry()
        }
    }

    /// Update the list and badge even if no new brew read happens at the deadline.
    private func scheduleExpiry() {
        expiry?.cancel()
        let deadlines = rules.values.flatMap(\.values).compactMap { rule -> Date? in
            if case .snoozed(let until) = rule { return until }
            return nil
        }
        guard let next = deadlines.min() else { return }
        let delay = max(0, next.timeIntervalSince(now()))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.expireSnoozes()
        }
    }
}
