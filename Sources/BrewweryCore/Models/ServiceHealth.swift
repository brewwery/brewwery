import Foundation

/// A comparison of observations, not proof that an upgrade stopped a service.
/// Persist only names and status transitions, never service commands or user paths.
public struct ServiceHealth: Codable, Hashable, Sendable {
    public struct Change: Codable, Hashable, Identifiable, Sendable {
        public let name: String
        public let before: ServiceStatus
        public let after: ServiceStatus
        public var id: String { name }
    }

    public let changes: [Change]
    public let isIncomplete: Bool

    private static func token(_ name: String) -> String {
        String(name.split(separator: "/").last ?? "").lowercased()
    }

    package static func uniqueFormulaIDs(in inventory: [Formula]) -> [String: String] {
        Dictionary(grouping: inventory.map { $0.id.lowercased() }, by: token)
            .compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    init?(formulae: Set<String>, before: [BrewService]?, after: [BrewService]?,
          installedBefore: [Formula]?, installedAfter: [Formula]?) {
        guard !formulae.isEmpty else { return nil }
        guard let before, let after else {
            changes = []
            isIncomplete = true
            return
        }

        let targets = Dictionary(grouping: formulae.map { $0.lowercased() }, by: Self.token)
        let oldIDs = Self.uniqueFormulaIDs(in: installedBefore ?? [])
        let newIDs = Self.uniqueFormulaIDs(in: installedAfter ?? [])
        let previous = Dictionary(grouping: before, by: \.name)
        let current = Dictionary(grouping: after, by: \.name)
        var changes: [Change] = []
        var incomplete = false
        for name in targets.keys.sorted() {
            guard let old = previous[name] else { continue } // Most formulae have no service.
            // brew services uses short names. Never guess between two taps.
            guard let target = targets[name], target.count == 1,
                  (try? HomebrewIdentifier.validateServiceName(name)) != nil,
                  let id = oldIDs[name], id == newIDs[name],
                  target[0] == name || target[0] == id,
                  old.count == 1, old[0].status != .unknown else {
                incomplete = true
                continue
            }
            guard old[0].status == .started else { continue }
            guard let new = current[name], new.count == 1, new[0].status != .unknown else {
                incomplete = true
                continue
            }
            if new[0].status == .stopped || new[0].status == .error {
                changes.append(Change(name: name, before: .started, after: new[0].status))
            }
        }
        guard incomplete || !changes.isEmpty else { return nil }
        self.changes = changes
        isIncomplete = incomplete
    }
}
