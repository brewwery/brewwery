import BrewweryCore
import SwiftUI

/// The application shell: a fixed 260 pt sidebar, the content area, and a status bar.
///
/// There is no title bar. The window opens with a hidden one and the top of the shell is an
/// empty strip that clears the traffic lights and drags the window; search and Settings live
/// in each page's header instead. A `NavigationSplitView` would bring a collapsible,
/// translucent sidebar Brewwery never had, so the shell is composed explicitly — see
/// `docs/ARCHITECTURE-DECISIONS.md`.
struct RootView: View {
    @Environment(AppEnvironment.self) private var brewwery

    var body: some View {
        VStack(spacing: 0) {
            WindowTopStrip()
            RecoveryBanner()
            if brewwery.favorites.persistenceError != nil || brewwery.history.persistenceError != nil
                || brewwery.ignoredUpdates.persistenceError != nil || brewwery.packageNotifications.hasUnsavedChanges
                || brewwery.snapshots.store.persistenceError != nil {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text("Local data could not be loaded or saved. Keep Brewwery open and retry.")
                    Spacer()
                    Button("Retry") {
                        Task {
                            await brewwery.favorites.retryPersistence()
                            await brewwery.history.retryPersistence()
                            await brewwery.updates.retryIgnoredUpdates()
                            await brewwery.snapshots.retryPersistence()
                            _ = await brewwery.packageNotifications.flushPersistence()
                        }
                    }
                    .brewweryButton(.secondary)
                }
                .font(BrewweryFont.caption)
                .padding(Metrics.rowSpacing)
                .accessibilityElement(children: .contain)
            }

            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: Metrics.sidebarWidth)
                Divider().overlay(BrewweryColor.border)
                PageContainer()
            }

            Divider().overlay(BrewweryColor.border)
            StatusBarView()
        }
        .background(BrewweryColor.appPanel)
        .foregroundStyle(BrewweryColor.foreground)
        .problemReportPresenter(brewwery)
        .overlay(alignment: .bottomTrailing) { ToastViewport() }
        .disabled(brewwery.pendingServiceRestart != nil)
        .overlay {
            if let pending = brewwery.pendingServiceRestart {
                ConfirmationDialogView(
                    request: pending.request,
                    onCancel: { brewwery.cancelServiceRestart() },
                    onConfirm: { Task { await brewwery.confirmServiceRestart(pending.request.id) } }
                )
                .onChange(of: brewwery.operations.progress?.id) { brewwery.cancelServiceRestart() }
                .onChange(of: brewwery.state.page) { brewwery.cancelServiceRestart() }
            }
        }
        // The window's hidden title bar still reserves a safe area; the shell draws under it
        // and `WindowTopStrip` provides the clearance instead.
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// Page-level overlays attach outside this scroll view, so they fill the viewport
/// regardless of the number of rows or the current scroll position.
struct PageScrollView<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { content }
                .padding(.horizontal, Metrics.contentPadding)
                .padding(.top, Metrics.tightSpacing)
                .padding(.bottom, Metrics.contentPadding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(BrewweryColor.appPanel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RecoveryBanner: View {
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        Group {
            switch app.recovery {
            case .none: EmptyView()
            case .busy: banner("Another Brewwery session is changing Homebrew.")
            case .running(let entry):
                banner("Homebrew is still running. Wait before starting another operation.", command: entry.command)
            case .needsReview(let entry):
                banner("Brewwery closed before it received a result.", command: entry.command,
                       action: entry.kind == .cleanup ? "Preview cleanup" : "Refresh data")
            case .unavailable:
                banner("Brewwery cannot verify the last operation. Changes are blocked.", action: "Retry")
            }
        }
        .task(id: app.recovery) {
            switch app.recovery {
            case .busy, .running:
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    await app.checkInterruption()
                }
            default: break
            }
        }
    }

    private func banner(_ title: LocalizedStringResource, command: String? = nil,
                        action: LocalizedStringResource? = nil) -> some View {
        HStack(spacing: Metrics.rowSpacing) {
            Image(systemName: "clock.badge.exclamationmark").foregroundStyle(BrewweryColor.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let command { Text(verbatim: command).font(BrewweryFont.monoCaption).textSelection(.enabled) }
            }
            Spacer()
            if let action {
                Button { Task {
                    if app.recovery == .unavailable { await app.checkInterruption() }
                    else { await app.reviewInterruption() }
                } } label: { Text(action) }
                .brewweryButton(.secondary)
                .disabled(app.isReviewing)
            }
        }
        .font(BrewweryFont.caption)
        .padding(Metrics.rowSpacing)
        .accessibilityElement(children: .contain)
    }
}

/// Routes to the active page. The `id` forces a fresh view identity on ⌘R, which is how the
/// legacy shell re-ran a page's data loading.
private struct PageContainer: View {
    @Environment(AppEnvironment.self) private var brewwery

    var body: some View {
        Group {
            switch brewwery.state.page {
            case .dashboard: DashboardView()
            case .discover: DiscoverView()
            case .search: SearchView()
            case .favorites: FavoritesView()
            case .packages: PackagesView()
            case .casks: CasksView()
            case .taps: TapsView()
            case .updates: UpdatesView()
            case .services: ServicesView()
            case .cleanup: CleanupView()
            case .doctor: DoctorView()
            case .brewfile: BrewfileView()
            case .snapshots: SnapshotsView()
            case .commands: CommandsView()
            case .history: HistoryView()
            case .settings: SettingsView()
            }
        }
        .id("\(brewwery.state.page.rawValue):\(brewwery.state.refreshToken)")
    }
}
