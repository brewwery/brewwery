import BrewweryCore
import SwiftUI

/// Lives only as long as this confirmation. Dismissing it cancels the read-only probes.
struct UpgradePreviewView<Actions: View>: View {
    @Environment(AppEnvironment.self) private var app
    let request: ConfirmationRequest
    let selection: UpgradeSelection
    @ViewBuilder let actions: (Bool) -> Actions

    @State private var preview: UpgradePreview?
    @State private var failed = false

    var body: some View {
        let stale = failed || !app.updates.stillAvailable(selection)
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            Label {
                Text(request.title).font(BrewweryFont.sectionTitle)
            } icon: {
                Image(systemName: "arrow.down.circle").foregroundStyle(BrewweryColor.accent)
            }
            if stale {
                Label("Selection could not be verified", systemImage: "exclamationmark.triangle")
                    .font(BrewweryFont.controlLabel)
                    .foregroundStyle(BrewweryColor.accent)
                Text("Refresh the list and try again.")
                    .foregroundStyle(BrewweryColor.mutedForeground)
            } else {
                if preview == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Loading upgrade preview...")
                    }
                    .foregroundStyle(BrewweryColor.mutedForeground)
                }
                ViewThatFits(in: .vertical) {
                    details.fixedSize(horizontal: false, vertical: true)
                    ScrollView { details.padding(.trailing, Metrics.tightSpacing) }
                        .frame(maxHeight: 460)
                }
                if let preview, preview.versionsIncomplete {
                    warning("Some package versions are unknown.")
                }
                if let note = request.note {
                    Text(note)
                        .font(BrewweryFont.caption)
                        .foregroundStyle(BrewweryColor.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            actions(preview != nil && !stale)
        }
        .font(BrewweryFont.body)
        .foregroundStyle(BrewweryColor.foreground)
        .task {
            do {
                let result = try await app.client.upgradePreview(for: selection.items, installation: selection.installation)
                guard !Task.isCancelled else { return }
                preview = result
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            packages(request.message, selection.items)
            if let preview {
                if !preview.dependencies.isEmpty {
                    packages("May also change", preview.dependencies)
                }
                if preview.dependenciesIncomplete {
                    warning("Dependency information is incomplete.")
                }
                if !preview.runningServices.isEmpty {
                    VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                        Text("Running services").font(BrewweryFont.panelTitle)
                        ForEach(preview.runningServices) { service in
                            HStack {
                                Text(verbatim: service.name)
                                Spacer()
                                BrewweryBadge(text: "Running", tone: .success)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if preview.servicesIncomplete {
                    warning("Service status is incomplete.")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                Text("Brewwery will run").font(BrewweryFont.panelTitle)
                ForEach(request.commands, id: \.self) { command in
                    Text(verbatim: command)
                        .font(BrewweryFont.monoCaption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func warning(_ message: LocalizedStringResource) -> some View {
        Label { Text(message) } icon: { Image(systemName: "exclamationmark.triangle") }
            .font(BrewweryFont.captionEmphasis)
            .foregroundStyle(BrewweryColor.accent)
    }

    private func packages(_ title: LocalizedStringResource, _ rows: [OutdatedPackage]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
            Text(title).font(BrewweryFont.panelTitle)
            ForEach(rows) { row in
                HStack(spacing: Metrics.tightSpacing) {
                    Text(verbatim: preview?.displayName(for: row) ?? row.name)
                        .font(BrewweryFont.controlLabel)
                    BrewweryBadge.kind(row.kind)
                    Spacer(minLength: 0)
                    Text(verbatim: row.installedVersions.isEmpty
                        ? version(row.currentVersion) : row.installedVersions.map { version($0) }.joined(separator: ", "))
                        .foregroundStyle(BrewweryColor.mutedForeground)
                    Image(systemName: "arrow.right").font(BrewweryFont.caption)
                        .foregroundStyle(BrewweryColor.mutedForeground)
                    Text(verbatim: version(row.latestVersion))
                }
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func version(_ value: String?) -> String {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Unknown")
        }
        return value
    }
}
