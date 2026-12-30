import BrewweryCore
import SwiftUI

struct DiskUsageView: View {
    @Environment(AppEnvironment.self) private var app
    private var model: CleanupModel { app.cleanup }

    var body: some View {
        BrewweryHeaderCard {
            HStack(spacing: Metrics.tightSpacing) {
                Label("Disk usage", systemImage: "internaldrive")
                    .font(BrewweryFont.panelTitle)
                    .foregroundStyle(BrewweryColor.foreground)
                Spacer()
                if model.isScanning {
                    ActionButton(title: model.isCancellingScan ? "Cancelling..." : "Cancel",
                                 systemImage: "xmark", height: Metrics.compactControlHeight) {
                        model.invalidate()
                    }
                    .disabled(model.isCancellingScan)
                } else {
                    ActionButton(
                        title: model.diskUsage == nil ? "Scan disk usage" : "Rescan",
                        systemImage: "arrow.clockwise", height: Metrics.compactControlHeight
                    ) { model.startScan() }
                    .disabled(model.isPreviewing || app.isPreparing || app.operations.isRunning || app.recovery != .none)
                }
            }
        } content: {
            if model.isScanning {
                HStack(spacing: Metrics.rowSpacing) {
                    ProgressView().controlSize(.small)
                    Text(model.isCancellingScan ? "Cancelling..." : "Scanning Homebrew storage...")
                }
                .accessibilityElement(children: .combine)
            } else if let error = model.scanError {
                ErrorDescriptionView(error: error)
            } else if let report = model.diskUsage {
                summary(report)
            } else {
                Text("Measure formulae, Caskroom and cache files. Nothing is removed without confirmation.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(BrewweryFont.body)
        .foregroundStyle(BrewweryColor.mutedForeground)
    }

    private func summary(_ report: DiskUsage) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            HStack(alignment: .top) {
                metric("Total on disk", value: size(report.total), color: BrewweryColor.foreground)
                Spacer()
                metric("Estimated savings", value: report.estimatedCleanup ?? String(localized: "Unknown"),
                       color: report.estimatedCleanup == nil ? BrewweryColor.mutedForeground : BrewweryColor.success)
            }
            GeometryReader { geometry in
                let scale = geometry.size.width / CGFloat(max(1, report.total))
                HStack(spacing: 0) {
                    BrewweryColor.accent.frame(width: scale * CGFloat(report.cellar))
                    BrewweryColor.caskAccent.frame(width: scale * CGFloat(report.caskroom))
                    BrewweryColor.success.frame(width: scale * CGFloat(report.cache))
                }
            }
            .frame(height: 8)
            .background(BrewweryColor.border)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            HStack(spacing: Metrics.cardSpacing) {
                category("Formulae", bytes: report.cellar, color: BrewweryColor.accent)
                category("Caskroom", bytes: report.caskroom, color: BrewweryColor.caskAccent)
                category("Cache", bytes: report.cache, color: BrewweryColor.success)
            }
            Text("Apps outside Caskroom are excluded. Homebrew estimates savings with brew cleanup -n.")
                .font(BrewweryFont.caption)
                .fixedSize(horizontal: false, vertical: true)
            if !report.packages.isEmpty {
                Divider().overlay(BrewweryColor.border)
                @Bindable var model = model
                DiskPackageList(report: report, selection: $model.selectedPackages, query: model.packageFilter)
            }
        }
    }

    private func metric(_ title: LocalizedStringResource, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(value).font(BrewweryFont.statValue).foregroundStyle(color).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func category(_ title: LocalizedStringResource, bytes: Int64, color: Color) -> some View {
        HStack(spacing: Metrics.tightSpacing) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(title)
            Text(size(bytes)).foregroundStyle(BrewweryColor.foreground).monospacedDigit()
        }
        .font(BrewweryFont.captionEmphasis)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
    }
}

private struct DiskPackageList: View {
    let report: DiskUsage
    @Binding var selection: Set<PackageReference>
    let query: String

    private var filtered: [DiskUsage.Package] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? report.packages : report.packages.filter { $0.id.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        let items = filtered
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(spacing: Metrics.tightSpacing) {
                Text("Packages")
                    .font(BrewweryFont.panelTitle)
                    .foregroundStyle(BrewweryColor.foreground)
                    .accessibilityAddTraits(.isHeader)
                BrewweryBadge(verbatim: "\(items.count)")
            }
            if items.isEmpty {
                Text("No packages found")
            } else {
                BrewweryTable(
                    accessibilityLabel: "Package sizes", items: items,
                    columns: [
                        TableColumnSpec("Package", width: .flexible(minimum: 216, weight: 1)) { item in
                            Toggle(isOn: Binding(
                                get: { selection.contains(item.reference) },
                                set: { selected in
                                    if selected { selection.insert(item.reference) }
                                    else { selection.remove(item.reference) }
                                }
                            )) {
                                packageName(item)
                            }
                            .toggleStyle(.checkbox)
                        },
                        sizeColumn("Size", width: 110) { $0.bytes },
                        sizeColumn("Dependencies", width: 146) { $0.dependencyBytes },
                        sizeColumn("Total", width: 110) { $0.total }
                    ],
                    rowHeight: 44, maxHeight: 220, activatesOnRowClick: false,
                    onActivate: { selection.formSymmetricDifference([$0.reference]) }
                )
                .frame(height: 40 + CGFloat(min(5, items.count)) * 44)
            }
            if !selection.isEmpty {
                breakdown(report.footprint(for: selection))
            }
            if report.packages.contains(where: { $0.dependencyBytes == nil }) {
                Text("Dependency information is incomplete.")
                    .font(BrewweryFont.caption)
                    .foregroundStyle(BrewweryColor.warning)
            }
        }
    }

    private func packageName(_ item: DiskUsage.Package) -> some View {
        HStack(spacing: Metrics.tightSpacing) {
            Text(verbatim: item.reference.name)
                .font(BrewweryFont.controlLabel)
                .foregroundStyle(BrewweryColor.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.reference.name)
            BrewweryBadge.kind(item.reference.kind).fixedSize()
        }
    }

    private func sizeColumn(_ title: LocalizedStringResource, width: CGFloat,
                            value: @escaping (DiskUsage.Package) -> Int64?) -> TableColumnSpec<DiskUsage.Package> {
        TableColumnSpec(title, width: .fixed(width), alignment: .trailing) { item in
            amount(value(item))
        }
    }

    private func amount(_ bytes: Int64?) -> some View {
        Text(bytes?.formatted(.byteCount(style: .file, spellsOutZero: false)) ?? String(localized: "Unknown"))
            .foregroundStyle(bytes == nil ? BrewweryColor.mutedForeground : BrewweryColor.foreground)
            .monospacedDigit()
            .lineLimit(1)
    }

    private func breakdown(_ footprint: DiskUsage.Footprint) -> some View {
        VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
            HStack {
                Text("\(selection.count) selected")
                    .font(BrewweryFont.controlLabel)
                    .foregroundStyle(BrewweryColor.foreground)
                Button("Clear selection") { selection.removeAll() }
                    .brewweryButton(.ghost, height: Metrics.compactControlHeight)
                Spacer()
                Text("Total")
                amount(footprint.total).font(BrewweryFont.panelTitle)
            }
            HStack {
                Text("Packages")
                amount(footprint.bytes)
                Spacer()
                Text("Dependencies")
                amount(footprint.dependencyBytes)
            }
            if !footprint.dependencies.isEmpty {
                Divider().overlay(BrewweryColor.border)
                ScrollView {
                    LazyVStack(spacing: Metrics.tightSpacing) {
                        ForEach(footprint.dependencies) { dependency in
                            HStack(spacing: Metrics.tightSpacing) {
                                packageName(dependency)
                                if footprint.shared.contains(dependency.reference) {
                                    BrewweryBadge(text: "Shared", tone: .success)
                                        .help("Counted once across selected packages.")
                                }
                                Spacer()
                                amount(dependency.bytes)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 168)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
