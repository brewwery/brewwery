import AppKit
import BrewweryCore
import Observation

/// The menu consumes the window's models. Opening or tracking it never asks brew for data.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private enum Action {
        case open, progress, showAll, package(OutdatedPackage), check, page(Page), report, quit
        case service(String), historyGroup(UUID)
    }

    let menu = NSMenu()
    private let app: AppEnvironment
    private let showWindow: () -> Void
    private let packages = NSMenu()
    private let services = NSMenu()
    private let recent = NSMenu()
    private let updates = NSMenuItem()
    private let progress = NSMenuItem()
    private let check = NSMenuItem()
    private var tracking = false
    private var observing = false

    init(app: AppEnvironment, showWindow: @escaping () -> Void) {
        self.app = app
        self.showWindow = showWindow
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(item(String(localized: "Open Brewwery"), .open))
        progress.isHidden = true
        menu.addItem(item("", .progress, using: progress))
        menu.addItem(.separator())
        addSubmenu(packages, title: "Updates", using: updates)
        menu.addItem(item(String(localized: "Check for updates"), .check, using: check))
        addSubmenu(services, title: "Services")
        addSubmenu(recent, title: "Recent Activity")
        menu.addItem(item(String(localized: "Run doctor"), .page(.doctor)))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Settings"), .page(.settings)))
        menu.addItem(item(String(localized: "Report a problem…"), .report))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Quit"), .quit))
    }

    private func addSubmenu(_ submenu: NSMenu, title: LocalizedStringResource, using entry: NSMenuItem = NSMenuItem()) {
        submenu.autoenablesItems = false
        submenu.delegate = self
        entry.title = String(localized: title)
        entry.submenu = submenu
        menu.addItem(entry)
    }

    private func item(_ title: String, _ action: Action, using item: NSMenuItem = NSMenuItem()) -> NSMenuItem {
        item.title = title
        item.target = self
        item.action = #selector(performAction(_:))
        item.representedObject = action
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === packages {
            populatePackages()
        } else if menu === services {
            populateServices()
        } else if menu === recent {
            populateRecentActivity()
        } else {
            refreshAndObserve()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        tracking = true
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu { tracking = false }
    }

    /// At most one outstanding observation across repeated opens. Never observe output chunks.
    private func refreshAndObserve() {
        guard !observing else { return refresh() }
        observing = true
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            // AppKit runs a nested event loop during menu tracking. Defer until after
            // Observation's willSet, without waiting for the menu to close.
            RunLoop.main.perform(inModes: [.common, .eventTracking]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.observing = false
                    if self.tracking { self.refreshAndObserve() }
                }
            }
        }
    }

    private func refresh() {
        let model = app.updates
        if app.system.isHomebrewMissing {
            updates.title = String(localized: "Homebrew not found")
        } else if app.ignoredUpdates.persistenceError != nil {
            updates.title = String(localized: "Could not verify ignored updates")
        } else if model.error != nil || model.lastReadFailed {
            updates.title = String(localized: "Failed to load updates")
        } else if model.lastChecked == nil {
            updates.title = model.isLoading ? String(localized: "Loading updates...") : String(localized: "Updates")
        } else {
            let count = model.count
            updates.title = count > 0 ? String(localized: "\(count) updates available") : String(localized: "No active updates")
        }
        check.isEnabled = app.canCheckHomebrewUpdates
        // Don't remove a menu item under the pointer during a refresh.
        for entry in packages.items {
            guard case .package(let row) = entry.representedObject as? Action else { continue }
            entry.isEnabled = canUsePackageRows && model.availableUpdates.contains(row)
        }
        let live = activity
        progress.title = live?.title ?? ""
        progress.isHidden = live == nil
    }

    private var canUsePackageRows: Bool {
        !app.system.isHomebrewMissing && app.ignoredUpdates.persistenceError == nil &&
            app.updates.error == nil && !app.updates.lastReadFailed && !app.updates.isLoading
    }

    /// A bounded snapshot for this hover. Never replace the item under the pointer mid-click.
    private func populatePackages() {
        packages.removeAllItems()
        let model = app.updates
        if let checked = model.lastChecked, canUsePackageRows {
            let time = checked.formatted(.relative(presentation: .named))
            packages.addItem(.sectionHeader(title: String(localized: "Last checked \(time)")))
            let rows = model.availableUpdates
            let limit = 10
            for row in rows.prefix(limit) {
                let from = Self.short(row.currentVersion ?? row.installedVersions.first)
                let to = Self.short(row.latestVersion)
                let entry = item("\(Self.short(row.name))   \(from) → \(to)", .package(row))
                let page: Page = row.kind == .formula ? .packages : .casks
                entry.image = NSImage(systemSymbolName: page.systemImage, accessibilityDescription: String(localized: page.title))
                packages.addItem(entry)
            }
            let more = rows.count - limit
            if more > 0 { packages.addItem(.sectionHeader(title: String(localized: "+\(more) more"))) }
            packages.addItem(.separator())
        }
        packages.addItem(item(String(localized: "Show all updates"), .showAll))
    }

    private static func short(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return String(localized: "Unknown") }
        let line = text.prefix(41).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 40 ? String(line.prefix(39)) + "…" : line
    }

    private func populateServices() {
        services.removeAllItems()
        let model = app.services
        if app.system.isHomebrewMissing || model.error?.code == .homebrewNotFound {
            services.addItem(.sectionHeader(title: String(localized: "Homebrew not found")))
        } else if model.isLoading {
            services.addItem(.sectionHeader(title: String(localized: "Loading services...")))
        } else if model.error != nil {
            services.addItem(.sectionHeader(title: String(localized: "Failed to load services")))
        } else if let checked = model.lastChecked {
            let time = checked.formatted(.relative(presentation: .named))
            services.addItem(.sectionHeader(title: String(localized: "Last checked \(time)")))
            if model.services.isEmpty {
                services.addItem(.sectionHeader(title: String(localized: "No Homebrew services found")))
            }
            let limit = 10
            for service in model.runningFirst.prefix(limit) {
                let label = String(localized: service.status.label)
                let entry = item("\(Self.short(service.name)) · \(label)", .service(service.name))
                let symbol = switch service.status {
                case .started: "play.circle"
                case .stopped: "stop.circle"
                case .error: "exclamationmark.triangle"
                case .unknown: "questionmark.circle"
                }
                entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                services.addItem(entry)
            }
            let more = model.services.count - limit
            if more > 0 { services.addItem(.sectionHeader(title: String(localized: "+\(more) more"))) }
        } else {
            services.addItem(.sectionHeader(title: String(localized: "Services not checked yet")))
        }
        services.addItem(.separator())
        services.addItem(item(String(localized: "Show all services"), .page(.services)))
    }

    private func populateRecentActivity() {
        recent.removeAllItems()
        let history = app.history
        if history.persistenceError != nil {
            recent.addItem(.sectionHeader(title: String(localized: "History may be incomplete")))
        } else if history.entries.isEmpty {
            recent.addItem(.sectionHeader(title: String(localized: "No operations yet")))
        }
        // History stores one receipt per command, not per user action. Never display raw logs.
        for group in HistoryFilter().groups(in: history.entries).prefix(5) {
            guard let last = group.receipts.last?.entry else { continue }
            var title = Self.short(last.title)
            var details = [String(localized: last.status.label)]
            if group.packageCount > 0 {
                let names = group.receipts.lazy.flatMap(\.results).map(\.displayName)
                title = String(localized: "Upgrade") + ": " + Self.short(names.joined(separator: ", "))
                let counts = group.summary
                if last.status == .success { details = [String(localized: "Command completed")] }
                for outcome in PackageOutcome.allCases {
                    if let count = counts[outcome] { details.append(String(localized: outcome.countLabel(count))) }
                }
            }
            details.append(last.timestamp.formatted(.relative(presentation: .named)))
            let entry = item(title, .historyGroup(group.id))
            let subtitle = details.joined(separator: " · ")
            if #available(macOS 14.4, *) {
                entry.subtitle = subtitle
            } else {
                entry.title += " · " + subtitle
            }
            let symbol = switch last.status {
            case .success: "checkmark.circle"
            case .failed: "xmark.circle"
            case .cancelled: "minus.circle"
            case .interrupted: "exclamationmark.triangle"
            }
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            recent.addItem(entry)
        }
        recent.addItem(.separator())
        recent.addItem(item(String(localized: "Open History"), .page(.history)))
    }

    private var activity: (title: String, page: Page?)? {
        if app.snapshots.isCapturing {
            return (app.operations.isCancelling ? String(localized: "Cancelling...") : String(localized: "Taking snapshot..."), .snapshots)
        }
        if let phase = app.homebrewCheckPhase { return (String(localized: phase.label), .updates) }
        let operations = app.operations
        if operations.isRunning {
            guard let current = operations.progress, current.status == .running else {
                return (String(localized: "Running Homebrew operation"), operations.isUpgradingSelection ? .updates : nil)
            }
            let name = Self.short(current.target)
            let library: Page = current.packageKind == .cask ? .casks : .packages
            let label: LocalizedStringResource
            let page: Page
            switch current.kind {
            case .upgrade: (label, page) = ("Upgrading \(name)…", .updates)
            case .install: (label, page) = ("Installing \(name)…", library)
            case .uninstall: (label, page) = ("Uninstalling \(name)…", library)
            case .service: (label, page) = ("Running service action", .services)
            case .cleanup: (label, page) = ("Running Homebrew cleanup", .cleanup)
            case .bundle: (label, page) = ("Installing from Brewfile", .brewfile)
            }
            return (operations.isCancelling ? String(localized: "Cancelling...") : String(localized: label), page)
        }
        if app.updates.isCheckingRemaining || (app.updates.isLoading && app.updates.lastChecked != nil) {
            return (String(localized: "Checking outdated packages..."), .updates)
        }
        if app.doctor.isRunning { return (String(localized: "Running brew doctor..."), .doctor) }
        if app.cleanup.isCancellingScan { return (String(localized: "Cancelling..."), .cleanup) }
        if app.cleanup.isScanning { return (String(localized: "Scanning Homebrew storage..."), .cleanup) }
        return nil
    }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? Action else { return }
        switch action {
        case .open: break
        case .progress:
            if let page = activity?.page { app.state.select(page) }
        case .showAll:
            app.updates.showAllUpdates()
            app.state.select(.updates)
        case .package(let row):
            // A background refresh may have invalidated this snapshot during tracking.
            guard canUsePackageRows, app.updates.availableUpdates.contains(row) else { return }
            app.updates.showAllUpdates()
            app.updates.filter = row.kind == .formula ? .formulae : .casks
            app.updates.query = row.name
            app.state.select(.updates)
        case .check:
            guard app.canCheckHomebrewUpdates else { return }
            app.state.select(.updates)
            app.state.pendingUpdateCheck = true
        case .service(let name):
            guard !app.system.isHomebrewMissing, !app.services.isLoading, app.services.error == nil,
                  app.services.services.contains(where: { $0.name == name }) else { return }
            app.state.select(.services)
            app.state.pendingService = name
        case .historyGroup(let id):
            guard app.history.entries.contains(where: { ($0.upgradeGroupID ?? $0.id) == id }) else { return }
            app.state.select(.history)
            app.state.pendingHistoryGroup = id
        case .page(let page): app.state.select(page)
        case .report: app.reportProblem()
        case .quit: NSApp.terminate(nil); return
        }
        showWindow()
    }
}
