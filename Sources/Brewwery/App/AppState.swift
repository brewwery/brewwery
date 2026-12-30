import BrewweryCore
import SwiftUI

/// Sidebar destinations, in the order and grouping the legacy sidebar used.
enum Page: String, CaseIterable, Identifiable, Hashable {
    case dashboard, discover, search, favorites, packages, casks, taps, updates
    case services, cleanup, doctor, brewfile, snapshots, commands
    case history, settings

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .dashboard: "Dashboard"
        case .discover: "Discover"
        case .search: "Search"
        case .favorites: "Favorites"
        case .packages: "Packages"
        case .casks: "Casks"
        case .taps: "Taps"
        case .updates: "Updates"
        case .services: "Services"
        case .cleanup: "Cleanup"
        case .doctor: "Doctor"
        case .brewfile: "Brewfile"
        case .snapshots: "Snapshots"
        case .commands: "Commands"
        case .history: "History"
        case .settings: "Settings"
        }
    }

    /// SF Symbols chosen to match the lucide icons the legacy sidebar used.
    var systemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.33percent"
        case .discover: "safari"
        case .search: "magnifyingglass"
        case .favorites: "star"
        case .packages: "shippingbox"
        case .casks: "archivebox"
        case .taps: "arrow.triangle.branch"
        case .updates: "arrow.down.circle"
        case .services: "waveform.path.ecg"
        case .cleanup: "sparkles"
        case .doctor: "stethoscope"
        case .brewfile: "doc.text"
        case .snapshots: "camera.viewfinder"
        case .commands: "terminal"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }

    struct Section: Identifiable {
        let id: String
        let title: LocalizedStringResource
        let pages: [Page]
    }

    static let sections: [Section] = [
        Section(id: "library", title: "Library", pages: [.dashboard, .discover, .search, .favorites, .packages, .casks, .taps, .updates]),
        Section(id: "system", title: "System", pages: [.services, .cleanup, .doctor, .brewfile, .snapshots, .commands]),
        Section(id: "app", title: "App", pages: [.history, .settings])
    ]

    /// Every page, top to bottom as the sidebar shows them.
    static let sidebarOrder: [Page] = sections.flatMap(\.pages)

    /// ⌘1…⌘9 go to the first nine sidebar pages, the way Finder and Mail number theirs.
    /// Settings keeps ⌘, rather than a number.
    var shortcutNumber: Int? {
        guard let index = Self.sidebarOrder.firstIndex(of: self), index < 9 else { return nil }
        return index + 1
    }

    var keyboardShortcut: KeyboardShortcut? {
        guard let number = shortcutNumber else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
    }
}

/// A transient notification (`toast-store`).
struct Toast: Identifiable, Equatable {
    enum Tone {
        case success
        case error
        case info
    }

    let id = UUID()
    let tone: Tone
    let title: LocalizedStringResource
    let description: LocalizedStringResource?

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// Navigation and other transient UI state.
///
/// Deliberately small: the legacy Zustand `ui-store` held only the active page and the
/// search query, and everything else lived with its feature.
@MainActor
@Observable
final class AppState {
    var page: Page = .dashboard
    var searchQuery: String = ""
    /// Bumped by ⌘R so pages can re-run their load, matching the legacy remount-on-refresh.
    private(set) var refreshToken = 0
    /// Raised by ⌘K and consumed by whichever search field appears next. A counter would not
    /// do: ⌘K also switches page, so the field that receives focus is a freshly built one
    /// that never saw the change.
    var pendingSearchFocus = false
    /// The status menu can request the Updates dialog even before the window exists.
    var pendingUpdateCheck = false
    /// One-shot navigation from the status menu. Never carry an operation to replay.
    var pendingService: String?
    var pendingHistoryGroup: UUID?
    /// The report the "Report a problem" window is showing, if it is open.
    var problemReport: ProblemReportDraft?

    private(set) var toasts: [Toast] = []
    private var dismissTasks: [UUID: Task<Void, Never>] = [:]

    static let toastLimit = 3
    static let toastDuration = Duration.milliseconds(4_200)

    func select(_ page: Page) {
        if page != .updates { pendingUpdateCheck = false }
        pendingService = nil
        pendingHistoryGroup = nil
        self.page = page
    }

    func requestRefresh() {
        refreshToken += 1
    }

    func beginSearch() {
        select(.search)
        pendingSearchFocus = true
    }

    func show(_ toast: Toast) {
        toasts.insert(toast, at: 0)
        if toasts.count > Self.toastLimit {
            let removed = toasts.suffix(from: Self.toastLimit)
            removed.forEach { dismissTasks.removeValue(forKey: $0.id)?.cancel() }
            toasts = Array(toasts.prefix(Self.toastLimit))
        }

        dismissTasks[toast.id] = Task { [weak self] in
            try? await Task.sleep(for: Self.toastDuration)
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }

    func dismiss(_ id: UUID) {
        toasts.removeAll { $0.id == id }
        dismissTasks.removeValue(forKey: id)?.cancel()
    }

    /// Every completed operation raises a toast, exactly as `history-store.addEntry` did.
    func show(historyEntry entry: HistoryEntry) {
        let tone: Toast.Tone = switch entry.status {
        case .success: .success
        case .cancelled, .interrupted: .info
        case .failed: .error
        }
        // Already translated when the entry was recorded; the command is never translated.
        show(Toast(tone: tone, title: "\(entry.title)", description: entry.command.map { "\($0)" }))
    }
}
