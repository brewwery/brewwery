import BrewweryCore
import SwiftUI

/// `pages/updates.tsx`.
///
/// Three distinct actions that the UI keeps deliberately separate:
/// * **Refresh list** re-reads `brew outdated` — no network writes, no confirmation.
/// * **Check for updates** runs `brew update`, which refreshes Homebrew's *metadata* only.
/// * **Upgrade**, **Upgrade selected** and **Upgrade all** change installed packages.
struct UpdatesView: View {
    @Environment(AppEnvironment.self) private var brewwery

    private enum Pending: Equatable {
        case upgradeSelected(UpgradeSelection)
        case metadata
        case unpin(String)
    }

    @State private var confirmation: ConfirmationRequest?
    @State private var pending: Pending?

    private var updates: UpdatesModel { brewwery.updates }
    private var isChecking: Bool { brewwery.homebrewCheckPhase != nil }
    private var isBusy: Bool { updates.isLoading || isChecking || brewwery.operations.isRunning || updates.isCheckingRemaining }
    private var rulesUnavailable: Bool { brewwery.ignoredUpdates.persistenceError != nil }

    var body: some View {
        PageScrollView {
            header
            summary
            OperationProgressPanel()
            content
        }
        .onChange(of: brewwery.state.pendingUpdateCheck, initial: true) { _, requested in
            guard requested else { return }
            brewwery.state.pendingUpdateCheck = false
            requestMetadataCheck()
        }
        .task {
            if updates.lastChecked == nil, !brewwery.isPreparing, !brewwery.state.pendingUpdateCheck,
               confirmation == nil, !brewwery.operations.isRunning {
                await updates.refresh()
            }
        }
        .confirmation($confirmation, isWorking: brewwery.operations.isRunning) { _ in
            guard let action = pending else { return }
            pending = nil
            Task { await confirm(action) }
        }
    }

    private func requestMetadataCheck() {
        guard brewwery.canCheckHomebrewUpdates, confirmation == nil else { return }
        pending = .metadata
        confirmation = ConfirmationRequest(
            title: "Check for Homebrew updates?",
            message: "Brewwery will run",
            command: "brew update",
            note: "Brewwery will then refresh outdated packages. This may use the network and can take a little while.",
            confirmLabel: "Check for updates"
        )
    }

    private var header: some View {
        @Bindable var updates = brewwery.updates
        return PageHeader(title: "Updates", subtitle: subtitle, filter: $updates.query, filterPlaceholder: "Filter updates...") {
            ActionButton(title: "Refresh list", systemImage: "arrow.clockwise",
                         isBusy: updates.isLoading && !isChecking && updates.lastChecked != nil) {
                Task { await updates.refresh() }
            }
            .disabled(isBusy)

            ActionButton(title: isChecking ? "Checking..." : "Check for updates",
                         systemImage: "arrow.triangle.2.circlepath", isBusy: isChecking) {
                requestMetadataCheck()
            }
            .disabled(!brewwery.canCheckHomebrewUpdates)

            ActionButton(title: "Upgrade all", systemImage: "arrow.down.circle", variant: .primary) {
                guard let selection = updates.upgradeAllForConfirmation() else { return }
                pending = .upgradeSelected(selection)
                confirmation = .upgradeSelection(selection, all: true)
            }
            .disabled(isBusy || !updates.canUpgradeAll)
        }
    }

    /// The Dock badge, the sidebar and the status bar all show `updates.count`, so the
    /// header names the command behind it and when it last ran. Kept to one short line —
    /// a long subtitle squeezes the actions on the right.
    private var subtitle: LocalizedStringResource {
        if let phase = brewwery.homebrewCheckPhase { return phase.label }
        guard let checked = updates.lastChecked else {
            return "Check installed formulae and casks for updates."
        }
        let time = checked.formatted(date: .omitted, time: .shortened)
        if updates.count == 0 && updates.ignoredCount > 0 {
            return "No active updates · checked \(time)"
        }
        return updates.count == 0 ? "Up to date · checked \(time)" : "\(updates.count) outdated · checked \(time)"
    }

    private var summaryCaption: Text {
        let base = Text("The Dock badge, sidebar and status bar show this total. Background checks never upgrade packages.")
        let pinned = updates.pinnedCount
        guard pinned > 0, updates.filter != .ignored else { return base }
        return base + Text(verbatim: " ") + Text("\(pinned) pinned formulae are listed below but not counted.")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(spacing: Metrics.cardSpacing) {
                SummaryCard(label: "Total updates", value: updates.count)
                SummaryCard(label: "Formulae", value: updates.formulaeCount)
                SummaryCard(label: "Casks", value: updates.casksCount)
            }

            // Answers "where is that number on the Dock coming from?" in the one place a
            // user goes looking for it.
            summaryCaption
                .font(BrewweryFont.caption)
                .foregroundStyle(BrewweryColor.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var content: some View {
        if rulesUnavailable {
            StatePanel(title: "Could not verify ignored updates")
        } else if updates.isLoading && updates.lastChecked == nil {
            StatePanel(title: "Loading updates...", kind: .loading)
        } else if let error = updates.error {
            if error.code == .homebrewNotFound {
                HomebrewNotFoundPanel()
            } else {
                StatePanel(
                    title: error.code == .updatesParseFailed ? "Failed to parse Homebrew updates" : "Failed to load updates",
                    kind: .error
                ) {
                    ErrorDescriptionView(error: error)
                } action: {
                    Button("Retry") { Task { await updates.refresh() } }.brewweryButton()
                }
            }
        } else if updates.updates.isEmpty && !updates.isReviewingRemaining {
            StatePanel(title: "Everything is up to date")
        } else {
            filterBar
            if updates.reviewIsEmpty {
                StatePanel(title: "No matching updates remain")
            } else if updates.filter == .ignored && updates.ignoredCount == 0 {
                StatePanel(title: "No ignored updates")
            } else if updates.visibleUpdates.isEmpty {
                StatePanel(title: "No updates match this filter")
            } else {
                if updates.filter != .pinned && updates.filter != .ignored { selectionToolbar }
                table
            }
        }
    }

    private var filterBar: some View {
        @Bindable var updates = brewwery.updates
        return HStack(spacing: Metrics.rowSpacing) {
            if updates.isReviewingRemaining {
                Label("Remaining updates", systemImage: "checklist")
                    .font(BrewweryFont.controlLabel)
                Spacer()
                Button("Show all updates") { updates.showAllUpdates() }
                    .brewweryButton(.ghost, height: Metrics.compactControlHeight)
            } else {
                BrewweryTabs(
                    options: UpdatesModel.Filter.allCases.map { ($0, $0.label(ignoredCount: updates.ignoredCount)) },
                    selection: $updates.filter
                )
            }
        }
        .disabled(isBusy)
    }

    private var selectionToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.rowSpacing) {
                selectionControls
                Spacer(minLength: 0)
                upgradeSelectionButton
            }
            FlowLayout(spacing: Metrics.rowSpacing) {
                selectionControls
                upgradeSelectionButton
            }
        }
        .disabled(isBusy)
    }

    @ViewBuilder private var selectionControls: some View {
        Button("Select all visible") { updates.selectAllVisible() }
            .brewweryButton(.secondary, height: Metrics.compactControlHeight)
            .disabled(!updates.canSelectAll)
        Text("\(updates.selectedIDs.count) selected")
            .font(BrewweryFont.controlLabel)
        if !updates.selectedIDs.isEmpty {
            Button("Clear selection") { updates.clearSelection() }
                .brewweryButton(.ghost, height: Metrics.compactControlHeight)
        }
    }

    private var upgradeSelectionButton: some View {
        ActionButton(title: "Upgrade selected", systemImage: "arrow.down.circle", variant: .primary) {
            guard let selection = updates.selectionForConfirmation() else { return }
            pending = .upgradeSelected(selection)
            confirmation = .upgradeSelection(selection)
        }
        .disabled(updates.selectedIDs.isEmpty)
    }

    private var table: some View {
        BrewweryTable(
            accessibilityLabel: "Outdated packages",
            items: updates.visibleUpdates,
            columns: [
                TableColumnSpec("Package", width: .flexible(minimum: 180, weight: 2)) { update in
                    HStack(spacing: Metrics.tightSpacing) {
                        if updates.filter != .ignored {
                            Toggle(isOn: Binding(
                                get: { updates.selectedIDs.contains(update.id) },
                                set: { updates.setSelected($0, for: update) }
                            )) {
                                if update.kind == .formula { Text("Select formula \(update.name)") }
                                else { Text("Select cask \(update.name)") }
                            }
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .disabled(isBusy || update.pinned == true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(update.name)
                                .font(BrewweryFont.controlLabel)
                                .foregroundStyle(BrewweryColor.foreground)
                            if update.installedVersions.count > 1 {
                                Text(update.installedVersions.joined(separator: ", "))
                                    .font(BrewweryFont.caption)
                                    .foregroundStyle(BrewweryColor.mutedForeground)
                            }
                        }
                    }
                    .lineLimit(1)
                },
                TableColumnSpec("Current", width: .fixed(128)) { update in
                    Text(update.currentVersion ?? update.installedVersions.first ?? String(localized: "Unknown"))
                        .font(BrewweryFont.body)
                        .foregroundStyle(BrewweryColor.mutedForeground)
                        .lineLimit(1)
                },
                TableColumnSpec("Latest", width: .fixed(128)) { update in
                    Text(update.latestVersion ?? String(localized: "Unknown"))
                        .font(BrewweryFont.body)
                        .foregroundStyle(BrewweryColor.foreground)
                        .lineLimit(1)
                },
                TableColumnSpec("Kind", width: .fixed(112)) { update in
                    BrewweryBadge.kind(update.kind)
                },
                TableColumnSpec("Status", width: .fixed(updates.filter == .ignored ? 152 : 112)) { update in
                    switch updates.rule(for: update) {
                    case .version:
                        BrewweryBadge(text: "Ignored", tone: .neutral)
                    case .snoozed(let until):
                        VStack(alignment: .leading, spacing: 2) {
                            BrewweryBadge(text: "Snoozed", tone: .neutral)
                            ViewThatFits(in: .horizontal) {
                                Text(until, format: .dateTime.month(.abbreviated).day().hour().minute())
                                Text(until, format: .dateTime.month(.abbreviated).day())
                            }
                            .font(BrewweryFont.caption)
                            .foregroundStyle(BrewweryColor.mutedForeground)
                            .lineLimit(1)
                            .accessibilityLabel(until.formatted())
                        }
                        .help(until.formatted())
                    case nil where update.pinned == true:
                        BrewweryBadge(text: "Pinned", tone: .neutral)
                            .help("Held with brew pin — not counted, and skipped by Upgrade all")
                    case nil:
                        BrewweryBadge(text: "Outdated", tone: .warning)
                    }
                }
            ] + (updates.isReviewingRemaining ? [] : [actionsColumn]),
            rowHeight: 64,
            maxHeight: 560,
            activatesOnRowClick: false,
            onActivate: { row in
                if !isBusy { updates.setSelected(!updates.selectedIDs.contains(row.id), for: row) }
            }
        )
    }

    private var actionsColumn: TableColumnSpec<OutdatedPackage> {
        TableColumnSpec("Actions", width: .fixed(168), alignment: .trailing) { update in
            if updates.filter == .ignored {
                Button("Restore") { updates.setVisibility(.restore, for: update) }
                    .brewweryButton(.secondary, height: Metrics.compactControlHeight)
                    .disabled(isBusy)
            } else if update.pinned == true {
                Button("Unpin") {
                    pending = .unpin(update.name)
                    confirmation = .pin(update.name, pinned: false)
                }
                .brewweryButton(.ghost, height: Metrics.compactControlHeight)
                .disabled(isBusy)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Metrics.tightSpacing) {
                        Button("Upgrade") { request(upgrade: update) }
                            .brewweryButton(.secondary, height: Metrics.compactControlHeight)
                        updateMenu(for: update)
                    }
                    updateMenu(for: update, includeUpgrade: true)
                }
                .disabled(isBusy)
            }
        }
    }

    private func updateMenu(for update: OutdatedPackage, includeUpgrade: Bool = false) -> some View {
        Menu {
            if includeUpgrade {
                Button("Upgrade", systemImage: "arrow.down.circle") { request(upgrade: update) }
                Divider()
            }
            Button("Ignore this version", systemImage: "eye.slash") {
                updates.setVisibility(.ignoreVersion, for: update)
            }
            .disabled(update.latestVersion?.isEmpty != false)
            Button("Snooze for 7 days", systemImage: "clock") {
                updates.setVisibility(.snooze, for: update)
            }
        } label: {
            Label("Update actions for \(update.name)", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(width: 28, height: Metrics.compactControlHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Update actions for \(update.name)")
    }

    private func request(upgrade update: OutdatedPackage) {
        guard let selection = updates.singleUpgradeForConfirmation(update) else { return }
        pending = .upgradeSelected(selection)
        confirmation = ConfirmationRequest(
            title: "Upgrade \(update.name)?",
            message: "Brewwery will run",
            commands: selection.commands.map { $0.displayCommand() },
            confirmLabel: "Upgrade"
        )
    }

    private func confirm(_ action: Pending) async {
        switch action {
        case .upgradeSelected(let selection): await brewwery.upgradeSelected(selection)
        case .metadata: await brewwery.refreshHomebrewMetadata()
        case .unpin(let name): await brewwery.setPinned(false, formula: name)
        }
    }
}

extension ConfirmationRequest {
    static func upgradeSelection(_ selection: UpgradeSelection, all: Bool = false) -> Self {
        Self(title: all ? "Upgrade all available packages?" : "Upgrade selected packages?",
             message: "Selected packages: \(selection.items.count)",
             commands: selection.commands.map { $0.displayCommand() },
             note: all
                 ? "Pinned and ignored packages are not selected. Homebrew may still update dependencies or dependents."
                 : "Homebrew may also update dependencies or packages that depend on them.",
             confirmLabel: all ? "Upgrade all" : "Upgrade selected")
    }
}
