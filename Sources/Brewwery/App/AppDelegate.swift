import AppKit
import BrewweryCore
import SwiftUI
import UserNotifications

/// AppKit-level behaviour SwiftUI does not express: the Dock badge, the menu-bar status
/// item, the About panel contents and the ⌃C window-centring gesture.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var statusItem: NSStatusItem?
    private var badgeTask: Task<Void, Never>?
    private var updatesMenuItem: NSMenuItem?
    private var keyMonitor: Any?
    private var aboutPanelOptions: [NSApplication.AboutPanelOptionKey: Any] = [:]
    private var terminationTask: Task<Void, Never>?

    private var pendingUpdatesClick = false
    private var openWindow: OpenWindowAction?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if SystemPackageNotifications.isAvailable {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApplication.shared.applicationIconImage = AppAssets.appIcon

        let credits = NSMutableAttributedString(
            string: "\(String(localized: AppInfo.tagline))\n\(AppInfo.authorCredit)\n\(AppInfo.copyright)",
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        )
        credits.addAttribute(.link, value: AppInfo.authorURL,
                             range: (credits.string as NSString).range(of: AppInfo.authorCredit))
        for (title, resource) in [("MIT License", "LICENSE"), ("Sparkle licenses", "Sparkle-LICENSE")] {
            if let url = Bundle.main.url(forResource: resource, withExtension: "txt") {
                credits.append(NSAttributedString(string: "\n\(title)", attributes: [.link: url, .font: NSFont.systemFont(ofSize: 11)]))
            }
        }
        aboutPanelOptions = [
            .applicationName: AppInfo.name,
            .applicationVersion: AppInfo.version,
            .credits: credits
        ]
    }

    /// Called once the SwiftUI scene exists and the environment is available.
    func configure(with environment: AppEnvironment, openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        guard self.environment == nil else { return }
        self.environment = environment

        installStatusItem()
        installWindowCenteringShortcut()
        startBackgroundOutdatedRefresh()
        observeOutdatedCount()
        configureMainWindow()
        if pendingUpdatesClick { openNotifiedUpdates() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let environment else { return .terminateNow }
        if environment.operations.isRunning {
            let alert = NSAlert()
            alert.messageText = String(localized: "Brewwery is still working")
            alert.informativeText = String(localized: "Wait for the Homebrew operation to finish before quitting.")
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
            return .terminateCancel
        }
        guard terminationTask == nil else { return .terminateLater }
        guard environment.isExportingHistory || environment.history.hasUnsavedChanges || environment.favorites.hasUnsavedChanges
                || environment.ignoredUpdates.hasUnsavedChanges
                || environment.packageNotifications.hasUnsavedChanges
                || environment.packageNotifications.isDelivering else { return .terminateNow }
        terminationTask = Task {
            let saved = await environment.flushPersistence()
            let shouldQuit = saved || confirmDiscardingUnsavedChanges()
            terminationTask = nil
            sender.reply(toApplicationShouldTerminate: shouldQuit)
        }
        return .terminateLater
    }

    private func confirmDiscardingUnsavedChanges() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Local changes have not been saved")
        alert.informativeText = String(localized: "Retry saving before quitting, or discard the unsaved changes.")
        alert.addButton(withTitle: String(localized: "Keep open"))
        alert.addButton(withTitle: String(localized: "Quit without saving"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NSApp.windows.first?.makeKeyAndOrderFront(nil) }
        return true
    }

    /// Shows the About panel with Brewwery's own name, version and credits.
    @objc func showAboutPanel() {
        NSApp.orderFrontStandardAboutPanel(options: aboutPanelOptions)
    }

    func applicationWillTerminate(_ notification: Notification) {
        badgeTask?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - Window

    private func configureMainWindow() {
        guard let window = NSApp.windows.first else { return }
        window.title = AppInfo.name
        if let qa = QALaunch.current {
            window.title = "\(AppInfo.name) - QA (\(qa.name))"
            // AppKit window frames otherwise use the main bundle's defaults, not the QA suite.
            window.setFrameAutosaveName("")
        }
        #if DEBUG
        // Demo builds name the window after the page they were asked to show, so
        // Scripts/screenshots.sh can prove it captured the right one.
        if let demo = DemoLaunch.current { window.title = "\(AppInfo.name) · \(demo.page.rawValue)" }
        #endif
        // `trafficLightPosition: { x: 16, y: 18 }` — the legacy inset.
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(BrewweryColor.appPanel)
        window.minSize = Metrics.minimumWindowSize
        centerOnActiveScreen(window)
    }

    /// `before-input-event` in `window.ts`: plain ⌃C re-centres and focuses the window.
    private func installWindowCenteringShortcut() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == .control, event.charactersIgnoringModifiers?.lowercased() == "c" else {
                return event
            }
            self?.presentMainWindow(centered: true)
            return nil
        }
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        guard let frame = (NSScreen.screens.first { $0.frame.intersects(window.frame) } ?? NSScreen.main)?.visibleFrame
        else { return }
        window.setFrameOrigin(
            NSPoint(
                x: frame.origin.x + (frame.width - window.frame.width) / 2,
                y: frame.origin.y + (frame.height - window.frame.height) / 2
            )
        )
    }

    func presentMainWindow(centered: Bool = false, page: Page? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = NSApp.windows.first else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if centered { centerOnActiveScreen(window) }
        window.makeKeyAndOrderFront(nil)
        if let page { environment?.state.select(page) }
    }

    // MARK: - Menu bar status item

    /// `tray.ts` — a template-image status item with the same five entries.
    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = AppAssets.menuBarIcon
        item.button?.image?.isTemplate = true
        item.button?.toolTip = AppInfo.name

        let menu = NSMenu()
        menu.addItem(menuItem(String(localized: "Open Brewwery"), page: nil))
        let updates = menuItem(Self.updatesMenuTitle(count: environment?.updates.count ?? 0), page: .updates)
        updatesMenuItem = updates
        menu.addItem(updates)
        menu.addItem(menuItem(String(localized: "Run doctor"), page: .doctor))
        menu.addItem(menuItem(String(localized: "Settings"), page: .settings))
        let report = NSMenuItem(title: String(localized: "Report a problem…"), action: #selector(reportFromStatusItem), keyEquivalent: "")
        report.target = self
        menu.addItem(report)
        menu.addItem(.separator())
        // A custom selector rather than `terminate:`: macOS attaches a symbol to menu items that
        // use the standard quit action, and the status menu is text-only.
        let quit = NSMenuItem(title: String(localized: "Quit"), action: #selector(quitFromStatusItem), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    private func menuItem(_ title: String, page: Page?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleStatusItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = page?.rawValue
        return item
    }

    @objc private func reportFromStatusItem() {
        presentMainWindow(page: nil)
        environment?.reportProblem()
    }

    @objc private func quitFromStatusItem() {
        NSApp.terminate(nil)
    }

    @objc private func handleStatusItem(_ sender: NSMenuItem) {
        presentMainWindow(page: (sender.representedObject as? String).flatMap(Page.init))
    }

    // MARK: - Outdated count

    /// Re-reads the outdated list periodically. It writes into `UpdatesModel`, which every
    /// visible counter also reads, so the Dock badge cannot drift away from the window.
    private func startBackgroundOutdatedRefresh() {
        guard let environment else { return }
        let interval = withObservationTracking {
            environment.settings.packageCheckInterval.duration
        } onChange: { [weak self] in
            Task { @MainActor in self?.startBackgroundOutdatedRefresh() }
        }
        badgeTask?.cancel()
        badgeTask = Task { [weak environment] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let environment else { return }
                await environment.refreshOutdatedInBackground()
            }
        }
    }

    private func openNotifiedUpdates() {
        // A notification can launch the app before SwiftUI has configured the window.
        pendingUpdatesClick = environment == nil
        guard let environment else { return }
        environment.openNotifiedUpdates()
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: "main")
    }

    /// Mirrors the count into the Dock and the menu bar whenever it — or the preference
    /// that hides it — changes. Observation re-arms after every change.
    private func observeOutdatedCount() {
        withObservationTracking {
            applyOutdatedCount()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeOutdatedCount() }
        }
    }

    private func applyOutdatedCount() {
        guard let environment else { return }
        let count = environment.updates.count
        NSApp.dockTile.badgeLabel = Self.badgeLabel(count: count, enabled: environment.settings.showDockBadge)
        updatesMenuItem?.title = Self.updatesMenuTitle(count: count)
    }

    /// Pure so the rule — hidden when disabled, hidden at zero — can be tested without a Dock.
    static func badgeLabel(count: Int, enabled: Bool) -> String? {
        guard enabled, count > 0 else { return nil }
        return String(count)
    }

    static func updatesMenuTitle(count: Int) -> String {
        count > 0 ? String(localized: "Check for updates (\(count))") : String(localized: "Check for updates")
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.identifier == PackageNotifications.identifier ? [.banner, .list] : []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.identifier == PackageNotifications.identifier else { return }
        await openNotifiedUpdates()
    }
}
