import BrewweryCore
import Foundation

enum PackageOutcome: CaseIterable, Hashable {
    case updated, unchanged, notRun, unverified

    init(_ result: SelectedUpgradeResult) {
        switch result.outcome {
        case .updated: self = .updated
        case .unchanged: self = .unchanged
        case .notRun: self = .notRun
        case .unverified: self = .unverified
        }
    }

    func countLabel(_ count: Int) -> LocalizedStringResource {
        switch self {
        case .updated: "\(count) updated"
        case .unchanged: "\(count) unchanged"
        case .notRun: "\(count) not run"
        case .unverified: "\(count) unverified"
        }
    }
}

struct HistoryGroup: Identifiable {
    struct Receipt: Identifiable {
        let entry: HistoryEntry
        let results: [SelectedUpgradeResult]
        var id: UUID { entry.id }
        var remaining: RemainingUpgrade? { entry.remainingUpgrade?.restricted(to: results) }
    }

    let id: UUID
    let receipts: [Receipt]
    let packageCount: Int
    let impact: UpgradeImpact?
    var visibleCount: Int { receipts.reduce(0) { $0 + $1.results.count } }
    var summary: [PackageOutcome: Int] {
        receipts.reduce(into: [:]) { counts, receipt in
            for result in receipt.results { counts[PackageOutcome(result), default: 0] += 1 }
        }
    }
}

struct HistoryFilter: Equatable {
    var kind: HistoryOperationKind?
    var status: HistoryStatus?
    var outcome: PackageOutcome?
    var query = ""

    func groups(in entries: [HistoryEntry]) -> [HistoryGroup] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep newest selections first but show the commands within each in execution order.
        let groups = Dictionary(grouping: entries) { $0.upgradeGroupID ?? $0.id }
        var seen = Set<UUID>()
        return entries.compactMap { entry in
            let id = entry.upgradeGroupID ?? entry.id
            guard seen.insert(id).inserted, let batch = groups[id] else { return nil }
            // The comparison spans both commands. It has no per-package outcome or retry action.
            let impact = outcome == nil ? batch.first(where: { $0.upgradeImpact != nil })?.upgradeImpact : nil
            let matchesImpact = !text.isEmpty && (impact?.changes.contains {
                $0.id.localizedCaseInsensitiveContains(text) || $0.displayName.localizedCaseInsensitiveContains(text)
            } == true || impact?.serviceHealth?.changes.contains { $0.name.localizedCaseInsensitiveContains(text) } == true)
            let receipts = batch.reversed().compactMap { match($0, text: text, matchesImpact: matchesImpact) }
            guard !receipts.isEmpty else { return nil }
            let count = batch.reduce(0) { $0 + ($1.selectedUpgradeResults?.count ?? 0) }
            return HistoryGroup(id: id, receipts: receipts, packageCount: count,
                                impact: text.isEmpty || matchesImpact ? impact : nil)
        }
    }

    private func match(_ entry: HistoryEntry, text: String, matchesImpact: Bool) -> HistoryGroup.Receipt? {
        let family: HistoryOperationKind = entry.kind == .brewfileInstall ? .brewfileExport : entry.kind
        guard kind == nil || family == kind, status == nil || status == entry.status else { return nil }
        let all = entry.selectedUpgradeResults ?? []
        var rows = all
        if !text.isEmpty {
            let packages = all.filter {
                $0.package.name.localizedCaseInsensitiveContains(text) ||
                $0.displayName.localizedCaseInsensitiveContains(text) ||
                $0.id.localizedCaseInsensitiveContains(text)
            }
            if !packages.isEmpty || matchesImpact {
                rows = packages
            } else {
                // Keep full-text search for older entries and logs, but never match a
                // different package's outcome just because the command mentions both.
                guard outcome == nil else { return nil }
                let fields = [entry.title, entry.command, entry.target, entry.details,
                              entry.stdout, entry.stderr, entry.error?.code.rawValue,
                              entry.error?.message, entry.error?.raw]
                guard fields.contains(where: { $0?.localizedCaseInsensitiveContains(text) == true }) else { return nil }
            }
        }
        if let outcome {
            rows = rows.filter { PackageOutcome($0) == outcome }
            guard !rows.isEmpty else { return nil }
        }
        return HistoryGroup.Receipt(entry: entry, results: rows)
    }
}
