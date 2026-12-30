import BrewweryCore
import SwiftUI

/// `components/ui/operation-progress-panel.tsx` — the live output card shown while a
/// mutating Homebrew command runs, with a confirmation-gated Cancel button.
struct OperationProgressPanel: View {
    @Environment(AppEnvironment.self) private var brewwery
    @State private var cancelRequest: ConfirmationRequest?

    var body: some View {
        if let progress = brewwery.operations.progress {
            content(progress)
                .confirmation($cancelRequest, isWorking: brewwery.operations.isCancelling) { request in
                    Task { await brewwery.operations.cancel(id: request.id) }
                }
                .onChange(of: progress.id) { cancelRequest = nil }
                .onChange(of: progress.status) { cancelRequest = nil }
        }
    }

    private func content(_ progress: OperationProgress) -> some View {
        BrewweryCard {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header(progress)
                if let results = progress.selectedUpgradeResults {
                    SelectedUpgradeResultsList(results: results, remaining: progress.remainingUpgrade)
                } else {
                    metadata(progress)
                    progressBar(progress)
                    output(progress)
                }

                if let error = progress.error {
                    Text(error.friendlyMessage)
                        .font(BrewweryFont.body)
                        .foregroundStyle(progress.status == .cancelled ? BrewweryColor.accent : BrewweryColor.danger)
                }
                if let impact = progress.upgradeImpact {
                    UpgradeImpactSection(impact: impact, progressID: progress.id)
                }
                if progress.selectedUpgradeResults != nil {
                    DisclosureGroup("Last command output") {
                        VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                            Text(verbatim: progress.command)
                                .font(BrewweryFont.monoCaption)
                                .textSelection(.enabled)
                            output(progress)
                        }
                    }
                    .id(progress.id)
                }
            }
        }
    }

    private func header(_ progress: OperationProgress) -> some View {
        HStack(alignment: .center, spacing: Metrics.rowSpacing) {
            StatusGlyph(status: progress.status)

            VStack(alignment: .leading, spacing: 2) {
                Text(progress.selectedUpgradeResults == nil ? title(for: progress.status) : "Selected upgrade results")
                    .font(BrewweryFont.controlLabel)
                    .foregroundStyle(BrewweryColor.foreground)
                if let results = progress.selectedUpgradeResults {
                    Text("\(results.count) selected")
                        .font(BrewweryFont.caption)
                        .foregroundStyle(BrewweryColor.mutedForeground)
                } else {
                    Text(progress.command)
                        .font(BrewweryFont.monoCaption)
                        .foregroundStyle(BrewweryColor.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: Metrics.tightSpacing)

            if progress.status == .running {
                ActionButton(
                    title: brewwery.operations.isCancelling ? "Cancelling..." : "Cancel operation",
                    systemImage: "stop.fill",
                    height: Metrics.compactControlHeight
                ) {
                    cancelRequest = ConfirmationRequest(
                        id: progress.id,
                        title: "Cancel this Homebrew operation?",
                        message: "Brewwery will stop the active Homebrew process. The package may require a retry or Homebrew cleanup afterward.",
                        confirmLabel: "Cancel operation"
                    )
                }
                .disabled(brewwery.operations.isCancelling)
            } else {
                // A failure is the moment a report is most useful and the output is all here.
                if progress.status == .failed || progress.status == .timedOut {
                    ActionButton(
                        title: "Report this failure",
                        systemImage: "ladybug",
                        height: Metrics.compactControlHeight
                    ) {
                        brewwery.reportFailure(of: progress)
                    }
                }
                Button("Dismiss") { brewwery.operations.clear() }
                    .brewweryButton(.ghost, height: Metrics.compactControlHeight)
                    .disabled(brewwery.operations.isRunning)
            }
        }
    }

}

struct SelectedUpgradeResultsList: View {
    @Environment(AppEnvironment.self) private var brewwery
    @State private var isChecking = false
    let results: [SelectedUpgradeResult]
    let remaining: RemainingUpgrade?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Metrics.tightSpacing) {
                ForEach(results) { row in
                    HStack(spacing: Metrics.tightSpacing) {
                        Text(verbatim: row.displayName)
                            .font(BrewweryFont.controlLabel)
                        BrewweryBadge.kind(row.package.kind)
                        Spacer(minLength: Metrics.tightSpacing)
                        switch row.outcome {
                        case .updated(let from, let to):
                            Text("Updated: \(from.joined(separator: ", ")) → \(to)")
                                .foregroundStyle(BrewweryColor.success)
                        case .unchanged(let versions):
                            Text("Unchanged: \(versions.joined(separator: ", "))")
                        case .notRun:
                            Text("Not run")
                        case .unverified:
                            Text("Could not verify")
                                .foregroundStyle(BrewweryColor.warning)
                        }
                    }
                    .font(BrewweryFont.body)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(Metrics.tightSpacing)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 192)
        .fixedSize(horizontal: false, vertical: true)

        if let remaining {
            ActionButton(
                title: "Review remaining (\(remaining.items.count))",
                systemImage: "checklist",
                height: Metrics.compactControlHeight,
                isBusy: isChecking
            ) {
                isChecking = true
                Task {
                    defer { isChecking = false }
                    await brewwery.reviewRemaining(remaining)
                }
            }
            .disabled(isChecking || !brewwery.canReviewRemaining)
        }
    }

}

struct UpgradeImpactSection: View {
    let impact: UpgradeImpact
    var progressID: UUID?

    var body: some View {
        if let health = impact.serviceHealth {
            ServiceHealthSection(health: health, progressID: progressID)
        }
        if !impact.changes.isEmpty || impact.isIncomplete {
            VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
                Divider().overlay(BrewweryColor.border)
                Text("Other detected changes")
                    .font(BrewweryFont.panelTitle)
                    .accessibilityAddTraits(.isHeader)
                if !impact.changes.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: Metrics.tightSpacing) {
                            ForEach(impact.changes) { change in
                                HStack(spacing: Metrics.tightSpacing) {
                                    Text(verbatim: change.displayName)
                                        .font(BrewweryFont.controlLabel)
                                    BrewweryBadge.kind(change.package.kind)
                                    Spacer(minLength: Metrics.tightSpacing)
                                    Text(verbatim: "\(change.before.joined(separator: ", ")) → \(change.after.joined(separator: ", "))")
                                        .font(BrewweryFont.body.monospacedDigit())
                                        .multilineTextAlignment(.trailing)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.horizontal, Metrics.tightSpacing)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 144)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if impact.isIncomplete {
                    Text("Some installed versions could not be compared.")
                        .font(BrewweryFont.caption)
                        .foregroundStyle(BrewweryColor.warning)
                }
            }
        }
    }
}

private struct ServiceHealthSection: View {
    @Environment(AppEnvironment.self) private var app
    let health: ServiceHealth
    // History is a receipt, never a source of commands.
    let progressID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.tightSpacing) {
            Divider().overlay(BrewweryColor.border)
            Text("Service Health")
                .font(BrewweryFont.panelTitle)
                .accessibilityAddTraits(.isHeader)
            ForEach(health.changes) { change in
                HStack(spacing: Metrics.tightSpacing) {
                    Text(verbatim: change.name)
                        .font(BrewweryFont.controlLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    HStack(spacing: Metrics.tightSpacing) {
                        BrewweryBadge(text: "Running", tone: .success)
                        Image(systemName: "arrow.right")
                            .font(BrewweryFont.caption)
                            .foregroundStyle(BrewweryColor.mutedForeground)
                        BrewweryBadge(text: change.after == .stopped ? "Stopped" : change.after.label,
                                     tone: change.after == .stopped ? .warning : .danger)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    if let progressID {
                        ActionButton(title: "Restart", systemImage: "arrow.clockwise", height: Metrics.compactControlHeight) {
                            app.requestServiceRestart(change, progressID: progressID)
                        }
                        .fixedSize()
                        .accessibilityValue(Text(verbatim: change.name))
                        .disabled(!app.canRequestRestart(change, progressID: progressID))
                    }
                }
            }
            if health.isIncomplete {
                Text("Service status is incomplete.")
                    .font(BrewweryFont.caption)
                    .foregroundStyle(BrewweryColor.warning)
            }
        }
    }
}

extension OperationProgressPanel {
    private func metadata(_ progress: OperationProgress) -> some View {
        HStack(alignment: .top, spacing: Metrics.cardSpacing) {
            MetaColumn(label: "Target", value: Text(verbatim: progress.target ?? progress.command))
            MetaColumn(label: "Work", value: Text(summary(progress).work))
            MetaColumn(label: "Safety timeout", value: Text("\(progress.timeoutSeconds / 60) min"))
            MetaColumn(label: "Operation ID", value: Text(verbatim: shortID(progress.id)), monospaced: true)
        }
        .padding(Metrics.rowSpacing)
        .background(BrewweryColor.background.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                .strokeBorder(BrewweryColor.border, lineWidth: 1)
        )
    }

    private func progressBar(_ progress: OperationProgress) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(summary(progress).status)
                Spacer()
                Text(progress.status.label)
            }
            .font(BrewweryFont.caption)
            .foregroundStyle(BrewweryColor.mutedForeground)

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(BrewweryColor.muted)
                    Capsule()
                        .fill(barColor(progress.status))
                        .frame(width: geometry.size.width * fraction(progress))
                        .animation(.easeOut(duration: 0.25), value: fraction(progress))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityLabel("Operation progress")
            .accessibilityValue(Text(summary(progress).status))
        }
    }

    private func output(_ progress: OperationProgress) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if progress.lines.isEmpty {
                        Text(progress.status == .running ? LocalizedStringResource("Waiting for Homebrew output...") : "No command output")
                            .font(BrewweryFont.monoCaption)
                            .foregroundStyle(BrewweryColor.mutedForeground)
                    }
                    ForEach(progress.lines) { line in
                        Text(line.text)
                            .font(BrewweryFont.monoCaption)
                            .foregroundStyle(
                                line.stream == .stderr ? BrewweryColor.warning : BrewweryColor.mutedForeground
                            )
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(Metrics.rowSpacing)
            }
            .frame(height: 192)
            .background(BrewweryColor.background.opacity(0.7))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                    .strokeBorder(BrewweryColor.border, lineWidth: 1)
            )
            .onChange(of: progress.lines.count) {
                guard let last = progress.lines.last else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    // MARK: - Presentation helpers

    private func title(for status: OperationStatus) -> LocalizedStringResource {
        switch status {
        case .running: "Running Homebrew operation"
        case .success: "Operation completed"
        case .cancelled: "Operation cancelled"
        case .timedOut: "Operation timed out"
        case .failed: "Operation failed"
        }
    }

    private func barColor(_ status: OperationStatus) -> Color {
        switch status {
        case .cancelled: BrewweryColor.accent
        case .failed, .timedOut: BrewweryColor.danger
        case .success: BrewweryColor.success
        case .running: BrewweryColor.accent
        }
    }

    /// `progressSummary()` — Homebrew gives no percentage, so the bar advances with each
    /// `==>` phase and is capped well short of full until the command actually finishes.
    private func fraction(_ progress: OperationProgress) -> Double {
        guard progress.status == .running else { return 1 }
        let phases = (progress.stdout + "\n" + progress.stderr)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .count { $0.hasPrefix("==>") }
        return min(0.85, max(0.12, Double(phases) * 0.12))
    }

    private func summary(_ progress: OperationProgress) -> (work: LocalizedStringResource, status: LocalizedStringResource) {
        let text = progress.stdout + "\n" + progress.stderr
        let queued = queuedPackageCount(in: text)

        let work: LocalizedStringResource = switch progress.kind {
        case .service: "Service action"
        case .cleanup: "Cleanup run"
        case .bundle: "Brewfile install"
        default: queued == 1 ? "1 package queued" : "\(queued) packages queued"
        }

        let status: LocalizedStringResource = switch progress.status {
        case .success:
            switch progress.kind {
            case .service: "Service action completed"
            case .cleanup: "Cleanup completed"
            case .bundle: "Brewfile install completed"
            default: queued == 1 ? "1 of 1 package completed" : "\(queued) packages completed"
            }
        case .failed: "Stopped with an error"
        case .cancelled: "Cancelled by user"
        case .timedOut: "Stopped by safety timeout"
        case .running:
            switch progress.kind {
            case .service: "Running service action"
            case .cleanup: "Running Homebrew cleanup"
            case .bundle: "Installing from Brewfile"
            default: queued == 1 ? "Processing 1 package" : "Processing \(queued) packages"
            }
        }

        return (work, status)
    }

    /// `parseQueuedPackageCount()` — "Upgrading N outdated packages" is the only count
    /// Homebrew reports up front.
    private func queuedPackageCount(in text: String) -> Int {
        guard let range = text.range(of: #"Upgrading\s+(\d+)\s+outdated package"#, options: [.regularExpression, .caseInsensitive]) else {
            return 1
        }
        let digits = text[range].filter(\.isNumber)
        return Int(digits) ?? 1
    }

    private func shortID(_ id: UUID) -> String {
        String(id.uuidString.split(separator: "-").first ?? "")
    }
}

private struct StatusGlyph: View {
    let status: OperationStatus
    @State private var isSpinning = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundStyle(tint)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .animation(
                status == .running ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                value: isSpinning
            )
            .onAppear { isSpinning = status == .running }
            .onChange(of: status) { isSpinning = status == .running }
    }

    private var symbol: String {
        switch status {
        case .running: "arrow.triangle.2.circlepath"
        case .success: "checkmark.circle"
        default: "xmark.circle"
        }
    }

    private var tint: Color {
        switch status {
        case .running: BrewweryColor.accent
        case .success: BrewweryColor.success
        case .cancelled: BrewweryColor.accent
        case .failed, .timedOut: BrewweryColor.danger
        }
    }
}

private struct MetaColumn: View {
    let label: LocalizedStringResource
    let value: Text
    var monospaced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(BrewweryFont.caption)
                .foregroundStyle(BrewweryColor.mutedForeground)
            value
                .font(monospaced ? BrewweryFont.monoCaption : BrewweryFont.captionEmphasis)
                .foregroundStyle(BrewweryColor.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
