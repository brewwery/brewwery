import BrewweryCore
import SwiftUI

struct SnapshotsView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var query = ""
    @State private var changesOnly = true
    @State private var pendingDeletion: EnvironmentSnapshot?

    private var model: SnapshotsModel { app.snapshots }
    private var comparing: Bool { model.before != nil }

    var body: some View {
        PageScrollView {
            PageHeader(title: "Environment snapshots", filter: model.after == nil ? nil : $query) {
                if app.operations.isReadingSnapshot {
                    ActionButton(title: app.operations.isCancelling ? "Cancelling..." : "Cancel",
                                 systemImage: "xmark", isBusy: app.operations.isCancelling) {
                        app.operations.cancelSnapshot()
                    }
                    .disabled(app.operations.isCancelling)
                } else {
                    ActionButton(title: model.isCapturing ? "Taking snapshot..." : "Take snapshot",
                                 systemImage: "camera", variant: .primary, isBusy: model.isCapturing) {
                        Task { await app.captureSnapshot() }
                    }
                    .disabled(!app.canCaptureSnapshot)
                }
            }
            if let error = model.error {
                BrewweryCard {
                    VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                        Text("Could not take snapshot").font(BrewweryFont.panelTitle)
                        ErrorDescriptionView(error: error)
                    }
                }
            }
            if let after = model.after, let comparison = model.comparison {
                selectors(after)
                results(comparison)
            } else if model.store.persistenceError != nil {
                StatePanel(title: "Could not load snapshots", kind: .error)
            } else if !model.store.isLoaded || model.isCapturing {
                StatePanel(title: model.isCapturing ? "Taking snapshot..." : "Loading snapshots...", kind: .loading)
            } else if app.system.isHomebrewMissing {
                HomebrewNotFoundPanel()
            } else if model.error == nil {
                StatePanel(title: "No snapshots yet")
            }
        }
        .task { await model.load() }
        .onChange(of: model.after?.id) { query = ""; changesOnly = true }
        .alert("Delete snapshot?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { snapshot in
            Button("Delete snapshot", role: .destructive) { Task { await model.delete(snapshot.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text(verbatim: snapshotTitles[snapshot.id] ?? "")
        }
    }

    private var snapshotTitles: [UUID: String] {
        // JSON timestamps have second precision. Keep rapid captures distinguishable.
        let bySecond = Dictionary(grouping: model.store.entries) { floor($0.capturedAt.timeIntervalSince1970) }
        var titles: [UUID: String] = [:]
        for entries in bySecond.values {
            for (index, snapshot) in entries.reversed().enumerated() {
                let date = snapshot.capturedAt.formatted(date: .abbreviated, time: .standard)
                titles[snapshot.id] = entries.count > 1 ? "\(date) (#\(index + 1))" : date
            }
        }
        return titles
    }

    private func selectors(_ after: EnvironmentSnapshot) -> some View {
        let earlier = model.baselines
        let titles = snapshotTitles
        return BrewweryCard {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack(spacing: Metrics.rowSpacing) {
                    if !earlier.isEmpty {
                        VStack(alignment: .leading) {
                            Text("Before")
                            Picker("Before", selection: Binding(get: { model.before?.id }, set: model.compare)) {
                                Text("No comparison").tag(nil as UUID?)
                                ForEach(earlier) { snapshot in
                                    Text(verbatim: titles[snapshot.id] ?? "").tag(Optional(snapshot.id))
                                }
                            }
                        }
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    VStack(alignment: .leading) {
                        Text(earlier.isEmpty ? "Snapshot" : "After")
                        Picker(earlier.isEmpty ? "Snapshot" : "After",
                               selection: Binding(get: { after.id }, set: { model.selectSnapshot($0) })) {
                            ForEach(model.store.entries) { snapshot in
                                Text(verbatim: titles[snapshot.id] ?? "").tag(snapshot.id)
                            }
                        }
                    }
                    IconButton("Delete snapshot", systemImage: "trash") { pendingDeletion = after }
                        .disabled(model.isCapturing || model.store.hasUnsavedChanges || model.store.persistenceError != nil)
                    Spacer(minLength: 0)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                HStack(spacing: Metrics.tightSpacing) {
                    Image(systemName: "internaldrive").accessibilityHidden(true)
                    Text(verbatim: after.installation.prefix)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(after.installation.prefix)
                    Divider().frame(height: 14)
                    Text("Packages")
                    BrewweryBadge(verbatim: "\(after.packages.count)")
                    Text("Services")
                    BrewweryBadge(verbatim: "\(after.services.count)")
                    Spacer()
                    if comparing {
                        BrewweryTabs(options: [(true, "Changes"), (false, "All")], selection: $changesOnly)
                            .fixedSize()
                    }
                }
            }
            .font(BrewweryFont.captionEmphasis)
            .foregroundStyle(BrewweryColor.mutedForeground)
        }
    }

    private func visible(_ rows: [SnapshotComparison.Row]) -> [SnapshotComparison.Row] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            if comparing && changesOnly && row.change == .unchanged { return false }
            return filter.isEmpty || row.name.localizedCaseInsensitiveContains(filter)
                || row.id.localizedCaseInsensitiveContains(filter)
        }
    }

    @ViewBuilder
    private func results(_ report: SnapshotComparison) -> some View {
        let packages = visible(report.packages)
        let services = visible(report.services)
        if packages.isEmpty && services.isEmpty {
            if !query.isEmpty {
                StatePanel(title: "No matching items")
            } else if comparing && changesOnly {
                StatePanel(title: "No changes")
            } else {
                StatePanel(title: "No packages or services")
            }
        } else {
            if !services.isEmpty { table("Services", rows: services) }
            if !packages.isEmpty { table("Packages", rows: packages) }
        }
    }

    private func table(_ title: LocalizedStringResource, rows: [SnapshotComparison.Row]) -> some View {
        var columns: [TableColumnSpec<SnapshotComparison.Row>] = [
            TableColumnSpec("Name", width: .flexible(minimum: 200, weight: 2)) { row in
                HStack(spacing: Metrics.tightSpacing) {
                    Text(verbatim: row.name)
                        .font(BrewweryFont.controlLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.packageReference?.name ?? row.name)
                    if let ref = row.packageReference { BrewweryBadge.kind(ref.kind) }
                }
            }
        ]
        if comparing { columns.append(valueColumn("Before", key: \.before)) }
        let current: LocalizedStringResource = rows.first?.packageReference == nil ? "Status" : "Version"
        columns.append(valueColumn(comparing ? "After" : current, key: \.after))
        if comparing {
            columns.append(TableColumnSpec("Change", width: .fixed(150), alignment: .trailing) { row in
                switch row.change {
                case .added: BrewweryBadge(text: "Added", tone: .success)
                case .removed: BrewweryBadge(text: "Removed", tone: .danger)
                case .changed: BrewweryBadge(text: "Changed", tone: .accent)
                case .unverified: BrewweryBadge(text: "Unknown", tone: .warning)
                case .unchanged: BrewweryBadge(text: "Unchanged")
                }
            })
        }
        let height = CGFloat(min(8, rows.count)) * 44
        return VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
            HStack(spacing: Metrics.tightSpacing) {
                Text(title).font(BrewweryFont.panelTitle).accessibilityAddTraits(.isHeader)
                BrewweryBadge(verbatim: "\(rows.count)")
            }
            BrewweryTable(accessibilityLabel: title, items: rows, columns: columns,
                          rowHeight: 44, maxHeight: height, onActivate: { _ in })
                .frame(height: 40 + height)
        }
    }

    private func valueColumn(_ title: LocalizedStringResource,
                             key: KeyPath<SnapshotComparison.Row, SnapshotComparison.Value?>)
        -> TableColumnSpec<SnapshotComparison.Row> {
        TableColumnSpec(title, width: .flexible(minimum: 140, weight: 1)) { row in
            switch row[keyPath: key] {
            case .versions(let versions) where !versions.isEmpty:
                let text = versions.joined(separator: ", ")
                Text(verbatim: text).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    .help(text).textSelection(.enabled)
            case .versions:
                Text("Unknown").foregroundStyle(BrewweryColor.mutedForeground)
            case .status(let status):
                ServiceStatusBadge(status: status)
            case nil:
                Text("Not listed").foregroundStyle(BrewweryColor.mutedForeground)
            }
        }
    }
}
