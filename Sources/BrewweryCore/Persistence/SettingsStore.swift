import Foundation
import Observation

/// User-facing appearance preference (`settings-store.theme`).
public enum AppTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case dark
    case light

    public var id: String { rawValue }
    /// The legacy buttons render the raw lowercase value.
    public var displayName: String { rawValue }
}

/// Minutes between read-only Homebrew checks, independent of the Sparkle updater.
public enum PackageCheckInterval: Int, CaseIterable, Sendable {
    case halfHour = 30, hour = 60, sixHours = 360, day = 1440

    public var duration: Duration { .seconds(rawValue * 60) }
}

/// Persisted preferences.
///
/// The legacy app split these across two stores — a renderer `localStorage` store and a
/// main-process `settings.json` holding only `homebrewPath`. Natively there is one owner:
/// `UserDefaults`, which also gives the app free state restoration and defaults management.
/// A saved path stays selected even if unavailable. Only Reset restores auto-detection.
@MainActor
@Observable
public final class SettingsStore {
    public enum Key {
        public static let theme = "brewwery.theme"
        public static let showPrereleaseUpdates = "brewwery.showPrereleaseUpdates"
        public static let customHomebrewPath = "brewwery.customHomebrewPath"
        public static let automaticallyCheckForUpdates = "brewwery.automaticallyCheckForUpdates"
        public static let showDockBadge = "brewwery.showDockBadge"
        public static let notifyPackageUpdates = "brewwery.notifyPackageUpdates"
        public static let packageCheckInterval = "brewwery.packageCheckInterval"
    }

    private let defaults: UserDefaults

    public var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Key.theme) }
    }

    public var showPrereleaseUpdates: Bool {
        didSet { defaults.set(showPrereleaseUpdates, forKey: Key.showPrereleaseUpdates) }
    }

    /// Empty string means "auto-detect", matching the legacy field.
    public var customHomebrewPath: String {
        didSet { defaults.set(customHomebrewPath, forKey: Key.customHomebrewPath) }
    }

    public var automaticallyCheckForUpdates: Bool {
        didSet { defaults.set(automaticallyCheckForUpdates, forKey: Key.automaticallyCheckForUpdates) }
    }

    /// Whether the number of outdated packages appears on the Dock icon. On by default,
    /// as in 0.9.7, but a badge nobody can explain is worse than no badge.
    public var showDockBadge: Bool {
        didSet { defaults.set(showDockBadge, forKey: Key.showDockBadge) }
    }

    public var notifyPackageUpdates: Bool {
        didSet { defaults.set(notifyPackageUpdates, forKey: Key.notifyPackageUpdates) }
    }

    public var packageCheckInterval: PackageCheckInterval {
        didSet { defaults.set(packageCheckInterval.rawValue, forKey: Key.packageCheckInterval) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 0.9.7 shipped with dark as the default, not "system".
        self.theme = defaults.string(forKey: Key.theme).flatMap(AppTheme.init) ?? .dark
        self.showPrereleaseUpdates = defaults.bool(forKey: Key.showPrereleaseUpdates)
        self.customHomebrewPath = defaults.string(forKey: Key.customHomebrewPath) ?? ""
        self.automaticallyCheckForUpdates = defaults.object(forKey: Key.automaticallyCheckForUpdates) as? Bool ?? true
        self.showDockBadge = defaults.object(forKey: Key.showDockBadge) as? Bool ?? true
        self.notifyPackageUpdates = defaults.bool(forKey: Key.notifyPackageUpdates)
        self.packageCheckInterval = PackageCheckInterval(rawValue: defaults.integer(forKey: Key.packageCheckInterval)) ?? .halfHour
    }

    public func resetCustomHomebrewPath() {
        customHomebrewPath = ""
    }
}
