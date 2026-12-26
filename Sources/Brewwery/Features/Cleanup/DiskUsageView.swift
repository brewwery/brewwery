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
            if !report.largest.isEmpty {
                Divider().overlay(BrewweryColor.border)
                Text("Largest packages")
                    .font(BrewweryFont.panelTitle)
                    .foregroundStyle(BrewweryColor.foreground)
                VStack(spacing: Metrics.rowSpacing) {
                    ForEach(report.largest) { item in
                        HStack(spacing: Metrics.tightSpacing) {
                            let isCask = item.reference.kind == .cask
                            Image(systemName: isCask ? "archivebox" : "shippingbox")
                                .foregroundStyle(isCask ? BrewweryColor.caskAccent : BrewweryColor.accent)
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            Text(verbatim: item.reference.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(BrewweryColor.foreground)
                            BrewweryBadge.kind(item.reference.kind)
                            Spacer()
                            Text(size(item.bytes)).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Text("Apps outside Caskroom are excluded. Homebrew estimates savings with brew cleanup -n.")
                .font(BrewweryFont.caption)
                .fixedSize(horizontal: false, vertical: true)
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
