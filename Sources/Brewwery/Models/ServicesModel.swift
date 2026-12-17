import BrewweryCore
import SwiftUI

/// `hooks/use-services.ts`.
@MainActor
@Observable
final class ServicesModel {
    private(set) var services: [BrewService] = []
    private(set) var isLoading = true
    private(set) var error: BrewweryError?

    private let client: HomebrewClient
    private var generation = 0

    func invalidate() {
        generation += 1
        services = []
        isLoading = false
        error = nil
    }

    init(client: HomebrewClient) {
        self.client = client
    }

    func count(of status: ServiceStatus) -> Int {
        services.count { $0.status == status }
    }

    /// Running services first, then the rest — the Dashboard preview order.
    var runningFirst: [BrewService] {
        services.filter { $0.status == .started } + services.filter { $0.status != .started }
    }

    func refresh() async {
        generation += 1
        let request = generation
        isLoading = true
        error = nil
        defer { if generation == request { isLoading = false } }

        do {
            let fresh = try await client.services()
            if generation == request { services = fresh }
        } catch {
            if generation == request { self.error = error }
        }
    }
}
