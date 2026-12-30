import BrewweryCore
import SwiftUI

/// The mutating flows, in one place.
///
/// Each one is confirmation-gated in the UI, runs through `OperationCoordinator` so only a
/// single mutating Homebrew command is ever in flight, streams its output, records history,
/// raises a toast and invalidates the caches the change affects.
extension AppEnvironment {

    // MARK: - Packages

    func installPackage(_ reference: PackageReference) async {
        await runOperation(
            .install(reference),
            kind: .install,
            historyKind: .install,
            target: reference.name,
            successTitle: "Installed \(reference.name)",
            failureTitle: { error in
                switch error.code {
                case .operationCancelled: "Cancelled install of \(reference.name)"
                case .operationTimeout: "Timed out while running install for \(reference.name)"
                default: "Failed to install \(reference.name)"
                }
            }
        )
    }

    func uninstallPackage(_ reference: PackageReference) async {
        await runOperation(
            .uninstall(reference),
            kind: .uninstall,
            historyKind: .uninstall,
            target: reference.name,
            successTitle: "Uninstalled \(reference.name)",
            failureTitle: { error in
                switch error.code {
                case .operationCancelled: "Cancelled uninstall of \(reference.name)"
                case .operationTimeout: "Timed out while running uninstall for \(reference.name)"
                default: "Failed to uninstall \(reference.name)"
                }
            }
        )
    }

    // MARK: - Updates

    /// Upgrades one package. Distinct from `refreshMetadata()`, which only updates
    /// Homebrew's own metadata.
    func upgradePackage(_ reference: PackageReference) async {
        await runOperation(
            .upgrade(reference),
            kind: .upgrade,
            historyKind: .upgrade,
            target: reference.name,
            successTitle: "Upgraded \(reference.name)",
            failureTitle: { error in
                switch error.code {
                case .operationCancelled: "Cancelled upgrade of \(reference.name)"
                case .operationTimeout: "Upgrade timed out for \(reference.name)"
                default: "Failed to upgrade \(reference.name)"
                }
            }
        )
    }

    var canReviewRemaining: Bool {
        !isPreparing && !isReviewing && recovery == .none && !operations.isRunning
            && homebrewCheckPhase == nil && !updates.isCheckingRemaining && ignoredUpdates.persistenceError == nil
    }

    func reviewRemaining(_ remaining: RemainingUpgrade) async {
        guard canReviewRemaining else { return }
        let page = state.page
        let refreshed = await updates.reviewRemaining(remaining)
        guard !Task.isCancelled, state.page == page else { return }
        guard refreshed else {
            state.show(Toast(tone: .error, title: "Selection could not be verified",
                             description: updates.error.map { "\($0.friendlyMessage)" }))
            return
        }
        guard !updates.selectedIDs.isEmpty else {
            state.show(Toast(tone: .info, title: "No matching updates remain",
                             description: "Review the updated list before trying again."))
            return
        }
        operations.clear()
        state.select(.updates)
    }

    func upgradeSelected(_ selection: UpgradeSelection) async {
        await HomebrewInstallation.$expected.withValue(selection.installation) {
            await runSelection(selection)
        }
    }

    private func runSelection(_ selection: UpgradeSelection) async {
        let admitted = await operations.withUpgradeSelection { id in
            // Read both kinds from the confirmed installation, not the UI cache. Keep the
            // outdated/pin check last so a slow inventory read cannot stale the confirmation.
            async let formulae = try? self.client.installedFormulae()
            async let casks = try? self.client.installedCasks()
            async let serviceRead = try? self.client.services()
            let before: UpgradeImpact.Inventory = await (formulae, casks)
            let servicesBefore = await serviceRead
            var receipts: [PackageKind: UUID] = [:]
            var lastReceipt: UUID?
            for command in selection.commands {
                guard !Task.isCancelled, case .upgradeSelected(let kind, let names) = command else { break }
                // Validate the entire plan first, then only groups still to run. The
                // first command may have changed versions or removed a later target.
                guard await self.updates.revalidate(selection, excluding: Set(receipts.keys)) else {
                    self.state.show(Toast(tone: .info, title: "Selection could not be verified",
                                          description: "Review the updated list before trying again."))
                    if lastReceipt == nil { return }
                    break
                }
                let target = names.joined(separator: ", ")
                let receipt = UUID()
                receipts[kind] = receipt
                lastReceipt = receipt
                let succeeded = await self.runOperation(
                    command, kind: .upgrade, historyKind: .upgrade, target: target,
                    successTitle: "Upgrade command completed for \(target)",
                    failureTitle: { error in
                        switch error.code {
                        case .operationCancelled: "Cancelled upgrade of \(target)"
                        case .operationTimeout: "Upgrade timed out for \(target)"
                        default: "Failed to upgrade \(target)"
                        }
                    },
                    historyID: receipt, selectionID: id
                )
                if !succeeded { break }
            }
            // A failing command can already have upgraded some names. Read the actual state once.
            let inventory = await self.invalidateAfterPackageChange()
            self.operations.finishUpgradeSelection(id, installation: selection.installation, items: selection.items,
                                                  before: before, after: (inventory.formulae, inventory.casks),
                                                  servicesBefore: servicesBefore, servicesAfter: inventory.services)
            if let lastReceipt, let progress = self.operations.progress, let results = progress.selectedUpgradeResults {
                self.history.recordUpgradeResults(results, selectionID: id, commands: receipts, last: lastReceipt,
                                                  remaining: progress.remainingUpgrade, impact: progress.upgradeImpact)
                _ = await self.history.flushPersistence()
            }
        }
        if !admitted {
            state.show(Toast(tone: .info, title: "Another Homebrew operation is running", description: "Try again when it finishes."))
        }
    }

    /// `brew update` — refreshes Homebrew's metadata only. Never confused with upgrading
    /// installed packages.
    func refreshHomebrewMetadata() async {
        guard homebrewCheckPhase == nil else { return }
        homebrewCheckPhase = .updatingMetadata
        defer { homebrewCheckPhase = nil }
        let id = UUID()
        switch await updates.updateMetadata(historyID: id) {
        case .success(let output):
            cleanup.invalidate()
            await recordMutation(id,
                HistoryEntry(
                    kind: .brewUpdate,
                    status: .success,
                    title: String(localized: "Updated Homebrew metadata"),
                    command: "brew update",
                    stdout: output.stdout.nilIfBlank,
                    stderr: output.stderr.nilIfBlank
                )
            )
            homebrewCheckPhase = .readingPackages
            async let info: Void = system.load()
            await updates.refresh()
            await info
        case .failure(let error):
            if error.code != .operationInProgress {
                // Even an interrupted update may have changed the set of removable files.
                cleanup.invalidate()
                homebrewCheckPhase = .readingPackages
                _ = await Task { await updates.refresh() }.value
            }
            await recordMutation(id,
                HistoryEntry(
                    kind: .brewUpdate,
                    status: error.code == .operationCancelled ? .cancelled : .failed,
                    title: error.code == .operationCancelled ? String(localized: "Operation cancelled")
                        : String(localized: "Failed to update Homebrew metadata"),
                    command: "brew update",
                    stderr: error.raw,
                    error: error
                )
            )
        }
    }

    // MARK: - Services

    func performServiceAction(_ action: ServiceAction, on name: String,
                              preflight: (@MainActor () async throws(BrewweryError) -> Void)? = nil) async {
        await runOperation(
            .service(action: action, name: name),
            kind: .service,
            historyKind: .service,
            target: name,
            successTitle: action.successTitle(name),
            failureTitle: { error in action.failureTitle(name, code: error.code) },
            preflight: preflight
        )
    }

    // MARK: - Taps

    /// Taps run buffered rather than streamed, exactly as in 0.9.7 — `brew tap` is quick and
    /// produces little output.
    func performTapAction(_ action: TapAction, name: String) async {
        let id = UUID()
        let command = action == .tap
            ? HomebrewCommand.addTap(name: name)
            : HomebrewCommand.removeTap(name: name)

        switch await taps.perform(action, name: name, historyID: id) {
        case .success(let output):
            await recordMutation(id,
                HistoryEntry(
                    kind: .tap,
                    status: .success,
                    title: action == .tap ? String(localized: "Added tap \(name)") : String(localized: "Removed tap \(name)"),
                    command: command.displayCommand(),
                    target: name,
                    stdout: output.stdout.nilIfBlank,
                    stderr: output.stderr.nilIfBlank
                )
            )
        case .failure(let error):
            await recordMutation(id,
                HistoryEntry(
                    kind: .tap,
                    status: .failed,
                    title: action == .tap ? String(localized: "Failed to add tap \(name)") : String(localized: "Failed to remove tap \(name)"),
                    command: command.displayCommand(),
                    target: name,
                    stderr: error.raw,
                    error: error
                )
            )
        }
    }

    // MARK: - Cleanup

    func runCleanup(previewID: UUID) async {
        guard let approved = cleanup.takePreviewForRun(previewID) else { return }
        await HomebrewInstallation.$expected.withValue(approved.installation) {
            await runConfirmedCleanup(approved.preview, previewID: previewID)
        }
    }

    private func runConfirmedCleanup(_ approved: CleanupPreview, previewID: UUID) async {
        let id = UUID()
        do {
            let outcome = try await operations.run(.cleanup, kind: .cleanup, historyID: id) { () async throws(BrewweryError) in
                let fresh = try await self.client.cleanupPreview()
                guard self.cleanup.previewID == previewID, fresh == approved else {
                    throw BrewweryError(code: .cleanupPreviewChanged, message: "Cleanup preview changed.")
                }
            }

            switch outcome {
            case .completed(let stdout, let stderr):
                let result = CleanupResult(
                    success: true,
                    removedItems: CleanupParser.countRemovals(stdout),
                    freedSpace: CleanupParser.findFreedSpace(stdout),
                    stdout: stdout.nilIfBlank,
                    stderr: stderr.nilIfBlank
                )
                cleanup.applyResult(result)
                await recordMutation(id,
                    HistoryEntry(
                        kind: .cleanup,
                        status: .success,
                        title: String(localized: "Cleanup completed"),
                        command: "brew cleanup",
                        stdout: result.stdout,
                        stderr: result.stderr,
                        details: [
                            result.removedItems.map { "\($0) removal operations" },
                            result.freedSpace.map { "\($0) freed" }
                        ]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                        .nilIfBlank
                    )
                )

            case .failed(let error, let stdout, let stderr):
                cleanup.applyFailure(error)
                let title = switch error.code {
                case .operationCancelled: String(localized: "Cleanup cancelled")
                case .operationTimeout: String(localized: "Cleanup timed out")
                default: String(localized: "Cleanup failed")
                }
                await recordMutation(id,
                    HistoryEntry(
                        kind: .cleanup,
                        status: error.code == .operationCancelled ? .cancelled : .failed,
                        title: title,
                        command: "brew cleanup",
                        stdout: stdout.nilIfBlank,
                        stderr: stderr.nilIfBlank ?? error.raw,
                        error: error
                    )
                )
            }
        } catch {
            guard cleanup.previewID == previewID else { return }
            cleanup.applyFailure(error)
            if error.code == .cleanupPreviewChanged || error.code == .cleanupPreviewFailed { return }
            record(
                HistoryEntry(
                    kind: .cleanup,
                    status: .failed,
                    title: String(localized: "Cleanup failed"),
                    command: "brew cleanup",
                    stderr: error.raw,
                    error: error
                )
            )
        }
    }

    // MARK: - Doctor and Brewfile

    func runDoctor() async {
        record(await doctor.run())
    }

    func exportBrewfile() async {
        record(await brewfile.export())
    }

    /// `brew pin` or `brew unpin` one formula.
    ///
    /// Quick, so it runs without the progress panel, but it is still a change to Homebrew:
    /// it waits for any running operation, is confirmed by the caller, and lands in History.
    func setPinned(_ pinned: Bool, formula: String) async {
        guard !operations.isRunning else {
            state.show(Toast(tone: .error, title: "Another Homebrew operation is running", description: "Try again when it finishes."))
            return
        }
        let command = pinned ? HomebrewCommand.pin(formula: formula) : HomebrewCommand.unpin(formula: formula)
        let id = UUID()

        do {
            let output = try await operations.runBuffered(command, historyID: id)
            await recordMutation(id,
                HistoryEntry(
                    kind: .pin,
                    status: .success,
                    title: pinned ? String(localized: "Pinned \(formula)") : String(localized: "Unpinned \(formula)"),
                    command: command.displayCommand(),
                    target: formula,
                    stdout: output.stdout.nilIfBlank,
                    stderr: output.stderr.nilIfBlank
                )
            )
        } catch {
            await recordMutation(id,
                HistoryEntry(
                    kind: .pin,
                    status: .failed,
                    title: pinned ? String(localized: "Failed to pin \(formula)") : String(localized: "Failed to unpin \(formula)"),
                    command: command.displayCommand(),
                    target: formula,
                    stderr: error.raw,
                    error: error
                )
            )
        }

        await library.reloadPinned()
        // `brew outdated` reports the pinned flag, and the count leaves pinned formulae out.
        await updates.refresh(silently: true)
    }

    /// Compares the open Brewfile with this Mac.
    func checkBrewfile() async {
        await brewfile.check()
    }

    /// Installs what the open Brewfile lists and this Mac lacks, as one streaming operation.
    ///
    /// Homebrew never sees the user's file: Brewwery writes the missing items, one validated
    /// name per line, to its own list and installs from that. Nothing is upgraded.
    func installMissingFromBrewfile(_ confirmed: BrewfileModel.Comparison) async {
        guard brewfile.comparison == confirmed, !confirmed.plan.missing.isEmpty, !brewfile.isWorking else { return }
        await HomebrewInstallation.$expected.withValue(confirmed.installation) {
            await installVerifiedBrewfile(confirmed)
        }
    }

    private func installVerifiedBrewfile(_ confirmed: BrewfileModel.Comparison) async {
        let plan = confirmed.plan
        let path: String
        do {
            path = try plan.writeInstallFile()
        } catch {
            state.show(Toast(tone: .error, title: "Could not prepare the install", description: "\(error.friendlyMessage)"))
            return
        }
        defer { try? FileManager.default.removeItem(atPath: path) }

        let count = plan.missing.count
        await runOperation(
            .bundleInstall(path: path),
            kind: .bundle,
            historyKind: .brewfileInstall,
            target: plan.missing.map(\.name).joined(separator: ", "),
            // A plural-aware key: the catalog carries one/few/many forms per language.
            successTitle: "Installed \(count) items from Brewfile",
            failureTitle: { error in
                switch error.code {
                case .operationCancelled: "Cancelled Brewfile install"
                case .operationTimeout: "Brewfile install timed out"
                default: "Brewfile install failed"
                }
            },
            preflight: { () async throws(BrewweryError) in
                guard self.brewfile.comparison == confirmed, !self.brewfile.isWorking,
                      await self.brewfile.check() == confirmed, !self.brewfile.isWorking else { throw .brewfileChanged }
            }
        )

        // A refused preflight already presented the new plan or the read error.
        guard brewfile.comparison == confirmed else { return }
        await invalidateAfterPackageChange()
        if plan.missing.contains(where: { $0.kind == .tap }) { await taps.refresh() }
        if brewfile.document == confirmed.document { await checkBrewfile() }
    }
}

extension String {
    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
