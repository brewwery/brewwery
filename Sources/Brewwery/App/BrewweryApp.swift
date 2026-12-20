import AppKit
import BrewweryCore
import SwiftUI

struct BrewweryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var environment: AppEnvironment?

    @MainActor
    private static func makeEnvironment() async -> AppEnvironment {
        let notifications = SystemPackageNotifications.isAvailable ? SystemPackageNotifications() : nil
        if let qa = QALaunch.current { return await qa.makeEnvironment(notificationDriver: notifications) }
        #if DEBUG
        if let demo = DemoLaunch.current { return await demo.makeEnvironment() }
        #endif
        return await AppEnvironment(history: HistoryStore(), favorites: FavoritesStore(), ignoredUpdates: IgnoredUpdateStore(),
                                    notificationDriver: notifications)
    }

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            // Never expose empty stores to the UI or check upgrades before loading the saved rules.
            Group {
                if let environment {
                    RootView()
                        .environment(environment)
                        .preferredColorScheme(environment.settings.theme.colorScheme)
                        .task {
                            appDelegate.configure(with: environment, openWindow: openWindow)
                            await environment.prepare()
                        }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .task {
                            let loaded = await Self.makeEnvironment()
                            if !Task.isCancelled, environment == nil { environment = loaded }
                        }
                }
            }
            .frame(minWidth: Metrics.minimumWindowSize.width, minHeight: Metrics.minimumWindowSize.height)
        }
        .defaultSize(Metrics.defaultWindowSize)
        // `titleBarStyle: "hiddenInset"` in the legacy window options.
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            if let environment { AppCommands(environment: environment) }
        }
    }
}

extension AppTheme {
    /// `system` follows macOS; the other two force an appearance, as the legacy
    /// `data-theme` attribute did.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}
