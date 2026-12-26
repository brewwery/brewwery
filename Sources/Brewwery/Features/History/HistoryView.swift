import BrewweryCore
import SwiftUI
import UniformTypeIdentifiers

/// `pages/history.tsx` — the local operation log, searchable, filterable and exportable.
struct HistoryView: View {
    @Environment(AppEnvironment.self) private var brewwery

    @State private var filter: HistoryFilter
    @State private var visibleLimit = 40
    @State private var highlightedGroup: UUID?

    init(filter: HistoryFilter = HistoryFilter()) {
        _filter = State(initialValue: filter)
    }

    private var entries: [HistoryEntry] { brewwery.history.entries }

    var body: some View {
        ScrollViewReader { proxy in
            let requested = brewwery.state.pendingHistoryGroup
            page
                .onChange(of: requested, initial: true) { _, id in
                    if id != nil { filter = HistoryFilter() }
                }
                // A receipt hidden by a filter only exists after the unfiltered view renders.
                .onChange(of: filter == HistoryFilter() ? requested : nil, initial: true) { _, id in
                    guard let id else { return }
                    brewwery.state.pendingHistoryGroup = nil
                    highlightedGroup = id
                    proxy.scrollTo(id, anchor: .top)
                }
        }
    }

    private var page: some View {
        PageScrollView {
            PageHeader(
                title: "History",
                subtitle: "Local operation log with command summaries, output details, and timestamps.",
                filter: $filter.query,
                filterPlaceholder: "Packages or logs..."
            ) {
                ExportHistoryButton(title: "Export JSON")
                ActionButton(title: "Clear", systemImage: "trash") { brewwery.history.clear() }
                    .disabled(entries.isEmpty)
            }

            summary
            filterBar
            content(filter.groups(in: entries))
        }
        .onChange(of: filter) {
            visibleLimit = 40
            if filter != HistoryFilter() { highlightedGroup = nil }
        }
    }

    private var summary: some View {
        HStack(spacing: Metrics.cardSpacing) {
            SummaryCard(label: "Operations", value: entries.count)
            SummaryCard(label: "Succeeded", value: entries.count { $0.status == .success })
            SummaryCard(label: "Failed", value: entries.count { $0.status == .failed })
            SummaryCard(label: "Cancelled", value: entries.count { $0.status == .cancelled })
        }
    }

    private var filterBar: some View {
        HStack(spacing: Metrics.tightSpacing) {
            Picker("Operation type", selection: $filter.kind) {
                Text("All operations").tag(nil as HistoryOperationKind?)
                ForEach(HistoryOperationKind.allCases.filter { $0 != .brewfileInstall }, id: \.self) { kind in
                    Text(kind.historyFilterLabel).tag(Optional(kind))
                }
            }
            Picker("Status", selection: $filter.status) {
                Text("All statuses").tag(nil as HistoryStatus?)
                Text("Succeeded").tag(Optional(HistoryStatus.success))
                Text("Failed").tag(Optional(HistoryStatus.failed))
                Text("Cancelled").tag(Optional(HistoryStatus.cancelled))
                Text("Interrupted").tag(Optional(HistoryStatus.interrupted))
            }
            Picker("Package result", selection: $filter.outcome) {
                Text("All package results").tag(nil as PackageOutcome?)
                ForEach(PackageOutcome.allCases, id: \.self) { outcome in
                    Text(outcome.label).tag(Optional(outcome))
                }
            }
            IconButton("Reset filters", systemImage: "arrow.counterclockwise", height: Metrics.compactControlHeight) {
                filter = HistoryFilter()
            }
            .disabled(filter == HistoryFilter())
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .font(BrewweryFont.body)
    }

    @ViewBuilder
    private func content(_ groups: [HistoryGroup]) -> some View {
        if entries.isEmpty {
            StatePanel(title: "No operations yet")
        } else if groups.isEmpty {
            StatePanel(title: "No operations match this filter")
        } else {
            LazyVStack(spacing: Metrics.rowSpacing) {
                ForEach(groups.prefix(visibleLimit)) { group in
                    HistoryCard(group: group)
                        .overlay {
                            if group.id == highlightedGroup {
                                RoundedRectangle(cornerRadius: Metrics.cardRadius)
                                    .strokeBorder(BrewweryColor.accent, lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .id(group.id)
                }
                if groups.count > visibleLimit {
                    Button("Show \(min(40, groups.count - visibleLimit)) more") {
                        visibleLimit += 40
                    }
                    .brewweryButton(.secondary, fullWidth: true)
                }
            }
        }
    }
}

private extension HistoryOperationKind {
    var historyFilterLabel: LocalizedStringResource {
        switch self {
        case .install: "Installs"
        case .uninstall: "Uninstalls"
        case .upgrade: "Upgrades"
        case .brewUpdate: "Metadata"
        case .tap: "Taps"
        case .pin: "Pins"
        case .service: "Services"
        case .cleanup: "Cleanup"
        case .doctor: "Doctor"
        case .brewfileExport, .brewfileInstall: "Brewfile"
        }
    }
}

private extension PackageOutcome {
    var label: LocalizedStringResource {
        switch self {
        case .updated: "Updated"
        case .unchanged: "Unchanged"
        case .notRun: "Not run"
        case .unverified: "Could not verify"
        }
    }

    var tone: BrewweryBadge.Tone {
        switch self {
        case .updated: .success
        case .unchanged: .accent
        case .notRun: .neutral
        case .unverified: .danger
        }
    }
}

struct ExportHistoryButton: View {
    @Environment(AppEnvironment.self) private var brewwery
    let title: LocalizedStringResource

    var body: some View {
        ActionButton(title: title, systemImage: "square.and.arrow.down", isBusy: brewwery.isExportingHistory) {
            Task { await chooseDestination() }
        }
        .disabled(brewwery.history.entries.isEmpty || brewwery.isExportingHistory)
    }

    private func chooseDestination() async {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = HistoryStore.exportFileName()
        panel.message = String(localized: "Export all operations in History.")
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
        await brewwery.exportHistory(to: url)
    }
}

private struct HistoryCard: View {
    let group: HistoryGroup

    var body: some View {
        BrewweryCard {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if group.visibleCount > 0 {
                    let counts = group.summary
                    HStack(spacing: Metrics.tightSpacing) {
                        ForEach(PackageOutcome.allCases, id: \.self) { outcome in
                            if let count = counts[outcome] {
                                BrewweryBadge(text: outcome.countLabel(count), tone: outcome.tone)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    if group.visibleCount < group.packageCount {
                        Text("\(group.visibleCount) of \(group.packageCount) packages")
                            .font(BrewweryFont.caption)
                            .foregroundStyle(BrewweryColor.mutedForeground)
                    }
                }
                ForEach(group.receipts) { receipt in
                    if receipt.id != group.receipts.first?.id { Divider().overlay(BrewweryColor.border) }
                    HistoryCommand(receipt: receipt)
                }
                if let impact = group.impact {
                    UpgradeImpactSection(impact: impact)
                }
            }
        }
    }
}

private struct HistoryCommand: View {
    @Environment(AppEnvironment.self) private var brewwery
    let receipt: HistoryGroup.Receipt
    private var entry: HistoryEntry { receipt.entry }
    private var title: Text {
        if entry.status == .failed, entry.selectedUpgradeResults != nil {
            return Text("Upgrade command failed")
        }
        return Text(verbatim: entry.title)
    }

    var body: some View {
        let output = entry.combinedOutput
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(alignment: .top, spacing: Metrics.cardSpacing) {
                VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                    HStack(spacing: Metrics.tightSpacing) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13))
                            .foregroundStyle(BrewweryColor.accent)
                        title
                            .font(BrewweryFont.panelTitle)
                            .foregroundStyle(BrewweryColor.foreground)
                            .lineLimit(1)
                    }

                    HStack(spacing: Metrics.tightSpacing) {
                        BrewweryBadge(text: entry.kind.label)
                        if entry.selectedUpgradeResults != nil, entry.status == .success {
                            BrewweryBadge(text: "Command completed")
                        } else {
                            BrewweryBadge(text: entry.status.label, tone: tone)
                        }
                        Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                        if let target = entry.target {
                            Text("Target: \(target)").lineLimit(1)
                        }
                    }
                    .font(BrewweryFont.caption)
                    .foregroundStyle(BrewweryColor.mutedForeground)

                    if let command = entry.command {
                        Text(command)
                            .font(BrewweryFont.monoCaption)
                            .foregroundStyle(BrewweryColor.mutedForeground)
                            .textSelection(.enabled)
                    }

                    if let error = entry.error {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(error.message)
                            Text(error.code.rawValue).font(BrewweryFont.monoCaption)
                        }
                        .font(BrewweryFont.body)
                        .foregroundStyle(BrewweryColor.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Metrics.rowSpacing)
                        .background(BrewweryColor.dangerBackground)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                                .strokeBorder(BrewweryColor.dangerBorder, lineWidth: 1)
                        )
                    }
                }

                Spacer(minLength: Metrics.tightSpacing)

                VStack(alignment: .trailing, spacing: Metrics.tightSpacing) {
                    ActionButton(title: "Copy", systemImage: "doc.on.clipboard", height: Metrics.compactControlHeight) {
                        Clipboard.copy(output)
                    }
                    .disabled(output.isEmpty)

                    if entry.status == .failed {
                        ActionButton(title: "Report", systemImage: "ladybug", height: Metrics.compactControlHeight) {
                            brewwery.reportFailure(of: entry)
                        }
                        .help("Report this failure on GitHub or by email")
                    }
                }
            }

            if !receipt.results.isEmpty {
                SelectedUpgradeResultsList(results: receipt.results, remaining: receipt.remaining)
            }
            if !output.isEmpty {
                OutputDisclosure(label: "Show output details", content: preview(output), maxHeight: 288)
            }
        }
    }

    private func preview(_ output: String) -> String {
        let prefix = output.prefix(8_000)
        guard prefix.endIndex != output.endIndex else { return output }
        return String(prefix) + "\n\n[Preview trimmed. Use Copy to copy the stored details.]"
    }

    private var tone: BrewweryBadge.Tone {
        switch entry.status {
        case .success: .success
        case .failed: .danger
        case .cancelled, .interrupted: .warning
        }
    }
}
