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
        case upgradeOne(PackageReference)
        case upgradeSelected(UpgradeSelection)
        case upgradeAll
        case metadata
        case unpin(String)
    }

    @State private var confirmation: ConfirmationRequest?
    @State private var pending: Pending?

    private var updates: UpdatesModel { brewwery.updates }
    private var isChecking: Bool { brewwery.homebrewCheckPhase != nil }
    private var isBusy: Bool { updates.isLoading || isChecking || brewwery.operations.isRunning }

    var body: some View {
        PageScrollView {
            header
            summary
            OperationProgressPanel()
            content
        }
        .task { if updates.lastChecked == nil { await updates.refresh() } }
        .confirmation($confirmation, isWorking: brewwery.operations.isRunning) { _ in
            guard let action = pending else { return }
            pending = nil
            Task { await confirm(action) }
        }
    }

    private var header: some View {
        PageHeader(title: "Updates", subtitle: subtitle) {
            ActionButton(title: "Refresh list", systemImage: "arrow.clockwise",
                         isBusy: updates.isLoading && !isChecking && updates.lastChecked != nil) {
                Task { await updates.refresh() }
            }
            .disabled(isBusy)

            ActionButton(title: isChecking ? "Checking..." : "Check for updates",
                         systemImage: "arrow.triangle.2.circlepath", isBusy: isChecking) {
                pending = .metadata
                confirmation = ConfirmationRequest(
                    title: "Check for Homebrew updates?",
                    message: "Brewwery will run",
                    command: "brew update",
                    note: "Brewwery will then refresh outdated packages. This may use the network and can take a little while.",
                    confirmLabel: "Check for updates"
                )
            }
            .disabled(isBusy)

            ActionButton(title: "Upgrade all", systemImage: "arrow.down.circle", variant: .primary) {
                pending = .upgradeAll
                confirmation = ConfirmationRequest(
                    title: "Upgrade all packages?",
                    message: "Brewwery will run Homebrew's allowlisted upgrade command for all outdated packages.",
                    note: updates.pinnedCount > 0 ? "Pinned formulae are skipped." : nil,
                    confirmLabel: "Upgrade"
                )
            }
            .disabled(isBusy || updates.count == 0 || !updates.selectedIDs.isEmpty)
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
        return updates.count == 0 ? "Up to date · checked \(time)" : "\(updates.count) outdated · checked \(time)"
    }

    private var summaryCaption: Text {
        let base = Text("The Dock badge, the sidebar and the status bar show this same total. Brewwery re-reads it in the background every 30 minutes and never upgrades anything on its own.")
        let pinned = updates.pinnedCount
        guard pinned > 0 else { return base }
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
        if updates.isLoading && updates.lastChecked == nil {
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
        } else {
            if updates.updates.isEmpty {
                StatePanel(title: "Everything is up to date")
            }

            if !updates.updates.isEmpty {
                selectionToolbar
                table
            }
        }
    }

    private var selectionToolbar: some View {
        HStack(spacing: Metrics.rowSpacing) {
            Text("\(updates.selectedIDs.count) selected")
                .font(BrewweryFont.controlLabel)
            if !updates.selectedIDs.isEmpty {
                Button("Clear selection") { updates.clearSelection() }
                    .brewweryButton(.ghost, height: Metrics.compactControlHeight)
            }
            Spacer()
            ActionButton(title: "Upgrade selected", systemImage: "arrow.down.circle", variant: .primary) {
                guard let selection = updates.selectionForConfirmation() else { return }
                pending = .upgradeSelected(selection)
                confirmation = .upgradeSelection(selection)
            }
            .disabled(updates.selectedIDs.isEmpty)
        }
        .disabled(isBusy)
    }

    private var table: some View {
        BrewweryTable(
            accessibilityLabel: "Outdated packages",
            items: updates.updates,
            columns: [
                TableColumnSpec("Package", width: .flexible(minimum: 180, weight: 2)) { update in
                    HStack(spacing: Metrics.tightSpacing) {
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
                TableColumnSpec("Status", width: .fixed(112)) { update in
                    if update.pinned == true {
                        BrewweryBadge(text: "Pinned", tone: .neutral)
                            .help("Held with brew pin — not counted, and skipped by Upgrade all")
                    } else {
                        BrewweryBadge(text: "Outdated", tone: .warning)
                    }
                },
                TableColumnSpec("Actions", width: .fixed(160), alignment: .trailing) { update in
                    // Homebrew refuses to upgrade a pinned formula, so offer what does work.
                    if update.pinned == true {
                        Button("Unpin") {
                            pending = .unpin(update.name)
                            confirmation = .pin(update.name, pinned: false)
                        }
                        .brewweryButton(.ghost, height: Metrics.compactControlHeight)
                        .disabled(isBusy)
                    } else {
                        Button("Upgrade") {
                            request(upgrade: update)
                        }
                        .brewweryButton(.secondary, height: Metrics.compactControlHeight)
                        .disabled(isBusy)
                    }
                }
            ],
            rowHeight: 64,
            maxHeight: 560,
            activatesOnRowClick: false,
            onActivate: { row in
                if !isBusy { updates.setSelected(!updates.selectedIDs.contains(row.id), for: row) }
            }
        )
    }

    private func request(upgrade update: OutdatedPackage) {
        let reference = PackageReference(name: update.name, kind: update.kind)
        pending = .upgradeOne(reference)
        confirmation = ConfirmationRequest(
            title: "Upgrade \(update.name)?",
            message: "Brewwery will run",
            command: HomebrewCommand.upgrade(reference).displayCommand(),
            confirmLabel: "Upgrade"
        )
    }

    private func confirm(_ action: Pending) async {
        switch action {
        case .upgradeOne(let reference): await brewwery.upgradePackage(reference)
        case .upgradeSelected(let selection): await brewwery.upgradeSelected(selection)
        case .upgradeAll: await brewwery.upgradeAllPackages()
        case .metadata: await brewwery.refreshHomebrewMetadata()
        case .unpin(let name): await brewwery.setPinned(false, formula: name)
        }
    }
}

extension ConfirmationRequest {
    static func upgradeSelection(_ selection: UpgradeSelection) -> Self {
        Self(title: "Upgrade selected packages?",
             message: "Selected packages: \(selection.items.count)",
             commands: selection.commands.map { $0.displayCommand() },
             note: "Homebrew may also update dependencies or packages that depend on them.",
             confirmLabel: "Upgrade selected")
    }
}
