import BrewweryCore
import SwiftUI

/// Composition root.
///
/// Everything the app needs is built once here and handed down through the SwiftUI
/// environment. The legacy app created a fresh hook instance per page, so opening the
/// Dashboard re-ran five Homebrew queries that other pages had already run; holding one
/// instance of each model keeps the same data on screen with fewer `brew` invocations.
@MainActor
@Observable
final class AppEnvironment {
    let client: HomebrewClient
    let settings: SettingsStore
    let history: HistoryStore
    let favorites: FavoritesStore
    let ignoredUpdates: IgnoredUpdateStore
    let operations: OperationCoordinator
    let state: AppState
    private(set) var recovery: MutationRecovery = .none
    private(set) var isReviewing = false
    enum HomebrewCheckPhase {
        case updatingMetadata, readingPackages

        var label: LocalizedStringResource {
            switch self {
            case .updatingMetadata: "Updating Homebrew metadata..."
            case .readingPackages: "Checking installed packages..."
            }
        }
    }
    var homebrewCheckPhase: HomebrewCheckPhase?
    var canCheckHomebrewUpdates: Bool {
        !isPreparing && !system.isHomebrewMissing && recovery == .none && !operations.isRunning &&
            homebrewCheckPhase == nil && !updates.isLoading && !updates.isCheckingRemaining
    }
    private(set) var isPreparing = false
    var canChangePath: Bool {
        guard !isPreparing, !operations.isRunning, !isReviewing, homebrewCheckPhase == nil else { return false }
        switch recovery {
        case .running, .busy: return false
        default: return true // Review may require restoring the original installation.
        }
    }

    let system: SystemModel
    let library: PackageLibrary
    let updates: UpdatesModel
    let services: ServicesModel
    private(set) var pendingServiceRestart: ServiceRestart?
    let taps: TapsModel
    let cleanup: CleanupModel
    let snapshots: SnapshotsModel
    let doctor: DoctorModel
    let brewfile: BrewfileModel
    let updater: AppUpdateController
    let packageNotifications: PackageNotifications

    init(
        client: HomebrewClient? = nil,
        settings: SettingsStore = SettingsStore(),
        history: HistoryStore,
        favorites: FavoritesStore,
        ignoredUpdates: IgnoredUpdateStore,
        notificationDriver: (any PackageNotificationDriver)? = nil,
        updateDriver: (any AppUpdateDriver)? = SparkleUpdateDriver.makeIfConfigured()
    ) {
        // Page tasks can run before prepare(). They must already see the saved selection.
        let client = client ?? HomebrewClient(detector: HomebrewDetector(customPath: settings.customHomebrewPath),
                                              journal: MutationJournal())
        let state = AppState()
        let operations = OperationCoordinator(client: client)

        self.settings = settings
        self.client = client
        self.state = state
        self.history = history
        self.favorites = favorites
        self.ignoredUpdates = ignoredUpdates
        self.packageNotifications = PackageNotifications(settings: settings, directory: ignoredUpdates.directory,
                                                         driver: notificationDriver)
        self.operations = operations
        self.system = SystemModel(client: client)
        self.library = PackageLibrary(client: client)
        self.updates = UpdatesModel(client: client, operations: operations, ignored: ignoredUpdates)
        self.services = ServicesModel(client: client)
        self.taps = TapsModel(client: client, operations: operations)
        self.cleanup = CleanupModel(client: client)
        self.snapshots = SnapshotsModel(directory: ignoredUpdates.directory)
        self.doctor = DoctorModel(client: client)
        self.brewfile = BrewfileModel(client: client)
        self.updater = AppUpdateController(settings: settings, driver: updateDriver)
    }

    /// Applies the stored custom Homebrew path before the first query runs, so a user who
    /// keeps Homebrew outside the standard prefixes never sees a "not found" flash.
    func prepare() async {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        await checkInterruption()
        let stored = settings.customHomebrewPath
        await client.detector.withStartupReads(stored) { validation in
            await self.loadStartupData(validation)
        }
    }

    private func loadStartupData(_ validation: BrewPathValidationResult?) async {
        if validation?.valid == false { notifyInstallationMismatch() }
        let source = await client.detector.selectInstallation()
        await system.load()
        guard !system.isHomebrewMissing else {
            library.invalidate()
            updates.invalidate()
            services.invalidate()
            taps.invalidate()
            return
        }

        // The status bar and every "Installed" badge read the installed lists, and the Dock
        // badge, the sidebar and the menu bar all read the outdated list, so both load at
        // launch rather than waiting for a page that happens to request them. Without this
        // the Dock could claim four updates while the window showed nothing at all.
        await withTaskGroup { group in
            group.addTask { _ = await self.library.loadAll() }
            group.addTask { await self.refreshOutdatedInBackground(source: source) }
            group.addTask { await self.services.refresh() }
        }
    }

    var canNotifyPackageUpdates: Bool {
        !operations.isRunning && recovery == .none && homebrewCheckPhase == nil &&
            !updates.isCheckingRemaining && ignoredUpdates.persistenceError == nil
    }

    /// Only launch and the timer announce updates, never a user refresh or upgrade preflight.
    func refreshOutdatedInBackground(source: Result<HomebrewInstallation, BrewweryError>? = nil) async {
        guard !Task.isCancelled, !system.isHomebrewMissing, !operations.isRunning,
              homebrewCheckPhase == nil, !updates.isCheckingRemaining,
              await updates.refresh(silently: true, source: source), canNotifyPackageUpdates else { return }
        await packageNotifications.notifyIfNeeded(in: self)
    }

    func openNotifiedUpdates() {
        updates.clearSelection()
        updates.showAllUpdates()
        state.select(.updates)
    }

    /// nil explicitly resets automatic detection. Validation alone never writes preferences.
    func changeHomebrewPath(_ path: String?) async -> BrewPathValidationResult {
        let refused = BrewPathValidationResult(valid: false, path: path ?? "", error: .operationInProgress)
        guard canChangePath else { return refused }
        var result = refused
        _ = await operations.withPathChange {
            if let path {
                result = await self.client.setCustomPath(path)
                guard result.valid else { return }
                self.settings.customHomebrewPath = result.path
            } else {
                await self.client.clearCustomPath()
                self.settings.resetCustomHomebrewPath()
                result = BrewPathValidationResult(valid: true, path: "")
            }
            self.cleanup.invalidate()
            self.brewfile.invalidate()
            self.updates.invalidate()
            self.library.invalidate()
            self.services.invalidate()
            self.taps.invalidate()
            let source = await self.client.detector.selectInstallation(reset: true)
            await self.system.load()
            guard !self.system.isHomebrewMissing else { return }
            async let inventory = self.library.loadAll()
            async let services: Void = self.services.refresh()
            await self.updates.refresh(source: source)
            _ = await (inventory, services)
        }
        return result
    }

    // MARK: - Post-upgrade service recovery

    struct ServiceRestart {
        let request: ConfirmationRequest
        let progressID: UUID
        let installation: HomebrewInstallation
        let service: BrewService
        let formulaID: String
    }

    func canRequestRestart(_ change: ServiceHealth.Change, progressID: UUID) -> Bool {
        guard let progress = operations.progress, progress.id == progressID,
              let installation = progress.upgradeInstallation, installation == updates.installation,
              progress.upgradeImpact?.serviceHealth?.changes.contains(change) == true,
              progress.restartFormulaIDs[change.name] != nil,
              !operations.isRunning, !isPreparing, recovery == .none, homebrewCheckPhase == nil,
              !services.isLoading, services.error == nil, pendingServiceRestart == nil else { return false }
        return services.services.filter { $0.name == change.name }.map(\.status) == [change.after]
    }

    func requestServiceRestart(_ change: ServiceHealth.Change, progressID: UUID) {
        guard canRequestRestart(change, progressID: progressID),
              let installation = operations.progress?.upgradeInstallation,
              let formulaID = operations.progress?.restartFormulaIDs[change.name],
              let service = services.services.first(where: { $0.name == change.name }) else { return }
        pendingServiceRestart = ServiceRestart(request: .service(.restart, name: service.name),
                                               progressID: progressID, installation: installation, service: service,
                                               formulaID: formulaID)
    }

    func cancelServiceRestart() {
        pendingServiceRestart = nil
    }

    func confirmServiceRestart(_ id: UUID) async {
        guard let pending = pendingServiceRestart, pending.request.id == id else { return }
        pendingServiceRestart = nil
        let service = pending.service
        await HomebrewInstallation.$expected.withValue(pending.installation) {
            await performServiceAction(.restart, on: service.name) { () async throws(BrewweryError) in
                // The same short service name may now refer to a different tap.
                guard self.operations.progress?.id == pending.progressID, self.recovery == .none,
                      self.updates.installation == pending.installation,
                      let installed = try? await self.client.installedFormulae(),
                      ServiceHealth.uniqueFormulaIDs(in: installed)[service.name] == pending.formulaID,
                      let current = await self.services.refreshSnapshot(),
                      current.filter({ $0.name == service.name }) == [service],
                      !Task.isCancelled else { throw .serviceStatusChanged }
            }
        }
    }

    // MARK: - Shared operation plumbing

    var canCaptureSnapshot: Bool {
        !isPreparing && !system.isHomebrewMissing && recovery == .none && !operations.isRunning &&
            homebrewCheckPhase == nil && !snapshots.isCapturing && snapshots.store.isLoaded &&
            snapshots.store.persistenceError == nil && !snapshots.store.hasUnsavedChanges
    }

    func captureSnapshot() async {
        guard canCaptureSnapshot else { return }
        await snapshots.capture(using: operations)
    }

    /// Runs a streaming operation, records it in history, raises the matching toast and
    /// returns whether it succeeded.
    ///
    /// Every mutating flow funnels through here so that history, toasts, cancellation and
    /// the "another operation is running" guard behave identically no matter which page
    /// started the work.
    @discardableResult
    func runOperation(
        _ command: HomebrewCommand,
        kind: OperationKind,
        historyKind: HistoryOperationKind,
        target: String?,
        successTitle: LocalizedStringResource,
        failureTitle: @escaping (BrewweryError) -> LocalizedStringResource,
        details: ((_ stdout: String) -> String?)? = nil,
        historyID id: UUID = UUID(),
        selectionID: UUID? = nil,
        preflight: (@MainActor () async throws(BrewweryError) -> Void)? = nil
    ) async -> Bool {
        let displayCommand = command.displayCommand()

        do {
            let outcome = try await operations.run(command, kind: kind, target: target, historyID: id,
                                                   selectionID: selectionID, preflight: preflight)

            let succeeded: Bool
            switch outcome {
            case .completed(let stdout, let stderr):
                await recordMutation(id,
                    HistoryEntry(
                        kind: historyKind,
                        status: .success,
                        title: String(localized: successTitle),
                        command: displayCommand,
                        target: target,
                        stdout: stdout,
                        stderr: stderr,
                        details: details?(stdout)
                    )
                )
                succeeded = true

            case .failed(let error, let stdout, let stderr):
                await recordMutation(id,
                    HistoryEntry(
                        kind: historyKind,
                        status: error.code == .operationCancelled ? .cancelled : .failed,
                        title: String(localized: failureTitle(error)),
                        command: displayCommand,
                        target: target,
                        stdout: stdout,
                        stderr: stderr.isEmpty ? error.raw : stderr,
                        error: error
                    )
                )
                succeeded = false
            }
            // Record the result immediately; a cache refresh may itself be slow or fail.
            // Failed and cancelled operations may already have changed Homebrew.
            switch kind {
            case .install, .uninstall, .upgrade:
                if selectionID == nil { await invalidateAfterPackageChange() }
            case .service: await Task { await services.refresh() }.value
            default: break
            }
            return succeeded
        } catch {
            if error.code == .serviceStatusChanged {
                state.show(Toast(tone: .info, title: "Restart skipped", description: "\(error.friendlyMessage)"))
                return false
            }
            if error.code == .brewfileChanged {
                state.show(Toast(tone: .info, title: "Brewfile install stopped", description: "\(error.friendlyMessage)"))
                return false
            }
            record(
                HistoryEntry(
                    id: id,
                    kind: historyKind,
                    status: error.code == .operationCancelled ? .cancelled : .failed,
                    title: String(localized: failureTitle(error)),
                    command: displayCommand,
                    target: target,
                    stderr: error.raw,
                    error: error
                )
            )
            return false
        }
    }

    /// Records a history entry and surfaces it as a toast.
    func record(_ entry: HistoryEntry) {
        let stored = history.add(entry)
        state.show(historyEntry: stored)
        if let code = entry.error?.code, [.operationInProgress, .operationRecoveryRequired].contains(code) {
            Task { await checkInterruption() }
        }
    }

    func checkInterruption() async {
        let snapshot = await client.recovery()
        // Brewwery may have been killed after History's atomic write but before unlink.
        if case .needsReview(let entry) = snapshot, !history.hasUnsavedChanges, history.persistenceError == nil,
           history.entries.contains(where: { $0.id == entry.id }) {
            try? await client.acknowledgeInterruption(entry.id)
            recovery = await client.recovery()
        } else { recovery = snapshot }
    }

    func recordMutation(_ id: UUID, _ result: HistoryEntry) async {
        var entry = result
        entry.id = id
        history.add(entry)
        let saved = await history.flushPersistence()
        await client.finishRecording(id, saved: saved)
        state.show(historyEntry: entry)
        if !saved || entry.error?.code == .operationInProgress || entry.error?.code == .operationRecoveryRequired {
            await checkInterruption()
        }
    }

    /// Reconcile by reading, never by replaying the saved display command. Keep the record
    /// until both the read and the idempotent History write have succeeded.
    func reviewInterruption() async {
        guard case .needsReview(let entry) = recovery, !isReviewing else { return }
        isReviewing = true
        defer { isReviewing = false }
        guard let current = try? await client.detector.installation(),
              entry.installation == nil || entry.installation == current else {
            notifyInstallationMismatch()
            return
        }
        await HomebrewInstallation.$expected.withValue(current) {
            await reconcile(entry)
        }
    }

    private func notifyInstallationMismatch() {
        state.show(Toast(tone: .error, title: "Check Homebrew path", description: "\(BrewweryError.homebrewChanged.friendlyMessage)"))
    }

    private func reconcile(_ entry: InterruptedMutation) async {
        switch entry.kind {
        case .cleanup:
            state.select(.cleanup)
            await cleanup.loadPreview()
            guard cleanup.error == nil else { return }
        case .service:
            state.select(.services)
            await services.refresh()
            guard services.error == nil else { return }
        case .tap:
            state.select(.taps)
            await taps.refresh()
            guard taps.error == nil else { return }
        default:
            state.select(entry.kind == .upgrade || entry.kind == .brewUpdate ? .updates : .packages)
            let inventory = await invalidateAfterPackageChange()
            guard inventory.formulae != nil, inventory.casks != nil, updates.error == nil else { return }
        }
        guard (try? await client.detector.installation()) != nil else { notifyInstallationMismatch(); return }
        if !history.entries.contains(where: { $0.id == entry.id }) {
            history.add(HistoryEntry(id: entry.id, kind: entry.kind, status: .interrupted,
                                     title: String(localized: "Operation interrupted; result unknown"),
                                     command: entry.command, timestamp: entry.startedAt))
        }
        guard await history.flushPersistence() else { return }
        do { try await client.acknowledgeInterruption(entry.id) }
        catch { Log.app.notice("Could not acknowledge the interrupted operation") }
        await checkInterruption()
    }

    private var historyExport: Task<Void, Never>?
    var isExportingHistory: Bool { historyExport != nil }

    func exportHistory(to url: URL) async {
        guard !isExportingHistory else { return }
        let task = Task {
            do {
                try await history.export(to: url)
                state.show(Toast(tone: .success, title: "History exported", description: "\(url.lastPathComponent)"))
            } catch {
                Log.persistence.error("History export failed")
                state.show(Toast(tone: .error, title: "Could not export history", description: "\(error.localizedDescription)"))
            }
        }
        historyExport = task
        await task.value
        historyExport = nil
    }

    func flushPersistence() async -> Bool {
        await historyExport?.value
        async let savedNotifications = packageNotifications.flushPersistence()
        async let savedHistory = history.flushPersistence()
        async let savedFavorites = favorites.flushPersistence()
        async let savedIgnored = ignoredUpdates.flushPersistence()
        async let savedSnapshots = snapshots.store.flushPersistence()
        let results = await (savedHistory, savedFavorites, savedIgnored, savedNotifications, savedSnapshots)
        return results.0 && results.1 && results.2 && results.3 && results.4
    }

    /// Refreshes the caches that a package mutation invalidates.
    @discardableResult
    func invalidateAfterPackageChange() async -> (formulae: [Formula]?, casks: [Cask]?, services: [BrewService]?) {
        cleanup.invalidate()
        // Reconcile partial changes even when the mutation's calling task was cancelled.
        return await Task {
            async let serviceRead = services.refreshSnapshot()
            let inventory = await library.loadAll()
            await updates.refresh()
            return await (inventory.formulae, inventory.casks, serviceRead)
        }.value
    }
}
